# The books side of the server: how a book gets from the phone into the Library.
#
#   phone --(Syncthing)--> Archive            the permanent copy of every book file
#     --(books-bridge: copies new files)--> Calibre-Web's inbox
#       --(Calibre-Web-Automated imports, then empties the inbox)--> Library
#
# module.nix takes it from there: Library --> the Shelf on the Kobo.
#
# Design notes:
#   * The Archive is never changed by us. The bridge only copies out of it.
#   * Calibre-Web deletes each file from its inbox after importing it. The
#     bridge keeps a marker per file (path, size, time), so a file that has
#     been imported is never copied in again.
#   * Calibre-Web listens on this machine only (127.0.0.1). Publishing it is
#     the host's business: a tunnel, a reverse proxy, or nothing.
#
# The host still owns Syncthing itself (services.syncthing: which user, where
# its settings live, its web page), the container backend, and the secret file
# named in library.environmentFile.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.reading;
  books = cfg.library;

  archiveDir = "${cfg.booksDir}/archive";
  inboxDir = "${cfg.booksDir}/ingest";
  configDir = "${cfg.booksDir}/config";
  markerDir = "${cfg.booksDir}/.state";

  # The container tool the host chose (docker or podman): its unit names and
  # its command both carry that name.
  backend = config.virtualisation.oci-containers.backend;
  backendBin = "${config.virtualisation.${backend}.package}/bin/${backend}";
in
{
  options.services.reading.library = {
    enable = lib.mkEnableOption "the books side of the reading system (Archive, Calibre-Web, Library)";

    image = lib.mkOption {
      type = lib.types.str;
      # v4.0.6, pinned by digest so a rebuild cannot bring a different version.
      # The covers job below exists because of a gap in this version; check
      # whether it is still needed before moving the pin.
      default = "crocodilestick/calibre-web-automated@sha256:c31a738b6d5ec6982c050063dd3f063b6943eb1051fc81144789f840d9093a8d";
      description = "The Calibre-Web-Automated image to run.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8083;
      description = "The port Calibre-Web answers on, on 127.0.0.1 only.";
    };

    uid = lib.mkOption {
      type = lib.types.int;
      example = 1000;
      description = "Numeric id of services.reading.user. The container writes the Library's files as this user.";
    };

    gid = lib.mkOption {
      type = lib.types.int;
      example = 100;
      description = "Numeric id of services.reading.group.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/var/lib/cwa/hardcover.env";
      description = ''
        A file of NAME=value lines given to the container, kept out of the
        Nix store. HARDCOVER_TOKEN in it lets Calibre-Web and the covers job
        look books up through Hardcover's API.
      '';
    };

    phone = {
      name = lib.mkOption {
        type = lib.types.str;
        default = "phone";
        description = "The name Syncthing shows for the phone.";
      };
      deviceId = lib.mkOption {
        type = lib.types.str;
        description = "The phone's Syncthing device ID. The phone adds books to the Archive.";
      };
    };
  };

  config = lib.mkIf (cfg.enable && books.enable) {
    # 2775 = setgid, so new files inherit the group.
    systemd.tmpfiles.rules = [
      "d ${cfg.booksDir}                 2775 root     ${cfg.group} - -"
      "d ${archiveDir}         2775 ${cfg.user} ${cfg.group} - -"
      "d ${inboxDir}          2775 root     ${cfg.group} - -"
      "d ${cfg.libraryDir} 2775 root     ${cfg.group} - -"
      "d ${configDir}          2775 root     ${cfg.group} - -"
      "d ${markerDir}          0755 root     ${cfg.group} - -"
    ];

    # Calibre-Web-Automated: the Library, with OPDS and its built-in KOSync.
    # A published container port bypasses the NixOS firewall, so who can reach
    # it is decided by the address it binds to, here this machine only.
    virtualisation.oci-containers.containers.calibre-web-automated = {
      image = books.image;
      ports = [ "127.0.0.1:${toString books.port}:8083" ];
      environment = {
        PUID = toString books.uid;
        PGID = toString books.gid;
        TZ = config.time.timeZone;
      };
      environmentFiles = lib.optional (books.environmentFile != null) books.environmentFile;
      volumes = [
        "${configDir}:/config"
        "${cfg.libraryDir}:/calibre-library"
        "${inboxDir}:/cwa-book-ingest"
      ];
    };

    # The bridge: copy NEW files from the Archive into Calibre-Web's inbox.
    systemd.paths.books-bridge = {
      wantedBy = [ "multi-user.target" ];
      pathConfig = {
        PathModified = archiveDir;
        Unit = "books-bridge.service";
      };
    };

    systemd.services.books-bridge = {
      description = "Copy new ebooks from the master archive into CWA's ingest folder";
      serviceConfig = {
        Type = "oneshot";
        User = "root";
        UMask = "0002";
      };
      path = [ pkgs.coreutils pkgs.findutils ];
      script = ''
        set -eu
        ARCHIVE=${archiveDir}
        INGEST=${inboxDir}
        STATE=${markerDir}
        find "$ARCHIVE" -type f \
          \( -iname '*.epub' -o -iname '*.mobi' -o -iname '*.azw3' -o -iname '*.pdf' \
             -o -iname '*.cbz' -o -iname '*.fb2' -o -iname '*.djvu' \) -print0 |
        while IFS= read -r -d "" f; do
          # Skip files still being written (download/Syncthing in progress): require the
          # size to be stable across a short interval, else a growing file gets copied as
          # partials and CWA imports duplicates. The timer re-runs to catch it once settled.
          size1=$(stat -c %s "$f")
          sleep 2
          size2=$(stat -c %s "$f" 2>/dev/null || echo skip)
          [ "$size1" != "$size2" ] && continue
          # Marker keyed on path+size+mtime: a given stable file is copied exactly once,
          # and stays "seen" even after CWA deletes it from the ingest folder.
          key=$(printf '%s' "$f-$size2-$(stat -c %Y "$f")" | md5sum | cut -d' ' -f1)
          marker="$STATE/$key"
          [ -e "$marker" ] && continue
          if cp -n -- "$f" "$INGEST/"; then
            : > "$marker"
          fi
        done
      '';
    };

    # Sweep on a timer too: PathModified isn't recursive and a file's final settle may
    # arrive between triggers, so the timer is the reliable pickup path. Short interval
    # keeps import latency low.
    systemd.timers.books-bridge = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2m";
        OnUnitActiveSec = "3m";
        Unit = "books-bridge.service";
      };
    };

    # Covers for books that lack one; cwa-cover-fill.py says why Calibre-Web
    # cannot do this itself. The script is piped into the container over
    # stdin, so changing it needs no rebuild of the container.
    systemd.services.books-covers = {
      description = "Fetch missing book covers (Hardcover/Kobo/Google) and set via calibredb";
      after = [ "${backend}-calibre-web-automated.service" ];
      wants = [ "${backend}-calibre-web-automated.service" ];
      serviceConfig = { Type = "oneshot"; };
      script = "${backendBin} exec -i calibre-web-automated python3 - < ${./cwa-cover-fill.py}";
    };

    # A while after boot, then every half hour: a new import without a cover
    # gets one within that time. Quick when every book already has one.
    systemd.timers.books-covers = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "8m";
        OnUnitActiveSec = "30m";
        Unit = "books-covers.service";
      };
    };

    # The phone's share: it drops book files into the Archive. Like the Kobo
    # in module.nix, the phone must be declared here, because a declared
    # folder is re-applied on every rebuild and loses any share added by hand.
    services.syncthing.settings.devices.${books.phone.name}.id = books.phone.deviceId;
    services.syncthing.settings.folders."books-archive" = {
      path = archiveDir;
      label = "Books";
      devices = [ books.phone.name ];
    };
  };
}
