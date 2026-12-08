#!/usr/bin/env bash
# Runs the sync engine against two local Syncthing instances:
#   A plays the Kobo (paired with the nixbox, none of the new folders yet, one stale share)
#   B plays the nixbox (shares the three folders)
# Needs: syncthing, luajit, curl, perl. Everything lives in a temp directory.
#
#   ./test/engine-test.sh
set -u
PLUGIN="$(cd "$(dirname "$0")/.." && pwd)"; export PLUGIN
T="$(mktemp -d "${TMPDIR:-/tmp}/sleepsync-test.XXXXXX")"; export T
ST="$(command -v syncthing)" || { echo "syncthing not found on PATH"; exit 1; }
mkdir -p "$T/A" "$T/B" "$T/data/B-hl" "$T/data/B-lib" "$T/data/B-log" "$T/data/A-hl"

for n in A B; do "$ST" generate --home="$T/$n" --no-port-probing >/dev/null 2>&1; done
IDA=$("$ST" device-id --home="$T/A"); IDB=$("$ST" device-id --home="$T/B")
perl -pi -e "s#<listenAddress>default</listenAddress>#<listenAddress>tcp://127.0.0.1:22100</listenAddress>#; s#<address>127.0.0.1:8384</address>#<address>127.0.0.1:18384</address>#" "$T/A/config.xml"
perl -pi -e "s#<listenAddress>default</listenAddress>#<listenAddress>tcp://127.0.0.1:22101</listenAddress>#; s#<address>127.0.0.1:8384</address>#<address>127.0.0.1:18385</address>#" "$T/B/config.xml"
KA=$(perl -ne 'print $1 if /<apikey>([^<]+)/' "$T/A/config.xml")
KB=$(perl -ne 'print $1 if /<apikey>([^<]+)/' "$T/B/config.xml")

cat > "$T/startA.sh" <<EOS
#!/usr/bin/env bash
STHOMEDIR="$T/A" STNOBROWSER=1 STNOUPGRADE=1 STLOGFILE="$T/A.log" "$ST" serve >/dev/null 2>&1 &
echo \$! > "$T/A.pid"
EOS
chmod +x "$T/startA.sh"
STHOMEDIR="$T/B" STNOBROWSER=1 STNOUPGRADE=1 STLOGFILE="$T/B.log" "$ST" serve >/dev/null 2>&1 &
echo $! > "$T/B.pid"

stop_all() { for n in A B; do [ -f "$T/$n.pid" ] && kill "$(cat "$T/$n.pid")" 2>/dev/null; done; if [ -n "${KEEP:-}" ]; then echo "kept: $T"; else rm -rf "$T"; fi; }
trap stop_all EXIT

api() { # key port method path [json]
  if [ $# -ge 5 ]; then curl -s -m 20 -X "$3" -H "X-API-Key: $1" -H 'Content-Type: application/json' -d "$5" "http://127.0.0.1:$2$4"
  else curl -s -m 20 -X "$3" -H "X-API-Key: $1" "http://127.0.0.1:$2$4"; fi
}
waitup() { for _ in $(seq 1 60); do api "$1" "$2" GET /rest/system/ping 2>/dev/null | grep -q pong && return 0; sleep 0.5; done; echo "Syncthing did not come up"; return 1; }
# minHomeDiskFree 0: Syncthing stops below 1 % free disk, and the test must not depend on
# how full this computer is. limitBandwidthInLan: lets the nixbox side be slowed (below).
OPT='{"globalAnnounceEnabled":false,"localAnnounceEnabled":false,"relaysEnabled":false,"natEnabled":false,"minHomeDiskFree":{"value":0,"unit":"%"},"limitBandwidthInLan":true}'
NOMIN='"minDiskFree":{"value":0,"unit":"%"}'

# B, the nixbox: knows the Kobo and shares three folders.
waitup "$KB" 18385; api "$KB" 18385 PATCH /rest/config/options "$OPT" >/dev/null
api "$KB" 18385 PUT "/rest/config/devices/$IDA" "{\"deviceID\":\"$IDA\",\"name\":\"kobo\",\"maxSendKbps\":2048}" >/dev/null
DEV="[{\"deviceID\":\"$IDA\"},{\"deviceID\":\"$IDB\"}]"
for spec in "kobo-library:B-lib:sendonly" "kobo-highlights:B-hl:receiveonly" "kobo-log:B-log:receiveonly"; do
  IFS=: read -r id dir type <<<"$spec"
  api "$KB" 18385 PUT "/rest/config/folders/$id" "{\"id\":\"$id\",\"path\":\"$T/data/$dir\",\"type\":\"$type\",\"devices\":$DEV,\"fsWatcherEnabled\":false,$NOMIN}" >/dev/null
done
printf '(?d)cover.jpg\n(?d)metadata.opf\n/metadata.db*\n/.calnotes\n' > "$T/data/B-lib/.stignore"

# A, the Kobo as it is today: paired with the nixbox, no new folders.
"$T/startA.sh"; waitup "$KA" 18384; api "$KA" 18384 PATCH /rest/config/options "$OPT" >/dev/null
api "$KA" 18384 PUT "/rest/config/devices/$IDB" "{\"deviceID\":\"$IDB\",\"name\":\"nixos\",\"addresses\":[\"tcp://127.0.0.1:22101\"]}" >/dev/null
# It also still carries a share from an older setup, which the nixbox no longer offers.
mkdir -p "$T/data/A-old"; echo keep > "$T/data/A-old/old-file.txt"
api "$KA" 18384 PUT "/rest/config/folders/kobo-shelf" "{\"id\":\"kobo-shelf\",\"path\":\"$T/data/A-old\",\"type\":\"sendonly\",\"devices\":$DEV,\"fsWatcherEnabled\":false,$NOMIN}" >/dev/null
api "$KA" 18384 POST /rest/system/shutdown >/dev/null
while kill -0 "$(cat "$T/A.pid")" 2>/dev/null; do sleep 0.2; done

newbook() { # author title id [bytes]
  mkdir -p "$T/data/B-lib/$1/$2 ($3)"
  head -c "${4:-400000}" /dev/urandom > "$T/data/B-lib/$1/$2 ($3)/$2 - $1.epub"
  echo x > "$T/data/B-lib/$1/$2 ($3)/cover.jpg"
  # Once the nixbox shares the flat folder (scenario 6), new books get a link there.
  [ -d "$T/data/B-flat" ] && ln "$T/data/B-lib/$1/$2 ($3)/$2 - $1.epub" "$T/data/B-flat/$2 - $1.epub"
  api "$KB" 18385 POST '/rest/db/scan?folder=kobo-library' >/dev/null
}
newhl() { mkdir -p "$T/data/A-hl/$1/$1$2.sdr"; echo "return {$2}" > "$T/data/A-hl/$1/$1$2.sdr/metadata.epub.lua"; }
count() { find "$1" -type f ! -path '*/.stfolder/*' ! -name '.stignore' 2>/dev/null | wc -l | tr -d ' '; }
show() { echo "   -> books on the Kobo: $(count "$T/data/A-shelf") | highlight files on the nixbox: $(count "$T/data/B-hl") | log lines on the nixbox: $(cat "$T/data/B-log/sync.log" 2>/dev/null | wc -l | tr -d ' ')"; }
engine() { luajit "$PLUGIN/test/run_engine.lua" "$@"; }
sleeprun() { luajit "$PLUGIN/test/run_sleep.lua" "$@" || FAILED=1; }
FAILED=0

echo "1. First run: folders get created, 1 highlight goes up, 1 book comes down"
newbook "Author One" "Book One" 1; newhl ab 1
engine first; show
if grep -q 'id="kobo-shelf"' "$T/A/config.xml"; then echo "   FAIL: the old share is still in the Kobo's Syncthing settings"; FAILED=1
elif [ ! -f "$T/data/A-old/old-file.txt" ]; then echo "   FAIL: the old share's files were touched"; FAILED=1
else echo "   PASS: the old share is gone from the settings, its files are untouched"; fi
echo "2. Nothing to sync"
engine noop; show
[ -n "${ONLY2:-}" ] && exit 0
echo "3. A new highlight and a new book while Syncthing was stopped"
newbook "Author Two" "Book Two" 2; newhl cd 2
engine both; show
echo "4. Cancelled two seconds in, with a 30 MB book on its way (the nixbox sends at 2 MB/s)"
newbook "Big" "Big" 9 30000000
engine cancel 120 8 cancel; sleep 1
echo "   Syncthing still running after cancel? $(kill -0 "$(cat "$T/A.pid")" 2>/dev/null && echo yes || echo no)"; show
echo "5. Run again: it picks up where it stopped"
engine resume 120; show
echo "6. The nixbox starts sharing a flat folder of hard links instead of the nested one"
# Same folder ID, new path: every book keeps its contents and gets a new, flat name.
# An existing folder that moves to a new path needs its marker there, or Syncthing
# stops the folder with "folder marker missing".
mkdir -p "$T/data/B-flat/.stfolder"
find "$T/data/B-lib" -name '*.epub' | while IFS= read -r f; do ln "$f" "$T/data/B-flat/$(basename "$f")"; done
api "$KB" 18385 PUT "/rest/config/folders/kobo-library" "{\"id\":\"kobo-library\",\"path\":\"$T/data/B-flat\",\"type\":\"sendonly\",\"devices\":$DEV,\"fsWatcherEnabled\":false,$NOMIN}" >/dev/null
sleep 2; api "$KB" 18385 POST '/rest/db/scan?folder=kobo-library' >/dev/null
engine flatten 120; show
echo "   folders left on the Kobo's Shelf: $(find "$T/data/A-shelf" -mindepth 1 -type d ! -name .stfolder | wc -l | tr -d ' ') | books at the top level: $(find "$T/data/A-shelf" -maxdepth 1 -name '*.epub' | wc -l | tr -d ' ')"
echo "7. Sleep sync: the Kobo is put to sleep with a new highlight and a new book waiting"
newhl gh 4; newbook "Author Four" "Book Four" 4
sleeprun sync; show
echo "8. Sleep sync: put to sleep ten minutes after a good sync, nothing changed"
sleeprun skip
echo "9. Sleep sync: woken three seconds in, with a 30 MB book on its way (the nixbox sends at 2 MB/s)"
newbook "Big Two" "Big Two" 10 30000000
sleeprun wake
echo "10. Sleep sync: no known Wi-Fi in range"
sleeprun no_wifi
echo "11. Sleep sync: Wi-Fi drops out three seconds in"
sleeprun wifi_lost
echo "12. Sleep sync: left alone, it finishes the big book"
sleeprun sync; show
echo "13. The nixbox is switched off"
kill "$(cat "$T/B.pid")"; sleep 2; newhl ef 3
engine offline 60 6; show
echo "14. Sleep sync with the nixbox off"
sleeprun unreachable
[ "$FAILED" = 0 ] && echo "All sleep sync checks passed." || echo "SOME SLEEP SYNC CHECKS FAILED."
echo "   Syncthing still running after the last run? $(kill -0 "$(cat "$T/A.pid")" 2>/dev/null && echo yes || echo no)"
