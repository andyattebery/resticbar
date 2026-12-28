# ResticBar: what it does

ResticBar is a menu bar app for macOS. It runs [restic](https://restic.net) backups on a schedule, shows what they are doing, and says what went wrong. restic writes and checks the backups. ResticBar starts restic, watches it and reports.

It is made for one person's own Mac: built from source and signed with the owner's own certificate. It isn't notarized or sold, and nobody else has to be able to install it.

How the code does this is in [ARCHITECTURE.md](ARCHITECTURE.md).

## Status: the first version is built

| Part | Built |
|---|---|
| It runs the backups | yes |
| The command line | yes |
| It shows the status | yes |
| It shows errors from the Mac's side | yes |
| It shows results from the server's side | yes |
| Cancel | yes |
| Pause | yes |
| It lists the backups | yes |

A change that builds a part changes its row.

## Words

- **Repository:** the restic repository the backups go to. The app has one.
- **Set:** paths that are backed up together, on a schedule of their own. Two sets are usual: the home folder every hour, and one folder that changes a lot once a day. All sets go to the same repository under the same host name, and are told apart by their paths.
- **Settings file:** the one file with everything that belongs to a particular Mac: the repository, the sets, and the addresses and keys of other services. An installer writes it. Nothing about a particular Mac or network is in the app itself.
- **Background program:** what macOS's launchd starts when a set is due. It runs restic.
- **Menu bar item:** what the owner sees and clicks.

## It runs the backups

- launchd starts the background program for each set on the set's schedule, for example at every full hour, or every day at 12:30. launchd keeps the schedule, so a run missed during sleep is made up at the next wake. The app has no timers of its own for this.
- A set's schedule can be empty. launchd then never starts that set by itself: it is backed up when the owner clicks "Back Up Now", and when a pause is ended or noticed to be over. That is for an installer that puts the app in place before it takes the schedule over from another tool. While every schedule is empty and the menu bar item is quit, nothing starts the background program: a pause that runs out isn't noticed, its silence isn't looked after, and a message for the phone isn't tried again, until the menu bar item runs or a set is started. The menu has a plain line for each set without a schedule: `Home has no schedule: nothing starts it by itself`.
- The background program starts restic for the set: with the set's paths, its lists of what is left out, and the host name from the settings. A set can say that files which are only in iCloud are skipped, since reading one would download it.
- The app's own state folder isn't part of a backup: restic is told to leave it out, whatever the settings' lists say. That holds for a set that reaches the folder through the home folder's own path, as `~` does. The app rewrites a file there twice a second during a run, and a file that vanishes while restic reads it would fail the run.
- One backup runs at a time. A set whose turn comes while another runs waits for it.
- While another restic has the repository locked, a run waits for as long as the settings say, for example 6 hours. Then it fails.
- A lock that a killed run left behind doesn't block later runs for good.
- During a run the Mac is kept awake, except on battery or with the lid closed.
- Quitting the menu bar item doesn't stop the backups.
- restic is not part of the app. The settings say where it is, for example Homebrew's. A new version of restic needs nothing done in the app.
- The repository has one address, from the settings.

## The command line

- The background program can be called in a terminal to run any restic command with the app's repository and password: list the backups, find a file, restore one.
- In the first version this is how files are restored.

## It shows the status

A menu bar item, with a window behind it:

```
 ◉   the icon: idle · backing up · problem · paused
┌─────────────────────────────────────────────────────────┐
│ Backing up Home: 42%, about 3 minutes left              │
│ Home: today 3:00 PM                                     │
│ Containers: today 12:30 PM · waits for its turn         │
├─────────────────────────────────────────────────────────┤
│ ⚠ Home: 2 files couldn't be read                 Show…  │
│ Server: checks passed, Sunday 8:34 AM            Show…  │
│ Home: 2 of Apple's own files weren't backed up   Show…  │
│ Containers has no schedule: nothing starts it by itself │
├─────────────────────────────────────────────────────────┤
│ Cancel Backup                                           │
│ Pause for… ▸ 1 day · 3 days · 7 days · Other: __        │
│ Backups…                          (window: list)        │
├─────────────────────────────────────────────────────────┤
│ Quit ResticBar                                          │
└─────────────────────────────────────────────────────────┘
```

- While a backup runs: which set, the percentage and the time left, as restic reports them. A set that waits for another says so on its own line.
- For each set: when its last backup was. The time is the repository's own: the newest backup it lists for the set. The app asks after every run. If the repository couldn't be asked then, and the Mac has had a good backup since the repository last answered, the line shows the Mac's own record and says so.
- Times follow the Mac's own time format: `today 3:00 PM`, or `today 15:00` where 24-Hour Time is switched on in System Settings. The words around them are English.
- "Back Up Now" stands in place of "Cancel Backup" while no set runs or waits. It backs up every set, one after the other.
  - It can't be clicked while the settings are wrong, while launchd has no job for any set, or while the background program is still finishing its last run: launchd would start nothing then.
  - A few seconds after a click, the menu says so if a set shows no sign of having started. macOS can accept a start and still refuse to launch the background program.
- The icon shows one state: backing up, else paused, else a problem, else idle. What the problem is, is in the menu, and every problem has "Show…", which opens a window with the whole of it.
- When the backups can't start, the menu says why, and that is a problem:
  - a set "isn't scheduled": launchd has no job for it. An installer loads the jobs. That is another thing than a set that "has no schedule": no clock starts its job, which is a plain line and no problem. A set can have both lines;
  - "ResticBar's background activity is switched off in System Settings": a set's job was switched off in System Settings' Background App Activity list, where the jobs are listed under the background program's name. The line has "Open…", which opens that page. launchd has no such job until it is switched on again; macOS then loads it again by itself.
- The menu bar item opens at login. A setting turns that off. If the owner switches it off in System Settings instead, that stands.
- While a pause is on, the first line says until when, and "End Pause" stands in place of "Pause for…" and "Back Up Now".

## It shows errors from the Mac's side

- A run that failed, with the reason:
  - files that couldn't be read, by name. restic still stores a backup of everything else, and that backup is listed;
  - a repository that stayed locked;
  - a wrong password;
  - no repository at the address;
  - a destination that wasn't reached, or any other failure, in restic's own words. restic keeps trying to reach the destination for about 15 minutes before it gives up.
- **Apple's own files that macOS keeps closed aren't a failure.** macOS closes some files to every program but the one that made them, and others to everybody at times: as tested, while the screen is locked. restic can't read those, whatever its access. Such a file doesn't count as a failure when all of this holds: restic was refused when it opened the file (`operation not permitted`); it is a file under `~/Library`; a folder on its path below `~/Library`, or its own name, starts with `com.apple.` or `group.com.apple.`, or it is inside a folder that the settings list as Apple's own; and macOS gives its data protection class as 1, 2 or 6.
  - These files show in a plain line of their own, with "Show…", which lists them by name with restic's words and the class. The icon doesn't change, and there is no notification and no Pushover message.
  - A run in which only such files couldn't be read is a good run. A run with other unreadable files as well is a failure for those alone, and its message says how many of Apple's own were left out besides.
  - Every other unreadable file is a failure: a file of such a class with no such name on its path and in no listed folder, such a file outside `~/Library`, a file without permission, a folder that can't be listed.
  - Whose a file is, is told by the name alone: macOS doesn't say who made a file. A file of such a class below any folder called `com.apple.…` counts as Apple's own, also inside another app's folder, where macOS itself keeps such folders.
  - The line is about the set's last finished run.
- Missing Full Disk Access is said as that, not as thousands of unreadable files. restic isn't started for that run.
- A settings file that is missing or wrong is said as that, with what is wrong. No set is backed up until it is fixed.
- A failure shows in the icon, as a macOS notification, and as a [Pushover](https://pushover.net) message on the phone.
  - With no Pushover keys in the settings, no message is sent.
  - The Pushover message is sent also while the menu bar item is quit. The notification then appears when the menu bar item is opened again: of the messages it missed, the newest of each set.
  - A message that couldn't be sent is tried again at every start of the background program, also during a pause, by whichever set starts first. Of the messages that wait, the phone gets the newest of each set, and one that is older than 7 days is dropped. A message carries the time of the event.
  - While a message for the phone waits, the menu says so in a plain line.
  - The phone's message has none of restic's own words: they can hold the repository's address and its login name, and the message leaves the Mac. For a failure that only restic's words describe, the phone says that the backup failed and that the words are in the menu.
  - A message that Pushover refuses, as with a wrong key, isn't sent again until a key file is written anew, or for a day. Pushover asks for that.
  - Wrong settings are the exception: they can't reach the phone, because the Pushover keys are named in the settings. The menu shows wrong settings at once, since the menu bar item reads the settings itself, and each set that tries to run meanwhile is reported once. The good run after them does reach the phone, as "Backing up again".
- A failure that lasts is reported once, not at every run, and once more when a run is good again.
  - After a wrong settings file was fixed, a failure of another kind is reported once more.
  - One exception: a failure that was reported as "some files couldn't be read", where a backup was still stored, is reported once more if a later run stores nothing at all. Otherwise one file that can never be read would hide every later failure of that set.
- A problem stays in the menu until the set's next good run. After Full Disk Access was granted, "Back Up Now" clears it.
- A cancelled run isn't a failure. Neither is a run that a restart of the Mac cut off.
- If notifications aren't allowed for the app, the menu says so in a plain line.

**What it can't report:** that it isn't running at all. Something outside the Mac should watch that new backups keep arriving, such as an alert on the repository's side. Nor that a program keeps real data in a file that macOS keeps closed: no backup can read it, and only the menu's line names it.

## It shows results from the server's side

- Jobs on the repository's side, such as a cleanup, a test restore and a full read, can each report to a check on a [Healthchecks](https://healthchecks.io) server. The settings name the checks. The app reads their results from Healthchecks with a read-only key, and shows for each whether it passed and when. It never logs in to the server.
- The menu has one line for them: "Server: checks passed", with the time of the newest report, or how many of them passed. "Show…" lists each check with its state and the time of its last report.
- A check that Healthchecks calls down is a problem, with a line of its own: its job reported a failure, or its report is overdue past its grace time. So is a check the settings name that Healthchecks doesn't list. A check inside its grace time, one that never reported and a paused one are said behind "Show…" and aren't problems.
- The app sends no notification for any of this: Healthchecks sends its own.
- Healthchecks is asked when the menu bar item starts, every 15 minutes, when the menu opens, and when that part of the settings changes. When it can't be asked, the last answer stays, and a plain line says since when there is none. That is no problem for the icon.

## Cancel

- **Cancel Backup** stops the running backup, and any set that waits for its turn. That is safe: a cancelled run saves no backup, and the next one reuses what was already sent.

## Pause

- **Pause** stops the backups for a number of days. The menu offers a few lengths, from the settings, and a field for any other. A pause is whole days, from 1 to 365, each 24 hours from the click.
- A run that has started when a pause starts goes on to its end, a waiting one included. Cancel is what stops it.
- A pause ends by itself, and can be ended early by hand. While a pause is on, "End Pause" stands in place of "Pause for…", "Back Up Now" isn't offered, and the menu says when the pause ends.
- A pause lasts through a restart of the Mac.
- When a pause ends, every set is backed up right away. If it ends by itself while the menu bar item isn't running, that happens at the next scheduled start of any set. While the settings file is wrong, "End Pause" ends the pause and nothing is started.
- A pause also sets a silence in [Grafana](https://grafana.com), for the alerts the settings name. That is for an alert that fires when no new backup has arrived for a while. The silence ends a little after the pause, by a margin from the settings, so the first backups have arrived before the alert looks again.
- Ending the pause early shortens the silence to the same margin. It doesn't remove it at once.
- After any end of a pause the alert stays silent for the margin: also when the pause never had a silence, because Grafana wasn't reached while it was on.
- If Grafana can't be reached when a pause starts, the menu says "The alert isn't silenced", and the app keeps trying. After a request whose answer never came it first asks Grafana for two minutes whether the silence was made after all. If a silence can't be shortened, ended or found again, it says "The alert's silence isn't as it should be", and keeps trying until that silence's own end. Both are problems with "Show…". While the pause is on, the icon still shows the pause.
- No silence stands without the app knowing of it. Before it asks Grafana for one, it notes that; if the answer never comes, it later asks Grafana for a silence with that comment, and makes no other until it knows. That needs a token that may list silences.
- The silence's comment names the Mac by the settings' host name, and says until when.
- A silence is made for the alerts and the Grafana that the settings name at that time. If those change during a pause, the pause has to be ended and started again.
- Without Grafana in the settings, a pause only stops the backups.

## It lists the backups

- A window with every backup the repository has under the settings' host name: its time, its set, and what it stored.
- Not in the first version: browsing a backup and restoring from it.

## Permissions

- **Full Disk Access** is granted to the app, once, by the owner in System Settings. macOS has no way to grant it from a script. The background program has the app's access, and restic inherits it from the background program. So a new version of restic changes nothing, and nothing has to sign restic.
- Nothing may rest on a permission that an older macOS carried over. After a macOS update, the owner can remove the grant and give it again, and that has to be enough.
- **Notifications** are allowed once by the owner, when macOS asks at the menu bar item's first start. That works for an app signed with a self-signed certificate.
- **Local Network** isn't needed as long as every address in the settings is reached through a VPN or is on the internet: the repository, Healthchecks, Grafana and Pushover. An address on the local network is in "After the first version".

## Settings

- An installer writes the settings file: where restic is, the repository, the sets with their paths, schedules and what is left out, the folders that count as Apple's own besides those the app knows by name, the lengths a pause offers, and the addresses and keys for Healthchecks, Grafana and Pushover.
- The addresses of Healthchecks and Grafana are `https`. A key never follows a redirect to another address.
- The first version has no settings window. A settings window comes next, so the file has a form the app can write as well as read.
- Passwords and keys are in files that only the Mac's user can read. The settings file names those files. They aren't in the Mac's keychain.
- A service that is left out of the settings switches its feature off: no Pushover messages, no results from the server's side, no silence with a pause.

## What it doesn't do

- It doesn't write or check backups itself. restic does.
- It doesn't clear out old backups or test them. That is the repository's side.
- It doesn't detect travel, locations or networks by name.
- The first version has no settings window, no restore window, and one address for the repository.
- It doesn't keep the schedule with timers of its own. launchd does.
- It isn't notarized or sold.

**What would make it a failure, even if it works:**
- a backup that stops without anyone hearing of it;
- two schedulers for the same backup at once, this app and another tool;
- a permission that only holds because an older macOS granted it;
- an app bundle put together by hand, where Xcode should build it;
- more small tools around it again: wrappers, hooks and scripts it needs in order to work.

## After the first version

Each gets a specification of its own first. The first is first. The order of the other two isn't decided.

### 1. A settings window
- What the installer writes into the settings file can be set in the app.
- Passwords and keys are to move into the Mac's keychain with it. To look up first: what the keychain allows an app that is signed with a self-signed certificate.
- To settle first: who wins when an installer and the window both write the settings.

### The backups over the local network
- Before a run the app checks whether the repository's direct address answers. If so it uses that, and otherwise the address through the VPN. The app knows nothing about travel or locations.
- The check has to prove that the right server answers, not only that something does. No login is sent before that. On another network with the same address range, the Mac would otherwise hand the server's login to whatever sits at that address.
- The status then shows which path the last backup took.
- This needs macOS's Local Network permission. Apple says it is recorded for an app and covers a program the app starts, but only promises that macOS tracks it reliably for an app signed with a certificate from Apple. So this starts with a test of its own: that the direct address is reached once the app is allowed, and that this lasts through a new restic and a rebuild of the app.
- The fallback is macOS's system-wide setting `AllowedEthernetLocalNetworkAddresses`, and its twin for Wi-Fi, set by the installer. Every program on the Mac may then reach those addresses, and it takes one restart.
- The repository's server then has to answer on the local network as well.

### A restore window
- Browse a backup, and restore a file or a folder into a new folder.
