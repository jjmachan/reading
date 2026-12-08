#!/usr/bin/env bash
# How long does Syncthing take to exit, by REST shutdown and by SIGTERM?
set -u
T="$(mktemp -d "${TMPDIR:-/tmp}/sleepsync-stop.XXXXXX")"; ST="$(command -v syncthing)"
trap 'kill $(cat "$T/pid" 2>/dev/null) 2>/dev/null; rm -rf "$T"' EXIT
"$ST" generate --home="$T/h" --no-port-probing >/dev/null 2>&1
perl -pi -e "s#<address>127.0.0.1:8384</address>#<address>127.0.0.1:18390</address>#; s#<listenAddress>default</listenAddress>#<listenAddress>tcp://127.0.0.1:22110</listenAddress>#" "$T/h/config.xml"
K=$(perl -ne 'print $1 if /<apikey>([^<]+)/' "$T/h/config.xml")
now() { perl -MTime::HiRes=time -e 'printf "%.1f", time'; }
for how in rest sigterm rest sigterm; do
  STHOMEDIR="$T/h" STNOBROWSER=1 STNOUPGRADE=1 STLOGFILE="$T/log" "$ST" serve >/dev/null 2>&1 & echo $! > "$T/pid"
  for _ in $(seq 1 60); do curl -s -m 2 -H "X-API-Key: $K" http://127.0.0.1:18390/rest/system/ping | grep -q pong && break; sleep 0.3; done
  sleep 2; t0=$(now)
  if [ "$how" = rest ]; then curl -s -m 5 -X POST -H "X-API-Key: $K" http://127.0.0.1:18390/rest/system/shutdown >/dev/null; else kill "$(cat "$T/pid")"; fi
  while kill -0 "$(cat "$T/pid")" 2>/dev/null; do sleep 0.1; done
  echo "$how: exited after $(echo "$(now) - $t0" | bc) s"
done
echo "--- last log lines"; tail -5 "$T/log" | cut -c1-150
