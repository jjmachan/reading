# The server side of the reading system, as a NixOS module.
#
#   Books come in:    phone --> Archive --> Library          (library.nix, optional)
#   Books go down:    Library --> flat folder of links --(send-only)--> the Shelf on the Kobo
#   Highlights go up: Kobo --(receive-only)--> highlightsDir --> the Export --> Obsidian vault
#
# The Kobo can never change the Library, and the server never writes
# highlights back to the Kobo. Words are defined in CONTEXT.md; why the server
# holds only one folder of the vault is in docs/adr/0002.
#
# A host switches this on and supplies what is particular to it:
#
#   imports = [ inputs.reading.nixosModules.default ];
#   services.reading = {
#     enable = true;
#     user = "alice";
#     group = "media";
#     booksDir = "/srv/media/books";
#     kobo.deviceId = "XXXXXXX-…";
#     # Optional: also run the books side (Calibre-Web and the phone's share).
#     library = { enable = true; uid = 1000; gid = 100; phone.deviceId = "XXXXXXX-…"; };
#   };
#
# It expects the host to run Syncthing already (services.syncthing.enable) and
# to allow unfree packages, because Obsidian's sync client is not open source.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.reading;

  # What the Kobo actually receives: one folder, one hard link per book.
  # Calibre keeps every book in Author/Title (id)/, which on the Kobo shows as
  # a folder per author with no covers. KOReader's library view (kobo/look)
  # wants the books side by side. A hard link is a second name for the same
  # file: no extra disk space, and it must sit on the same filesystem as the
  # Library.
  flatDir = "${cfg.booksDir}/kobo-library";
  highlightsDir = "${cfg.booksDir}/kobo-highlights"; # KOReader's hashdocsettings
  logDir = "${cfg.booksDir}/kobo-log"; # one line per sync, written on the Kobo
  # The older share: the Kobo's whole Books folder, sidecars next to the books.
  # Kept until that share is retired on the Kobo.
  shelfDir = "${cfg.booksDir}/kobo-shelf";
  # Own state dir: sqlite needs to create the db plus journal/WAL files as the
  # service user.
  stateDir = "${cfg.booksDir}/.state/highlights";
  dbPath = "${stateDir}/highlights.db";

  # This machine's copy of the Obsidian vault. Private to the user (0700):
  # besides Highlights it receives the loose files at the top of the vault,
  # which the client cannot leave out.
  vaultDir = "${cfg.obsidianDir}/vault";
  outputDir = "${vaultDir}/Highlights/Books";
  # Made by hand once the first sync has been checked. Until it exists the
  # sync service does not start: a client that syncs both ways must not run
  # before its list of left-out folders has been set and seen to work.
  syncReady = "${cfg.obsidianDir}/sync-ready";
in
{
  imports = [ ./library.nix ];

  options.services.reading = {
    enable = lib.mkEnableOption "the server side of the reading system (books to the Kobo, highlights to Obsidian)";

    user = lib.mkOption {
      type = lib.types.str;
      example = "alice";
      description = ''
        The user that owns the Library's files and the Obsidian login. The
        services run as this user: only a file's owner may hard-link it, and
        Obsidian's client keeps its login under this user's home.
      '';
    };

    group = lib.mkOption {
      type = lib.types.str;
      default = "users";
      example = "media";
      description = "Group given to the folders under booksDir, so other services there can read them.";
    };

    booksDir = lib.mkOption {
      type = lib.types.str;
      example = "/srv/media/books";
      description = ''
        Where the book folders live. The folders this module makes
        (kobo-library, kobo-highlights, kobo-log, kobo-shelf, .state) go
        inside it. It must be on the same filesystem as libraryDir.
      '';
    };

    libraryDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.booksDir}/calibre-library";
      defaultText = lib.literalExpression ''"''${config.services.reading.booksDir}/calibre-library"'';
      description = "The Library: a Calibre library. library.nix makes and fills it when services.reading.library is on; otherwise something else must.";
    };

    obsidianDir = lib.mkOption {
      type = lib.types.str;
      default = "/srv/obsidian";
      description = "Holds this machine's copy of the Obsidian vault, in a folder called vault.";
    };

    kobo.deviceId = lib.mkOption {
      type = lib.types.str;
      example = "ABCDEFG-HIJKLMN-OPQRSTU-VWXYZ23-4567ABC-DEFGHIJ-KLMNOPQ-RSTUVWX";
      description = ''
        The Kobo's Syncthing device ID. Its identity (certificate and key)
        lives on the Kobo, under KOReader's settings/syncthing.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Open Syncthing's ports (22000 TCP and UDP, 21027 UDP) on every
        interface. The Kobo syncs over the local network and finds the server
        by local discovery, so it needs them unless something else opens them.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${shelfDir}  2775 ${cfg.user} ${cfg.group} - -"
      "d ${cfg.obsidianDir} 0700 ${cfg.user} users - -"
      "d ${vaultDir}    0700 ${cfg.user} users - -"
      "d ${stateDir}  0775 ${cfg.user} ${cfg.group} - -"
      "d ${highlightsDir} 2775 ${cfg.user} ${cfg.group} - -"
      "d ${logDir}        2775 ${cfg.user} ${cfg.group} - -"
      "d ${flatDir}       2775 ${cfg.user} ${cfg.group} - -"
      # Syncthing's marker for the folder. Without it Syncthing stops the folder
      # ("folder marker missing") rather than treat an empty or unmounted
      # directory as "every book was deleted".
      "d ${flatDir}/.stfolder 2775 ${cfg.user} ${cfg.group} - -"
    ];

    # Keep flatDir in step with the Library: a link for every book, none for
    # books that are gone.
    systemd.services.kobo-library-links = {
      description = "Flat folder of hard links to the Library's books, for the Kobo";
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        UMask = "0002";
      };
      path = [ pkgs.coreutils pkgs.findutils pkgs.gnused ];
      script = ''
        set -eu
        shopt -s nullglob
        LIB=${cfg.libraryDir}
        OUT=${flatDir}

        mapfile -d "" sources < <(find "$LIB" -mindepth 3 -maxdepth 3 -type f -name '*.epub' -print0 | sort -z)
        # An empty list means the Library is missing or unreadable, not that
        # every book was deleted. Removing the links would wipe the Kobo's Shelf.
        if [ "''${#sources[@]}" -eq 0 ]; then
          echo "no books found under $LIB, leaving $OUT alone" >&2
          exit 1
        fi

        # Two books can share a file name; those get their Calibre id appended.
        declare -A uses want
        for src in "''${sources[@]}"; do
          name=$(basename "$src")
          uses["$name"]=$(( ''${uses["$name"]:-0} + 1 ))
        done

        linked=0
        for src in "''${sources[@]}"; do
          name=$(basename "$src")
          if [ "''${uses["$name"]}" -gt 1 ]; then
            id=$(basename "$(dirname "$src")" | sed -n 's/.*(\([0-9]*\))$/\1/p')
            name="''${name%.epub} ($id).epub"
          fi
          want["$name"]=1
          # -ef: both names point at the same file. False for a missing link and
          # for a book whose file Calibre has replaced.
          if ! [ "$OUT/$name" -ef "$src" ]; then
            ln -f -- "$src" "$OUT/$name"
            linked=$((linked + 1))
          fi
        done

        removed=0
        for f in "$OUT"/*.epub; do
          if [ -z "''${want["$(basename "$f")"]:-}" ]; then
            rm -f -- "$f"
            removed=$((removed + 1))
          fi
        done
        echo "books: ''${#sources[@]}, links made: $linked, links removed: $removed"
      '';
    };

    # Run when Calibre's database changes (an import or an edit), and on a timer
    # as a backstop.
    systemd.paths.kobo-library-links = {
      wantedBy = [ "multi-user.target" ];
      pathConfig = {
        PathChanged = [ "${cfg.libraryDir}/metadata.db" "${cfg.libraryDir}/metadata.db-wal" ];
        Unit = "kobo-library-links.service";
      };
    };
    systemd.timers.kobo-library-links = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "3m";
        OnUnitActiveSec = "10m";
        Unit = "kobo-library-links.service";
      };
    };

    # The Kobo and its shares MUST be declared here. With Syncthing's
    # override* options off, entries added at runtime survive a rebuild, but
    # declared folders are still re-applied every time, so a folder without a
    # `devices` list gets its share wiped.
    services.syncthing.settings.devices.kobo.id = cfg.kobo.deviceId;
    services.syncthing.settings.folders."kobo-shelf" = {
      path = shelfDir;
      label = "Kobo Shelf";
      type = "receiveonly";
      devices = [ "kobo" ];
    };

    # Sleep sync folders. The folder IDs (the attribute names) must match the
    # ones the Kobo's plugin uses, in kobo/plugin/sleepsync_config.lua.
    services.syncthing.settings.folders."kobo-library" = {
      path = flatDir;
      label = "Kobo Library";
      type = "sendonly"; # Syncthing never changes or removes a book here
      devices = [ "kobo" ];
    };
    services.syncthing.settings.folders."kobo-highlights" = {
      path = highlightsDir;
      label = "Kobo Highlights";
      type = "receiveonly";
      devices = [ "kobo" ];
    };
    services.syncthing.settings.folders."kobo-log" = {
      path = logDir;
      label = "Kobo Sync Log";
      type = "receiveonly";
      devices = [ "kobo" ];
    };

    # The Export: parse what the Kobo sent, keep it in SQLite, write the pages.
    # highlights-ingest.py is stdlib-only Python with its own parser for
    # KOReader's Lua files; nothing from the Kobo is executed.
    systemd.services.highlights-ingest = {
      description = "Parse KOReader .sdr sidecars into SQLite + Markdown notes";
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        UMask = "0002";
      };
      script = ''
        ${pkgs.python3}/bin/python3 ${./highlights-ingest.py} \
          --shelf ${shelfDir} \
          --shelf ${highlightsDir} \
          --db ${dbPath} \
          --out ${lib.escapeShellArg outputDir}
      '';
    };

    # A Sleep sync lands whenever the Kobo is put to sleep, and the reader opens
    # Obsidian soon after. A run that finds nothing new costs a directory scan,
    # so run often.
    systemd.timers.highlights-ingest = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2m";
        OnUnitActiveSec = "2m";
        Unit = "highlights-ingest.service";
      };
    };

    # A dated copy of the database every night. The database is the only place
    # most highlights live: the Kobo's own file for a book goes when the book
    # is deleted from it. The copies sit on the same disk, so they guard
    # against a bad change, not against losing the disk.
    systemd.services.highlights-backup = {
      description = "Nightly copy of the highlights database";
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = cfg.group;
        UMask = "0007";
      };
      script = ''
        set -eu
        mkdir -p ${stateDir}/backups
        # sqlite's own backup: a consistent copy even if the Export is writing.
        ${pkgs.sqlite}/bin/sqlite3 ${dbPath} ".backup '${stateDir}/backups/highlights-$(date +%F).db'"
        # Keep the newest 60.
        ls -1t ${stateDir}/backups/highlights-*.db | tail -n +61 | xargs -r rm -f --
      '';
    };
    systemd.timers.highlights-backup = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true; # catch up after a night the machine was off
      };
    };

    # Obsidian Sync for the vault copy, with Obsidian's own headless client
    # (`ob`). It watches vaultDir and sends each page the Export writes; it also
    # brings down whatever changes elsewhere in the folders this machine holds.
    #
    # Set up by hand, once (the login and the vault's encryption password are
    # typed by the user and stored under ~/.config/obsidian-headless):
    #   ob login
    #   ob sync-setup --vault <name> --path ${vaultDir} --device-name <this machine>
    #   ob sync-config --path ${vaultDir} --excluded-folders <every other top folder>
    #   touch ${syncReady}
    environment.systemPackages = [ pkgs.obsidian-headless ];

    systemd.services.obsidian-sync = {
      description = "Obsidian Sync for the vault copy that holds Highlights";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      unitConfig.ConditionPathExists = syncReady;
      serviceConfig = {
        User = cfg.user;
        ExecStart = "${pkgs.obsidian-headless}/bin/ob sync --path ${vaultDir} --continuous";
        Restart = "on-failure";
        RestartSec = "30s";
      };
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [ 22000 ];
      allowedUDPPorts = [ 22000 21027 ];
    };
  };
}
