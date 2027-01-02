# ResticBar

A macOS menu bar app that runs restic backups and shows their status.

## Read both documents first

- `docs/SPEC.md`: what the app does.
- `docs/ARCHITECTURE.md`: how the code is built.

Triggered by: any work in this repo.
Required artifact: before the first change, quote the line that starts `## Status:` from each of the two. No quotes = not read = don't start.

## The documents lead

- A change to what the app does starts in `docs/SPEC.md`. A change to how the code is built starts in `docs/ARCHITECTURE.md`. The code and the document change in the same commit.
- Code that disagrees with a document is a bug in one of the two. Fix that one. Don't work around it.
- Both say what is true now. A part that isn't built is marked as not built. No history, no progress notes, no dates of runs.
- `docs/ARCHITECTURE.md` ends with a table of what the design assumes and hasn't run yet. Before building on a row, test it. Then move it to "What has been shown to work", or change the design.

## This repo is public

- Nothing private is in any file: no real host name, domain, address, home folder path, login name of a Mac, e-mail address, key or token. The one exception is the GitHub account's name in the app's identifier.
- Examples use `example.com`, `backup.example.com`, `192.0.2.10`, a Mac called `example-mac`, a user called `alex`, and paths that start with `~/`.
- restic output recorded for tests comes from a made-up folder that a script in this repo makes. Never from a real home folder: its file names would be published.
- `tasks/` and `plans/` are working notes. They are ignored and never committed.

Triggered by: a commit.
Required artifact: the output of the owner's check for private names, run over what is staged, with `HITS: 0` in it. The check and its list of names are kept outside this repo, because that list can't be public. If you don't know where the check is, ask the owner. No output = don't commit.

## The owner tries a change before its commit is offered

Triggered by: a change that the owner can see or click, in the menu, a window, an alert or a text, whether it is in `App/` or in `Core/`.
Required artifact, all three in the message that offers the commit. No artifact = not done = no offer:
1. the last line of `scripts/test-copy.sh try`, with `0 wrong`;
2. what `scripts/test-copy.sh` prints about the copy that the owner had: the time it was built, and each file that changed since;
3. the owner's own words about that copy.

- `open` puts something on the owner's screen. Ask first, and only when `try` has passed, so that it starts within seconds of the answer.
- Honest labelling: the first two are **structural**. The script prints them, and only after it built and ran the copy. Seeing that a change is one that shows, and that the owner tried the very thing that changed, is **exhortation**.

## The interface follows Apple's guidelines, by name

Triggered by: a new or changed window, menu, control or text.
Required artifact: in the plan or the table that the owner approves, each changed element with the page of Apple's Human Interface Guidelines that it follows, by the page's name, such as "Menus", "Alerts", "Settings" or "Writing", and what that page says about it. An element that departs from its page has the reason beside it. No name = not done.

- Read the pages for this change before the plan is written: https://developer.apple.com/design/human-interface-guidelines
- A session that has these skills gets to the pages, and to how they are built, through them: `apple-hig:apple-hig`, `axiom-design:axiom-design`, `axiom-macos:axiom-macos`, `axiom-swiftui:axiom-swiftui`.
- Honest labelling: the page's name and what it says are **structural**. That the page was read, and not remembered, is **exhortation**.

## Rules for the code

- restic does the backup. Nothing here reads, writes or checks a repository itself.
- Only the background program starts restic, and only `ResticCommand` builds restic's arguments. The menu bar item starts `launchctl` and `resticbar-helper`, never restic.
- What the menu bar item decides is in `Core/`, where it has tests. `App/` reads, draws and asks macOS.
- No third-party packages. The build downloads nothing.
- ResticBar knows this Mac and the restic repository. It sends reports out, and reads or controls no other system.
- Only the two web clients talk to a network, through `WebTransport`. A key is read from the keychain at each use, by the background program alone, and is written nowhere: not to a log, a state file, an error's words or a notification. Neither is a ping's URL. What leaves the Mac for a service holds none of restic's own words.
- The Xcode project is generated. Change `project.yml`, never a `.xcodeproj`. Xcode builds the app: nothing puts a bundle together by hand.
- No test touches the real keychain or the real preferences. A built copy of the app reads the real ones, whatever folder it is in: beside an installed app, start nothing of it but `resticbar-helper version`. An installer's `settings check` is the one exception.
- Whatever reads restic's output has a test with recorded output. Whatever starts restic has a test with the stand-in for restic.
- Whatever reads a service's answer has a test with a recorded answer, or one written after the service's documentation, against the stand-in for the network.
- Nothing may rest on a permission that an older macOS carried over. A fresh grant has to be enough.
- The tests: `swift test --package-path Core`. A new test is seen to fail once, with the code it tests broken, before it counts.
- A commit that is to be installed has a version that no installed one had, in `project.yml` and in `Version.swift`. The tests only check that the two agree.
- The build: `xcodegen generate`, then the `xcodebuild` line in `docs/ARCHITECTURE.md`, "Build and signing". Both need Xcode, not only its command line tools.
