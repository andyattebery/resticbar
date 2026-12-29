#!/bin/bash
# record-restore-fixtures.sh: records what restic prints when a backup is read and restored, over a folder of made-up
# files, into Core/Tests/ResticBarCoreTests/Fixtures. It needs restic, python3 and about 1 GB of free space.
# Everything it makes is under /private/tmp/resticbar-fixtures-restore, which it removes at its start and at its end.
# It overwrites its own recordings and leaves those of the other recording scripts alone.
set -uo pipefail
RESTIC=${RESTIC:-restic}
OUT="$(cd "$(dirname "$0")/.." && pwd)/Core/Tests/ResticBarCoreTests/Fixtures"
W=/private/tmp/resticbar-fixtures-restore
HELD=""
cleanup() {
  [ -z "$HELD" ] || { kill -CONT "$HELD" 2>/dev/null; kill "$HELD" 2>/dev/null; }
  chmod -R u+rwX /private/tmp/resticbar-fixtures-restore 2>/dev/null
  rm -rf /private/tmp/resticbar-fixtures-restore
}
trap cleanup EXIT
cleanup
mkdir -p "$W/out" "$W/tmp" "$W/big" "$W/data/notes"
export TMPDIR="$W/tmp" RESTIC_PROGRESS_FPS=1
N="$W/data/notes"
ACUTE=$'\xcc\x81'
mkdir -p "$N/drafts" "$N/empty" "$N/was a folder" "$N/archive [old]"
for f in plain.txt differs.txt changes.txt goes.txt drafts/one.txt drafts/two.txt "was a folder/in.txt" "archive [old]/in.txt" \
  "a [1].txt" "star*.txt" "q?.txt" 'back\slash.txt' "with space.txt" "cödé.txt" "cafe$ACUTE.txt" 'quote".txt' "brace{].txt" tagged.txt; do
  printf 'made-up %s\n' "$f" > "$N/$f"
done
printf 'made-up twin\n' > "$N/hard-1.txt"
ln "$N/hard-1.txt" "$N/hard-2.txt"
ln -s plain.txt "$N/link"
# A Finder tag: a binary property list with the one word "Red".
xattr -wx com.apple.metadata:_kMDItemUserTags "$(/usr/bin/python3 -c 'import plistlib; print(plistlib.dumps(["Red\n6"], fmt=plistlib.FMT_BINARY).hex())')" "$N/tagged.txt"
for i in 1 2 3 4; do head -c 52428800 /dev/urandom > "$W/big/big-$i.bin"; done
openssl rand -hex 16 > "$W/password"
R=("$RESTIC" --json --cache-dir "$W/cache" --password-file "$W/password")
for r in repo repo-big; do
  "$RESTIC" init --repo "$W/$r" --password-file "$W/password" --quiet > /dev/null || { echo "RECORD: init failed"; exit 1; }
done
backup() { "${R[@]}" --quiet --repo "$W/$1" backup --host example-mac "$2" | /usr/bin/python3 -c 'import json, sys; print(json.loads(sys.stdin.readlines()[-1])["snapshot_id"])'; }
OLDER=$(backup repo "$N")
printf 'made-up changes.txt, written again\n' > "$N/changes.txt"
printf 'made-up new.txt\n' > "$N/new.txt"
rm -r "$N/goes.txt" "$N/was a folder"
printf 'made-up, a file by now\n' > "$N/was a folder"
NEWER=$(backup repo "$N")
BIG=$(backup repo-big "$W/big")
for id in "$OLDER" "$NEWER" "$BIG"; do [ "${#id}" -eq 64 ] || { echo "RECORD: a backup failed"; exit 1; }; done
# wanted <name> <code> <wanted code>
wanted() {
  echo "$2" > "$W/out/$1.exit"
  [ "$2" -eq "$3" ] || { echo "RECORD: $1 ended with $2, wanted $3"; tail -3 "$W/out/$1.stdout" "$W/out/$1.stderr"; exit 1; }
  echo "recorded $1: exit $2"
}
# record <name> <wanted code> <command…>
record() {
  local name=$1 want=$2
  shift 2
  "$@" > "$W/out/$name.stdout" 2> "$W/out/$name.stderr"
  wanted "$name" $? "$want"
}
READ=("${R[@]}" --no-lock --repo "$W/repo")

record restore-snapshots 0 "${READ[@]}" snapshots
record ls-folders 0 "${READ[@]}" ls "$NEWER" "$N" "$N/drafts"
record ls-absent 0 "${READ[@]}" ls "$NEWER" "$N/drafts" "$N/none"
record ls-recursive 0 "${READ[@]}" ls --recursive "$NEWER" "$N"
record find-name 0 "${READ[@]}" find --ignore-case --snapshot "$NEWER" '*DRAFTS*'
record find-every-name 0 "${READ[@]}" find --snapshot "$NEWER" "$N/*"
record find-none 0 "${READ[@]}" find --snapshot "$NEWER" '*nothing has this name*'
record find-path 0 "${READ[@]}" find --snapshot "$NEWER" --snapshot "$OLDER" "$N/changes.txt"
record find-link 0 "${READ[@]}" find --snapshot "$NEWER" "$N/link"
record find-no-backup 1 "${READ[@]}" find --snapshot 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef x
record diff 0 "${READ[@]}" diff "$OLDER" "$NEWER"
record dump 0 "${READ[@]}" dump "$NEWER" "$N/plain.txt"

# A place with files that are the same, one that differs, and many that are missing.
mkdir -p "$W/place/notes/drafts"
cp -p "$N/plain.txt" "$W/place/notes/"
cp -p "$N/drafts/one.txt" "$W/place/notes/drafts/"
printf 'the Mac has another text\n' > "$W/place/notes/differs.txt"
FROM="$NEWER:$W/data"
record restore-dry-run 0 "${READ[@]}" --verbose=2 restore "$FROM" --target "$W/place" --dry-run --overwrite if-changed --include /notes
record restore-new-folder 0 "${R[@]}" --repo "$W/repo" --verbose=2 restore "$FROM" --target "$W/new" --overwrite never --verify --include /notes
mkdir "$W/closed"; chmod 555 "$W/closed"
record restore-cannot-write 1 "${R[@]}" --repo "$W/repo" --verbose=2 restore "$FROM/notes" --target "$W/closed" --overwrite never --verify --include /plain.txt

# Cancelled: SIGINT as soon as some of it is written.
"${R[@]}" --repo "$W/repo-big" --verbose=2 --limit-download 40960 restore "$BIG:$W" --target "$W/new-big" --overwrite never --verify --include /big \
  > "$W/out/restore-cancelled.stdout" 2> "$W/out/restore-cancelled.stderr" &
PID=$!
for _ in $(seq 300); do /usr/bin/grep -q '"bytes_restored"' "$W/out/restore-cancelled.stdout" && break; sleep 0.1; done
kill -INT "$PID"
wait "$PID"
wanted restore-cancelled $? 130

# A lock that stays: restic check takes an exclusive lock, and a stopped process keeps it.
"$RESTIC" --repo "$W/repo-big" --password-file "$W/password" --cache-dir "$W/cache" --limit-download 2048 check --read-data > "$W/check.log" 2>&1 &
HELD=$!
for _ in $(seq 200); do [ -n "$(ls "$W/repo-big/locks" 2>/dev/null)" ] && break; sleep 0.1; done
kill -STOP "$HELD" || { echo "RECORD: restic check ended before it could be stopped"; exit 1; }
record restore-locked 11 "${R[@]}" --repo "$W/repo-big" --verbose=2 restore "$BIG:$W" --target "$W/new-locked" --overwrite never --verify --retry-lock 2s --include /big
kill -CONT "$HELD"; kill "$HELD"; wait "$HELD" 2>/dev/null; HELD=""

# Nothing of the machine that recorded this may stay in a recording.
HOME_PREFIX="/Us""ers/"
/usr/bin/python3 - "$W/out" "$HOME_PREFIX" "$(id -un)" "$(hostname)" "$(hostname -s)" \
  "$(scutil --get LocalHostName 2>/dev/null)" "$(scutil --get ComputerName 2>/dev/null)" <<'EOP' || exit 1
import os, sys
folder, home_prefix, user = sys.argv[1], sys.argv[2], sys.argv[3]
hosts = sorted({h for h in sys.argv[4:] if h}, key=len, reverse=True)
bad = 0
for name in sorted(os.listdir(folder)):
    path = os.path.join(folder, name)
    text = open(path, encoding="utf-8", errors="surrogateescape", newline="").read()
    for h in hosts:
        text = text.replace(h, "example-mac")
    text = text.replace(user, "alex")
    open(path, "w", encoding="utf-8", errors="surrogateescape", newline="").write(text)
    for word in [home_prefix, user] + hosts:
        if word in text:
            print("RECORD: %s still names this machine" % name)
            bad = 1
sys.exit(bad)
EOP
mkdir -p "$OUT"
cp "$W"/out/* "$OUT"/
echo "RECORD: done, $(ls "$W/out" | wc -l | tr -d ' ') files"
