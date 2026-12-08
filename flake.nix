{
  description = "A reading system: a Kobo's plugin and look, and the server side that turns highlights into Obsidian pages";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" "aarch64-linux" "x86_64-linux" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # The server side. A NixOS host imports this and sets services.reading.*;
      # nixbox/module.nix documents the options.
      nixosModules.default = ./nixbox/module.nix;

      # `nix flake check` runs these. The plugin's sync-engine test is not
      # here: it starts two real Syncthing instances, so it runs from the dev
      # shell (`just test`).
      checks = forAll (pkgs: {
        export = pkgs.runCommand "reading-export-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          cd ${./nixbox}
          python3 -B test_highlights_ingest.py
          touch $out
        '';
        look = pkgs.runCommand "reading-look-tests" { nativeBuildInputs = [ pkgs.luajit ]; } ''
          cd ${./kobo/look}
          luajit tests/test_spread.lua
          touch $out
        '';
      });

      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          packages = [
            # Same Lua as KOReader: syntax checks, patch tests, the plugin's engine test
            pkgs.luajit
            # The Export and its tests; font instancing, cover extraction, settings edits
            (pkgs.python3.withPackages (ps: [ ps.fonttools ps.pillow ps.zstandard ]))
            # The plugin's engine test runs two of these against each other
            pkgs.syncthing
            pkgs.perl
            pkgs.sqlite
            pkgs.just
            pkgs.gh
            pkgs.curl
            pkgs.unzip
            pkgs.xz
          ];
          shellHook = ''
            echo "reading dev shell: luajit, python, syncthing, sqlite, just. The emulator also needs Docker."
          '';
        };
      });
    };
}
