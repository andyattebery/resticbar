#!/bin/bash
# test-copy.sh open|close|remove|try [<part>…]: "ResticBar Test", a second ResticBar over a made-up Mac, built from this folder as it is,
# committed or not. It runs beside an installed one and touches nothing of it.
#   open    builds it, gives it a home folder and backups that nobody has used, and opens it: two items in the menu bar
#   close   quits it. Its home folder stays until the next open
#   remove  quits it, deletes all of it, and says how much is left. The last line is "LEFT: <n>"
#   try     has it try itself without showing anything on a screen, and draws every window into files. The last line is
#           "TRIED: <n> checks, <n> wrong", and the exit code is 0 only with none wrong. "try <part>…" tries only these
#           of states, backups, restores, settings, settings-window, other-windows, alerts, alert-clicks, files-window,
#           pictures-backups and pictures-others
# Without a word it says which copy there is, and which files have changed since.
# Everything is in /private/tmp/resticbar-test, but for the copy's preferences, which macOS keeps in ~/Library/Preferences.
set -uo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd -P)
root=/private/tmp/resticbar-test
checksum=$(printf '%s' "$repo" | shasum | cut -c1-8)
place=$root/$(basename "$repo")-$checksum
name="ResticBar Test"
identifier=io.github.andyattebery.resticbar.test
# Each part of a trial has one of its own, and so preferences of its own, also beside a trial of another folder.
trial_identifier() { echo "$identifier.trial-$checksum-$1"; }
built="$place/derived/Build/Products/Debug/$name.app"
parts="states backups restores settings settings-window other-windows alerts alert-clicks files-window pictures-backups pictures-others"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

die() { echo "$*" >&2; exit 1; }
now() { date "+%Y-%m-%d %H:%M"; }

# --- what there is

# The processes whose program is below a folder, and nobody's whose command line only names it.
processes() { pgrep -f "^(/bin/bash )?$(printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g')/"; }
# The open copies, of any folder: "<pid> <its place>".
open_copies() { ps -axo pid=,command= | sed -nE "s|^ *([0-9]+) ($root/[^/]+)/open/$name\.app/Contents/MacOS/.*|\1 \2|p"; }
# Everything that is built into the copy, with a checksum each.
sources() { (cd "$repo" && find App Core/Sources Core/Package.swift TestCopy project.yml -type f ! -name .DS_Store -print0 | sort -z | xargs -0 shasum); }
changed_since() { # changed_since <a list of sources>: the files that are new, gone or different now
  diff "$1" <(sources) | sed -nE 's/^[<>] [0-9a-f]+  //p' | sort -u
}

# --- what it takes away

clear() { # clear <folder>…: only what this script made
  local folder
  for folder in "$@"; do
    case "$folder" in *..*) die "not deleted: $folder" ;; "$root"/?*) ;; *) die "not deleted: $folder" ;; esac
    [ -e "$folder" ] || continue
    # Out of macOS's list of apps first: once an app is gone, its entry can't be taken out any more.
    find "$folder" -name "$name.app" -prune -exec "$lsregister" -u {} \; > /dev/null 2>&1
    rm -rf "$folder"
  done
}
end() { # end <folder>: whatever still runs out of it
  local pids
  pids=$(processes "$1") || return 0
  kill $pids 2> /dev/null
  for _ in 1 2 3 4 5 6 7 8 9 10; do processes "$1" > /dev/null || return 0; sleep 0.3; done
  kill -9 $(processes "$1") 2> /dev/null
  sleep 0.3
}
# What macOS made for the copy outside its folder.
traces() {
  local folder
  for folder in Preferences Caches HTTPStorages "Saved Application State" "Application Support" WebKit Logs; do
    find "$HOME/Library/$folder" -maxdepth 1 -name "$identifier*" 2> /dev/null
  done
}
# restic fails a backup in which a file vanishes while it reads the folder, so an installed ResticBar finishes first.
forget() {
  local state="$HOME/Library/Application Support/ResticBar/state" said="" waited=0
  while [ -n "$(find "$state" -maxdepth 1 -name 'run-*.json' 2> /dev/null)" ]; do
    [ -n "$said" ] || { said=yes; echo "waiting for the installed ResticBar's backup to end"; }
    [ "$waited" -lt 600 ] || { echo "not deleted, a backup still runs: $(traces)"; return 1; }
    sleep 1; waited=$((waited + 1))
  done
  # `defaults delete` alone leaves an empty file.
  defaults delete "$1" > /dev/null 2>&1
  rm -rf "$HOME/Library/Preferences/$1.plist" "$HOME/Library/Caches/$1" "$HOME/Library/HTTPStorages/$1" "$HOME/Library/Saved Application State/$1.savedState"
}

# --- what it makes

alone() { # one run of this script at a time works in this folder's place
  mkdir -p "$place"
  if ! mkdir "$place/busy" 2> /dev/null; then
    kill -0 "$(cat "$place/busy/pid" 2> /dev/null)" 2> /dev/null && die "another run of this script is at work on the copy of $repo"
    mkdir -p "$place/busy"
  fi
  echo $$ > "$place/busy/pid"
  trap 'rm -rf "$place/busy"' EXIT
  trap 'kill $(jobs -p) 2> /dev/null; exit 1' INT TERM
  printf '%s\n' "$repo" > "$place/from"
}
tools() {
  command -v restic > /dev/null || die "restic isn't installed"
  command -v xcodegen > /dev/null || die "XcodeGen isn't installed"
  case $(xcode-select -p 2> /dev/null) in *.app/*) ;; *) export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} ;; esac
  xcodebuild -version > /dev/null 2>&1 || die "Xcode isn't installed: the command line tools alone don't build an app"
}
build() {
  mkdir -p "$place/project"
  sources > "$place/sources.new"
  (cd "$repo" && xcodegen generate --quiet --project "$place/project") || die "XcodeGen failed"
  if ! xcodebuild -quiet -project "$place/project/ResticBar.xcodeproj" -scheme ResticBarTest -configuration Debug -derivedDataPath "$place/derived" build > "$place/build.log" 2>&1; then
    grep -E 'error:' "$place/build.log" | sort -u | sed "s|$repo/||; s|${repo#/private}/||" >&2
    die "the copy doesn't build. All of it is in $place/build.log"
  fi
  "$lsregister" -u "$built" > /dev/null 2>&1
  [ "$(defaults read "$built/Contents/Info" CFBundleIdentifier)" = "$identifier" ] || die "the built app isn't a test copy"
  mv "$place/sources.new" "$place/sources"
  now > "$place/built"
}
version() { defaults read "$1/Contents/Info" CFBundleShortVersionString; }
# The home folder of an open copy. It is made once a day, with backups up to then, and every `open` starts from a clone of that one,
# in the same place: the repository works in no other.
make_open_home() {
  if [ "$(cat "$place/clean/made" 2> /dev/null)" != "$(date +%F)" ]; then
    clear "$place/open" "$place/clean"
    bash "$repo/TestCopy/make-home.sh" "$place/open" || return 1
    date +%F > "$place/open/made"
    mv "$place/open" "$place/clean"
  fi
}

# --- the commands

open_copy() {
  local copies building pid=""
  copies=$(open_copies)
  [ -z "$copies" ] || die "a copy is open already, of $(cat "$(echo "$copies" | head -1 | cut -d' ' -f2-)/from"). Close that one first"
  alone; tools
  end "$place/open"
  # Both come to their end, whatever the other does: nothing goes on behind a script that has failed.
  build & building=$!
  make_open_home || { wait "$building"; die "its home folder couldn't be made"; }
  wait "$building" || exit 1
  forget "$identifier" || exit 1
  clear "$place/open"
  cp -Rc "$place/clean" "$place/open" || die "its home folder couldn't be cloned"
  cp -Rc "$built" "$place/open/"
  # What the owner gets, for as long as nothing else is opened.
  mkdir -p "$place/had" && cp "$place/sources" "$place/built" "$place/had/" && version "$built" > "$place/had/version"
  open -n -g --stderr "$place/open/stderr" "$place/open/$name.app" --args -run "$place/open" || die "macOS didn't open it"
  for _ in $(seq 60); do
    grep -q '^open$' "$place/open/notes.txt" 2> /dev/null && pid=$(processes "$place/open" | head -1) && break
    sleep 0.25
  done
  "$lsregister" -u "$place/open/$name.app" > /dev/null 2>&1
  [ -n "$pid" ] || die "it didn't come up: $(cat "$place/open/stderr" 2> /dev/null)"
  now > "$place/had/opened"
  echo "OPENED: $name $(version "$built") of $repo, $(cat "$place/had/opened")"
}
close_copy() {
  if processes "$place/open" > /dev/null; then end "$place/open"; echo "closed: the copy of $repo"; else echo "no copy of $repo is open"; fi
}
remove_copy() {
  local left part
  alone
  close_copy
  end "$place"
  if [ -n "$(open_copies)" ]; then echo "its preferences stay: another copy is open"; else forget "$identifier"; fi
  for part in $parts; do forget "$(trial_identifier "$part")"; done
  trap - EXIT
  clear "$place"
  rmdir "$root" 2> /dev/null
  left=$(traces; processes "$place"; [ -e "$place" ] && echo "$place"; "$lsregister" -dump | grep -F "$place" | sort -u)
  [ -z "$left" ] || echo "$left"
  echo "LEFT: $(printf '%s' "$left" | grep -c .)"
}
try_copy() {
  local part folder code building made sum=0 bad=0 only="" elsewhere=$root-elsewhere-$$
  for part in "$@"; do case " $parts " in *" $part "*) ;; *) die "there is no part “$part”, only: $parts" ;; esac; done
  [ $# = 0 ] || { parts=$*; only=" only $parts"; }
  alone; tools
  for folder in "$place"/try-* "$place/trial"; do [ -e "$folder" ] && { end "$folder"; clear "$folder"; }; done
  build & building=$!
  # Small homes, four at a time, and with them the one of the next `open`, so that it starts within seconds.
  (
    [ -n "$only" ] || processes "$place/open" > /dev/null || make_open_home || exit 1
    printf '%s\n' $parts | xargs -P 4 -I{} bash "$repo/TestCopy/make-home.sh" "$place/try-{}" small
  )
  made=$?
  wait "$building" || exit 1
  [ "$made" = 0 ] || die "the home folders couldn't be made"
  for part in $parts; do
    mkdir -p "$place/trial/$part" && cp -Rc "$built" "$place/trial/$part/"
    plutil -replace CFBundleIdentifier -string "$(trial_identifier "$part")" "$place/trial/$part/$name.app/Contents/Info.plist"
    codesign --force --sign - "$place/trial/$part/$name.app" 2> /dev/null || die "the trial's app couldn't be signed"
  done
  for part in $parts; do "$place/trial/$part/$name.app/Contents/MacOS/$name" -run "$place/try-$part" -trial "$part" > "$place/try-$part/out.txt" 2>&1 & done
  # It has to refuse a home folder that isn't in its own place, before it makes anything there. As a part of the trial, or it
  # would stand on the screen if it didn't.
  "$place/trial/$part/$name.app/Contents/MacOS/$name" -run "$elsewhere" -trial settings 2> /dev/null
  code=$?
  sum=1
  [ "$code" = 5 ] && [ ! -e "$elsewhere" ] || { bad=1; echo "!!  it started with a home folder in $elsewhere: exit code $code"; }
  rm -rf "$elsewhere"
  # Each ends by itself, by its own clock if it has to.
  wait
  for part in $parts; do "$lsregister" -u "$place/trial/$part/$name.app" > /dev/null 2>&1; done
  clear "$place/pictures"; mkdir -p "$place/pictures"
  for part in $parts; do
    folder="$place/try-$part"
    if code=$(grep '^== ' "$folder/notes.txt"); then
      sum=$((sum + $(echo "$code" | cut -d' ' -f2))); bad=$((bad + $(echo "$code" | cut -d' ' -f4)))
    else
      bad=$((bad + 1)); echo "!!  $part didn't come to its end: $(tail -3 "$folder/out.txt" "$folder/notes.txt")"
    fi
    grep '^!!' "$folder/notes.txt" | sed "s/^!!/!!  $part:/"
    [ ! -d "$folder/pictures" ] || cp "$folder"/pictures/* "$place/pictures/"
    cp "$folder/notes.txt" "$place/pictures/notes-$part.txt"
  done
  for part in $parts; do forget "$(trial_identifier "$part")"; done
  # What went wrong is easier found with the folders still there.
  [ "$bad" != 0 ] || clear "$place/trial" "$place"/try-*
  echo "pictures of every window: $place/pictures"
  echo "TRIED$only: $sum checks, $bad wrong, $name $(version "$built") of $repo, $(now)" | tee "$place/tried"
  [ "$bad" = 0 ]
}
say_what_there_is() {
  local changed
  if [ -e "$place/had/opened" ]; then
    echo "$name $(cat "$place/had/version") of $repo: built $(cat "$place/had/built"), opened $(cat "$place/had/opened"), $(processes "$place/open" > /dev/null && echo open || echo closed)"
    changed=$(changed_since "$place/had/sources")
    if [ -z "$changed" ]; then echo "no file has changed since it was built"; else printf 'changed since it was built:\n%s\n' "$changed"; fi
  else
    echo "no copy of $repo has been opened"
  fi
  [ ! -e "$place/tried" ] || echo "last trial: $(cat "$place/tried")"
  open_copies | grep -vF " $place" | while read -r _ other; do echo "another copy is open, of $(cat "$other/from")"; done
  return 0
}

case ${1:-} in
  open) open_copy ;;
  close) close_copy ;;
  remove) remove_copy ;;
  try) shift; try_copy "$@" ;;
  "") say_what_there_is ;;
  *) sed -n '2,13s/^# \{0,1\}//p' "$0"; exit 64 ;;
esac
