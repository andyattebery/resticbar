#!/bin/bash
# record-locked-screen-fixture.sh: records what restic prints for files that macOS closes while the screen is
# locked (data protection class 1 and 2), into Core/Tests/ResticBarCoreTests/Fixtures/backup-locked-screen.*.
# It makes the two files in a made-up home folder, /private/tmp/resticbar-fixtures-locked/mac, says when to lock
# the screen, waits until macOS refuses to open the class 1 file, and then runs restic, if the class 2 file is closed
# too. It removes /private/tmp/resticbar-fixtures-locked at its start and at its end. Never make such a file in a
# real home folder: a backup of that folder fails on it. It needs restic, python3, and an unlocked screen at its start.
set -uo pipefail
RESTIC=${RESTIC:-restic}
OUT="$(cd "$(dirname "$0")/.." && pwd)/Core/Tests/ResticBarCoreTests/Fixtures"
W=/private/tmp/resticbar-fixtures-locked
trap 'rm -rf /private/tmp/resticbar-fixtures-locked' EXIT
rm -rf /private/tmp/resticbar-fixtures-locked
# The made-up home folder is called "mac": a recording must not hold a path that looks like a real home folder's.
CLOSED="$W/mac/Library/Group Containers/group.com.apple.example/Caches"
mkdir -p "$CLOSED" "$W/mac/Documents" "$W/out"
printf 'made-up letter\n' > "$W/mac/Documents/letter.txt"
make() {   # <class> <file>
  /usr/bin/python3 - "$1" "$2" <<'PY'
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
make = libc.open_dprotected_np
make.argtypes = [ctypes.c_char_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]   # the mode follows as a variable argument
fd = make(sys.argv[2].encode(), os.O_RDWR | os.O_CREAT | os.O_EXCL, int(sys.argv[1]), 0, ctypes.c_int(0o600))
if fd < 0:
    sys.exit(os.strerror(ctypes.get_errno()))
os.write(fd, b"made-up data\n")
os.close(fd)
PY
}
opens() { /usr/bin/python3 -c 'import os, sys; os.close(os.open(sys.argv[1], os.O_RDONLY))' "$1" 2> /dev/null; }
make 1 "$CLOSED/class1.bin" && make 2 "$CLOSED/class2.bin" \
  || { echo "RECORD: a protected file couldn't be made. Is the screen unlocked?"; exit 1; }
openssl rand -hex 16 > "$W/password"
"$RESTIC" init --repo "$W/repo" --password-file "$W/password" --quiet > /dev/null || { echo "RECORD: init failed"; exit 1; }
echo "RECORD: lock the screen now"
closed=0
for _ in $(seq 300); do
  if ! opens "$CLOSED/class1.bin"; then closed=1; break; fi
  sleep 1
done
[ "$closed" -eq 1 ] || { echo "RECORD: the class 1 file was never closed. Nothing is recorded"; exit 1; }
# Both or nothing: a recording of class 1 alone must not replace one that has both, which takes a person to make.
if opens "$CLOSED/class2.bin"; then echo "RECORD: class 2 still opens while class 1 is closed. Nothing is recorded"; exit 1; fi
echo "RECORD: class 2 is closed too"
RESTIC_PROGRESS_FPS=1 "$RESTIC" --json --cache-dir "$W/cache" --password-file "$W/password" --repo "$W/repo" \
  backup --host example-mac "$W/mac" > "$W/out/backup-locked-screen.stdout" 2> "$W/out/backup-locked-screen.stderr"
CODE=$?
echo "$CODE" > "$W/out/backup-locked-screen.exit"
[ "$CODE" -eq 3 ] || { echo "RECORD: backup-locked-screen ended with $CODE, wanted 3"; tail -3 "$W/out/backup-locked-screen.stderr"; exit 1; }
echo "recorded backup-locked-screen: exit $CODE"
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
cp "$W"/out/backup-locked-screen.* "$OUT"/
echo "RECORD: done, $(ls "$OUT"/backup-locked-screen.* | wc -l | tr -d ' ') files"
