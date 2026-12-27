#!/bin/bash
# record-protected-fixture.sh: records what restic prints for a file that macOS keeps closed to every program but
# the one that made it (data protection class 6), into Core/Tests/ResticBarCoreTests/Fixtures/backup-protected.*.
# It makes one such file in a made-up home folder, /private/tmp/resticbar-fixtures-protected/mac, and removes
# /private/tmp/resticbar-fixtures-protected at its start and at its end. Never make such a file in a real home
# folder: a backup of that folder fails on it. It needs restic and python3.
set -uo pipefail
RESTIC=${RESTIC:-restic}
OUT="$(cd "$(dirname "$0")/.." && pwd)/Core/Tests/ResticBarCoreTests/Fixtures"
W=/private/tmp/resticbar-fixtures-protected
trap 'rm -rf /private/tmp/resticbar-fixtures-protected' EXIT
rm -rf /private/tmp/resticbar-fixtures-protected
# The made-up home folder is called "mac": a recording must not hold a path that looks like a real home folder's.
CLOSED="$W/mac/Library/Group Containers/group.com.apple.example/Caches"
mkdir -p "$CLOSED" "$W/mac/Documents" "$W/out"
printf 'made-up letter\n' > "$W/mac/Documents/letter.txt"
/usr/bin/python3 - "$CLOSED/model.bin" <<'EOF' || { echo "RECORD: the protected file couldn't be made"; exit 1; }
import ctypes, os, sys
libc = ctypes.CDLL(None, use_errno=True)
make = libc.open_dprotected_np
make.argtypes = [ctypes.c_char_p, ctypes.c_int, ctypes.c_int, ctypes.c_int]   # the mode follows as a variable argument
fd = make(sys.argv[1].encode(), os.O_RDWR | os.O_CREAT | os.O_EXCL, 6, 0, ctypes.c_int(0o600))
if fd < 0:
    sys.exit(os.strerror(ctypes.get_errno()))
os.write(fd, b"made-up model\n")
os.close(fd)
EOF
openssl rand -hex 16 > "$W/password"
"$RESTIC" init --repo "$W/repo" --password-file "$W/password" --quiet > /dev/null || { echo "RECORD: init failed"; exit 1; }
RESTIC_PROGRESS_FPS=1 "$RESTIC" --json --cache-dir "$W/cache" --password-file "$W/password" --repo "$W/repo" \
  backup --host example-mac "$W/mac" > "$W/out/backup-protected.stdout" 2> "$W/out/backup-protected.stderr"
CODE=$?
echo "$CODE" > "$W/out/backup-protected.exit"
[ "$CODE" -eq 3 ] || { echo "RECORD: backup-protected ended with $CODE, wanted 3"; tail -3 "$W/out/backup-protected.stderr"; exit 1; }
echo "recorded backup-protected: exit $CODE"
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
cp "$W"/out/backup-protected.* "$OUT"/
echo "RECORD: done, $(ls "$OUT"/backup-protected.* | wc -l | tr -d ' ') files"
