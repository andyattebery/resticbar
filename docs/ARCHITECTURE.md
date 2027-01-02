# ResticBar: how the code is built

What the app does is in [SPEC.md](SPEC.md). This document says how.

## Status: the first version is built

| Part | Built |
|---|---|
| The helper's commands: `run`, `restic`, `snapshots`, `jobs`, `settings`, `secrets`, `repository`, `sizes`, `pause-script`, `check-settings`, `version` | yes |
| The settings in the Mac's preferences, the secrets in the keychain | yes |
| A run: every step | yes |
| The launchd job files, and `jobs status` with what macOS says about each | yes |
| The alerts: whether a result is news, the messages for the owner, and the Pushover message | yes |
| The menu bar item: status, errors, Back Up Now, Cancel, notifications, the window with the backups, opening at login, the pause's row | yes |
| The menu bar item's menu, the alerts for its problems, the window with the files that couldn't be read, "Pause Backups", an overdue backup, the Dock icon and menu bar while a window is open, the app's icon | yes |
| The settings window, and the helper's commands behind it | yes |
| The pause, and the owner's script at its start and its end | yes |
| The ping of a set's URL after a successful backup | yes |
| The two web clients: Pushover, and the ping | yes |
| The helper's commands for a restore window: `list`, `search`, `fetch`, `restore` | yes |
| The window with the backups: the sidebar, the table of folders, a search by name, a look at a file before it is restored, a restore into a new folder with its record, and the question before quitting | yes |

"What has been shown to work" lists what has run on a Mac, and "Not run yet" lists what the design assumes without having run it.

## In short

```
launchd ──starts──▶ resticbar-helper run <set>            backs up one set (run by launchd)
resticbar-helper restic <arguments…>  runs restic with the repository and its password
resticbar-helper snapshots            lists the backups as JSON, and refreshes state/repository.json
resticbar-helper jobs write           writes a launchd job file for each set
resticbar-helper jobs load            loads the job files into launchd
resticbar-helper jobs unload          unloads the jobs from launchd
resticbar-helper jobs status          shows each job's file, whether it is loaded, and its state in macOS
resticbar-helper settings check       checks settings read from input, as JSON, and saves nothing
resticbar-helper settings write       checks settings read from input, as JSON, and saves them
resticbar-helper settings change      makes one change read from input, as JSON (for the settings window)
resticbar-helper settings changes     prints, as JSON, what was changed since an installer saved the settings
resticbar-helper secrets write        saves passwords and keys read from input, as JSON, in the keychain
resticbar-helper secrets set          saves Pushover's keys read from input (for the settings window)
resticbar-helper secrets status       lists which passwords and keys can be read
resticbar-helper secrets show         prints the passwords and keys, as JSON (for the app alone)
resticbar-helper repository set       tries and saves an address, password or host name read from input (for the settings window)
resticbar-helper sizes                measures the items read from input, as a JSON list (for the settings window)
resticbar-helper check-settings       checks the saved settings, and that their keys can be read
resticbar-helper pause-script paused <time>
                                      runs the pause script for a pause that started and ends at that time
resticbar-helper pause-script resumed runs the pause script for a pause that ended
resticbar-helper list <backup> <path>…       lists these folders of a backup
resticbar-helper search <text> <backup>…     finds files by name in one or more backups
resticbar-helper fetch <backup> <file> <size> <target>
                                      writes one file's content to a new file
resticbar-helper restore check        previews the restore read from input, as JSON
resticbar-helper restore write        runs the restore read from input, as JSON
resticbar-helper restore look         shows what is in the folder of the unfinished restore read from input, as JSON
resticbar-helper version              prints the version
```

- **Two programs in one app bundle.** `ResticBar` is the menu bar item. `resticbar-helper` is the background program, in the same bundle's `Contents/MacOS`.
- **They share files, not a connection.** The helper writes small JSON files about what it does. The menu bar item reads them. Neither needs the other to run.
- **Both read the settings from the Mac's preferences. Only the helper reads the keychain.** So whatever needs a key is the helper's work, and the menu bar item starts it for that, as for the list of the backups.
- **Only the helper saves settings and secrets,** for an installer and for the settings window alike.
- **launchd is the only thing that starts a backup.** On the schedule, and when the menu bar item asks it to.
- **One shared library,** `ResticBarCore`, holds everything that can be tested without macOS's permissions: the settings, restic's arguments and output, the state, the alerts, what the menu shows, the pause, and the two web clients. The keychain and the preferences are behind protocols, and no test reaches the real ones.

## Two programs

A menu bar item can be quit, and a backup must not stop with it. So what runs restic is a program of its own, started by launchd. It is inside the app's bundle because macOS then counts it as the app: Full Disk Access is granted to `ResticBar`, once, and the helper has it.

The helper never replaces itself with restic. It starts restic as a child and waits, so that macOS keeps checking the helper, and restic inherits the access.

## What has been shown to work

On macOS 27.2 with Xcode 27.3, XcodeGen 2.49.1, restic 0.20.0 and a self-signed code-signing certificate.

**Full Disk Access**
- A program in the app's `Contents/MacOS`, started by launchd from a job file in `~/Library/LaunchAgents` that names the app in `AssociatedBundleIdentifiers`, has the app's Full Disk Access. Before the grant it was refused. After the grant was removed it was refused again.
- That holds for a start by the job's schedule (`StartCalendarInterval`) as for a start by `launchctl kickstart`.
- restic started by that program inherits the access.
- The access lasts through a different version of restic, and through a rebuild of the app.
- After a refused run, macOS lists the app by itself under Full Disk Access, switched off, under the app's name. Switching that entry on is the grant.
- `tccutil reset SystemPolicyAllFiles <bundle identifier>` removes the grant.
- After the grant, macOS offers to restart the app, and the grant holds through a rebuild of the app.
- An app that was granted it without the hardened runtime keeps it when a version with the hardened runtime replaces it, and restic has it too.

**Background activity**
- Each job shows in System Settings' Background App Activity list. Seen under the helper's name, `resticbar-helper`, once for each job, beside an entry for the app itself; for another app the name changed to the app's a while after loading.
- `SMAppService.statusForLegacyPlist(at:)` tells a switched-off job apart: `enabled` while it is allowed, `requiresApproval` once the owner has switched it off. A program inside the app and one outside any app get the same answer.
- It says `enabled` also for a job file in `~/Library/LaunchAgents` that was never loaded, and `notRegistered` for a path that doesn't exist. So only `requiresApproval` means something.
- A switched-off job isn't loaded at all: `launchctl print` doesn't find it, `launchctl kickstart` fails, and its schedule starts nothing.
- Switched on again, macOS loads the job again by itself, and with it every job file of the app in `~/Library/LaunchAgents`, also one that was written and never loaded.
- `SMAppService.mainApp.register()` works for an app signed with a self-signed certificate: the status is `enabled` afterwards, and `unregister()` takes it out again. That the app then opens at a login wasn't watched.
- A notification from an app signed that way appears once the owner has allowed it. While macOS's question is still open, the app's notification settings already read as not allowed.

**launchd**
- launchd starts a job at its calendar minute, a few seconds into it.
- A job file without `ProcessType` lets restic work at full speed. A full backup of 2 GB to a repository on the same disk, the median of three runs: 4.7 s without the key, 4.7 s with `Interactive`, 22.9 s with `Background`. Started from a shell it took 5.7 s. Not measured: `Standard`, which launchd's manual calls the same as leaving the key out, and a repository reached over a network.
- A signal of `launchctl kill` reaches the helper. The helper sends restic SIGINT, restic ends with exit code 130, stores no backup and leaves no lock.
- **After the app was replaced while its jobs were loaded, launchd refused the first start of each job.** Its log said `OS_REASON_CODESIGNING | Launch Constraint Violation … (Constraint not matched)`; `launchctl kickstart` still exited 0, the helper never ran, and the next start worked. With the jobs unloaded before the app was replaced and loaded after, the first start worked. Seen once each way; why macOS does it isn't known.
- When the helper is killed with SIGKILL, launchd ends its restic with it. restic's lock stays in the repository.
- Loading a job file starts nothing.
- A start that is missed in sleep is made up in the first wake after it, also in a short one with the screen off: an hourly job started so through a whole night, two to four minutes after each full hour. Seen on mains power.
- `launchctl kickstart` starts a job that has no `StartCalendarInterval`: "Back Up Now" started two such jobs, and each backed up.

**restic**
- With `--json` into a pipe and `RESTIC_PROGRESS_FPS=1`, restic prints one status line a second.
- restic counts the bytes before it reads them. When files grow meanwhile, `percent_done` passes 1, and `seconds_remaining` becomes a number around 30,000,000,000: it is worked out with numbers that can't go below zero.
- `--exclude` and `--iexclude` with a folder's full path leave that folder and what is in it out of the backup, and nothing else. A `[` in the path has to be escaped: unescaped, the pattern missed the folder. A line `!<a folder above it>` in an exclude file put the folder back in spite of `--exclude`, and not in spite of `--iexclude`.
- `restic unlock` removes the lock of a restic that was killed, and leaves the lock of one that is alive.
- While another restic holds an exclusive lock, a backup with `--retry-lock` waits, and goes on when the lock is released. If the lock stays, it ends with exit code 11 when the wait is over.
- A destination that isn't reached: restic tries again for about 15 minutes, then ends with exit code 1.
- `--include` and `find` take a name with `[`, `]`, `*`, `?` or `\` when each is escaped with `\`, and match that one item. 2,000 names in one call work, and so does a name with a line break.
- `ls`, `find`, `dump` and a dry run of `restore` work with `--no-lock` while another restic holds an exclusive lock.
- One `find` over a backup of 800,000 files takes 6 seconds and keeps one core busy. Seven at once, each over another backup of the same repository, take 1.6 seconds for each backup and 330 MB of memory each; ten and more are hardly quicker. A backup with folders of another kind took one restic 1.8 GB.
- A `restore` that gets SIGINT ends with exit code 130 and leaves no lock, and can leave a new file half written. When the reader of its output goes away, it dies and leaves its lock.
- **A stop of a search of several backups, and of a `fetch`,** by the helper's own code in an optimised build, over a made-up repository with 60 backups: SIGINT, SIGTERM and a reader that goes away, each with seven restic running, ended the helper with exit code 130 within a second and left no restic. SIGINT after 7 MB of a file of 100 MB did the same, and the file was gone.
- `restore --overwrite never` over a folder that exists: a missing hard link got the content of the Mac's edited file, whose date was changed, and an attribute of the folder was gone.
- A link is restored with today's date.

**The preferences**
- A program in the app's `Contents/MacOS` has the app as its main bundle. `UserDefaults(suiteName:)` with the app's own identifier gives nil in both programs, with a warning in the log. `CFPreferencesCopyValue` with the identifier, for the current user and any host, gives the same values in both.
- Lists and dictionaries keep their types there: true, 1 and "1" stay apart.
- `defaults import` merges: a key that isn't in the file stays.
- A running app sees another program's change of its preferences.
- What `CFPreferencesSetMultiple` saves, `CFPreferencesCopyMultiple` and another program's reads give back the same.

**The keychain**
- The newer kind, the data protection keychain, refuses an app without a provisioning profile (-34018). A self-signed certificate can't have one. So the items are in the login keychain, a file.
- There, macOS lists who may read an item by the hash of the exact build, unless the program is signed with a certificate of Apple's. **Another build of the same app is refused** (-25293), and so is the menu bar item for an item of the helper's.
- A new build can delete an older build's item, save it anew and read it, without a question to the owner.
- With `SecKeychainSetUserInteractionAllowed(false)` a refusal comes back within 10 milliseconds. A locked keychain gives -25293 too, so the number doesn't tell the two apart. An item that isn't there gives -25300.
- A helper started by launchd reads its items as one started in a terminal does.
- restic reads the address and the password from two pipes, `--repository-file /dev/fd/3 --password-file /dev/fd/4`, with the same exit codes as from files: `init`, `backup`, `snapshots`, `unlock`, `ls`, `restore`, `dump`, and 12 for a wrong password. While it ran, neither was in `ps -ww` or `ps eww`.
- **Without the hardened runtime, `DYLD_INSERT_LIBRARIES` puts other code into the helper, and that code reads the helper's items.** With it, and without the entitlement `get-task-allow`, the code isn't loaded.
- A helper reads its items also when the menu bar item started it, and while the screen is locked. `SecKeychainGetStatus` says of an unlocked login keychain that it is unlocked.

**The services**
- The helper, started by launchd, and the menu bar item both reach a service over `https` by a name on a VPN, and Pushover over the internet, with `URLSession`. macOS asked for no Local Network permission.
- Pushover accepts a message with a token, a user key, `title`, `message` and `timestamp`, and answers 400 with `application token is invalid` to a wrong token.
- A pause from the menu to its end: a start during the pause backs up nothing, "End Pause" starts every set, and a pause that runs out is noticed by the menu bar item within 30 seconds.
- **The helper, started by launchd, can ask launchd to start another job** (`launchctl kickstart`): with the menu bar item quit, the helper of one set noticed a pause's end and started the other set, and both backed up.

**A program without the app's access**
- A child that is started with `responsibility_spawnattrs_setdisclaim(&attributes, 1)` is held responsible for itself by macOS, as `responsibility_get_pid_responsible_for_pid` says; without it the child shares its starter's responsible process. Both are in the system's library and in no header. Chromium starts programs this way.

**Files that macOS keeps closed**
- `getattrlist()` with `ATTR_CMN_DATA_PROTECT_FLAGS` gives a file's data protection class without opening it, also to a program without Full Disk Access. Ordinary files say 3.
- `open_dprotected_np` makes a file of class 1, 2 or 6; of class 1 only while the screen is unlocked, where it was refused with "Operation not permitted" on a locked one. One of class 6 is refused to every other program, with "Operation not permitted". Those of class 1 and 2 were read by another program while the screen was unlocked. Files of class 1 and of class 2 couldn't be opened any more once the screen was locked.
- `fcntl` with `F_SETPROTECTIONCLASS` and 6 is refused on a new, empty file. So a class 6 file is made with `open_dprotected_np`, which Swift can't call: its last argument is a variable one.
- restic 0.20.0 prints one `error` line for a class 6 file, `open <file>: operation not permitted`, ends with exit code 3, and stores a backup of everything else, with its summary.
- For a file of class 1 and one of class 2 on a locked screen it prints the same words, one `error` line each, and ends the same way.
- For a folder that it can't list restic 0.20.0 prints two `error` lines with the same words, one with `during` `scan` and one with `archival`. For a file that it can't open there is one, `archival`.

**The menu and the windows**
- A `MenuBarExtra` in the menu style changes while it is open: a running backup's percentage, a line that comes or goes, and the icon.
- Its label takes a picture and nothing else of a view. `accessibilityLabel` on the view, or the title of a `Label`, doesn't reach the button in the menu bar, and the `accessibilityDescription` of an `NSImage` does.
- A `Section` in the menu puts a separator above itself, also where it is the first thing in the menu, and AppKit gives that separator its room.
- On macOS 27 an item's symbol is hidden unless its label has the style `titleAndIcon`.
- A window with `windowResizability(.contentSize)` follows its content while it is open: it shrinks to a text and grows to a list's smallest size. Without a `defaultSize` a content whose width has no limit opens 900 points wide.
- `openWindow` called from the icon's view opens a window when the app has none and is an accessory.
- With `Window` scenes alone SwiftUI leaves the File menu out, and Cmd-W with it. A command in the place of `.saveItem` brings both back.
- SwiftUI's `Menu` among the menu bar's commands can be opened whatever `disabled` says, and with nothing in it is an empty submenu.
- **An alert that the run loop starts** (`RunLoop.main.perform`) lets the main dispatch queue go on: a restore's progress rose and the menu followed the files while one was open.
- While an alert is open AppKit lets no item of the app's menus do anything, in the icon's menu neither: `NSApp.sendAction` answers false. The items are grey, but not those in a submenu of SwiftUI's.
- An alert's first button gets Return as its key when the alert becomes the key window, and not before.
- While an alert with two buttons is open, the app refuses the quit event that macOS sends at a restart, with error -128. With `preventsApplicationTerminationWhenModal` false on the alert's window it quits. `NSApp.terminate` quits either way.
- An alert is drawn by a window of glass that hangs on its panel, and a picture of the panel alone is empty.
- **After an alert of a menu bar app that has no window open, macOS leaves that app in front,** and what is typed goes nowhere. `NSApp.yieldActivation(to:)` and then `activate(from: .current)` on `NSWorkspace.shared.menuBarOwningApplication` bring the app back that somebody was in. After the app's last window has closed and it is an accessory again, macOS does that by itself.
- A click on a real notification is told to the menu bar item while it runs, and with it quit macOS starts it and then tells it. Seen with a window that opened.
- A window with a `dismissalConfirmationDialog` shows it when the app quits too. After "Discard" SwiftUI ends the app without `applicationShouldTerminate`; `willTerminateNotification` always comes.
- A `Window` scene with `.restorationBehavior(.disabled)` opens again at the size and place it was left within one run of the app, and at its default size after a quit: SwiftUI gives it no frame autosave name. `setFrameAutosaveName` on its window sets the saved frame and keeps it through a quit. A `NavigationSplitView` keeps its sidebar's width through a quit by itself.
- A text that wraps as far as it needs (`fixedSize` in its height), outside a scroll view, makes its column ask for the height that the text has at the narrowest width there can be: a line of 52 characters beside two buttons asked for 753 points, and none inside a scroll view. The content of a window 640 points high then stood 97 points too high, under the toolbar.
- The window's menu commands follow a value of the object that the app's scenes are made from: with the window "Backups" in front they could be chosen, as its state allowed.
- An `NSOutlineView` put 5,030 rows in, sorted them by name, opened 20 folders, selected 50 rows and took other rows of the same paths with those folders and rows kept, each in under 80 milliseconds of the main thread. It keeps its columns' widths exactly through a quit under an autosave name. SwiftUI's `Table` with `DisclosureTableRow` did the same in under 190 milliseconds, and kept the widths only roughly.
- SwiftUI's `List` with a selection, over an `NSOutlineView`: a row that comes into the list and is selected in the same update, as a child of an open `DisclosureGroup` that comes with it, leaves a second, lit row view on screen for good. Selected one update later it doesn't. When a list exchanges its rows for others, a selected row that isn't in view stays selected in the table, and the arrow keys go on from there; with an `id` of its own for each set of rows they go on from the row that is lit. The same happens when another row is picked from outside: a picked one that isn't in view has no row view, and stays selected beside the new one although the list takes only one. The outline says so (`NSOutlineView.selectionDidChangeNotification`), and `deselectRow` on the one without a row view ends it. A section that isn't in view is opened when it comes into view.
- An `NSPathControl` with `pathItems` made by hand names the clicked item in its action, in a window and in a sheet. With 12 folders in a window 780 points wide it cuts the names in the middle short and keeps the first and the last two whole.
- **Quick Look from this app:** `quickLookPreview(_:)` on the window's root shows a text, a picture and a PDF that the helper fetched into a folder with mode 700, each a file with mode 400, also while the keyboard is in the search field. The space bar, Esc and a menu command of the app's with Command-Y close its panel, and the value becomes nil then. The panel can hand the file to another program ("Open with"). A table that takes the panel itself (`acceptsPreviewPanelControl`) shows "No items selected" while a text field has the keyboard. What is inside the panel is missing from a picture that the app takes of it: another process draws it.
- **While its panel is open, another value makes `quickLookPreview` call `reloadData` on it and nothing else:** the window that has the keyboard keeps it.
- **A heading of an `NSTableView`** is drawn in its attributed text's colour. Its `textColor` is ignored. The heading of the column that the table is sorted by is made bold, but only with a plain text. A heading of another class may draw its interior: with more of its own, or with a header view of another class, AppKit draws an opaque header as in earlier versions of macOS. It draws a line before the first heading too, which Finder's list doesn't have, before the interior.
- **The panel stays when the window that opened it is closed.** SwiftUI takes it away when the value becomes nil, but only while that window is there. `orderOut` on `QLPreviewPanel.shared()` takes it away then. But a panel that is told to go while it fades out, about a quarter of a second, comes back and stays, and one that is told so while it comes up can stay too. macOS closes the panel of one program when another opens its own.
- **`quickLookPreview` writes to its value too:** nil when the panel is closed, and the file that it shows once it has come up, about 0.3 seconds after it was asked for. A value that was set to nil in the meantime is a file again then, and the panel comes back. A binding that takes only nil from it prevents that.
- A `TabView` that comes into the closed window of a `Settings` scene, in the place of another view, gets a toolbar whose items have no icon and no name, and they stay so when the window opens. In an open window they have both, also while the app is hidden.
- In a sheet, toolbar items with the placements `.cancellationAction` and `.confirmationAction` answer Esc and Return. Without a confirming item Return does nothing. A button with the role `.cancel` and no key closes the sheet on Esc without its action.
- `ForEach($rows)`, and a binding that SwiftUI unwraps (`Binding($optional)`), end the app when the row or the value goes away while a field still shows it.
- **A restore from the window, in the installed app:** one file restored into a new folder under `~/Restored` is the original by checksum, with its date and permissions, and only that folder was made. "Cancel Restore" while two files of 360 and 461 MB were written stopped restic (exit code 130, the record stayed), a "Resume Restore" was stopped the same way, and a second "Resume Restore" ran to its end: both files the originals by checksum, no record left. That was a release build: a build of the same code that held its signal sources in a local ignored the stop, and ran the restore to its end.

**The build**
- Xcode registers a built app with macOS under its identifier, from whatever folder. A copy with a higher version than the installed app is then the one that macOS starts, as at a click on a notification: `lsregister -u <the copy>` takes it out again.
- Xcode builds and signs the app with the self-signed certificate, from a project that XcodeGen generated.
- XcodeGen links the local package `Core/` into both targets, and `xcodebuild -target` builds it.
- After a build that was signed another way, Xcode signs the helper again but doesn't copy it into the app again: the app keeps the helper with the old signature. From an empty build folder both are signed alike.

## The repo

```
project.yml                 XcodeGen's spec. The .xcodeproj is generated from it and ignored by git
App/                        the menu bar item (SwiftUI): the scenes, the model that reads, the menu and its icon, the
                            windows, the window with the backups and its model, the settings window, the app's own menus, the Dock, the notifications, opening at login, the log, and
                            what starts the helper
  Surroundings.swift        the one place that names this Mac's folders, launchd and clock for the model, with two hooks for
                            the test copy that do nothing in the app
  AppIcon.icon/             the app's icon, for Icon Composer: one JSON file and the drawings
Helper/                     resticbar-helper: reads its arguments, calls ResticBarCore
Core/                       the Swift package ResticBarCore
  Package.swift
  Sources/ResticBarCore/
  Sources/CProtectedFile/   one C function that makes a file of a data protection class. Only the tests use it
  Tests/ResticBarCoreTests/
    Fixtures/               recorded output of restic, and answers of Pushover written after its documentation
    fake-restic             the stand-in for restic
TestCopy/                   what the test copy has in the place of the files that reach the Mac, its made-up Mac, its states and its trial
scripts/
  test-copy.sh              builds, opens, closes, removes and tries the test copy
  record-fixtures.sh        makes a folder of made-up files and records restic's output over it
  record-restore-fixtures.sh  makes a folder of made-up files and records what restic prints when it is read and restored
  record-protected-fixture.sh  makes a file that macOS keeps closed, in a made-up folder, and records restic's output over it
  record-locked-screen-fixture.sh  makes two files that macOS closes with the screen, waits for the screen to be locked,
                            and records restic's output over them
docs/
```

## Build and signing

- `xcodegen generate` writes `ResticBar.xcodeproj` from `project.yml`. `xcodebuild` builds it. Nothing else puts the bundle together.
- Two targets, and a third for the test copy ("The test copy"), which neither of them knows:
  - `ResticBar`, an application, bundle identifier `io.github.andyattebery.resticbar`, with `LSUIElement` set, so it starts without a Dock icon. `DockPresence` shows one while a window is open.
  - `resticbar-helper`, a command-line tool, signed under the identifier `io.github.andyattebery.resticbar.helper`. The app target embeds it into `Contents/MacOS` (in XcodeGen: a target dependency with `embed: true`, `link: false`, `copy: {destination: executables}`).
- **Both programs have the hardened runtime, and neither has the entitlement `get-task-allow`** (`ENABLE_HARDENED_RUNTIME`, `CODE_SIGN_INJECT_BASE_ENTITLEMENTS: NO`). Otherwise any program could load its own code into the helper and read the keys through it. A test looks for both settings in `project.yml`. What stays open: restic is a program in a folder of the owner's, and gets the address and the password from the helper.
- Both are signed with `--timestamp=none`, and the helper also with `-i $(PRODUCT_BUNDLE_IDENTIFIER)`, because Xcode would otherwise sign a tool under its file name.
- Both link `ResticBarCore`, the local package in `Core/`.
- **No third-party packages.** The helper reads its few arguments itself.
- **Swift's language mode is 5,** in the package (`swift-tools-version: 5.9`) and in both targets (`SWIFT_VERSION: "5.0"`).
- **The version** is `MARKETING_VERSION` in `project.yml` and the constant in `Core/Sources/ResticBarCore/Version.swift`. A test fails when the two differ. A commit that is to be installed has a version that no installed one had: "About ResticBar" shows it, and it is how two builds are told apart.
- **The certificate is not in the repo's files.** `project.yml` signs ad hoc (`CODE_SIGN_IDENTITY: "-"`, `CODE_SIGN_STYLE: Manual`), which is enough to compile. Whoever installs the app passes their own certificate to the build:
  ```
  xcodegen generate
  rm -rf build
  xcodebuild -project ResticBar.xcodeproj -target ResticBar -configuration Release \
    CODE_SIGN_IDENTITY="<name of your certificate>" SYMROOT="$PWD/build" OBJROOT="$PWD/build/obj" build
  ```
  A self-signed certificate for code signing is enough. An ad hoc signature isn't: Apple's TN3127 says macOS can't track ad hoc signed code across versions, so the grant wouldn't carry over to the next build.
- **A build with a certificate starts from an empty build folder,** hence the `rm -rf build`. Otherwise the app can keep a helper that an earlier build signed another way, and macOS then doesn't count the helper as the app.
- **An installer unloads the jobs before it replaces the app, and loads them after** (`resticbar-helper jobs unload` of the old app, then `jobs load` of the new one). Otherwise launchd refuses the first start of each job ("What has been shown to work"), and `jobs load` alone doesn't help: the job files don't change, so it leaves loaded jobs alone.
- **An installer saves the secrets again after every install** (`secrets write` of the new helper), before it loads the jobs: the new build can't read what the old one saved.
- **An installer keeps the old app until the new one has read its settings and secrets** (`check-settings` exits with 0), so that it can put it back.
- **An installer checks both signatures,** the app's and that of the helper inside it:
  ```
  codesign --verify --strict -R='identifier "io.github.andyattebery.resticbar.helper" and certificate leaf = H"<the certificate's SHA-1>"' \
    build/Release/ResticBar.app/Contents/MacOS/resticbar-helper
  ```
- If `xcode-select -p` doesn't point at Xcode, the commands need `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- The lowest supported macOS is 26.0.
- The app isn't sandboxed: it starts restic, which reads the whole home folder.
- `swift test --package-path Core` builds into `Core/.build/`, which git ignores, as it ignores `build/` and `ResticBar.xcodeproj`.

## Files on the Mac

| Path | What | Who writes it |
|---|---|---|
| `/Applications/ResticBar.app` | the app. Any other folder works too | the installer |
| `~/Library/Preferences/io.github.andyattebery.resticbar.plist` | the settings, and what AppKit keeps for the app, with the window "Backups"'s sort order and its open sections and days (keys that begin with `backupsWindow.`). macOS's own file: it is read and written through `CFPreferences`, `UserDefaults` or `defaults`, never by itself | the helper, for an installer and for the settings window; the menu bar item, for its windows |
| the login keychain | the secrets, each an item of its own | the helper, for both |
| `io.github.andyattebery.resticbar.quicklook/` in the Mac's temporary folder (`$TMPDIR`) | the files that Quick Look shows, while the window with the backups is open | the menu bar item makes and removes the folders, the helper writes the files |
| the lists of what is left out, `excludeFiles` | where the settings say. What was excluded in the window for one set alone: `~/Library/Application Support/ResticBar/excluded-<set>` | an installer, and the helper for the window |
| `~/Library/Application Support/ResticBar/state/` | what the two programs tell each other | both, see "The state files" |
| `~/Library/LaunchAgents/io.github.andyattebery.resticbar.backup.<set>.plist` | one launchd job for each set | the helper, from the settings |
| `~/Library/Logs/ResticBar/resticbar.log` | one line for each thing the helper does, and what restic printed that isn't JSON | the helper |
| `~/Library/Logs/ResticBar/launchd-<set>.log` | what the helper prints if it crashes. Empty otherwise | launchd |

A line of the log is `<time, ISO 8601, UTC> <set, or - > <text>`. The log is cut at 5 MB: the full file becomes `resticbar.log.1`, and the one before it is deleted.

The menu bar item keeps no file of its own. It writes what it does to macOS's own log, under the subsystem `io.github.andyattebery.resticbar`: `log show --predicate 'subsystem == "io.github.andyattebery.resticbar"'`.

## The settings

In the app's own preferences, each of the names below as a key of its own. An installer hands them to the helper as one JSON object. Every name in the example is made up.

```json
{
  "version": 2,
  "restic": "/opt/homebrew/bin/restic",
  "repository": {"host": "example-mac", "lockWaitMinutes": 360},
  "sets": [
    {
      "name": "home",
      "title": "Home",
      "paths": ["~"],
      "excludeFiles": ["~/Library/Application Support/ResticBar/excludes"],
      "skipCloudOnlyFiles": true,
      "schedule": [{"minute": 0}],
      "pingURL": "https://healthchecks.example.com/ping/0f1e2d3c"
    },
    {
      "name": "containers",
      "title": "Containers",
      "paths": ["~/Library/Containers"],
      "excludeFiles": [],
      "skipCloudOnlyFiles": true,
      "schedule": [{"hour": 12, "minute": 30}]
    }
  ],
  "pauseChoicesDays": [1, 3, 7],
  "pauseScript": "~/.local/bin/backup-pause",
  "openAtLogin": true,
  "applesOwnFolders": ["~/Library/Metadata/CoreSpotlight"],
  "pushover": true
}
```

- `host` is the name the backups are stored under. It is fixed, because a Mac's own name can change with its network, and restic finds the last backup by this name.
- `lockWaitMinutes` is how long a backup waits while the repository is locked. 0 means it doesn't wait.
- A path may start with `~/`.
- A set's `name` is small letters, digits and hyphens. It is part of the launchd job's label and of file names. `title` is what the menu shows.
- A set's `schedule` is a list of entries with any of `minute` (0 to 59), `hour` (0 to 23), `day` (1 to 31), `weekday` (0 to 7) and `month` (1 to 12). One that is left out means "every". They become launchd's `StartCalendarInterval`, whose keys are the same words with a capital letter. The list can be empty, and the key has to be there all the same: such a set has a job that nothing starts by itself.
- A set's `pingURL` is what is called after each of its successful backups: `https`, with a host and without a fragment. macOS refuses plain `http` from an app.
- `pauseScript` is a program of the owner's ("The pause script"). In settings that are to be saved it has to be there, be executable, and be a file that nobody else can change. In saved settings nothing of that is looked at: a script that is gone must not stop a backup. The next pause finds it.
- `pushover` says whether the phone gets messages. Pushover has nothing to set but its two keys.
- `pauseChoicesDays` are the durations the menu offers: whole days from 1 to 365.
- `applesOwnFolders` are folders below `~/Library` whose files count as Apple's own, besides those the app knows by name ("Apple's own files that macOS keeps closed", under "restic"). Each starts with `~/Library/` and names a folder below it, without `*`, `?` or `[`, and without `..`. It needn't exist: macOS makes and removes such folders.
- **Every key the example shows has to be there,** with these exceptions: a set's `pingURL`, `pauseScript` and `pushover` can each be left out, which switches that feature off; `pauseChoicesDays` defaults to 1, 3 and 7, `openAtLogin` to true, `applesOwnFolders` to none.
- **A key the app doesn't know is a mistake.** So a misspelt `excludeFiles` is reported, and nothing is backed up without the list. At the top level that holds only for what is handed to `settings check` and `settings write`: in the preferences AppKit's own keys stand beside the app's, and only the app's are read.
- `SettingsReader` checks all of it before anything is used: the keys and their kinds, the ranges above, that `version` is 2, that restic and each exclude file exist, that each path of a set exists (below), that restic can be run, that every set has a path, and that no two sets share a name. One mistake makes all of it wrong, and every mistake is listed.
- **A set's folder that isn't there** is a mistake only in settings that are to be saved: in `settings check` and `settings write`, and in a change of the window for a folder that this change brings in. In saved settings it is none. The run of that set finds it (step 6b), and the other sets go on.
- `PreferenceStore` is what the core knows of the preferences: read these keys, and save these values and remove those keys in one call. The real one is `AppPreferences`, over `CFPreferences`. `Locations()` has it, and a `Locations` for another home folder has to be given one, so that no test can reach the real preferences by leaving something out.
- `settings write` compares each value with the saved one as property list text, in which 1 and true differ, and says each key that it changed or removed. So an installer can say what it put back.
- **Retired keys:** `healthchecks`, `grafana` and `switchedOffServices` are of versions before 0.7.0. Nothing reads them. `settings write` removes those that are still there (`SettingsReader.retiredKeys`, `SettingsEditor.Extra.retired`), and says so of the first two. Handed to it, they are unknown keys like any other.

**Beside the settings** the app keeps three keys of its own there. `SettingsReader` doesn't know them, so they are no part of the settings, and nothing goes wrong without them. `SettingsEditor` reads them:

| Key | What | Written by |
|---|---|---|
| `installerSettings` | the settings as an installer last handed them over | `settings write` |
| `installerLists` | the text of each exclude file at that time, by its path | `settings write` |
| `keysChangedHere` | the names of the secrets that were saved in the window since | `secrets set`, `repository set`. `secrets write` removes it |

`settings changes` compares them with what is saved now. The window says nothing about them.

## The secrets

Four items in the login keychain, each a generic password with the app's identifier as its service, one of these names as its account, and `ResticBar: <name>` as its label:

| Name | What | Needed |
|---|---|---|
| `repository` | what restic takes as `--repository-file`. The address can hold a login | always |
| `password` | the repository's password | always |
| `pushover-token`, `pushover-user` | the application's token and the user key | with `pushover` |

- An installer hands them to `secrets write` as one JSON object of names and texts. A name that isn't in it is removed from the keychain. So are the two items of versions before 0.7.0, `healthchecks-key` and `grafana-token` (`Secret.retired`).
- The settings window hands one or two of them to `secrets set` or `repository set`, and the others stay. A secret goes over the helper's stdin.
- **The window shows them, and the helper gives them to nobody else.** `secrets show` prints them as JSON, but only when the process that started it is ResticBar: `Caller` asks macOS whether that process has the app's identifier and the very certificate that signed the helper, and whether its signature holds. Any other program gets exit code 43, and so does every caller of a build without a certificate. The app keeps them in memory while the window is open, and logs none. What stays open: a program of the owner's own account that starts the helper and then turns itself into ResticBar (`exec`) while another one reads the pipe. Such a program could also replace restic, which gets the address and the password anyway.
- An item is deleted before it is saved anew. So these two read the old values first, and put them back when one can't be saved. If the keychain gives no answer to that read, nothing is saved. From the first save on the helper ignores the signals that would end it.
- `SecretStore` is what the core knows of the keychain. The real one is `Keychain`, and only `Helper/main.swift` names it.
- **macOS never asks the owner.** `Keychain` forbids it for the whole process when it is made. Each call has 20 seconds, on a thread of its own, and counts as refused after that: a helper that hangs would keep the lock on `state/run.lock`, launchd would start no second one, and nothing would say so.
- What can go wrong is one of four, `SecretRefusal`: `missing` (-25300), `locked` (any other number while `SecKeychainGetStatus` says that the keychain isn't unlocked), `noAnswer`, and `refused` with macOS's number.
- `secrets write` first looks whether the keychain is locked, and touches nothing then: a deleted item couldn't be saved anew.
- A secret is in no log, state file, error's words or notification, in no argument and no environment. `ResticCommand` never holds one: `RepositoryAccess` goes to `ChildProcess` beside it.

## The helper's commands

```
resticbar-helper run <set>            what launchd starts: one backup of one set
resticbar-helper restic <arguments…>  restic with the repository and the password from the settings
resticbar-helper snapshots            lists the backups as JSON, and refreshes state/repository.json
resticbar-helper jobs write           writes one job file for each set, from the settings
resticbar-helper jobs load            loads the job files into launchd
resticbar-helper jobs unload          unloads them
resticbar-helper jobs status          for each job: its file, whether it is loaded, and what macOS says
resticbar-helper settings check       checks the settings on its input, and that the keychain is open. Saves nothing
resticbar-helper settings write       checks the settings on its input, and saves them
resticbar-helper settings change      makes one change to the saved settings, as JSON on its input. For the settings window
resticbar-helper settings changes     what was changed since an installer saved the settings, as JSON
resticbar-helper secrets write        saves the passwords and keys on its input in the keychain
resticbar-helper secrets set          saves one or both of Pushover's keys on its input. For the settings window
resticbar-helper secrets status       which of the passwords and keys the keychain gives
resticbar-helper secrets show         the passwords and keys, as JSON. For the settings window: only the app gets an answer
resticbar-helper repository set       tries an address, a password or a host name, and saves them. For the settings window
resticbar-helper sizes                measures the entries on its input. For the settings window
resticbar-helper check-settings       says what is wrong with the saved settings, and which key the keychain doesn't give
resticbar-helper pause-script paused <time>
resticbar-helper pause-script resumed
                                      runs the pause script. For the menu bar item
resticbar-helper list <backup> <path>…    what is in these folders of a backup
resticbar-helper search <text> <backup>…  what has the text in its name, several backups at once
resticbar-helper fetch <backup> <file> <size> <target>
                                      one file's content into a new file
resticbar-helper restore check        says what the restore on its input would do
resticbar-helper restore write        does the restore on its input
resticbar-helper restore look         says what is in the folder of the unfinished restore on its input
resticbar-helper version
```

What the commands about settings and secrets print, one on a line. No line has a value:
- `settings check`: `settings: ok`, or each mistake, or that the keychain is locked;
- `settings write`: `changed: <key>` and `removed: <key>`, or `settings: unchanged`, or each mistake. With a mistake nothing is saved;
- `secrets write`: `saved: <name>`, `unchanged: <name>`, `removed: <name>`, `could not save <name>: <why>`. A secret that can't be read, or that differs, is deleted, saved anew and read back. A name the app doesn't know, an empty text, or a missing `repository` or `password` is a wrong call, and changes nothing;
- `check-settings`: `settings: ok`, or each mistake, or `the keychain doesn't give <name>: <why>`.

- `settings change`: `changed: <key>` and `removed: <key>`, or `settings: unchanged`, or `changed: <the list's name>`, then the lines of `jobs write` and `jobs load` where jobs have to follow. Or each mistake;
- `settings changes`: a JSON object with `settings` (each key that differs, with `installer` and `now`), `lists` (each list's name, with `added` and `removed`), `keys` (names of secrets) and `saved` (all settings as they are now). Or `no changes`, or `no installer has saved settings`. This is the one command that prints values of settings, the ping URLs among them, which whoever reads its output should keep to themselves. No secret of the keychain is among them;
- `secrets set`: as `secrets write`, for the names it was given;
- `secrets status`: `<name>: saved`, `<name>: missing` or `<name>: <why>` for each of the four. After one without an answer it stops;
- `secrets show`: a JSON object of those that the keychain gives, for ResticBar alone. Else one line that says so;
- `repository set`: `<n> backups under this name`, then `saved: <name>` for each secret and `saved`. Or one fixed sentence, also for a server that refuses the login (401 or 403, which restic names only in its text, with exit code 1);
- `sizes`: a line of JSON for each entry, as it is measured;
- `pause-script`: nothing, or why the script didn't work.

The commands that read their input end with the usage when that is a keyboard: `settings check`, `settings write`, `settings change`, `secrets write`, `secrets set`, `repository set`, `sizes`, `restore check` and `restore write`, `restore look`.

**One change at a time.** `settings write`, `settings change`, `secrets set`, `repository set` and the three `jobs` commands that change something hold the lock on `state/settings.lock`, and wait up to 70 seconds for it. So does `secrets write`. The `jobs` commands read the settings once they have it. `Changing` does the window's part:

| Step of `settings change` | |
|---|---|
| 1 | Take `settings.lock`. For a schedule, folders, a set that is added or removed: also `run.lock`, without waiting, and look that no helper has a set's lock: one that has ended its backup still asks the repository, with the settings it knows. Held: exit 75, and nothing is changed. A run that starts meanwhile waits, and reads the settings anew when it is its turn |
| 2 | Read the saved settings, put the change into them, and check them. A mistake: exit 41 |
| 3 | Make a process group of its own, and ignore SIGINT, SIGTERM, SIGHUP and SIGPIPE from here on: the app that started this can quit |
| 4 | Write the list, if one changes: into the state folder first, then renamed into its place, mode 0600. Then save the settings that differ, in one call |
| 5 | A set whose folders changed loses its entry in `repository.json` and its `lastOk`: the backups there are of the old folders |
| 6 | For a schedule, a set that is added or removed: `jobs write` and `jobs load`, also when the settings were the same already. So the same change sent again mends a job that wasn't loaded. A job file that can't be written: the old settings are saved again, exit 1. A job that launchd refuses: exit 45 |

`repository set` holds the same two locks. It has restic list the backups under the host's name (`restic snapshots --json --no-lock`) with the new address and password, and saves only if that works. No backup can start meanwhile, so the try has an end whatever restic does: SIGINT after 30 seconds, SIGKILL 5 seconds later, and 5 seconds after that it isn't waited for any more. No backups there: exit 46, unless the input says `anyway`. SIGINT and SIGTERM end restic's try, and nothing is saved then. **What restic prints is never passed on:** for an address that it can't read, that is the whole address with its login. Another address or host forgets what is known of every set's backups, as in step 5.

`sizes` measures six entries at a time, reads each folder with `getattrlistbulk` (`Folder`: one call for many files; asking for each file by itself took eight times as long, most of it for `access`), follows no link, stays on the home folder's disk, counts a hard link once and opens no file. It has macOS download nothing (`IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES`), and its reading has the priority `IOPOL_UTILITY`. `used` is the space taken on the disk, `claimed` the size that restic reads, `unreadable` how many files and folders this user can't read, files of protection class 6 among them, and `closedAtTimes` how many are of class 1 or 2, which macOS closes while the screen is locked. Apple's own files of these classes count for neither. A name has to be on the disk byte for byte: the disk also finds one in other letters or with its accents stored another way, and restic doesn't. An entry that can be at any depth isn't measured (`anywhere`); the others are `missing`, `elsewhere` or `measured`.

A line of `jobs status` is `<label>: file there, loaded, macOS: enabled`. macOS's word is one of `enabled`, `requires approval` (the owner switched the job off in System Settings), `not registered`, `not found`, `unknown`.

Started in a terminal, the helper has the terminal's permissions, not the app's. That is enough for `restic`, `snapshots` and `jobs`, and for the commands that read a backup, which read no protected folder. `restore` reads and writes the folder it restores to, so for one that macOS protects the terminal needs Full Disk Access itself. `run` is for launchd: in a terminal without Full Disk Access it reports the access as missing.

`restic <arguments…>` puts `--repository-file` and `--password-file` in front of the arguments, both naming a pipe, and adds nothing else, so a command that should see only this Mac's backups names the host itself. Ctrl-C is restic's to handle: the helper waits for it.

**What the helper exits with**

| Exit code | When |
|---|---|
| 0 | the command did its work. For `pause-script` also: there is no script in the settings. For `run`: the backup ended `ok`, was cancelled, or its set was being worked on already |
| restic's own | `run` when restic failed, `restic` and `snapshots` always, and the commands that read a backup or restore when restic failed. 1 if a signal ended restic or it couldn't be started, for a `fetch` whose content isn't of the size that was said or can't be written, and for a `restore write` in which a file failed though restic ended well |
| 1 | `pause-script`, when the script didn't work |
| 40 | `run` without Full Disk Access |
| 41 | the settings are wrong, or have no set of the name `run` was given |
| 42 | the keychain doesn't give a secret that the command needs, or `secrets write` couldn't save one |
| 43 | `restore` or `fetch` refused: it wouldn't be safe or right. A line says why. `secrets show` was started by another program than ResticBar |
| 44 | `run` had nothing to back up: a folder of the set is gone, or the backup has no file in it |
| 45 | `settings change` saved the settings, and launchd didn't load a job |
| 46 | `repository set` found a repository without backups under this name, and saved nothing |
| 64 | a wrong call. The usage is printed, or what is wrong with the input |
| 75 | a backup is running, so `settings change` or `repository set` changed nothing |
| 130 | `repository set` was stopped before it saved anything. `list`, `search`, `fetch` and `restore` when they were stopped, or when nobody reads what they print |

`repository set` also exits with restic's 10 and 12.

78 isn't used: launchd itself reports it for a job it couldn't start.

## The launchd jobs

The helper writes the job files itself, so the schedule has one source, the settings. An installer runs `secrets write`, `settings write` and `check-settings`, then `jobs write` and `jobs load`.

Each job file has:
- `Label`: `io.github.andyattebery.resticbar.backup.<set>`.
- `AssociatedBundleIdentifiers`: `io.github.andyattebery.resticbar`. This is what makes macOS count the job as the app's.
- `ProgramArguments`: the helper's own full path, `run`, the set's name.
- `StartCalendarInterval`: the set's `schedule`. The key is left out when the schedule is empty: launchd then never starts the job by itself. `launchctl kickstart` runs a service "regardless of its configured launch conditions", by its manual, and "Back Up Now" did start such jobs. A pause's end starts the sets the same way.
- `ExitTimeOut`: 60, so restic has time to stop cleanly before launchd kills the job.
- `StandardOutPath` and `StandardErrorPath`: the full path of `launchd-<set>.log` in the log folder. launchd takes no `~`.
- No `ProcessType`. Without the key restic works at full speed; `Background` makes it about five times slower ("What has been shown to work").

How the commands treat them:
- `jobs write` makes the log folder and the state folder if they aren't there: launchd writes each job's own log file into the log folder before the helper runs. It replaces a job file only when its content would change. A job file with the app's label whose set is gone from the settings is unloaded and deleted.
- `jobs load` loads what isn't loaded (`launchctl bootstrap gui/<uid> <file>`). A loaded job whose file changed is unloaded and loaded again, which stops a run in progress. An unchanged one is left alone. It waits up to 65 seconds for a job to end before it loads it anew, since restic has 60 to stop. To tell a changed file from an unchanged one, `jobs load` keeps `state/jobs.json`: for each label, the SHA-256 of the job file it loaded. A loaded job without an entry there counts as changed.
- `jobs unload` unloads every job of the settings that is loaded (`launchctl bootout gui/<uid>/<label>`).
- No job has `RunAtLoad`: loading never starts a backup.
- **Whether launchd has the settings' schedule** is in `JobState.hasSchedule`: the job file has it, and `jobs.json` doesn't have another file's hash for it. A job that launchd wouldn't take while the old one was still loaded gets a hash that no file has. `ScheduleWatch` calls it missing once it has been for 25 seconds of the Mac's waking time, and nothing counts while `settings.lock` is held.
- launchd is asked through `/bin/launchctl`, and only its exit code is used.

## A run, step by step

`resticbar-helper run <set>`, in `BackupRun`. A name that isn't small letters, digits and hyphens is a wrong call: nothing is written.

1. **The set's lock.** Take a lock on `state/run-<set>.lock` (`flock`), trying for up to 2 seconds, and hold it to the end. If another process keeps it that long, the set is being worked on already: exit 0. The 2 seconds are for the menu bar item, which takes this lock for an instant to see whether a helper is alive: a start in that instant must not be skipped. The kernel drops a lock when its process ends, however it ends, so none can be left behind.
2. **Settings.** Read and check them. If that fails, the outcome is `bad-settings`, with what is wrong as its message: go to steps 11 and 12, and step 13 is left out. If the settings are right and have no set of this name, the log says so, the set's lock file is deleted, and the helper exits 41: there is no set to write a result for.
   **2b. The phone.** Send the Pushover messages that are still to be sent (`PhoneMessages.sendPending`, under "Alerts"). This comes before the pause, so a paused start sends them too. While the keychain doesn't give Pushover's keys, they wait.
3. **Pause.** By `pause.json` (under "Pause"):
   - a pause is on: note `paused until <time>: no backup` in the log, let go of the set's lock, and exit 0. No state file of the set is touched;
   - a pause is over and nobody has noticed yet: delete the file, ask launchd to start every other set (`launchctl kickstart`), and go on. The pause script is this run's to run then, in step 5.
4. **A run that died.** If `state/run-<set>.json` is there, its writer is gone, since this process holds the set's lock. Write it as the set's last result with the outcome `interrupted`, its start kept and its end the time it was found, note it in the log, and delete the file.
5. **One at a time.** Write `state/run-<set>.json` with `waiting`. If this run noticed a pause's end, run the pause script now (under "The pause script"): the menu says meanwhile that this set waits. Take the lock on `state/run.lock`, trying five times a second for as long as another set holds it. Then write `running`: what comes before restic's backup is part of the run, and a set that is alone must not show as waiting.
   **5b. The settings again.** Read them once more: a run can wait for hours, and they can have been changed meanwhile. From here on what would misdirect the run can't change, since the repository, the folders and the sets are changed under `run.lock`; the run keeps its copy of the rest. Wrong ones, or none for this set any more, end the run as in step 2.
   **5c. The secrets.** Read the repository's address and its password from the keychain. If one isn't given, the outcome is `keychain-refused`, with why as its message: go to step 11. restic isn't started, and step 13 is left out.
6. **Full Disk Access.** Try to list `~/Library/Safari`, which macOS protects. If that is refused, the outcome is `no-full-disk-access`: go to step 11, and restic isn't started for the backup. If the folder doesn't exist, go on.
   **6b. The folders.** If one of the set's folders isn't there, the outcome is `no-files`, with its name as the message: go to step 11, and restic isn't started for the backup. This comes after step 6, since a protected folder can look as if it weren't there.
7. **Awake.** If the Mac is on mains power, hold a power assertion named `ResticBar backup` that prevents idle sleep until the run ends. It doesn't prevent sleep when the lid closes.
8. **Stale locks.** `restic unlock`. It removes only locks that restic itself counts as stale: older than 30 minutes, or made on this Mac by a process that is gone. What it prints goes to the log. If it fails, go on: the backup will say why.
9. **The backup.** Start restic (below), read its output line by line, and write `state/run-<set>.json` with `running` and restic's last status, at most twice a second. For each item restic couldn't read, the helper asks macOS for its data protection class, and `ProtectedFiles` says whether it is one of Apple's own that macOS keeps closed.
10. **The outcome.** Turn restic's exit code into an outcome (below). Exit code 3 is `ok` when every item that couldn't be read is one of those. A backup that would be `ok` and has no file in it, by restic's summary, is `no-files`.
11. **The result.** Write `state/last-<set>.json`, delete `state/run-<set>.json`, and let go of the lock on `state/run.lock`.
12. **Alerts.** `AlertPolicy` decides whether this result is news, and if so adds a message for the owner (below). Then the Pushover messages that are still to be sent are sent, as in step 2b.
13. **The newest backups.** Ask the repository for its newest backup of each set (`restic snapshots --json --latest 1`), and write `state/repository.json`. If that fails, the file keeps what it had, and notes when the asking failed. This runs after every outcome but `bad-settings`, `keychain-refused`, `cancelled` and `interrupted`, so also without Full Disk Access: asking the repository reads no protected folder.
14. **The ping.** After the outcome `ok`, and only then: if the set has a `pingURL`, call it (`Ping`, under "The two web clients") and write `state/ping-<set>.json`. The URL is read from the settings once more, since it can have been changed during the run, and nothing is written when another one is saved by the time of the answer. A pause can have begun during the run: while one is on nothing is called, since a ping could start a monitor again that the pause script has just paused, and the log says `ping: skipped, backups are paused`. A pause that begins while the request is on its way is too late for that. Without a `pingURL`, a `ping-<set>.json` that is still there is deleted.

**How the helper takes a signal.** `run`, `repository set` and the commands that the window starts (`list`, `search`, `fetch`, `restore`) ignore SIGINT and SIGTERM and handle them through dispatch sources, on a queue of their own, since the command blocks the main thread. `Signals.handle` makes those sources and keeps them for as long as the process runs. That is its whole purpose: a source that is held in a local is let go after its last use by an optimised build, though not by a debug build, and the signal then does nothing at all, so a stop from the window would be ignored in the installed app while every test passes.

**A signal.** On SIGINT, which is the menu's "Cancel Backup", or SIGTERM, which launchd sends when the Mac restarts or the job is unloaded, from step 5 on: if restic runs, send it SIGINT and wait for it. A run that waits for its turn gives up. The outcome is `cancelled` after SIGINT and `interrupted` after SIGTERM, by whichever came first, also when the keychain was still being asked. Step 11 follows, step 12 finds nothing to report, and step 13 is left out. A backup that had already ended well stays `ok`. One exception: when the helper's input is a terminal, SIGINT isn't passed on, because Ctrl-C has reached restic already.

## restic

Only the helper starts restic, and only `ResticCommand` builds its arguments.

```
restic backup --json --repository-file /dev/fd/3 --password-file /dev/fd/4 --host <host>
       [--retry-lock <minutes>m] [--exclude-file <file>]… --iexclude <the state folder> [--exclude-cloud-files] <path>…
restic unlock --repository-file /dev/fd/3 --password-file /dev/fd/4
restic snapshots --json [--latest 1 | --no-lock] --repository-file /dev/fd/3 --password-file /dev/fd/4 --host <host>
restic --repository-file /dev/fd/3 --password-file /dev/fd/4 <the owner's own arguments…>

restic ls --json --no-lock … [--recursive] <backup> <path>…
restic find --json --no-lock … --ignore-case --snapshot <backup> *<text>*…
restic dump --json --no-lock … <backup> <file>
restic restore --json --verbose=2 --no-lock … --dry-run --overwrite if-changed|always --target <place> --include <item>… <backup>:<folder>
restic restore --json --verbose=2 … --overwrite never --verify [--retry-lock <minutes>m] --target <folder> --include <item>… <backup>:<folder>
restic restore --json --verbose=2 … --overwrite always --verify --target <folder> --include <item>… <backup>:<folder>
```
In the last six `…` stands for the two files of the repository. The very last is for finishing a restore that didn't finish, and for nothing else.

**How restic gets the two secrets.** `ChildProcess` makes a pipe for each, fills it and closes it for writing before it starts restic, which finds them as descriptors 3 and 4 and reads each once. It starts every program with `posix_spawn`: Foundation's `Process` hands over no more than three descriptors.
- `POSIX_SPAWN_CLOEXEC_DEFAULT`: the child has only the descriptors that are named. All pipes have numbers from 10 on, so none of them is one of those that the child gets.
- `POSIX_SPAWN_SETSIGDEF` and an empty `POSIX_SPAWN_SETSIGMASK`: the helper ignores SIGINT, and a dispatch queue's threads block signals. A child would inherit both, and couldn't be cancelled.
- No process group of its own: Ctrl-C in a terminal reaches restic.
- **Whatever the helper starts has the app's Full Disk Access,** and restic needs it. A program that doesn't is started with `inheritsAccess: false`: macOS then holds it responsible for itself ("What has been shown to work"). Where macOS doesn't have the call for that, the program isn't started, and that is said.
- The end is waited for with `waitid` and `WNOWAIT`, and collected under the lock that `interrupt()` takes. So no signal goes to a number that macOS has given to another program meanwhile.

The backup and the commands under "Reading a backup" and "A restore" run with `RESTIC_PROGRESS_FPS=1` in their environment, which gives one status line a second.

**The state folder is left out of every backup,** whatever the settings' lists say: the helper rewrites `run-<set>.json` there twice a second during the run, and a file that vanishes while restic reads its folder makes the run end with exit code 3. It is given with `--iexclude`, not `--exclude`: restic puts the patterns of `--exclude` and of the exclude files into one list, where a later line that starts with `!` takes an earlier exclude back, and keeps those of `--iexclude` apart. `--iexclude` ignores the letters' case, as the Mac's own file system does. The pattern is the folder's full path with `\`, `*`, `?` and `[` each escaped by a `\`, code point by code point (`ResticCommand.literalPattern`), so it names that folder with what is in it and nothing else. restic tests a pattern against the path as it walks it and resolves no link, so the pattern matches when a set's path reaches the folder by the same route as the app's own home folder, which is the case for `~`. Nothing says so when it matches nothing.

**Its output,** read by `ResticOutput`.
- On stdout, one JSON object in each line: `status` lines while it runs (`percent_done`, `seconds_remaining`, `bytes_done`, `total_bytes`, `files_done`, `total_files`, `error_count`) and one `summary` at the end (`snapshot_id`, `files_new`, `files_changed`, `data_added`, `total_files_processed`, `total_bytes_processed`, `total_duration`). restic leaves a field out when it holds 0, so a missing number counts as 0. When more is done than the total, `seconds_remaining` is passed over, and the menu shows 99% at most while a backup runs.
- On stderr: an `error` line for each item it couldn't read (`item`, and the reason under `error.message`). One with `during` `scan` is from restic's estimate of the size, which goes through the folders on its own, and is passed over: what is missing in the backup has `archival`. And as its last line after anything but a good run one `exit_error` line (`code`, `message`). That includes exit code 3, where the summary with a snapshot id comes all the same.
- A line that isn't JSON goes to the log. With `--json`, restic prints no line while it waits for a lock. While it can't reach the destination it prints one such line for each try.
- JSON of another kind, and fields this app doesn't use, are passed over.

**Its exit code,** turned into an outcome by `Outcome`:

| Exit code | Outcome | A failure | What the menu says |
|---|---|---|---|
| 0 | `ok` | no | |
| 3 | `unreadable` | yes | how many files couldn't be read. The window behind the line has their names. restic stored a backup of the rest |
| 3, and every item that couldn't be read is one of Apple's own that macOS keeps closed | `ok` | no | nothing. The settings window has how many, and a sheet with their names |
| 10 | `no-repository` | yes | no repository at the address |
| 11 | `locked` | yes | the repository stayed locked for the whole wait |
| 12 | `wrong-password` | yes | the repository's password is wrong |
| 130 | `cancelled` | no | |
| 1, 2, any other | `failed` | yes | restic's own message, from `exit_error` |

- The outcome comes from the exit code alone, with that one exception for exit code 3. The message is the `exit_error` line's, and if restic printed none, its last line that isn't JSON. A run with exit code 3 that ends `ok` has no message.
- A destination that isn't reached ends with exit code 1, after about 15 minutes of restic's own tries. Its message says what happened.
- restic ended by a signal that the helper didn't send is `failed`, with the message "restic was ended by signal <number>".

Outcomes that don't come from restic's exit code: `no-full-disk-access`, `keychain-refused`, `no-files` and `bad-settings` are failures. `interrupted` isn't.

**A list of what is left out** is restic's to read, one pattern on each line. The window has to know what a line does, so `LeftOut` and `Pattern` do what restic 0.20 does (`internal/filter`): a line is trimmed; an empty one and one that starts with `#` say nothing; `$$` is a dollar sign; a pattern without a `/` at its start matches at any depth; each part of a path is matched as Go's `filepath.Match` does, and `**` stands for any number of folders, none too. `RealResticTests` holds that against the real restic, entry by entry. Refused are:
- a line that restic can't read. It would end every run with an error;
- a `$` that isn't doubled, which restic replaces from the environment, a `!`, which puts back what another line leaves out, a `#` at the start, a line break, and space at either end;
- **a line that leaves nothing in a set that uses the list,** by nine made-up names with different first letters. restic takes the set's own folder in any case, ends well, and stores an empty backup. The same is looked at when a set's folders change.

**Apple's own files that macOS keeps closed.** macOS closes some files to every program but the one that made them (data protection class 6), and others to everybody at times (class 1 and 2). restic can't read them, whatever its access, and ends with exit code 3. For class 1 and 2, Apple's guide says that on a Mac they close once the last user has logged out, and describes a locked screen only for the iPhone and iPad. On macOS 27.2 a file made in class 1 and one made in class 2 could no longer be opened once the screen was locked, and restic 0.20.0 ended with exit code 3 on a backup that had to read them, with the same words as for class 6. So "while the screen is locked" is what was seen, not what is documented. Class 6 isn't in Apple's guide: Siri's compiled speech models are of it, and Siri makes them again at every login ([an account of them](https://lapcatsoftware.com/articles/2025/2/4.html)). `ProtectedFiles` says that an item restic couldn't read is one of these when all four hold:

| | |
|---|---|
| restic's message for the item | exactly `open <item>: operation not permitted` |
| Its path | starts with the home folder's `Library/` |
| It is Apple's own | a part of its path below `Library/`, a folder's name or the file's own, starts with `com.apple.` or `group.com.apple.`; or the path is inside one of the settings' `applesOwnFolders` |
| Its class | `FileProtection` gives 1, 2 or 6 for it |

- Such an item is counted and kept apart from the others, in the result's `applesOwn`. It doesn't make a run a failure.
- Every other item counts as before: a file of such a class with no such name on its path and in no listed folder, one outside `Library/`, one with the ordinary class 3, a file without permission (`permission denied`), a folder that can't be listed (`openfile for readdirnames failed: open <folder>: operation not permitted`, which is also what lost Full Disk Access looks like), a file that was deleted during the run (`incomplete metadata for …`, `open …` or `can not obtain extended attribute …`, each ending in `no such file or directory`).
- **Whose a file is, is told by the name alone.** macOS doesn't say who made a file. A folder called `com.apple.…` can be inside another app's folder, where macOS itself keeps some, and a file of such a class below it counts as Apple's own.
- `FileProtection` reads the class with `getattrlist` and `ATTR_CMN_DATA_PROTECT_FLAGS`, without opening the file and without following a link, and only for a regular file. The helper asks when restic reports the item.
- A run's check for Full Disk Access comes before restic is started (step 6), so a file that is refused in a run that got this far isn't lost access.

## Reading a backup

`BackupReading`, over a `ResticSession`: restic with the two secrets, one `Cancellation` for all it starts, and the `LineWriter`. `BackupCall` checks the arguments. A backup is given by its identifier, 8 to 64 hexadecimal digits: `latest` can be a backup of another folder.

Everything is printed as one JSON object in each line, a `HelperLine`, which the menu bar item reads with the same type. restic's own words, wrong settings and a refusing keychain go to stderr. `kind` is `file`, `folder`, `link` or `other`, `size` is there for a file alone, and `modified` is the time as restic wrote it.

| Command | Its lines |
|---|---|
| `list` | `item` for each asked path and each thing directly in one, once; `absent` for an asked path that the backup doesn't have, about which restic says nothing |
| `search` | `hit` as they are found, each with its `backup`; for each backup, after its own, `searched` with `hits`, `more` when it ended early at 5,000, and `incomplete` when restic couldn't load a folder; `gone` in its place for a backup that the repository no longer has. The lines of several backups come mixed |
| `fetch` | `progress` at most twice a second, then `fetched` |

- **None of them takes a lock** (`--no-lock`), so they work while a cleanup has the repository locked.
- **A text to search for is taken as it is.** `\`, `*`, `?` and `[` are escaped, and both forms of an accent are asked for, since restic compares bytes. restic's `find` compares a pattern with every folder on a path, so whatever is in a folder of that name comes too: the helper keeps what has the text in its own name.
- **A search reads several backups at once,** each with a restic of its own (`BackupReading.search`). The first backup, which is the newest as the window gives them, is searched alone. What its restic took at most (`ChildProcess.peakMemory`, from `wait4`) says how many of the others run at once (`SearchWidth`): as many as fit into an eighth of the Mac's memory, at most half of its cores, and at least one. That number can't be fixed: it differs by a factor of five between two repositories, or two sets of one. One that is gone says nothing, so the next runs alone too. After a failure no further one starts, those that run go to their end, and the helper exits with the first failure's code. A stop reaches each of them: `Cancellation` keeps every restic that runs.
- **`find` prints one array in one line,** each match when it is found. `MatchSplitter` takes it apart from the bytes, so hits show during the search and a big answer isn't held in memory. For a folder it can't load, restic prints text in between and ends with exit code 0.
- **When restic fails at a search,** the backup can be gone, as after a cleanup. The helper asks which backups are there, of any host and without a lock, names this one as `gone` if it isn't, and goes on with the next. By then it can have printed some of its results: whoever reads the lines drops them at `gone`, as `BackupSearch` does. In every line a backup has the identifier that the caller gave, also when that is only the beginning of the whole one.
- **`fetch`** makes its target itself, new and for the owner alone, and never through a link. restic's `dump` writes an archive for a folder, so the caller says the file's size, and anything of another size is a failure. The file is removed when it isn't whole.
- **When nobody reads any more,** as when the menu bar item was quit, the next line can't be written. The process ignores SIGPIPE, `LineWriter` notices, and restic gets SIGINT. Without that a restore's restic would die of SIGPIPE and leave its lock. A line that nobody reads makes the exit code 130, the last one too.

## A restore

`RestoreRequest` is one JSON object on the helper's input. A key that isn't known is a wrong call: a misspelt `finish` would ask for another restore.
```json
{"backup": "0123abcd", "items": ["~/Projects/notes"], "place": "~/Restored/2026-01-05 15-00 Home"}
```
- Paths are whole ones. `~` only stands for the home folder in this example: the helper doesn't know it.
- `items` are paths in the backup. The deepest folder that holds all of them is the one that `place` stands for.
- `place` is a new folder. It must not exist, but for a `finish`.
- `finish` is left out, or true: the restore into that folder didn't finish, and is done again over it ("Finishing such a restore", below). The folder has to be there then.

**`RestorePlan` works out what would happen,** for `restore check` and again for `restore write`. It writes nothing.
1. `LibraryRule`: refused when `place` is `~/Library`, inside it, or holds it. By device and inode, so that neither a link nor another spelling gets around it.
2. `ls --recursive` says what is selected.
3. In a new folder all of it is missing. For a finish `lstat` says what is at each place, from `place` down, so that a link on the way counts too. Something of another kind is left alone with everything below it. A socket is too, in either: restic can't make one.
4. restic's dry run with `--overwrite if-changed` has to name everything that is selected, and nothing else but the folders on the way. A line or an action that the app doesn't know is a refusal too.

`restore check` prints `leftAlone` for each such thing, with `why` as `cantBeRestored`, or for a finish `otherKind` or `unreadable`, and `counts` with `files`, in which links and what is left alone count too, their `bytes`, and `leftAlone`.

**The place is always a new folder,** because of what restic does in one that exists. `--overwrite never` looks once whether a file is there and opens it later without looking again. A missing file that is a hard link of one that is there is linked to the Mac's file, whatever that holds by now. A file or a link where the backup has a folder is deleted. And an existing folder loses every attribute the backup doesn't have.

**One at a time:** `state/restore.lock` lets one `restore write` run. A `restore write` tries for it for up to 2 seconds: the menu bar item takes it for an instant to see whether a restore runs, and a start in that instant must not be refused.

**Into a new folder** restic writes by itself. The helper makes the folder with `mkdir`, which fails when something of that name is there by now: restic itself would write into a folder that has appeared since the check. It also makes the one folder above it, and no more. After the `mkdir` restic can wait for hours for a lock, with the empty folder standing there. So when restic has ended, the folder has to be the one that was made, by device and inode: if it isn't, every file is `failed`, or `unfinished` after a stop, nothing is removed by the folder's name, and the record stays. When restic never began, as with a repository that stayed locked, there is only its exit code then too. If the folder is the one that was made and something was put into it meanwhile, it can't be removed: each file is then named as `failed`, with restic's exit code, and the window's alert says that the restore didn't start and why. What that doesn't close: something put into the waiting folder is treated as restic treats it, and a file or a link that stands where the backup has a folder is deleted.

**What came out is looked at,** after the first run and after a finish. restic restores with `--verify`. After any error it ends without that check, so the helper has a dry run with `--overwrite always` compare the files, and trusts only what that calls unchanged. A file that restic named in an error, that is absent, or has another size, is `failed`. So are two files whose names the disk can't tell apart: there is one file, and nobody knows which. restic's own count isn't used: it counts a file that couldn't be written.

**The record of a restore into a new folder,** `state/restore.json` (`RestoreRecord`). A file there can be half written: restic writes into the folder itself, and a restore that is stopped, or whose helper is killed, leaves what it had begun. No later look can tell such a file from a whole one, so the record says that the folder isn't to be trusted yet.
- It is written right after the `mkdir`, with the folder's device and inode, and is on the disk itself (`F_FULLFSYNC`) before restic is started. If it can't be written, the folder is removed again and the restore is refused.
- It is removed in two cases only: restic never wrote, and the empty folder could be removed again (`rmdir`); or restic ended by itself with exit code 0 after its summary, and no file is `failed` or `unfinished`. After a stop, a signal, a helper that was killed, an end without a summary, or exit code 1 with files that couldn't be written, it stays.
- While it is there, a `restore write` into a new folder is refused: an earlier restore didn't finish. A record whose folder is gone counts as none, and is removed.
- A record that can't be read, damaged or of another version, is no record of any restore, and is never passed over: `RestoreRecord.unreadable(store:)` gives its path while no restore runs, the window has a notice for it and the menu a line. The notice's "Dismiss" (`RestoreRecord.putAside`) renames it to `restore-unreadable-<time>.json` in the state folder, under `state/restore.lock`, never over another file. It doesn't hold a new restore up: the helper puts it aside the same way before it makes anything, and if that can't be done, the restore is refused, so the file is never written over. A file that couldn't be opened isn't called damaged, since it may be whole: nothing is said of it, and a restore into a new folder is refused while it is so. What is at the record's path is told from one look and one reading (`RestoreRecord.find`), so two readings can't disagree.
- **The record is believed as it is written.** Nothing ties it to a restore that this helper made, so a program that runs as the owner can write one that names any folder with that folder's device and inode, and "Resume Restore" then restores over that folder. That is the kind of program that can already call the helper itself; the restore's page names the folder, as `To`, before the click.
- `RestoreRecord.unfinished(store:)` is how the menu bar item asks: the record, when it is there and no restore runs. `state/restore.lock` is asked only when the file is there. `RestoreRecord.leave(store:)` is what "Dismiss" does for such a restore: it takes `state/restore.lock` itself, removes the record and nothing else, and lets go. While a restore holds the lock it does nothing.

**Finishing such a restore:** the same request with `"finish": true`. In this order:
1. It is refused unless the record is there with the same `backup`, `items` and `place`, and `place` is a real folder, not a link, with the record's device and inode.
2. `RestorePlan` looks at what is in the folder. Anything of another kind there, such as a file where the backup has a folder, refuses the finish: restic would delete it. So does something that can't be looked at.
3. restic restores the whole selection again into the folder, with the same `--include` as the first time and `--overwrite always --verify`: every file is read, one that isn't the backup's is written again, and each gets its date and permissions. A file that was changed in the folder since is the backup's again. Before that, each folder there that holds something of the selection and that the owner may not write to is opened for the owner (`open(_:in:)`): a run that came to its end has given the folders the backup's permissions, and in such a folder restic can't make what is missing, nor a link, which it makes anew each time. At its end it gives the permissions again. It doesn't wait for a lock (no `--retry-lock`): a locked repository is exit code 11, nothing is called failed, and the record stays.
4. A file is good when restic names it `restored`, `updated` or `unchanged`, no error names it, and restic ended by itself with its summary.
5. Right after restic has ended, the folder has to be the record's still, by device and inode. If it isn't, every file is `failed`, and the record stays.

The record goes by the same rule as after the first run. What this doesn't close, both for as long as restic takes to start and, where the selection needs more than one start of restic, until the last one:
- the folder can be exchanged for another after the last look at it. Step 5 says so afterwards, and restic has written into the other folder by then;
- something of another kind can be put into the folder after step 2 has looked: a file where the backup has a folder. restic deletes it, and nothing says so.
Both need something that writes in that folder at that moment.

**`restore look`** takes the request of a finish and says what the folder of that restore holds now. It makes the plan without restic's comparison (`RestorePlan.make(comparing: false)`): restic gives the backup's listing, and `lstat` says what is at each place, so no file's content is read. A finish's own plan compares, which reads every file whose size or date isn't the backup's, and after a stop that is every file. The look prints a `result` for each file and link that the restore was to bring, `unfinished`, with `source`, a file's `size`, and `why` as `notThere` (also for a file below something that stands in its way), `partlyThere` (a file of another size than the backup's), `wholeSize` or, for a link, `there`; then one `end`. It never says that a file is whole. It writes nothing, not a line in the log, takes no lock and asks nothing of the record; a request that isn't a finish is refused before restic is asked. The model ends a look that nobody waits for: at a finish, at "Dismiss", when the page or the window is left, and at a quit.

**What `restore write` prints:** `phase` (`preparing`, `waiting`, `restoring`, `checking`), said again every 5 seconds, which is how an app that is gone is noticed while restic waits and prints nothing; `progress`; at the end a `result` for each file (`failed`, `unfinished`, `leftAlone`, `restored`, in this order) and one `end` with their counts. A `result` has the file's `path` where it is restored to, its `source`, which is its path in the backup, and a file's `size` there. When restic never began, as with a repository that stayed locked, there is only its exit code, unless the new folder couldn't be removed again ("Into a new folder"). `why` of something left alone is `cantBeRestored`. **After a stop,** of the first run or of a finish, `why` of each `unfinished` file says what is known of it without reading it: `written` when restic had named the file before it was stopped and the file is there in the backup's size, `notWritten` for every other, and `unchecked` when restic had printed its summary in its last start, so that dates and permissions are set and only its check was cut short. Two of the backup's names that the disk takes for one file count as not written. In a finish, a file that this run didn't name is `notReached`: the run before may have written it. A restic that ended by itself without its summary gives the same words, and its files are `failed`. A file for which restic itself reported an error is `failed` with restic's words, also after a stop. restic names a file in its `--json --verbose=2` output once that file's content is written, long before its own end; a test stops the real restic in the middle and compares the files it had named with the backup's, byte for byte. A restore that went to its end or was refused is one line in the helper's log.

## The state files

All in `~/Library/Application Support/ResticBar/state/`, all JSON, with times as ISO 8601 in UTC. A file is never changed in place: the new content is written beside it and renamed over it, so a reader never sees half a file.

| File | What it holds | Written by | Built |
|---|---|---|---|
| `run-<set>.json` | what the helper is doing for that set right now | the helper | yes |
| `last-<set>.json` | the set's last finished run | the helper | yes |
| `repository.json` | the newest backup of each set as the repository lists it, and when that was asked | the helper | yes |
| `jobs.json` | for each launchd job the helper loaded, the SHA-256 of its job file | the helper | yes |
| `alerts.json` | for each set with a failure on: since when, the worst that was reported, and the failed run's record. And `unsent`, the Pushover messages that still have to be sent, with `refused`, when Pushover last refused one, and `notSentSince`, since when none has got through | the helper | yes |
| `notifications.json` | the last 50 messages for the owner, each with a number, a time, its set, its kind, a title and a text | the helper | yes |
| `posted.json` | the number of the last message the menu bar item showed as a notification | the menu bar item | yes |
| `restore.json` | a restore into a new folder that runs, or that didn't finish: the backup, what was selected, the folder, and what that folder is on the disk | the helper | yes |
| `pause.json` | a pause: its start and its end. It is there while a pause is on, and until somebody has noticed that it is over | both programs | yes |
| `pause-script.json` | the last call of the pause script, while it runs and if it failed: which one, when, and why | the helper | yes |
| `ping-<set>.json` | the set's last ping: when, and why it failed if it did | the helper | yes |

`run-<set>.json`: `phase` is `waiting` or `running`, `since` is when that phase began, and `progress` is absent until restic's first status line.
```json
{"set": "home", "started": "2026-01-05T15:00:02Z", "phase": "running", "since": "2026-01-05T15:00:04Z",
 "progress": {"percentDone": 0.42, "secondsRemaining": 180, "bytesDone": 420, "totalBytes": 1000,
              "filesDone": 4, "totalFiles": 10, "errorCount": 0}}
```

`last-<set>.json`: `resticExitCode` is absent when restic didn't run or a signal ended it, and `stored` when restic stored nothing. `unreadable.items` holds the first 500 items, `unreadable.count` how many there were in all. An item's `protectionClass` is there when macOS gave one. `applesOwn` holds the items of Apple's own that macOS kept closed, in the same form, and they aren't in `unreadable`; a file without the key reads as none. `lastOk` is when the set last had a run that ended `ok`: it is carried over from the file before. `keychain` is there after the outcome `keychain-refused` alone, as `{"secret": "password", "why": "refused", "status": -25293}`: which of the two it was, `why` as `missing`, `locked`, `no-answer` or `refused`, and with the last one macOS's number. It never holds the secret itself.
```json
{"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "unreadable",
 "resticExitCode": 3, "message": "Warning: at least one source file could not be read",
 "unreadable": {"count": 2, "items": [{"item": "/private/tmp/x", "message": "open /private/tmp/x: permission denied", "protectionClass": 3}]},
 "applesOwn": {"count": 0, "items": []},
 "stored": {"snapshotId": "0123abcd", "filesNew": 1, "filesChanged": 2, "dataAdded": 300,
            "totalFilesProcessed": 40, "totalBytesProcessed": 4000, "totalDuration": 12.5},
 "lastOk": "2026-01-05T14:00:31Z"}
```

`repository.json`: `asked` is when the repository last answered. After an asking that failed, the file keeps its `asked` and `sets` and gains `askFailed` with that time, which the next good asking removes. A backup's set is the one whose paths equal the backup's paths. Two askings can overlap, a run's and the window's with the list: the answer to the one that began before the file's own answer came is dropped.
```json
{"asked": "2026-01-05T15:04:12Z", "sets": {"home": {"time": "2026-01-05T15:00:03Z", "snapshotId": "0123abcd"}}}
```

`alerts.json`: `since` is when the failure came on, `result` is the content of the set's `last-<set>.json` at its newest failed run, and `reported` is the worst that the owner was told: `unreadable` (a backup was stored, without some files) or `nothing-stored`.
```json
{"sets": {"home": {"since": "2026-01-05T15:04:10Z", "reported": "nothing-stored",
  "result": {"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "locked",
             "resticExitCode": 11, "message": "unable to create lock in backend", "unreadable": {"count": 0, "items": []}}}}}
```

`notifications.json`: a message's `number` is one above the highest in the file, and 1 in a new file. `kind` is `failure` or `good-again`.
```json
{"messages": [{"number": 7, "time": "2026-01-05T15:04:10Z", "set": "home", "kind": "failure",
               "title": "Backup failed: Home", "text": "Timed out waiting for the locked repository. Nothing was backed up."}]}
```

`alerts.json` also has `unsent`: the messages for the phone that are still to be sent, each as it is in `notifications.json` but for a failure's text, which for the phone has none of restic's own words. A file without the key reads as none. `refused`, when it is there, is when Pushover last refused a message. `notSentSince`, when it is there, is the first try that didn't send since one last did, or since nothing waited: the messages themselves change meanwhile, since a newer one of a set takes the older one's place.
```json
{"sets": {}, "unsent": [{"number": 8, "time": "2026-01-05T16:00:40Z", "set": "home", "kind": "good-again",
  "title": "Backing up again: Home", "text": "The last backup ended well. It had failed since Jan 5, 2026 at 3:04 PM."}]}
```

`pause.json`:
```json
{"started": "2026-01-05T15:00:00Z", "ends": "2026-01-08T15:00:00Z"}
```
A file of a version before 0.7.0 can have more. `ended` in it means that the pause is over, also when `ends` is ahead, and that its sets were started: it is no pause, and `Pause.finishIfOver` deletes it. Everything else in it is passed over.

`pause-script.json`: `event` is `paused` or `resumed`. It is written before the script is started, without `failed`, and deleted when the call worked. Without `failed` and with nobody holding `pause-script.lock` the call was cut off, as by a restart of the Mac: the menu takes that for a failure.
```json
{"event": "paused", "time": "2026-01-05T15:00:01Z", "failed": "curl: (6) Could not resolve host: grafana.example.com"}
```

`ping-<set>.json`: `failed` is absent when the ping was sent. The URL is never in it. When a set gets another `pingURL` the file is deleted: what it says is about the old one.
```json
{"time": "2026-01-05T15:04:13Z", "failed": "server returned 404"}
```

`posted.json`: `{"number": 7}`. A number above the highest in `notifications.json` counts for nothing: that file was lost and its numbers began again.

`restore.json`: paths are whole ones, as in the request, and `~` only stands for the home folder in this example. `items` are the request's, `place` is the new folder, `files` and `bytes` are what was to be restored, and `device` and `inode` are the folder as the helper made it. It is there while a restore into a new folder runs, and after one that didn't finish ("A restore"). This one file is also on the disk itself before the helper goes on.
```json
{"backup": "0123abcd", "items": ["~/Projects/notes"], "place": "~/Restored/2026-01-05 15-00 Home",
 "started": "2026-01-05T15:04:10Z", "files": 214, "bytes": 38000000, "device": 16777234, "inode": 1234567}
```

Seven more files are empty and exist to be locked with `flock`:
- `run-<set>.lock`: held by the helper for as long as it works on the set. The menu bar item asks whether it is held (`FileLock.isHeld`: it makes no file, and lets go at once if it gets the lock). Held with a `run-<set>.json`: the run is live. Not held: a `run-<set>.json` is left over from a killed run; it isn't shown, and the helper's next run records it as interrupted. Held without a `run-<set>.json`: the helper is at its very start, or has written its result and is still asking the repository.
- `run.lock`: held by the one helper that may run restic now, and by one that changes what a run goes by.
- `settings.lock`: held by the one helper that saves settings or changes launchd's jobs.
- `pause-script.lock`: held by the one helper that is running the pause script. The menu bar item asks whether it is held when `pause-script.json` has no end. Another helper waits, for up to 70 seconds of the Mac's waking time, so that the call for a new pause doesn't overtake the one for the end of the last.
- `phone.lock`: held by the one helper that is sending to Pushover. Another one skips its turn.
- `restore.lock`: held by the one helper that restores. Another one waits for it for 2 seconds and is refused then. The menu bar item asks whether it is held when `restore.json` is there, and takes it for the instant in which it removes that file or puts aside one that can't be read.
- `.lock`: held for a moment around every change to a file that more than one process writes: `repository.json`, `alerts.json` and `notifications.json`, which the helpers of two sets can write at the same time, and `pause.json`, which both programs write. It is never held during a request to a service. A process waits for it for 30 seconds at most and then goes on without it: a helper that never ends is never started again. `AlertPolicy` and `Snapshots` note that in the log. Nothing waits for it where there is no pause file, so not before the state folder exists either.

## The menu bar item

SwiftUI's `MenuBarExtra` in its menu style, with macOS's alerts and some windows behind it: the files that couldn't be read, "Pause Backups", "Backups" and the settings. Everything it decides is in `ResticBarCore` and has tests; `App/` reads, draws and asks macOS.

**What it starts:** `launchctl`, and the helper: `snapshots`, `list`, `search`, `fetch`, `restore check`, `restore write` and `restore look` for the window with the backups, `pause-script` at a pause's start and end, and the commands of the settings window. Never restic. It talks to no service itself, since it can't read a key.

**Reading.** `StatusModel` keeps a `StatusInputs`, read by `StatusReader`:
- everything, on a queue of its own: at its start, every 30 seconds, when the menu opens, and after an action. That is the settings (read and checked as the helper does), each set's job (`launchctl print` for loaded, `SMAppService.statusForLegacyPlist(at:)` for macOS's word), and the state files;
- a menu that is opened counts for any menu of the app (`NSMenu.didBeginTrackingNotification`): SwiftUI doesn't say which one is the icon's. The 30-second timer runs in the run loop's common modes, or it would stand still while a menu is open;
- only the state files, whenever the state folder changes (a `DispatchSource` on the folder): the helper renames each new file into it.
- The live runs come from the folder's own `run-<set>.json` files, each checked against its set's lock, so a run is found also when the settings are wrong or no longer have its set.

**What the menu shows,** made by `MenuState.make` from the inputs alone:

| Part | Rule |
|---|---|
| A live run's title | the `title` of the settings' set of that name. With wrong settings, or for a set the settings don't have: the set's name |
| The icon | backing up, if there is a live run; else paused, if a pause is on; else a problem, if the list of problems isn't empty; else idle |
| The first line | a run that says `running`, with a status from restic: `Backing up <Title>: 42%`, and `, about 3 minutes left` when restic gives a time left above 0. Without a status yet: `Preparing to back up <Title>…`. No run says `running` and at least one says `waiting`: `Waiting to back up <Title>`, for the first of them in the settings' order. No live run, and a pause on: `Paused until <time>`, the time as `today at 3:00 PM`, `tomorrow at 3:00 PM`, the weekday for two to six days ahead, else the locale's own date, as below. No live run, no pause, and a helper alive for a set: `Finishing backup of <Title>…`. Else no first line |
| A set's line | `<Title>: <time>`. The time is the set's in `repository.json`. If `repository.json` has `askFailed`, and the set's `lastOk` in `last-<set>.json` is newer than `asked`: `lastOk`. No time: `no backup yet`. A set that waits while another runs gets ` · waiting` |
| A time | the same day `today at 3:00 PM`, the day before `yesterday at 3:00 PM`, two to six days before the weekday, older `TimeText.full`: the locale's medium date with its short time, `Jan 5, 2026 at 3:00 PM` or `5 Jan 2026 at 15:00`. The words are English. The clock is the Mac's own: `TimeText.clock` makes it with the locale's own form for hour and minute, and the menu bar item passes the locale that follows System Settings, so 24-Hour Time gives `15:00` |
| The problems, in this order | 1. The settings are wrong: `Settings error`. It is then the only problem, and there are no lines for sets. 2. A set's job has macOS's word `requiresApproval`: one line for the app, `Background App Activity is turned off`. 3. For each set whose job isn't loaded or has no file, unless rule 2 holds for it: `<Title>: not scheduled`. For each other set whose schedule launchd doesn't have, and hasn't had for a while ("The launchd jobs"): `<Title>: new schedule not applied`. 4. For each set of the settings with a failure on in `alerts.json`, but not one whose record's outcome is `bad-settings`: `<Title>: <the words below>`, which count only the items that count. 5. For each set that is overdue (below): `<Title>: backup overdue`. 6. `pause-script.json` has a call that failed, while the settings have a pause script: `Pause script failed`. One for a pause's start counts while that pause is on, one for a pause's end for a day |
| What a problem opens | `Problem.click` ("What a click opens", below) |
| A ping that failed (`failedPings`) | not in the menu: the settings window has it below the set's field, as `Last ping failed: <why>`, for each set of the settings with a `pingURL` whose `ping-<set>.json` has `failed` |
| Apple's own files | not in the menu: the settings window has them in the set's pane, as a row `Skipped` with `2 protected macOS files` and a button that opens a sheet, `2 protected macOS files skipped`, with the files in a table. For each set of the settings whose last finished run has items in `applesOwn`, whatever its outcome. Never a problem for the icon. None with wrong settings |
| The plain lines | never a problem for the icon: `<Title>: backs up manually`, first, for each set of the settings whose `schedule` is empty (no clock starts its job. The line goes by the schedule alone: it is there during a pause too, and beside the problem `<Title>: not scheduled`, which is for a set that launchd has no job for); `Notifications are turned off`, the one plain line that can be clicked: the menu has it as the item `Turn On Notifications…`, which opens that page of System Settings, and the log in the words here; `Open at Login couldn’t be turned on: <the error, cut at 80 characters>`; `<Title> couldn’t be started`; `<Title> didn’t start. Try again.`; `Backups couldn’t be paused`; `The pause couldn’t be ended`; `Pushover notification not sent yet`, if the settings have `pushover`, `alerts.json` has something `unsent`, and either Pushover has refused a message less than a day ago (`refused`, by the same rule that holds the next try back) or none has got through for a day (`notSentSince`, or the oldest's own time). The four lines about a click that did nothing are `ActionNote`s: a backup's goes once that set shows a sign of having started since (`Actions.silent`), and of two sets the one that did leaves the line. With wrong settings it doesn't show and is kept; the pause's two go once a pause is on, or none is |
| The action | a live run: `Cancel Backup`, also with wrong settings. Else, with a pause on: none. Else `Back Up Now`, which can be clicked when the settings are right, at least one job is loaded, and no helper is finishing |
| The pause's row | a pause on: `End Pause`, also with wrong settings. Else, with right settings: the submenu `Pause For`, with the settings' durations as `1 Day` or `<n> Days`, and `Other…`, which opens the window "Pause Backups" with a field for any whole number of days from 1 to 365. With wrong settings and no pause: none |
| The icon's name for VoiceOver | `ResticBar`, and `, backing up`, `, problem` or `, paused` |

**The icon** is drawn by the app (`App/MenuBarPicture.swift`), after the app's icon: a stack of backups, in one color that the menu bar chooses. The lowest bar is always there, and what stands on it is the state: the two older backups when idle, an arrow down onto the stack while backing up, a warning sign for a problem, two upright bars for a pause.

**How the menu is drawn.** Each group of the menu stands between two separators, and a group without a line leaves its separator out: the problems; the first line with the action and the pause's row, which act on what it says; the sets' lines under the heading `Latest Backup`, which is a line of text in a heading's font, with `Browse Backups` and below it the restore's line; the plain lines; `About ResticBar`, `Settings…` and `Quit ResticBar`. A line that opens something is an item that ends in "…"; any other is text, which a menu shows grey. `Settings…` and `Quit ResticBar` have their usual keys here too: the app's own menu, which has them as well, is only there while a window is open. Only the problems have a symbol, and every one of them has: a group's items have icons all or none.

**An overdue backup,** in `Overdue` and `OverdueWatch`. Neither has a clock of its own.
- **Due** is the later of two times. The first is the first start of the set's schedule after it counts from. The second is where it counts from plus the longest gap in the schedule: an hour for `{"minute": 0}`, a day for `{"hour": 12, "minute": 30}`. The second one is there because launchd may keep the old time zone after a flight. When the menu bar item has seen the zone change since, there is a third: the first start by the new zone once the gap is about over, since a flight west puts that start hours after a day has passed. And launchd may drop a start that falls into a running job.
- **It counts from** the end of the set's last run, whatever its outcome, or from its job file's date when that is later: `jobs write` replaces the file only when its content changes, so what came before was no start of this schedule. An `interrupted` or `bad-settings` result is no end of a backup, though it has a time: then it is `lastOk`. A set without a schedule is never due.
- The schedule is read as launchd reads it: a field that is missing means every, and with both a day and a weekday either one counts. The days are the Gregorian calendar's, in the Mac's time zone, which is read again at every full read.
- **Late** is a set whose due time has passed. **Overdue** is a late one once the Mac has been awake for 90 minutes since the menu bar item first saw that, by `CLOCK_UPTIME_RAW`, which stands still in sleep. The count is in memory: opening the app begins it anew, so a warning comes later, never earlier. It is dropped when the due time is ahead again, as after a clock that was set back.
- The count stops and begins anew after a pause and after a job that isn't loaded, has no file or is switched off. With wrong settings there is no set to count. While a run of the set is live, waiting included, it isn't said, and the count goes on: a run that is cut off leaves the set as late as it was.
- One notification for as long as a set is late: a live run in between makes no second one.
- Its alert says `It was due <the schedule's start>.`, and after it `The last attempt was interrupted.` or `No backup has finished yet.` where that is so. The notification says more, and with whole dates, since it can be read days later: `The last attempt ended <time>. The next was due <the schedule's start>.`, or `The last attempt was interrupted. …`, `The last attempt failed with a settings error. …`, or `No backup has finished yet. The first was due <time>.`

**What a click opens** is a `MenuState.Click`, the same type for a line of the menu (`Problem.click`) and for a notification:

| `Click` | What opens |
|---|---|
| `alert` | an `Alert`: a title, a text, and a `Step` for its first button, or none |
| `files` | the window with the files that the set's latest backup couldn't read |
| `settings` | the settings window at a `Place`: General, Backups at a set, or the pane that was shown last |
| `systemSettings` | a `Page` of System Settings |
| `backups` | the window "Backups" |

| The problem | What its click opens | First button |
|---|---|---|
| wrong settings | `settings`, where no pane shows then | |
| a set that isn't scheduled, or whose new schedule isn't applied | `settings` at that set | |
| a failure, `unreadable` | `files` | |
| any other failure | an alert, `“Home” couldn’t be backed up.`, with `ProblemText.reason(for:)`: | |
| `locked` | `The repository is locked.` | `Back Up Now` |
| `failed`, the server not reached | `The repository can’t be reached: connection refused.` | `Back Up Now` |
| `failed`, anything else | restic's words, cut at 600 characters | `Back Up Now` |
| `keychain-refused`, locked | `The keychain is locked. Unlock it in Keychain Access, or log out and back in.` | `Back Up Now` |
| `keychain-refused`, no answer | `The keychain didn’t respond within 20 seconds.` | `Back Up Now` |
| `keychain-refused`, missing | `The repository password can’t be found in the keychain.`, or `address` | `Open Settings…`, General |
| `keychain-refused`, refused | `ResticBar can’t access the repository password in the keychain (error -25293).`, or `address` | `Open Settings…`, General |
| `wrong-password` | `The repository password is incorrect.` | `Open Settings…`, General |
| `no-repository` | `The repository can’t be found.` | `Open Settings…`, General |
| `no-files` | `The folder “~/Projects” can’t be found.`, or `The backup contains no files: its folders are empty or everything in them is excluded.` | `Open Settings…`, Backups at that set |
| `no-full-disk-access` | `ResticBar needs Full Disk Access.` | `Open System Settings…` |
| an overdue backup | an alert, `The backup of “Home” is overdue.`, with `It was due today at 3:50 PM.` | `Back Up Now` |
| background activity that is turned off | an alert, `Background App Activity is turned off.`, with `To run backups, turn on every ResticBar and resticbar-helper item.` | `Open System Settings…` |
| the pause script | an alert, `The pause script failed.`, with what `pause-script.json` has | `Open Settings…`, General |

- **The second button is "Cancel".** An alert without a step has "OK" alone. That is so for `Back Up Now` whenever it would start nothing: during a pause, while a run is live or a helper is finishing, and while launchd has no job for the set (`Actions.startable`). It starts every set, as the menu's own item does.
- **The server that isn't reached** is told by restic's message: `dial tcp` in its first line (`ProblemText.unreachable`). The reason is what follows that line's last `: `. Four are said in the words of the two web clients: `no such host` is `server not found`, `i/o timeout` and `operation timed out` are `timed out`, `network is unreachable` is `no network connection`. Anything else, such as an answer with 502, stays in restic's words.
- **Which way the keychain refused** is in the record (`keychain` in `last-<set>.json`). A record without it, of a version before 0.7.1, has the message as it was written, and `Open Settings…`.
- **A click on a notification** looks at the state as it is then, `click(set:overdue:)`: wrong settings first, then the set's failure, then its other problems, in the menu's order. A set whose notification said that it is overdue can be late still and not in the menu, as just after the app was opened by that very click: its alert opens too, but not during a pause or while the set is being backed up. With none of these it is over, and `backups` opens. A notification that is about no set, as the pause script's, carries its problem's identifier (`click(problem:)`).
- The problems' identifiers are `settings`, `switched-off`, `not-scheduled-<set>`, `schedule-<set>`, `failure-<set>`, `overdue-<set>` and `pause-script`.

**The alert** is AppKit's `NSAlert` (`App/ProblemAlert.swift`): it is asked for from outside any view, by a notification, and the next one has to take its place.
- It is run from the run loop (`RunLoop.main.perform`), never from a block of the main dispatch queue. `runModal` returns when somebody has answered, and a block that waits holds up every later one of that queue: a restore's progress, the menu and what was read. Started by the run loop, all of it goes on.
- There is one at a time. While it is open macOS lets nothing in the app's menus be chosen, in the icon's menu neither, so only a click on a notification can come. That ends the alert (`NSApp.abortModal`), and what it asks for opens when the alert has returned. While the question before a quit is open, such a click does nothing, and an alert that was about to open doesn't come.
- It holds up no logout and no restart (`preventsApplicationTerminationWhenModal`). By itself an alert with two buttons refuses the quit that macOS asks for then. A quit cancels it.
- It doesn't bring the app into the Dock: `DockPresence` passes over the modal window.
- macOS leaves a menu bar app in front when its alert has gone. So when nothing else opens, the app whose menu bar is on the screen gets the front back (`yieldActivation(to:)`, then `activate(from:)`): that is the one somebody was in, as long as ResticBar has no window open.

**The window with the files that couldn't be read** (`App/FilesWindow.swift`) is about one set, the one that was clicked last. `UnreadableFiles.report(of:in:home:)` makes what it shows from the state, and gives nil where the window keeps what it has:

| The set's failure in `alerts.json` | The window |
|---|---|
| `unreadable` | that record's files |
| none | no files, and `No Unreadable Files` in the empty table |
| any other, or wrong settings | what it showed: that attempt stored no backup, so the files are still those of the latest one |

- **Its texts:** the title `Home Backup`, and beneath it `11 files couldn’t be read` or `11 files couldn’t be read, 6 now excluded`. Above the table stand `Latest Backup`, the time of the set's line in the menu, and `Failing Since`, as labelled values. `, without these files` follows the time when the backup that is listed is the one of that run or a later one. The times are made anew every minute.
- **Its rows** (`UnreadableFiles.Row`) have a name, a folder with `~` for the home folder, and a reason: restic's words without the file's path, or for a file that was refused (`operation not permitted`) and is of class 1, 2 or 6 what that means (`ProtectedFiles.words`). `UnreadableFiles.sorted` is their order by each column, after the restore's report: names as in Finder, and where two are alike the name and then the folder decide. A record keeps the first 500 files, and the table's last line says how many more there are.
- **A file that an entry of the set's lists covers** has no row (`LeftOut.Entries`, which reads each entry once). A file that a line with `!` names keeps its row, since such a line can put it back. The window reads the lists itself, with `SettingsEditor.state()`, when it opens or comes to the front, after a save and with every full read: `SettingsModel` takes no state while the settings window is closed.
- **"Exclude"** offers what `Exclusion.choices` makes of the selected files:

| Choice | Its entry | Offered |
|---|---|---|
| `“letter.txt”…`, or `6 Selected Files…` | each file's path, as `LeftOut.line(chosen:)` writes it | unless a folder that the backup itself starts at is among them |
| `Folder “Caches”…` | the folder's path, the same way | for files of one folder, unless the backup itself starts there |
| `All “.sqlite” Files in “Caches”…` | `<the folder>/*.sqlite` | for files of one folder whose names have the same ending |
| `All “.sqlite” Files…` | `*.sqlite` | for files of several folders with the same ending |

  A choice opens the settings window's own sheet for what is excluded (`LeftOutSheet`) over this window, with the entries in the set's own list. So an entry is checked, edited and saved there as any other.
- **"Show in Finder"** is for files of one folder (`UnreadableFiles.inFinder`): each folder would open a window of its own. It selects those that are there. When none is, it opens the nearest folder that is, or selects it when that is a package, which would open in an app of its own.
- **An item without its whole path** isn't shown in Finder, and nothing is offered for it: an entry of its name alone would mean every file of that name.
- **The table** is the restore report's (`App/FileTable.swift`), with other columns: the same `NSOutlineView`, its look, Copy and widths that are kept under a name. Its selection goes by the files' paths, since a later run can have other rows, and it says what is selected whenever that has changed, its rows' changes included. The sheet with Apple's own files has it too.
- Its two commands are in the File menu as well (`FilesCommands`), for whoever hides the toolbar. While nothing is selected, or another window is in front, "Show in Finder" is grey, and the submenu "Exclude" has one grey line, `Selected Files…`: a submenu can always be opened, and SwiftUI draws it so whatever it is told.

`TimeText.stamp`, as `2026-01-05 15:04`, is for the log and the name of a folder that a restore makes. It doesn't follow the Mac's format. A message's "failed since" is `TimeText.full` with the locale of the program that writes it, the helper.

**The windows.** Each is a `Window` scene that neither opens at the start nor comes back by itself. `AppWindow` opens them: it shows the app in the Dock, opens the window, and brings the app to the front.
- **The one with the files that couldn't be read** opens at 720 × 400 points in the middle of the screen, and keeps its frame by a name, as "Backups" does (`WindowFrame`).
- **"Pause Backups"** has a number field with a stepper, when the backups would start again, "Cancel" and "Pause". `Pause.days(from:)` reads the field. It can't be minimised: it waits for an answer.
- **The Dock.** `DockPresence` makes the app a regular one (`setActivationPolicy(.regular)`) when a window opens, and an accessory again when the last one closes. It watches from the app's start on, and counts the app's windows with a title bar that are visible or minimised, so the About window counts too.
- **The menu bar** is then SwiftUI's own (`AppCommands`), with "Close" in the File menu and without the Help menu's item, which would have nothing to open. The window with the backups adds its commands (`BackupsCommands`), in the places that Finder has for them. The window with the files that couldn't be read and "Pause Backups" aren't in the Window menu (`commandsRemoved()`): they are about something that was clicked, and would open empty.

**The actions,** in `Actions`:
- **Back Up Now** (`Actions.startAll`)**:** `launchctl kickstart gui/<uid>/<label>` for every set whose job is loaded and that no helper is working on, in the settings' order. They queue on `run.lock`. Five seconds later the menu bar item looks whether each set it started shows a sign of it: a run, a helper alive, or a result since the click. If not, it says so in a plain line: launchd can exit 0 and still not launch the helper. It asks only for the sets that launchd took: the others were said at the click. Either line goes by itself (`ActionNote`). The click has closed the menu, so whatever a click couldn't start or end is also a notification.
- **Cancel Backup:** `launchctl kill SIGINT gui/<uid>/<label>` for every live run, by the set's name in its file's name. It reaches runs that launchd started.

**Backups** opens the window with the backups. What it shows is decided in the core, by types that take the helper's lines and say what to draw:

| In the core | What it decides |
|---|---|
| `BackupSidebar` | the sections, the days and their hours with their labels, from restic's list and the settings; which backup is picked when the window opens, opens again, and when the picked one is gone; a section with some of its backups alone, as after a search of all; the line beneath the title and the facts above the table |
| `FolderBrowser` | the right side as plain state: the backup and the folder that are shown, the opened folders, the selection, what was read, the sort order and the rows in order; the root of what is shown; what one call of `list` has to ask after another backup is picked; Back and Forward, for which the results of a search are one more place; the line for a folder that the backup doesn't have, and for one that another set backs up |
| `BackupSearch` | one search from the lines of `search`: the backups it goes through and those that are left, its state, what was found and which backup has what of it, the backup whose results show, the words for how far it is and for what is missing, and whether another search asks for the same |
| `SearchFeed` | when the window is told of what a search finds: of the first result at once, and then after a pause as long as something came, so that what came last is told without another line after it; and what stands at a stop |
| `QuickLookFetch`, `QuickLookCopies` | a file on its way to Quick Look, with its words; where the copies are, their modes, which are there already, and their removal |
| `OnThisMac` | `Missing`, `Different` or nothing for an item, by `lstat` of its path, through a protocol |
| `HelperAnswer` | what a helper's end means for the window: done, locked, no repository, a wrong password, wrong settings, the keychain, refused with why, stopped, or failed with restic's last words; and the helper's arguments |
| `RestoreOffer` | the sheet: what is restored, its title, the new folder's path, the request, and from the lines of `restore check` the counts, what is left alone, or why it is refused |
| `RestoreActivity` | a running restore from the lines of `restore write`: the one line, the share done, whether "Cancel Restore" asks first, the two questions, and at the end the report: each file's row with its folder in the backup, its size and its status. `RestoreReport.status` writes a status in one form, how the file ended and after a colon what more is known; `countsText` counts the files by how they ended; `sorted` is the rows' order by each column |
| `RestoreRecord`, `RestoreNotice` | a restore that didn't finish, and the words of its panel and its page; the words of the notice about a record that can't be read |
| `RestoreState` | which of its states the window's one restore is in, from the restore that the app ran, the unfinished restore's record and a refused finish; and what the panel, the page, its toolbar and "Restore…" show in each (`RestoreScreen`) |
| `BackupsFlow` | the window as a whole: which backup is shown when the list arrives, when the window opens again and when the picked one is gone; what each click asks of the helper next; what "Try Again" asks; when the list is read again (with `BackupsReload`); what Esc and a click on a backup do while a restore's page shows, and that the page has no Back and Forward (`showsNavigation`); the window's title and the line beneath it; which backup a restore is from; whether there is something for Restore…, and why not; the words of an empty table. For the search: what Return, the two choices, Stop and Continue ask of the helper, the line under the toolbar (`ScopeBar`), which backups the sidebar has (`shownSidebar`) and what a click on one does, the results in the list's order and which are selected. For Quick Look: which file it is for, whether that one is fetched or opened, when it goes over to another file and when it closes |
| `BackupsReload` | whether `repository.json` names a newest backup that the list doesn't have, once for each such backup |

- **`BackupsModel`** in `App/` starts the helper, hands what comes back to `BackupsFlow`, `RestoreOffer` and `RestoreActivity`, and does the step that they name. `StatusModel` owns it, so a restore goes on when the window is closed. At most three helpers run for it at once: a search, a restore, and the reading of a folder. One restore runs at a time, and one search: a new one ends the one before. The list of the backups and the folders are asked for apart from each other, so a click doesn't stop the list and the list doesn't stop a click. A call for folders that a newer one overtakes is stopped, also when it hasn't started yet, and its answer is dropped. So is one that nobody waits for any more: a folder was opened from the results, and before it was there another backup or the other choice was picked, or Return or Back came; or a search began before a clicked backup's folder was there, which is read on the way out then. Each of the two has its own failure, so a good answer to one doesn't take the other's line away. One line shows, the folders' before the list's, and "Try Again" asks for what that line is about. A line goes when the window closes, and the folders' also when the owner moves to something that was read before. Stop ends the reading of folders, and the reading of the list when nothing else is read (`BackupsFlow.stops`). Esc and Command-Period do what `BackupsFlow.escape` says for the place that has the keyboard. A restore's lines are taken where they come, and the window is told four times a second: a restore of a home folder prints a line for each of its files. What a call of `list` gave becomes rows off the main thread: the look at the Mac's disk is made once, there.
- **The list of backups** is read with `snapshots` when the window opens, on "Reload", after a restore, and when `repository.json` names a newest backup of a set that the list doesn't have, once for each such identifier, also when that reading failed or was stopped: the helper writes that file after every run, and `StatusModel` already watches its folder. So a repository that can't be reached isn't asked at every change.
- **The table** is AppKit's `NSOutlineView`, wrapped (`FolderTable`): it keeps the columns' widths exactly, under an autosave name, and holds thousands of rows. It draws the folders and the results of a search, each with its own columns, name and order; the results are a plain list. The first time, the narrow columns are made as wide as their longest value can be: a date in the month with the widest name, a size of three digits with a fraction or in bytes, and `Different`. A row's identity is its path, among the results too: they are those of one backup, which has a path once. Typing goes by the names alone (`typeSelectStringFor`): by itself AppKit takes the text of every column, and "m" would find a row that says `Missing`. A double-click on the line between two headings asks `sizeToFitWidthOfColumn`, without which a table of views does nothing; the 200 longest values are measured. Its look is Finder's (`FinderList`, for the report on the restore's page too): grey values beside the names, grey headings but for the one that the list is sorted by, and "Name" above the names, without a line before it. A list that comes with many rows has the bar at its side before AppKit has fitted its columns: those that miss the room by no more than that bar are fitted then, or a second bar would show below. A date's text (`ListDates`) and a size's are made when a row is drawn, since "Today" is true for a day only, and the rows in view are drawn again when a day begins. What a right-click was on is kept when its menu opens, with its backup: results that arrive meanwhile move the rows, and the list stays with that backup (`BackupsFlow.stayWithTheResults`). The folders' sort order, the opened sections and days are in the app's preferences, under keys that begin with `backupsWindow.`; AppKit keeps the widths and the window's frame there too, and SwiftUI the sidebar's width.
- **The search.** The field is SwiftUI's `searchable` on the split view, which puts it at the toolbar's end. SwiftUI's own `searchScopes` isn't used: macOS shows it only while the field has the keyboard, and nothing can stand beside it. So the two choices are a line of the window's own (`ScopeBar`), with the styles that macOS has for one, `accessoryBar` for the choices and `accessoryBarAction` for Stop and Continue. It stands in the content's `safeAreaBar`: so it is one surface with the toolbar and the list's headings, as Finder's is. As a toolbar item with the placement `accessoryBar` it is that too, but the smallest window grows by its height whenever it shows. The helper prints a line for everything it finds. They are taken where they come, by a `SearchFeed` with a copy of the `BackupSearch`, and handed to `BackupsFlow` four times a second, or once a second from 2,000 results on: each telling sorts those of the backup that shows, off the main thread. The list is drawn anew only when they changed. What several backups have alike, by path, kind, size and date, is kept once, with its look at the Mac. A stop takes everything that came until then. A stop, another search and the window's end count the search's number up: what an older helper still says is dropped. A click on another backup in a search of one backup searches that one after a quarter of a second, so that the arrow keys don't start a helper for each row on their way. What lies beneath the results stays as it is; the way out of them goes over to that backup (`BackupsFlow.wayOut`), as a click on it in the folders does. After Return the list takes the keyboard from the field. When the field is left, when one list takes the other's place and when a restore's page closes, it gets it only if nothing else has it by then, so that the sidebar keeps the arrow keys. It is the list that shows, and once it is in the window. SwiftUI also updates the list that is on its way out, and a new one before it has a window.
- **Quick Look** is SwiftUI's `quickLookPreview` on the window's root, over a copy that `fetch` makes. Each copy has a folder of its own in `io.github.andyattebery.resticbar.quicklook`, in the Mac's temporary folder, so that two files of one name don't meet. The folder has mode 700, and a copy 400 once it is whole. Quick Look is for the selected file from the space bar on until it is closed: when another file is selected (`BackupsFlow.lookTarget`), the model asks `BackupsFlow.follow` what comes next, at once for a file whose copy is there and else after a quarter of a second, so that the arrow keys don't start a helper for each row on their way. A second fetch stops the first. A file opens only if `BackupsFlow` still waits for it. The panel takes the arrow keys and does nothing with them for a single file: a monitor of the app's key events hands them to the list that has the keyboard in the window behind it. All copies go when the window closes and when the app quits, and once more when a fetch that was stopped has ended, since the helper makes its file at its start; what a crash left goes at the app's next start. From SwiftUI the model takes only that the panel was closed. A while after a closing it looks whether macOS left the panel there. It watches whether that panel is the key window, so that its command in the menu can be chosen from there.
- **The path** is AppKit's `NSPathControl`, wrapped (`PathBar`), with items made by hand: a backup's folders aren't files on this Mac. It stands below the table, and leads on to the one row that is selected (`BackupsFlow.pathParts`), with the same picture as in the list. The window's title is `BackupsFlow.title`: the folder that is shown.
- **The window's frame.** The scene has `.restorationBehavior(.disabled)`, and SwiftUI then forgets a window's frame at a quit. So the window gets a frame autosave name from a view inside it, before it shows. Its default size is 1040 × 640, and the window is never smaller than 880 × 420, which leaves room for "Restore…" beside a search field with a text in it. The lines above the table, and the values on the restore's page, are as high as their text while there is room, and scroll when there isn't: a text that wraps and stands outside a scroll view asks for a column as high as that text is at the narrowest width there can be, and the content then slides out of the window at the top.
- **The commands** (`BackupsCommands`) are on the "backups" scene beside `AppCommands`. Which of them can be chosen is `BackupsFlow.menu(isFront:)`: a view in the window tells the model when the window becomes the key window and when it stops being it, so each is grey while another window is in front, but for "Quick Look" while its own panel is. The answer is kept in `StatusModel`, the object that the app's scenes are made from, so that a change of it makes the commands anew. What can be done with a restore is `BackupsFlow.PageAction`, with its name and its symbol: the page's toolbar and the menu "Restore" both take it from there, and `BackupsModel.act` does it.
- **The search field's text** is written by SwiftUI in a fixed colour, that of the look the Mac had when it was typed. So the view that names the window writes it anew when the look changes, unless somebody types: then the field's editor draws it, in the right colour.
- **A restore** is `restore check` for the sheet and `restore write` once "Restore" is clicked, each with a `RestoreRequest` on its input. The place is always a new folder. `RestoreRecord.unfinished` says whether an earlier one didn't finish: `StatusReader` reads it with the other state files, and the sidebar's panel, the restore's page and the menu's line come from it. "Resume Restore" sends the record's request again with `finish`, and "Dismiss" calls `RestoreRecord.leave`.
- **A restore in the window** is a panel at the bottom of the sidebar (`RestorePanel`) and a page of its own in the place of the folders (`RestorePage`), which the panel shows: `BackupsFlow.showsReport` says that the page stands there. The page's actions are toolbar items, in the place of Back, Forward and "Restore…". There is one restore at a time, so the panel is never a list: the running one, else the one whose record says that it didn't finish, else the last one. `RestoreState.of` says which state it is in, and `RestoreState.screen` what the panel, the page, its toolbar and "Restore…" show in it, with a `switch` that has no `default`: a new state doesn't compile until it has its answers. The words are those of `RestoreActivity` and `RestoreNotice`. The views read the screen alone (`BackupsModel.screen`). A finish that ends without a word on anything and before restic began to write, as one that was refused or stopped at its start, doesn't take the place of the restore that the app ran before it into that folder (`RestoreActivity.keeping`): that one's report still describes the folder, and what the finish said is its error. A finish that ended well is `restored` though its record is still known to the window, since the helper removes the record exactly then; `RestoreState.wantsLook` says when the folder is to be looked at; and what the app ran belongs to a record only when it was into the record's folder. SPEC's table "What the window shows in each state" has every state. For a restore that didn't finish and that this start of the app has no report of, the model asks `restore look` whenever the page is shown (`BackupsModel.lookAtTheFolder`), and `RestoreNotice.looked` makes the report from its lines; `RestoreState.screen` puts it where what was selected would stand. **The report, and what was selected,** are one table on the page (`RestoreTable`, over the `FileTable` that the files that couldn't be read have too), with the same four columns whatever it lists: the same wrapped `NSOutlineView` as the folders have, as a plain list without headings: how a file ended is its status, and the rows stand in the order that `RestoreReport.sorted` gives for the heading that was clicked, by status at first. That order is kept while the page shows, not in the preferences; AppKit keeps the columns' widths under an autosave name of its own. Both tables are a `CopyingOutlineView`, which gives the Edit menu's Copy the selected rows' paths and hands on Esc, the space bar, Command-Down and a firm press. Esc reaches the search field or a list only when that has the keyboard. While a file is on its way to Quick Look, and on a restore's page, where often nothing has it, a button that doesn't show has Esc as its key (`BackupsFlow.takesEscape`). In the search field Esc is always the field's.
- **The sidebar's list** is SwiftUI's (`BackupsList`). It has one `id` while every backup is in it, and another one for the results of each text, so that each of these is a list of its own. The picked row is lit and brought into view one step after the rows are there. When it is another one than the owner clicked, as when Forward leads from one backup's folder to the results of another, the light is taken off the old one too (`takeTheOldLightOff`). Why all three: "What has been shown to work". When the list that goes had the keyboard, the main list gets it.
- **The sidebar's pictures:** a day has the system's calendar page with its day of the month (`Symbols.calendar(day:)`). An hour has a clock face that the app draws (`ClockPicture`, by `ClockHands`), since macOS has no clock symbol for each hour: a template picture in one line weight, an outline before noon and filled from noon on, as the system's two clock symbols are.
- **The menu** has one line about a restore (`MenuState.restoreLine`): the running one's line with "Cancel Restore", which both stand below "Browse Backups", else `Unfinished restore`, else `Restore record is damaged`, else how the last one ended, while nobody has seen that: the window wasn't the key window of the app in front when the restore ended, and hasn't become it since (`BackupsFlow.hasUnseenEnd`). `StatusInputs.restore` is what the model knows of a running restore, since no file tells of it. The icon's rule doesn't look at it.
- **Quitting during a restore.** `AppDelegate.applicationShouldTerminate` asks with an alert in which no button answers Return. After "Stop and Quit" the helper gets SIGINT, and the app quits when it has ended, or after 10 seconds. A restore that ended while the question stood needs no wait. Both come through the run loop, a block in its common modes and a timer: the main dispatch queue can stand still while the app waits to quit. `applicationWillTerminate` tells the helper to stop too, for an end that never asked the delegate. When the quit event's reason is a logout, a restart or a shutdown, there is no alert. A helper whose reader is gone stops restic by itself, so a quit that never reaches the delegate stops the restore too, and the record stays.

**Notifications.** At its start the menu bar item asks macOS for the permission, with the standard sound. Whenever it has read the state, and only if notifications are allowed, it shows what `OwnerMessages.toShow()` gives, then writes the newest number to `posted.json`: of the entries of `notifications.json` above that number, the newest of each set. So after being quit for a while it doesn't show every message it missed. Not allowed: nothing is shown, `posted.json` is left alone, and the menu has its plain line. It also notifies by itself, without an entry in a file: of a backup that has become overdue, of a click that did nothing, and of a pause script that it had run and that failed.

**A click on a notification** opens what "What a click opens" says, except on one about a click that did nothing. Each notification about a set carries the set's name and whether it is about a failure or an overdue backup. One that is about no set, as the pause script's, carries the identifier of its problem instead. When the click is what starts the menu bar item, it waits for the first full read, and only then opens anything. The notification centre's delegate is set when the model is made, which is before the app has finished launching. A notification of an older version carries no set: the number in its identifier, `resticbar-<number>`, leads to it through `notifications.json`, and if it isn't there, nothing opens. `openWindow` exists only inside a view, and the one view that is always there is the icon in the menu bar, so that view opens whatever was clicked when the model asks (`StatusModel.wants`).

**Opened again while it runs:** macOS asks `applicationShouldHandleReopen`. With a window on screen or in the Dock macOS does what it does by itself. Without one the delegate asks the model for the window "Backups", and the icon's view opens it, as after a click on a notification.

**Open at login.** With `openAtLogin` true and a status of not registered, `SMAppService.mainApp.register()`. With false, `unregister()`. A status of `requiresApproval` while the settings say true means the owner switched it off in System Settings: that stands, and nothing registers it again.

**Its log.** One line in macOS's log for: its start, the permission's answer, each message shown, each action, each change of the login item, and the menu's words whenever they change (`menu: <icon> | <Paused until …> | <the sets' lines> | <the problems> | <the plain lines> | <the action> | <End Pause, or Pause for… 1, 3, 7>`, where a part that isn't there is left out, and without a running backup's first line and its percentage). That line has the menu's words without the "…" of an item, and the pause's row in a form of its own, so that it can be searched for the same words in every version.

**A full read** that is still waiting for its turn isn't queued a second time by the 30-second timer.

**The pause's actions:**
- **Pause For,** and "Pause" in the window: `Pause.start`, then the pause script. A pause that couldn't be started is a plain line, `Backups couldn’t be paused`.
- **End Pause:** `Pause.end`; if that ended it, every set is started as by "Back Up Now", with the same look five seconds later; then the pause script.
- **A pause that is over:** at every full read with right settings, `Pause.finishIfOver`; if that noticed it, the same two things are done.
- **The pause script** is the helper's to run (`resticbar-helper pause-script`), on a queue of its own, one call after the other, so that nothing else waits for it. It is asked for also when the settings are wrong, as they can be at "End Pause". When it failed, the menu bar item notifies with what the helper said.
- A set that has a live run, or whose helper is alive, isn't asked for when the sets are started.

## The settings window

SwiftUI's `Settings` scene with a `TabView` of three panes, each a grouped `Form`. What it shows and what it may save is `SettingsEditor`'s, in the core; `App/SettingsModel.swift` reads and starts the helper, and the panes and sheets draw.

- **It saves nothing itself.** A change is one `SettingsChange`, as JSON on the stdin of `settings change`. While the owner types, `SettingsEditor.problems(with:)` checks the same change without saving, so that a mistake is said beside its field.
- **It reads** when it opens or comes to the front, with every read of `StatusModel`, and after each of its own changes. So a backup that starts dims its buttons at once, and an installer's run shows within 30 seconds.
- **`SettingsState`** is the settings, each list with its sets and entries, and which keys were saved here since an installer handed over its own. With wrong settings it is what is wrong with them (`WrongSettings`), and there are no panes: a grouped form has a line that the backups are stopped, each mistake, and below them how they are put right. It names the `defaults` command and not the file: Apple warns against editing the file, and a program that runs already goes on with the old values after such an edit. Where a missing restic is all that is wrong (`SettingsEditor.wrongRestic`, which checks the settings once more with a program that is there in its place), the form has its path and how to install it. Where there are no settings it has that line alone.
- **A closed window keeps its panes, or what is wrong,** until it opens and reads again (`SettingsState.replaces`): SwiftUI would make the panes' toolbar without icons and names.
- **Passwords and keys** come from `secrets show` when the window comes to the front, and are forgotten when it closes. An `Input` with `secret` shows dots and an eye. Every `Input` has the same width, its eye included, and a border: in macOS's grouped form a field without one looks like the row's name. `RepositoryAddress` takes the login out of a `rest:` address, the only kind that has one inside, and puts it back in; `RepositoryDraft` holds the repository's fields until they are saved, and hands over only what differs.
- **A field counts when it is left,** when the window closes, and when the app quits, which waits up to 10 seconds for the helper. A click on a password's eye doesn't count as leaving it.
- **Folders, and what is excluded,** can be dragged into their lists from Finder (`dropDestination`): a folder list takes folders alone. Both go the way of what is chosen behind the +.
- **A few values of one kind** are a `SavedList`, with + and − below it. A value counts when its row is left, a removal at once. What is saved meanwhile waits until nobody types: `ListDraft`, in the core.
- **What is excluded** stands in SwiftUI `Table`s, sorted by `EntryOrder` in the core and not by the table: an entry without a size comes last both ways, and nothing moves while an entry is typed. AppKit writes "reentrant operation in its NSTableView delegate" into the log when rows move after typing; it is its own row-height code that calls itself.
- **It** is a `LeftOutDraft` until its sheet is saved: one change for each list. The window with the files that couldn't be read opens the same sheet with new entries in the set's own list, selected. A set without a list of its own gets the file with the first entry (`SettingsChange.excluded`), and the settings name it from then on.
- **A pane** is as high as its content, up to what the screen has room for. Then it scrolls.
- **What dims what:** a live run, or a helper that is alive, dims folders, schedules, the repository, adding and removing. 
- **A sheet stays with its set,** whatever is selected behind it, and closes when an installer's run takes the set away.
- **Pushover, while its keys aren't there yet,** is saved as a whole when it is turned on: `secrets set`, then `settings change`. If a key can't be saved, nothing else is. After that each key counts by itself. Turned off, it is gone from the settings, and its keys stay in the keychain: so it can be turned on again.
- **The pause script's path** is chosen in macOS's own panel, which shows hidden folders too: scripts are often in `~/.local/bin`. A path is a text and no button to type into, so a mistake can only be a file that isn't right for it, and `SettingsEditor` says why.
- **How the script is called** stands in a popover behind the button with the "i": `PauseScript.usage`, one text, so that all of it can be selected at once. The script is `<script>` there, whatever file is chosen: with its name it looks as if the script had to be called that.
- **A try of a repository ends** with "Cancel", and when the window closes, also while it still waits for another save. What the helper is saving already is saved.
- **After other folders, another name, address or password** the helper lists the newest backups there (`snapshots`), on a queue of its own. Until then the menu says `no backup yet`, but not after a new password alone: the backups are the same.
- **The sizes** come from `sizes`, started when the list opens and stopped with SIGINT when it closes. "Save" doesn't wait for them.
- **Apple's own files** of the set's last run are in a sheet of the pane "Backups", with the table of the window for files that couldn't be read, "Show in Finder" and "Close".
- **A click in the menu** on a set's missing schedule opens the window at that set. "Try Again" there sends the set's own schedule once more.

## Pause

`Pause` in the core is used by both programs: either starts, ends and reads a pause. `pause.json` is changed under the lock on `state/.lock`, which is waited for as the state files' part says.

| The file | The pause |
|---|---|
| none | no pause |
| `ends` ahead | on |
| `ends` passed | over and not noticed yet. Whoever notices first deletes the file, and starts the sets |
| `ended` in it | none: a version before 0.7.0 left the file there. Whoever looks next deletes it, and starts nothing |

- **`Pause.start(days:)`** (the menu bar item): `ends` is now plus that many times 24 hours. It gives back the pause that it wrote, or nothing. A pause that ran out and that nobody has noticed yet is replaced like any other that isn't on: the sets aren't started for it, and the script isn't told of its end, since a new pause is on.
- **`Pause.end`** (the menu bar item) deletes the file of a pause that is on. **`Pause.finishIfOver`** (both programs) deletes the file of one that is over. Each returns true to exactly one caller, the one whose deletion worked. That one starts the sets, the menu bar item every set and the helper every other set, and then runs the pause script. If the file can't be deleted, nobody has ended the pause: otherwise a disk that takes no change would start the sets at every look.
- **While a pause is on,** `resticbar-helper run` exits without a backup (step 3). launchd keeps starting it on schedule, which costs nothing and needs no job to be unloaded.
- **With wrong settings** neither program notices a pause's end: the helper ends at step 2, and the menu bar item waits for right settings. "End Pause" still ends the pause then, and starts nothing: each set waits for its next scheduled start, or for "Back Up Now". The pause script is run all the same: its path is read by itself (`SettingsReader.pauseScript`).
- Everything goes by the Mac's clock: a clock that is far ahead for one look ends the pause.

### The pause script

`PauseScript` runs it, in the helper alone: for the menu bar item as `resticbar-helper pause-script`, and in a run that noticed a pause's end.

- **Its arguments** are `paused` and the pause's end as ISO 8601 in UTC, or `resumed`. The menu bar item hands the same words to the helper, so the helper doesn't read `pause.json` for them: the pause can be over by the time it is this call's turn.
- **Whether it may be run** is looked at before each run, and when it is chosen (`PauseScript.Problem`): it is there; it is a file and executable; it, and the folder that it is in, belong to this user or to root, and neither the group nor others may write to them. Of a link this holds for both folders, the link's and that of the file it leads to, and that file is what is started, by its own path. What it doesn't look at: the folders further up, those of links in between, and access control lists.
- **How it is run:** through `ChildProcess`, without a shell, with nothing on its input, in a process group of its own, and with `inheritsAccess: false`. It has the helper's environment, which under launchd is a short one: `PATH` is `/usr/bin:/bin:/usr/sbin:/sbin`.
- **An app that must start nobody's script** hands over a `PauseScript` with a `standIn`, to `RunEnvironment` and to `Commands.pauseScript`. All but the start of the file is as it is then.
- **It has 60 seconds.** Then its group gets SIGTERM, and SIGKILL once the script itself has ended, or 5 seconds later. When the script has ended, whatever it left running can keep its output open: that is waited for no longer than a second.
- **How it went:** exit code 0 is good, and deletes `pause-script.json`. Anything else writes that file. Its words are the last line that the script printed, cut at 200 characters, or what happened: `The script exited with code 1.`, `The script timed out after 60 seconds.`, which comes before anything it printed, `The script “~/bin/pause” can’t be found.`, `The script “~/bin/pause” isn’t executable.`, `The script “~/bin/pause” can be changed by other users.`, `The folder of the script “~/bin/pause” can be changed by other users.`, `The script was terminated by signal 9.`, `The script couldn’t be started: <why>.` or `The script was interrupted.`, which the menu says of a call that was cut off.
- The log has `pause script (start): ok` or `pause script (end): failed, <the words>`, under the set of the run that did it, or `-`.
- **What isn't closed:** a menu bar item that ends in the instant between a pause's start and the helper's has started the pause without the script.

## Alerts

`AlertPolicy.record` runs after a run's result is written (step 12), under the lock on `state/.lock`, and keeps `alerts.json`:

| The run's outcome | A failure is on for the set | What happens |
|---|---|---|
| a failure | no | the failure is on from now, with the run's result as its record, and `reported` is `unreadable` or `nothing-stored`, by this run. One message, kind `failure` |
| a failure | yes | the record becomes this run's. No message, with the exception of the next row |
| a failure that stored nothing | yes, and its `reported` is `unreadable` | the record becomes this run's, and `reported` becomes `nothing-stored`. One message, kind `failure`. So this happens once while a failure is on |
| `ok` | yes | the failure is cleared. One message, kind `good-again` |
| `ok` | no | nothing |
| `cancelled`, `interrupted` | either | nothing |

A failure is any outcome that the table under "restic" marks as one, and `no-full-disk-access`, `keychain-refused`, `no-files` and `bad-settings`. A run that ended with restic's exit code 3 and the outcome `ok` is an `ok` run here: it clears a failure that was on, and is no news otherwise. "Stored nothing" is any of them but `unreadable`. After wrong settings the message's title has the set's name, since the settings can't say its title.

**The words,** in `ProblemText`, for the messages and for the menu:

| Outcome | In the menu, after "<Title>: " | The message's text |
|---|---|---|
| `unreadable` | `2 files couldn’t be read` | `2 files couldn’t be read. Everything else was backed up.` Items in `applesOwn` aren't mentioned |
| `locked` | `repository locked` | `Timed out waiting for the locked repository. Nothing was backed up.` |
| `wrong-password` | `incorrect repository password` | `Incorrect repository password. Nothing was backed up.` |
| `no-repository` | `repository not found` | `The repository can’t be found. Nothing was backed up.` |
| `failed` | `backup failed` | `The repository can’t be reached: connection refused.` when that is why ("What a click opens"). Else the first line of restic's message, cut at 200 characters. Without one: `restic exited with code <n>.` |
| `keychain-refused` | `keychain couldn’t be read` | why, and which of the two where that matters: `The repository password can’t be found in the keychain. Enter it in ResticBar’s settings.`, `The keychain is locked. Unlock it in Keychain Access, or log out and back in.`, `ResticBar can’t access the repository password in the keychain (error <number>). Run the installer again, or enter it in ResticBar’s settings.`, which is what happens when the app was replaced and its keys weren't saved again, or `The keychain didn’t respond within 20 seconds.` Each ends in `Nothing was backed up.` |
| `no-files` | `nothing to back up` | `The folder “~/Projects” can’t be found. Nothing was backed up.`, or `The backup contains no files: its folders are empty or everything in them is excluded.` |
| `no-full-disk-access` | `no Full Disk Access` | `ResticBar needs Full Disk Access to back up. Turn it on in System Settings > Privacy & Security > Full Disk Access.` |
| `bad-settings` | not shown for a set: the menu has one line of its own for the settings | `Settings error: <the first problem>`, and ` (and <n> more)` |

A message's title is `Backup failed: <Title>`, or `Backup succeeded: <Title>`, whose text says since when the set had failed.

A message is two things:
- an entry in `notifications.json`, which the menu bar item shows as a macOS notification.
- the Pushover message, which the helper sends itself, so the phone gets it whether or not the menu bar item runs.

**The phone.** With `pushover` in the settings and any outcome but `bad-settings`, `AlertPolicy.record` also puts the message into `unsent` in `alerts.json`, in the same write. After wrong settings it doesn't: they say whether there is Pushover at all. So the good run after wrong settings sends "Backup succeeded" to a phone that never had the failure.

- **The phone's copy has none of restic's own words.** It leaves the Mac for another company's servers and a lock screen, and restic's message for a destination that isn't reached holds the repository's address and its login name. For the outcome `failed` the phone gets `The backup failed. See ResticBar on your Mac for details.`, and for `keychain-refused` `The repository address or password couldn’t be read from the keychain. Nothing was backed up. See ResticBar on your Mac for details.` For `no-files` it is a fixed sentence too, without the folder's name. Every other text is fixed words and a count, the same as on the Mac. What is wrong with the settings, which can hold a path, would be a fixed sentence too, should it ever be sent.
- **After wrong settings, a failure of another kind is news once more,** on the Mac and on the phone: the owner had the settings fixed, and the phone never had the first failure.

`PhoneMessages.sendPending` runs at every start of the helper (step 2b) and after every result (step 12):

| Step | Rule |
|---|---|
| 1 | No `pushover` in the settings: `unsent` is emptied, `notSentSince` goes, and that is all |
| 2 | Try the lock on `state/phone.lock`. Held: another helper is sending, and it reads the list again before it lets go. Return |
| 2b | Pushover refused a message less than a day ago, and neither of its keys was saved since: return. Pushover says the same request won't work a second time. A key counts by its item's own date in the keychain, which can be read without the key. A refusal dated ahead of the clock holds nothing back |
| 3 | Under `state/.lock`: read `unsent` afresh. Drop each message older than 7 days, and each that has a newer one of the same set. With none left `notSentSince` goes. Take the oldest that this round hasn't tried. None: step 5 |
| 4 | Send it. Sent: take it out of `unsent`, forget an earlier refusal and `notSentSince`, note `phone: sent "<title>"` in the log, and go to step 3. Refused, any 4xx but 429: keep when (`refused` in `alerts.json`), note it, and end the round. No answer, 429 or 5xx: note `phone: not sent, <words>`, and end the round; the next start tries again. After either, `notSentSince` is now, if it isn't there yet |
| 5 | Let go of `phone.lock` |

So of the messages that wait, the phone gets the newest of each set, a message that another helper adds during a round goes out in that round, and one that a newer message has replaced meanwhile isn't sent. A message can reach the phone twice when Pushover took it and the helper didn't learn of it: killed before the write of step 4, or the answer lost or cut short on the way.

## The two web clients

Both are in the core and go through `WebTransport`, so a test passes a stand-in for the network. Nothing else in the app talks to a network.

- **`SystemWebTransport`** is the real one: a `URLSession` without cache and cookies, 15 seconds for a request and 20 for the whole exchange. It blocks its caller until the answer. Only the helper uses it, on its main thread, which has nothing else to do then.
- **Neither follows a redirect.** A redirect is refused, so a 3xx is the answer, and it counts as a failure.
- **A key is read from the keychain at each use,** and is written nowhere: not to a log, a state file, an error's words or a notification. Neither is a ping's URL. What is said about Pushover's answer is the service's name, the status, and the answer's own `message` or `errors`, cut at 200 characters, with the key taken out should the service hand it back. Never a request's header, never an address. When there is no answer, the reason is one of a few fixed phrases by the kind of error, such as `timed out`, `server not found`, `connection refused` or `no network connection`: the system's own description can name the address.
- **`PushoverClient`:** one `POST https://api.pushover.net/1/messages.json`, form-encoded, with `token`, `user`, `title` (its first 250 characters), `message` (its first 1024) and `timestamp`, the time of the event. Sent: 200 with `"status": 1`. Refused: a 4xx other than 429 with Pushover's own `"status": 0`, which Pushover says not to repeat unchanged. Not now: no answer, 429, 5xx, and a 4xx without that mark, which comes from something in between. The helper's starts are an hour apart at the closest, far beyond Pushover's 5 seconds between repeats.
- **`Ping`:** one `GET` to the set's `pingURL`, as it is in the settings, with no header and no body of its own. Any 2xx is good, but for an answer that begins with `OK (not found)`: that is how Healthchecks answers 200 to an address that no check has. The words for a failure are `check not found`, `server returned <status>`, or why there was no answer.

## Tests

- **`swift test --package-path Core`** runs everything that needs no permission and no network, with XCTest:
  - `ResticOutput` against recorded output in `Fixtures/`, one recording for each outcome in the table above, one for a file of class 6 and one for files of class 1 and 2 on a locked screen;
  - `ResticCommand`, `Settings`, `Outcome`, `Snapshots`, the state files, the lock, the log and the job files as plain input and output, the job files against a stand-in for launchd;
  - `ProtectedFiles` row by row, with the recorded lines among the rows, for class 6 and for class 1 and 2; `FileProtection` against files the test makes, one of them in class 6 through `CProtectedFile`, in a temporary folder outside the home folder, removed in the same test, and skipped on a Mac that can't make one;
  - `BackupRun` from start to end, and the commands `restic` and `snapshots`, against `fake-restic`: also a run with Apple's own files alone, one with both kinds, and one after a failure;
  - `AlertPolicy` row by row, and `ProblemText`, `OwnerMessages` and `TimeText` as plain input and output, a time's clock with a locale whose hours go to 12 and one whose hours go to 23;
  - `StatusReader` against a temporary state folder, with a test holding a set's lock for a live run;
  - `Overdue` case by case, with the time, the calendar and the time awake passed in: a night with short wakes, a flight, both changes of daylight-saving time, a clock that is set back;
  - `UnreadableFiles` by its rows, reasons and order, and the window's report after each kind of run; `Exclusion` by what each choice leaves out, with the real restic too: that, and nothing else;
  - `MenuState.make` rule by rule, `Actions` against a stand-in for launchd, and that macOS has each symbol of the menu and the windows;
  - the two web clients and `PhoneMessages` against a stand-in for the network (`FakeWeb`, which answers by method and path and records every request), and a whole run with a ping after each outcome and with a message that waits for the phone;
  - `Pause` by its table, with two callers at once and with files of a version before 0.7.0, and a whole run with a pause on and with one that is over;
  - `PauseScript` with scripts that the test writes: one that works, fails, prints much, is too slow, leaves something running, is gone, can't be run or can be changed by others; and that macOS holds such a child responsible for itself;
  - `settings` and `secrets` against stand-ins for the preferences and the keychain (`FakePreferences`, `FakeSecrets`, both in memory), and a run with each way the keychain can refuse. **No test reaches the real ones,** and none can by leaving something out: neither is a default anywhere in the core;
  - `SettingsEditor` for every kind of change, saved, refused, and what is said of it once an installer has saved settings; `ScheduleChoice` there and back; `LeftOut` line by line, and some fifty lines against the real restic;
  - `Changing`: each command with a lock that is held, a save that fails, a launchd that refuses, a restic that doesn't answer, and that nothing it says holds a secret; `Sizes` over made-up folders with a sparse file, a hard link and files without permission;
  - `ChildProcess` with its pipes and signals, and the real restic with its address and password in the pipes, in a temporary folder with restic's cache in it. That one is skipped where restic isn't installed;
  - that after a whole run no key is in any file.
- The commands for a restore window:
  - a search of several backups at once against `fake-restic`, which then answers by the backup it is asked about: how many run at once, one that fails and one that is gone among them, a stop and a reader that goes away with three running, each of which gets its signal; `SearchWidth` with made-up numbers; and with the real restic the same results as one backup after the other;
  - `BackupItem`, `MatchSplitter` and `RestoreOutcome` against recorded output, the search's answer cut at every byte;
  - `BackupReading`, `RestorePlan` and `RestoreRun` against `fake-restic`, which "restores" by copying a folder that the test made;
  - the whole of it with the real restic: a new folder that is an exact copy, more names than one start of restic takes, a restore that is stopped in the middle, by the owner and by an app that is gone, and one that is stopped in the middle and then finished, which is an exact copy afterwards, also of a file that was changed in between. Skipped where restic isn't installed.
  - the record of a restore into a new folder, case by case against `fake-restic`: when it is written, kept and removed, and each way a finish is refused or fails.
- What the window with the backups decides, as plain input and output: `BackupSidebar` against lists of backups with a set time, calendar and locale, `FolderBrowser` step by step through picking, flipping, opening and going back, `OnThisMac` against a temporary folder, `HelperAnswer` by exit code, `RestoreOffer` and `RestoreActivity` against the helper's lines, `BackupsReload` and `RestoreNotice`, and `BackupsFlow` through the sequences of a window's life: opened, opened again with a newer backup, a picked backup that is gone, a click that the list overtakes, a call that fails. `BackupSearch` and `SearchFeed` against the helper's lines, mixed as they come, and `BackupsFlowSearchTests` has a test for each state of a search that SPEC's table has, for each cell of the table of what can be done with a result, and for the keys. `QuickLookCopies` on the real disk, in a temporary folder. `RestoreStatesTests` has a case for each state of a restore that SPEC's table has: which rule leads to it, and the whole `RestoreScreen`, compared with a value that is written out. That the views draw what the screen says isn't tested.
- **`fake-restic`** is a script that a test copies to a temporary folder as `restic`, with files beside it. For the restic command it is called with (`backup`, `unlock`, `snapshots`, and `ls`, `find`, `dump` and `restore` where they come first, else `other`) it prints `<command>.stdout` and `<command>.stderr`, and exits with the number in `<command>.exit`. It appends every call's arguments to `calls.log`, and what came in descriptors 3 and 4 to `given.log`. If `<command>.hold` exists it prints one line, waits for SIGINT and exits 130. If `<command>.kill` exists it ends itself with SIGKILL. If `<command>.run` exists it is run first, with the same arguments, and can give this one call an exit code of its own (`exit.<pid>`). A file with a number, `<command>.<n>.stdout` and so on, is for the n-th call of that command alone.
- **`scripts/record-fixtures.sh`** makes the recordings. It builds a folder of made-up files under `/private/tmp/resticbar-fixtures`, throwaway repositories beside it, and runs the real restic over it with the host name `example-mac`, once for each case, insisting on each case's exit code. In what restic printed it replaces the name of the user who ran it with `alex` and the Mac's own names with `example-mac`, and it copies nothing into `Fixtures/` if a recording still names the machine. No recording comes from a real folder. Its last case, a destination that isn't reached, takes about 15 minutes. It overwrites its own recordings and leaves those of the other recording scripts alone.
- **`scripts/record-restore-fixtures.sh`** does the same for listing, searching and restoring, over a folder of its own under `/private/tmp/resticbar-fixtures-restore`, whose names have what restic reads as a pattern, accents in both forms and quotes, and in which there are a link, a hard link, an empty folder and a file with a Finder tag. It takes about 25 seconds.
- **`scripts/record-protected-fixture.sh`** makes one class 6 file in a made-up home folder under `/private/tmp/resticbar-fixtures-protected`, runs the real restic over it into a throwaway repository beside it, insists on exit code 3, and removes all of it. **A file of class 1, 2 or 6 is never made in a real home folder:** a backup of that folder fails on it.
- **`scripts/record-locked-screen-fixture.sh`** makes one file of class 1 and one of class 2 in a made-up home folder under `/private/tmp/resticbar-fixtures-locked`, which needs an unlocked screen. Then it says to lock the screen and waits for up to 5 minutes until macOS refuses to open the class 1 file. If the class 2 file still opens then, it stops and copies nothing, so a recording of both that is already there stays. Else it runs the real restic over the folder, insists on exit code 3, and removes all of it. Only a person can lock and unlock the screen, so this recording isn't made again lightly.
- **A test fails if a file in `Fixtures/` holds a home folder's path.**
- **A test that has never failed proves nothing.** A new test is seen to fail once, with the code it tests broken, before it counts.
- **The windows and the menu** are tried by `scripts/test-copy.sh try`, in about a minute, and by hand in the copy that `scripts/test-copy.sh open` opens, before a change that can be seen is committed ("The test copy").
- **By hand, the built app.** It reads the settings and the keychain of whoever starts it, whatever folder it is in. So nothing below can be done beside an installed app on the same account.
- **By hand, before a real repository:** the built helper, signed with a certificate, started by launchd from the job files it wrote, against a throwaway repository: without the grant, a good backup, a start by the schedule, two sets at once, a cancel, a killed helper, a killed restic, a lock that is released and one that stays, an unreadable file, a wrong password, no repository, wrong settings, and a restore with `resticbar-helper restic`.
- **By hand, the services:** the built app with throwaway settings and the real services' keys, and a ping URL: the ping after a backup, a failure's message and a good-again message on the phone, a message that is refused and one that is sent later, a pause from the menu, a start during the pause, "End Pause", a number of days from the field, and a pause that runs out with the menu bar item running and with it quit, each with a pause script.
- **By hand, the menu bar item:** the built app, signed with a certificate, with throwaway settings and made-up state files for each kind of problem: the first start with macOS's question about notifications, a failure and a good-again notification, a backup with its percentage, a cancel, each problem's item and what it opens, a click on a notification with the menu bar item running and quit, the buttons into System Settings, the Dock icon and the menu bar coming and going, the window with the backups, wrong settings, unloaded jobs, a job switched off and on in System Settings, a quit during a backup, and `openAtLogin` set to false.
- Nothing in `App/` has a unit test: what it decides is in `ResticBarCore`, and the test copy's trial drives the rest.

## The test copy

"ResticBar Test" is the app over a made-up Mac, for clicking through a change before it is committed or installed. It runs beside an installed ResticBar. `scripts/test-copy.sh` builds it from the working folder as it is:

| Command | What it does |
|---|---|
| `open` | builds it, gives it an unused home folder, and opens it: the icon with "TEST" beside it, and a menu "TEST: States". A copy that is open already, of any folder, has to be closed first |
| `close` | quits it, with whatever restic it started. The next `open` starts from an unused home folder |
| `remove` | quits it, deletes all that was made, and looks for what is left: processes, files in `~/Library`, its entry in macOS's list of apps. The last line is `LEFT: <n>` |
| `try` | the copy tries itself without showing anything on a screen, and draws every window into files. The last line is `TRIED: <n> checks, <n> wrong` |
| none | which copy was opened, when it was built, and which files have changed since, by their checksums |

- **It is the app's own code but for five files,** which are all that reaches the Mac: `Surroundings`, `HelperProgram`, `LoginItem`, `Notifier` and `AppLog`. `TestCopy/` has a file of the same name for each. `TestCopyTests` fails when another file of `App/` names the real folders, settings, launchd, notifications, log, network or another program. Two hooks in `Surroundings` are for the copy: `started`, so that it can have everything read again, and `marked`, for the "TEST" beside the icon.
- **The app has nothing of it.** The target `ResticBar` doesn't depend on `ResticBarTest`, and no switch turns one into the other.
- **The helper's commands run in the copy's own process,** by the same code of the core, with the real restic over a throwaway repository. A start by "launchd" is a `BackupRun` in a thread. `HelperProgram` there needs a line for every command that the app starts: one that it doesn't know is a failed check. The pause script isn't started, whatever file is chosen (`PauseScript.standIn`), and a ping is answered without a network.
- **What it refuses** (`Refusal`). It ends with exit code 5, before it has read or written anything, when its identifier isn't a test copy's, or its home folder or its repository isn't inside `/private/tmp/resticbar-test`, with links followed. A repository's address that is typed into its settings and isn't in its own folder is refused before restic is started, and so are folders outside its made-up home.
- **Everything is in `/private/tmp/resticbar-test`,** with a folder for each working folder and in it one for each run: a home folder, two repositories, restic's cache, and the app that runs, which is a clone of the built one, so that a build takes nothing away from an open copy. `make-home.sh` makes the home folder and its backups, with times that count back from now. That of an open copy is made once a day, and each `open` starts from a clone of it in the same place. A repository only works where it was made, since its backups carry the home folder's full path, and two runs in one home folder would disturb each other's restore.
- **Its preferences are in `~/Library/Preferences`,** where macOS keeps them for any home folder that a program names. The script deletes them, and the file itself, since `defaults delete` leaves an empty one. It waits with that while an installed ResticBar backs up: restic fails a run in which a file vanishes.
- **A state** (`MadeUpState`) is made through the files, the settings and the stand-ins that the app reads, so what shows is the app's own. Every file that one names as unreadable or skipped is in the home folder too, so it can be shown in Finder and has a size. It says by the identifiers of the menu's lines what has to show, so a change of wording doesn't touch it. The trial also compares the lines of the real menu with those before: a state that changes nothing there has to say that it shows in Settings (`showsInSettings`), and a click on it opens the window at that place.
- **The trial's parts** are processes of their own, each with a home folder, an identifier and so preferences of its own, also beside a trial of another working folder: the states, and that "Back Up Now" ends in each as the state says; a whole backup, a cancelled one and a pause; a restore that ends, one that is stopped and resumed, and one that is dismissed; changes in Settings, and the refusals; every window, opened by a click in the menu, closed, and opened again after something has changed meanwhile, Settings in a part of its own; each problem's alert with its words, what its buttons do, a click on a notification meanwhile, and a restore that goes on behind it; the window with the files that couldn't be read, with none, one and hundreds of them, and "Exclude" up to the saved entry; the pictures, which also write the menus as text. A bug that is found by hand in a window gets a check in one of them, and that check is seen to fail on the code that has the bug. Its windows stand to the right of every screen and never take the keyboard (`OffScreen`), and it fails if macOS's list of windows has one of them on a screen. What an open window says is read from its picture, the quick way: the accurate one has macOS compile its model for every newly signed app, which took up to 146 seconds.

**What it can't show:** a backup that the clock starts, a notification, a message on the phone, and opening at login; the helper as a program of its own, its signals, its signature and the real keychain; Full Disk Access; an install. Copy uses the real clipboard, and "Open System Settings…" opens the real ones.

## Not run yet

Each row is something the design assumes. Whoever builds on a row tests it first.

| The design assumes | Tested when | If it doesn't hold |
|---|---|---|
| The menu bar item, registered with `SMAppService.mainApp.register()`, opens at the next login | the owner logs in again | a launchd job file with `RunAtLoad` that starts the menu bar item |
| Switching off the app's own entry in the Background App Activity list, the one named after the app, leaves the backups' jobs alone | someone tries it | the menu's line about background activity also has to look at that entry |
| The first start of a job is refused only when the app was replaced while the job was loaded | an installer replaces the app | the installer starts each job once after an install and looks whether it ran |
| A job file with `ProcessType` `Standard` lets restic work at full speed, as one without the key does | a job file is given that key | the key is left out |
| A backup to a repository over a network is as fast from launchd as from a shell | the app backs up to a real repository | the job files set `ProcessType` to `Interactive` |
| The pause script has no Full Disk Access when the installed app runs it. Seen: macOS holds it responsible for itself | the installed app runs a script that lists `~/Library/Safari` | the script is run by launchd, as a job of its own |
| A pause script in a folder that macOS protects, such as Documents, can be chosen, since the app has Full Disk Access, and then can't be read by its own interpreter, which hasn't | someone chooses one there | the menu says `Pause script failed`, with the interpreter's words |
| The settings and the keychain items of an installed 0.6 are cleaned by `settings write` and `secrets write`. Seen only with the stand-ins | 0.7.0 is installed over one | an installer removes them |
| A pause of days, and a restart of the Mac during one | the owner pauses for a trip | not known |
| The helper, started by launchd, gets the class of a file in `~/Library` that it can't open | the app backs up a real home folder with such a file | not known |
| The menu bar item follows the switch "24-Hour Time" while it runs. The tests use a locale that is built to have such hours | the owner flips the switch | the menu bar item reads the locale again when macOS says it changed |
| After the Mac's time zone changed, launchd goes on starting a job by the old one, or by the new one: `Overdue` allows for both | someone flies with the Mac | not needed |
| launchd drops a calendar start that falls into a run of the same job, or makes up for it after: `Overdue` allows for both | a run is still going at the set's next start | not needed |
| A click on a notification opens its alert, or the window with the files, in the installed app, and with that app quit. Seen: a click that opened a window in 0.6, and made-up clicks in the test copy | a backup fails in the installed app, and its notification is clicked | the click opens the window "Backups" |
| The address of the Full Disk Access page opens the list of Privacy & Security on macOS 27.3, where Apple dropped the page's own | that macOS is installed | the button opens System Settings alone |
| `SecKeychainGetStatus` says that a locked login keychain is locked. That an unlocked one is unlocked was seen | a keychain is locked | the message says "refused" in place of "locked", and `secrets write` doesn't look |
| An item's modification date can be read without the item | Pushover refuses a message, and a key is saved anew | the message is tried again after a day |
| In the check at the end of a restore an error names the file by its whole path. Seen in restic's source alone | a disk fails while it is read | the file isn't told apart, and the comparison that follows any error finds it |
| The signals and the input of the new commands, as `Helper/main.swift` wires them up | a version with them is installed | not known |
| "Resume Restore" over a folder whose first run went to its end with a failed file, where the backup has a folder that may not be written to: the first run has given it those permissions by then | such a restore is finished | every finish fails the same way, and "Dismiss" is what is left |
| The built helper stops a restore when the app quits, and stops the reading of a folder or of the list at the window's "Stop". The same signal as "Cancel Restore", which is shown to work | the app is quit during a restore, and "Stop" is clicked during a long reading, in the installed app | the record stays, and "Resume Restore" does the rest; a reading goes on to its end, and its answer is dropped |
| A quit at a logout, a restart or a shutdown during a restore comes with a reason that `AppDelegate` knows, and shows no alert | someone logs out during a restore | the alert holds the logout up until it is answered |
| The window with about 200 backups in its sidebar, and a report with hundreds of thousands of rows. Seen with about 100 backups and some thousand rows | a repository late in a week; a restore of a home folder | not known |
| A search of about 200 backups to its end. Seen with 60 made-up ones | someone searches all backups late in a week | not known |
| A search while a cleanup removes backups and their data: restic fails at one, and the helper names it as gone or ends with restic's words | a search and a cleanup run at the same time | "Try Again" goes on with the backups that are left |
| "On This Mac" inside a folder that macOS protects. The app has Full Disk Access; seen only in folders that nothing protects | the owner opens such a folder in the window | the column says nothing there |
| The window opens in the middle of the screen the first time: `center()` is called when its view enters the window | the app's first start on a Mac | the window is centred after its first layout |
| A tooltip on the path, on a name that is cut and on a word of "On This Mac" shows on screen. Seen only as a value that was set | someone rests the pointer on one | not known |
| Copy in a table of files puts the selected rows' paths on the clipboard. Seen only as the text that it takes | someone copies a row | not known |
| A helper reads its items after a restart of the Mac | the first backup after one | the message says why. Not known |
| The installed helper takes the installed app for ResticBar, and nothing else. Seen only with two small programs signed with the same certificate | the settings window is opened after an install | the window says that a password can't be shown |
| A job that is loaded anew while its backup runs ends within 65 seconds | an installer changes a schedule during a backup | `launchd refused to load`, and "Try Again" |
| Full Disk Access granted afresh on macOS 27.3, where an app signed with a self-signed certificate goes through System Settings' longer steps ("Bypass System Protections") | that macOS is installed | not known |
