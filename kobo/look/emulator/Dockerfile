# Headless runtime for KOReader's Linux (arm64) build.
# KOReader brings its own LuaJIT and SDL3; SDL renders off-screen and the
# emulator driver patch saves screenshots with Screen:shot().
FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends libstdc++6 ca-certificates \
 && rm -rf /var/lib/apt/lists/*
ENV LC_ALL=C.UTF-8 \
    SDL_VIDEODRIVER=offscreen
# KOReader is copied into the container filesystem first: SQLite databases
# (reading statistics) do not work on folders shared from macOS.
# Exit code 85 means "restart", like KOReader's own launcher.
CMD ["sh", "-c", "cp -a /ko-src /ko && cd /ko && rc=85; while [ $rc -eq 85 ]; do ./reader.lua; rc=$?; done"]
