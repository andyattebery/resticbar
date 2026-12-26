#!/bin/bash
# record-fixtures.sh: records restic's real output over a folder of made-up files, into
# Core/Tests/ResticBarCoreTests/Fixtures. It needs restic, python3 and about 1 GB of free space.
# Everything it makes is under /private/tmp/resticbar-fixtures, which it removes at its start and at its end.
set -uo pipefail
RESTIC=${RESTIC:-restic}
OUT="$(cd "$(dirname "$0")/.." && pwd)/Core/Tests/ResticBarCoreTests/Fixtures"
W=/private/tmp/resticbar-fixtures
HELD=""
cleanup() {
  [ -z "$HELD" ] || { kill -CONT "$HELD" 2>/dev/null; kill "$HELD" 2>/dev/null; }
  rm -rf /private/tmp/resticbar-fixtures
}
trap cleanup EXIT
rm -rf /private/tmp/resticbar-fixtures
mkdir -p "$W/data" "$W/big" "$W/out" "$W/empty"
for d in a b c d; do
  mkdir -p "$W/data/$d"
  for i in 0 1 2 3 4 5 6 7 8 9; do printf 'made-up file %s/%s\n' "$d" "$i" > "$W/data/$d/file-$i.txt"; done
done
for i in $(seq -w 1 30); do head -c 10485760 /dev/urandom > "$W/big/big-$i.bin"; done
openssl rand -hex 16 > "$W/password"
openssl rand -hex 16 > "$W/wrong-password"
export RESTIC_PROGRESS_FPS=1
BASE=("$RESTIC" --json --cache-dir "$W/cache")
OK=("${BASE[@]}" --password-file "$W/password")
for r in repo repo-cancel; do
  "$RESTIC" init --repo "$W/$r" --password-file "$W/password" --quiet > /dev/null || { echo "RECORD: init failed"; exit 1; }
done
# wanted <name> <code> <wanted code, or "not0">
wanted() {
  echo "$2" > "$W/out/$1.exit"
  if [ "$3" = not0 ]; then [ "$2" -ne 0 ]; else [ "$2" -eq "$3" ]; fi \
    || { echo "RECORD: $1 ended with $2, wanted $3"; tail -3 "$W/out/$1.stdout" "$W/out/$1.stderr"; exit 1; }
  echo "recorded $1: exit $2"
}
# record <name> <wanted code> <command…>
record() {
  local name=$1 want=$2
  shift 2
  "$@" > "$W/out/$name.stdout" 2> "$W/out/$name.stderr"
  wanted "$name" $? "$want"
}

# About 15 seconds, so that there are several status lines: the upload is held to 20 MiB a second.
record backup-ok 0 "${OK[@]}" --repo "$W/repo" --limit-upload 20480 backup --host example-mac "$W/data" "$W/big"
record backup-again 0 "${OK[@]}" --repo "$W/repo" backup --host example-mac "$W/data" "$W/big"
chmod 000 "$W/data/a/file-0.txt" "$W/data/b/file-1.txt"
record backup-unreadable 3 "${OK[@]}" --repo "$W/repo" backup --host example-mac "$W/data"
chmod 644 "$W/data/a/file-0.txt" "$W/data/b/file-1.txt"
record backup-no-repository 10 "${OK[@]}" --repo "$W/empty" backup --host example-mac "$W/data"
record backup-wrong-password 12 "${BASE[@]}" --password-file "$W/wrong-password" --repo "$W/repo" backup --host example-mac "$W/data"

# A lock that stays: restic check takes an exclusive lock, and a stopped process keeps it.
"$RESTIC" --repo "$W/repo" --password-file "$W/password" --cache-dir "$W/cache" --limit-download 2048 check --read-data > "$W/check.log" 2>&1 &
HELD=$!
for _ in $(seq 200); do [ -n "$(ls "$W/repo/locks" 2>/dev/null)" ] && break; sleep 0.1; done
[ -n "$(ls "$W/repo/locks" 2>/dev/null)" ] || { echo "RECORD: restic check made no lock"; exit 1; }
kill -STOP "$HELD" || { echo "RECORD: restic check ended before it could be stopped"; exit 1; }
record backup-locked 11 "${OK[@]}" --repo "$W/repo" --retry-lock 2s backup --host example-mac "$W/data"
kill -CONT "$HELD"; kill "$HELD"; wait "$HELD" 2>/dev/null; HELD=""
[ -z "$(ls "$W/repo/locks")" ] || { echo "RECORD: restic check left its lock behind"; exit 1; }

# Cancelled: SIGINT as soon as the first status line is there.
"${OK[@]}" --repo "$W/repo-cancel" --limit-upload 5120 backup --host example-mac "$W/big" \
  > "$W/out/backup-cancelled.stdout" 2> "$W/out/backup-cancelled.stderr" &
PID=$!
for _ in $(seq 300); do /usr/bin/grep -q '"message_type":"status"' "$W/out/backup-cancelled.stdout" && break; sleep 0.1; done
kill -INT "$PID"
wait "$PID"
wanted backup-cancelled $? 130

record snapshots 0 "${OK[@]}" --repo "$W/repo" snapshots --host example-mac
record snapshots-latest 0 "${OK[@]}" --repo "$W/repo" snapshots --host example-mac --latest 1
record unlock 0 "${OK[@]}" --repo "$W/repo" unlock

# A destination that isn't reached: nothing listens on this port. restic may retry for a long time.
START=$SECONDS
"${OK[@]}" --repo rest:http://127.0.0.1:9/ backup --host example-mac "$W/data" \
  > "$W/out/backup-unreachable.stdout" 2> "$W/out/backup-unreachable.stderr" &
PID=$!
for _ in $(seq 1200); do kill -0 "$PID" 2>/dev/null || break; sleep 1; done
if kill -0 "$PID" 2>/dev/null; then kill "$PID"; echo "RECORD: backup-unreachable still ran after 20 minutes"; exit 1; fi
wait "$PID"
wanted backup-unreachable $? not0
echo "backup-unreachable took $((SECONDS - START)) seconds"

# Nothing of the machine that recorded this may stay in a recording.
HOME_PREFIX="/Us""ers/"
/usr/bin/python3 - "$W/out" "$HOME_PREFIX" "$(id -un)" "$(hostname)" "$(hostname -s)" \
  "$(scutil --get LocalHostName 2>/dev/null)" "$(scutil --get ComputerName 2>/dev/null)" <<'EOF' || exit 1
import os, sys
folder, home_prefix, user = sys.argv[1], sys.argv[2], sys.argv[3]
hosts = sorted({h for h in sys.argv[4:] if h}, key=len, reverse=True)
bad = 0
for name in sorted(os.listdir(folder)):
    path = os.path.join(folder, name)
    text = open(path, encoding="utf-8", errors="surrogateescape").read()
    for h in hosts:
        text = text.replace(h, "example-mac")
    text = text.replace(user, "alex")
    open(path, "w", encoding="utf-8", errors="surrogateescape").write(text)
    for word in [home_prefix, user] + hosts:
        if word in text:
            print("RECORD: %s still names this machine" % name)
            bad = 1
sys.exit(bad)
EOF
echo "backup-ok: $(/usr/bin/grep -c '"message_type":"status"' "$W/out/backup-ok.stdout") status lines in $(/usr/bin/grep '"message_type":"summary"' "$W/out/backup-ok.stdout" | sed 's/.*"total_duration":\([0-9.]*\).*/\1/') seconds"
mkdir -p "$OUT"
rm -f "$OUT"/*.stdout "$OUT"/*.stderr "$OUT"/*.exit
cp "$W"/out/* "$OUT"/
echo "RECORD: done, $(ls "$OUT" | wc -l | tr -d ' ') files"
