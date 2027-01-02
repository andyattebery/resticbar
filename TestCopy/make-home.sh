#!/bin/bash
# make-home.sh <new folder> [small]: a made-up home folder and a restic repository with backups of it, for one run of the
# test copy: one a day for three weeks, one an hour for two days, and the newest a few minutes old. A second repository has
# none. With "small" there are fewer backups and smaller files, for a part of the trial. `scripts/test-copy.sh` calls it.
# The repository only works where it was made: its backups carry the home folder's full path.
set -euo pipefail
run=$1
if [ "${2:-}" = small ]; then days=2 film=40000000 many=300; else days=22 film=60000000 many=5200; fi
case "$run" in /private/tmp/resticbar-test/*) ;; *) echo "$run isn't a test copy's folder" >&2; exit 1 ;; esac
mkdir "$run"
tools=$(cd "$(dirname "$0")" && pwd)
home=$run/home
mkdir -p "$home" "$run/cache" "$run/tmp"
ln -s "$(command -v restic)" "$run/real-restic"
cp "$tools/restic" "$run/restic"
export RESTIC_REPOSITORY=$run/repo RESTIC_PASSWORD=made-up-password RESTIC_CACHE_DIR=$run/cache TMPDIR=$run/tmp

day() { date -v-"$1"d "+%Y-%m-%d"; } # the date that many days ago
put() { # put <path below the home folder> <days ago> <HH:MM> <bytes>: a text of that length, last changed then
  mkdir -p "$(dirname "$home/$1")"
  # head ends before yes does.
  (set +o pipefail; yes "A made-up line of $(basename "$1"), so that Quick Look has something to show." | head -c "$4" > "$home/$1")
  touch -t "$(date -j -f "%Y-%m-%d %H:%M" "$(day "$2") $3" "+%Y%m%d%H%M")" "$home/$1"
}
backups() { # backups <time>…: one of the home folder for each of these times, six at once
  printf '%s\0' "$@" | xargs -0 -P 6 -I{} restic backup --quiet --host example-mac --time {} --exclude "$home/Library/Containers" "$home" > /dev/null
}

put "Projects/notes/drafts/intro.md" 26 09:02 4096
put "Projects/notes/drafts/outline.md" 26 09:12 2048
put "Projects/notes/plan.md" 26 13:40 11000
put "Projects/notes/old-list.txt" 26 08:00 2000
put "Projects/notes/a [1].txt" 26 07:10 120
put "Projects/notes/star*.txt" 26 07:11 130
put "Projects/notes/café ünï.txt" 26 07:12 140
put "Projects/notes/a file with a very long name that goes on and on so that the table has to cut it in its middle and show the whole of it in a tooltip.txt" 26 07:13 150
put "Projects/a/very/deep/tree/of/folders/that/goes/down/twelve/levels/leaf.txt" 26 07:20 64
put "Documents/letter.txt" 26 10:00 900
put "Documents/budget.xlsx" 26 08:00 47200
put "Documents/Budget 2025/household budget.txt" 26 08:10 2100
put "Documents/Budget 2025/budget.xlsx" 26 08:20 31000
put "Documents/Taxes/2025/letter.txt" 26 10:05 1800
put "Library/Preferences/com.example.app.plist" 26 11:30 700
put "Library/Containers/com.example.mail/Data/inbox.db" 26 12:00 90000
ln -s "Documents/budget.xlsx" "$home/budget link"
/usr/bin/python3 - "$home" "$film" "$many" <<'PY'
import os, struct, sys, zlib
home, film, many = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
for folder in ("Pictures", "Movies", "Big/many"): os.makedirs(f"{home}/{folder}", exist_ok=True)
# A picture: a sky over a green field, with a yellow sun.
wide, high, rows = 800, 500, bytearray()
for y in range(high):
    rows.append(0)
    for x in range(wide):
        sun = (x - 620) ** 2 + (y - 120) ** 2 < 70 ** 2
        rows += bytes((255, 210, 40) if sun else (110, 170 + y // 8, 235) if y < 330 else (70, 150 - (y - 330) // 4, 60))
def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
with open(home + "/Pictures/field.png", "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", wide, high, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(rows), 6)) + chunk(b"IEND", b""))
# A PDF of one page.
page = b"BT /F1 28 Tf 72 700 Td (A made-up invoice) Tj /F1 14 Tf 0 -40 Td (One page, so that Quick Look has a PDF to show.) Tj ET"
parts = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
         b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
         b"<< /Length %d >>\nstream\n%s\nendstream" % (len(page), page), b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
out, at = b"%PDF-1.4\n", []
for n, part in enumerate(parts, 1):
    at.append(len(out))
    out += b"%d 0 obj\n%s\nendobj\n" % (n, part)
start = len(out)
out += b"xref\n0 6\n0000000000 65535 f \n" + b"".join(b"%010d 00000 n \n" % a for a in at) + b"trailer << /Size 6 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % start
with open(home + "/Documents/invoice.pdf", "wb") as f: f.write(out)
# More files of one name's beginning than a search shows of one backup.
for n in range(many):
    with open(f"{home}/Big/many/file-{n:04}.txt", "w") as f: f.write("x" * (n % 977 + 1))
# What restic can't make smaller, for a restore and a look that take a while.
with open(home + "/Movies/holiday.mov", "wb") as f: f.write(os.urandom(film))
PY
find "$home/Big" "$home/Movies" "$home/Pictures" "$home/Documents/invoice.pdf" -exec touch -t "$(date -j -f "%Y-%m-%d %H:%M" "$(day 26) 06:00" "+%Y%m%d%H%M")" {} +

restic init --quiet > /dev/null
RESTIC_REPOSITORY=$run/repo-empty restic init --quiet > /dev/null
# The first one alone: it stores the big files, and the others find them there.
backups "$(day "$((days + 2))") 14:00:00"
# Before yesterday: one a day, and two changes on the way.
times=()
for d in $(seq "$((days + 1))" -1 3); do times+=("$(day "$d") 14:00:00"); done # one with "small"
put "Documents/budget.xlsx" 9 16:10 48000
rm "$home/Projects/notes/old-list.txt"
backups "${times[@]}"
restic backup --quiet --host example-mac --time "$(day 1) 12:30:00" "$home/Library/Containers" > /dev/null
# Yesterday and the day before: one an hour.
put "Projects/notes/plan.md" 2 08:20 12000
times=()
for d in 2 1; do for h in 08 09 10 11 12 13 14 15 16 17 18 19 20 21; do times+=("$(day "$d") $h:30:00"); done; done
[ "${2:-}" != small ] || times=("${times[@]:26:1}")
backups "${times[@]}"
# Now: the newest is a few minutes old.
put "Projects/notes/drafts/intro.md" 1 09:20 4200
times=()
for minutes in 245 185 125 65 5; do times+=("$(date -v-"$minutes"M "+%Y-%m-%d %H:%M:%S")"); done
[ "${2:-}" != small ] || times=("${times[@]:3:2}")
backups "${times[@]}"
# Since then one file is gone from the Mac, and one is changed.
rm "$home/Documents/letter.txt"
put "Projects/notes/plan.md" 0 00:01 12345
