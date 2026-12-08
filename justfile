# Run from the repo root. Each recipe enters the Nix dev shell for its tools.

dev := "nix develop --command"

# List recipes
default:
    @just --list

# Every test: the Export, the look's status line, and the plugin's sync engine
test:
    {{dev}} python3 -B nixbox/test_highlights_ingest.py
    cd kobo/look && {{dev}} luajit tests/test_spread.lua
    {{dev}} kobo/plugin/test/engine-test.sh

# Copy the plugin to a Kobo plugged in over USB
install-plugin *args:
    kobo/plugin/install-to-kobo.sh {{args}}

# Copy patches and fonts to a Kobo plugged in over USB (`--settings` applies settings too)
deploy-look *args:
    kobo/look/scripts/deploy.sh {{args}}

# Render the Kobo's screens in the emulator (needs Docker)
emulator:
    kobo/look/emulator/run.sh
