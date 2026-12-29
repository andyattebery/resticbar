# ResticBar: what it does

ResticBar is a menu bar app for macOS. It runs [restic](https://restic.net) backups on a schedule, shows what they are doing, and says what went wrong. restic writes and checks the backups. ResticBar starts restic, watches it and reports.

**The goal: ResticBar stands on its own.** Anyone who uses restic on a Mac should be able to use it. An installer, such as a playbook, is one way to configure it, and never needed.

It isn't there yet. What is still missing:
- A Mac without settings gets its first ones from an installer. From then on nearly everything can be changed in the app.
- A pause knows only Grafana, and an installer names the alerts that it silences.
- What the repository's side has to know of a backup, for its cleanup, its tests and its alerts, is set up elsewhere.
- It is built from source and signed with the certificate of whoever builds it. It isn't notarized or sold.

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
| It reads a backup and restores from it, in the background program | yes |
| It has a settings window | yes |
| The restore window | no |
| It can be set up without an installer | no |

A change that builds a part changes its row.

## Words

- **Repository:** the restic repository the backups go to. The app has one.
- **Set:** paths that are backed up together, on a schedule of their own. Two sets are usual: the home folder every hour, and one folder that changes a lot once a day. All sets go to the same repository under the same host name, and are told apart by their paths.
- **Settings:** everything that belongs to a particular Mac: the name its backups are stored under, the sets, and the addresses of other services. They are in the Mac's preferences, under the app's identifier. An installer saves them, and so does the settings window. Nothing about a particular Mac or network is in the app itself.
- **Secrets:** the repository's address, which can hold a login, its password, and the keys of the other services. They are in the Mac's login keychain. An installer or the settings window hands them over, and only the background program saves and reads them. It hands them to the settings window, so that the owner can see them.
- **Installer:** whatever puts the app in place and hands it settings and secrets, such as a playbook. There needn't be one.
- **Background program:** what macOS's launchd starts when a set is due. It runs restic.
- **Menu bar item:** what the owner sees and clicks.

## It runs the backups

- launchd starts the background program for each set on the set's schedule, for example at every full hour, or every day at 12:30. launchd keeps the schedule, so a run missed during sleep is made up at the next wake. The app has no timers of its own for this.
- A set's schedule can be empty. launchd then never starts that set by itself: it is backed up when the owner clicks "Back Up Now", and when a pause is ended or noticed to be over. That is for an installer that puts the app in place before it takes the schedule over from another tool. While every schedule is empty and the menu bar item is quit, nothing starts the background program: a pause that runs out isn't noticed, its silence isn't looked after, and a message for the phone isn't tried again, until the menu bar item runs or a set is started. The menu has a plain line for each set without a schedule: `Home has no schedule: nothing starts it by itself`.
- The background program starts restic for the set: with the set's paths, its lists of what is left out, and the host name from the settings. A set can say that files which are only in iCloud are skipped, since reading one would download it.
- The app's own state folder isn't part of a backup: restic is told to leave it out, whatever the settings' lists say. That holds for a set that reaches the folder through the home folder's own path, as `~` does. The app rewrites a file there twice a second during a run, and a file that vanishes while restic reads it would fail the run.
- One backup runs at a time. A set whose turn comes while another runs waits for it. When its turn comes it reads the settings again, so it never goes on with ones that were changed meanwhile.
- **A set whose folder isn't there fails, and the others go on.** The failure names the folder, and restic isn't started for that run.
- **A backup without a single file in it is a failure,** also when restic ended well: everything in the set's folders is excluded, or they are empty.
- While another restic has the repository locked, a run waits for as long as the settings say, for example 6 hours. Then it fails.
- A lock that a killed run left behind doesn't block later runs for good.
- During a run the Mac is kept awake, except on battery or with the lid closed.
- Quitting the menu bar item doesn't stop the backups.
- restic is not part of the app. The settings say where it is, for example Homebrew's. A new version of restic needs nothing done in the app.
- The repository has one address, from the settings.

## The command line

- The background program can be called in a terminal to run any restic command with the app's repository and password: list the backups, find a file, restore one.
- In the first version this is how files are restored. "It reads a backup and restores from it" is what the restore window will use.
- restic gets the address and the password from the background program directly: neither is in a file, in restic's arguments or in its environment.
- It works where the login keychain is open, as in a terminal on the Mac itself. Over ssh the keychain is usually locked, and the command is refused.

## It shows the status

A menu bar item with a menu, and windows behind it:

```
 ◉   the icon: idle · backing up · problem · paused
┌─────────────────────────────────────────────────────────┐
│ ⚠ Home: 2 files couldn't be read…                       │
├─────────────────────────────────────────────────────────┤
│ Backing up Home: 42%, about 3 minutes left              │
│ Cancel Backup                                           │
│ Pause For                                            ▸  │  1 Day · 3 Days · 7 Days · Other…
├─────────────────────────────────────────────────────────┤
│ Last Backup                                   (heading) │
│ Home: today 3:00 PM                                     │
│ Containers: today 12:30 PM · waits for its turn         │
│ Backups…                          (window: list)        │
├─────────────────────────────────────────────────────────┤
│ Server: checks passed, Sunday 8:34 AM…                  │
│ Home: 2 of Apple's own files weren't backed up…         │
│ Containers has no schedule: nothing starts it by itself │
├─────────────────────────────────────────────────────────┤
│ About ResticBar                                         │
│ Settings…                                      (window) │
│ Quit ResticBar                                          │
└─────────────────────────────────────────────────────────┘
```

- It is a Mac menu: a click on an item closes it, "Pause For" has a submenu, and a line that can't be clicked is grey. An item that ends in "…" opens a window.
- Its order: a problem first, when there is one; then what goes on now, with what stops or starts it; then the last backups, with the list of all of them; then what is only to know.
- While a backup runs: which set, the percentage, up to 99, and the time left, as restic reports them. When files have grown since restic counted them, it has no time left to show. A set that waits for another says so on its own line.
- For each set, under the heading "Last Backup": when that was. The time is the repository's own: the newest backup it lists for the set. The app asks after every run. If the repository couldn't be asked then, and the Mac has had a good backup since the repository last answered, the line shows the Mac's own record and says so.
- Times and dates follow the Mac's own format: `today 3:00 PM`, or `today 15:00` where 24-Hour Time is switched on in System Settings, and `Dec 31, 2025 at 8:34 AM` or `31 Dec 2025 at 08:34` for a day more than six days away. The words around them are English. That holds for the menu, the window with the details and the messages. The window that lists the backups has a fixed form, `2026-01-05 15:04`.
- "Back Up Now" stands in place of "Cancel Backup" while no set runs or waits. It backs up every set, one after the other.
  - It can't be clicked while the settings are wrong, while launchd has no job for any set, or while the background program is still finishing its last run: launchd would start nothing then.
  - A few seconds after a click, the menu says so if a set shows no sign of having started. macOS can accept a start and still refuse to launch the background program. The click has closed the menu, so a click that did nothing, on "Back Up Now", on a length of a pause or on "End Pause", is also said in a notification.
- The icon shows one state: backing up, else paused, else a problem, else idle. Each has a shape of its own. VoiceOver says it too: "ResticBar, backing up". What the problem is, is in the menu, and a click on it opens the window "Details" with the whole of it.
- **Details** has what a line of the menu has no room for: since when a backup fails and when it was last tried, the files by reason, each with its name and its folder, whole however long they are, the server's checks with their state. The window is as big as what it shows, and its title says what it is about, such as "Home Backup". It stays current while it is open, and says so when the problem is over. Where the fix is in System Settings, it has a button that opens the page: for Full Disk Access, for notifications and for background activity.
- **A backup that is overdue is a problem:** `Home: a backup is overdue`. A set's next backup is due at the first start of its schedule after its last run ended, and not before the schedule's longest gap has passed since that end: an hour for a set that runs every hour, a day for one that runs daily. When that time has passed, no run has ended since, and the Mac has been awake for 90 minutes since the menu bar item first saw it, the set is overdue. A shorter wait could be wrong just after the Mac wakes: launchd makes up for a missed start then.
  - A run that is cut off, by a restart or a crash, or that finds wrong settings, is no end of a backup. A cancelled one is. A new or changed schedule counts from the time its job was written.
  - It isn't said during a pause, of a set without a schedule, or where the menu already says why nothing starts: wrong settings, a set that isn't scheduled, background activity that is switched off. After any of these the 90 minutes begin again, as they do when the menu bar item is opened.
  - It isn't said while a run of the set is live, or waits for its turn. So a run that hangs isn't overdue.
  - It comes once as a notification on the Mac, and not on the phone: the menu bar item finds it, so nobody does while that is quit. The set's next finished run clears it, a cancelled one too.
- When the backups can't start, the menu says why, and that is a problem:
  - a set "isn't scheduled": launchd has no job for it. A click on it opens the settings window, which can load it. That is another thing than a set that "has no schedule": no clock starts its job, which is a plain line and no problem. A set can have both lines;
  - a set's "schedule isn't loaded": launchd has another schedule than the settings, as when the app was quit while a new one was saved. A click on it opens the settings window, which can try again;
  - "ResticBar's background activity is switched off in System Settings": a set's job was switched off in System Settings' Background App Activity list, where the jobs are listed under the background program's name. Details has a button that opens that page. launchd has no such job until it is switched on again; macOS then loads it again by itself.
- The menu bar item opens at login. A setting turns that off. If the owner switches it off in System Settings instead, that stands.
- While a pause is on, the first line says until when, and "End Pause" stands in place of "Pause For" and "Back Up Now".
- **While one of its windows is open, ResticBar is in the Dock and has a menu bar,** as other apps have, also while that window is minimised. With no window open it is only the icon in the menu bar. Quit, from any of its menus or with Cmd-Q, takes the icon away too. The backups go on.
- "About ResticBar" shows the version. Every version that is installed has a number of its own.

## It shows errors from the Mac's side

- A run that failed, with the reason:
  - files that couldn't be read, by name. restic still stores a backup of everything else, and that backup is listed;
  - a repository that stayed locked;
  - a wrong password;
  - no repository at the address;
  - a folder of the set that isn't there, or a backup without a file in it;
  - a destination that wasn't reached, or any other failure, in restic's own words. restic keeps trying to reach the destination for about 15 minutes before it gives up.
- **Apple's own files that macOS keeps closed aren't a failure.** macOS closes some files to every program but the one that made them, and others to everybody at times: as tested, while the screen is locked. restic can't read those, whatever its access. Such a file doesn't count as a failure when all of this holds: restic was refused when it opened the file (`operation not permitted`); it is a file under `~/Library`; a folder on its path below `~/Library`, or its own name, starts with `com.apple.` or `group.com.apple.`, or it is inside a folder that the settings list as Apple's own; and macOS gives its data protection class as 1, 2 or 6.
  - These files show in a plain line of their own. Details lists them by name, with restic's words and the class. The icon doesn't change, and there is no notification and no Pushover message.
  - A run in which only such files couldn't be read is a good run. A run with other unreadable files as well is a failure for those alone, and its message says how many of Apple's own were left out besides.
  - Every other unreadable file is a failure: a file of such a class with no such name on its path and in no listed folder, such a file outside `~/Library`, a file without permission, a folder that can't be listed.
  - Whose a file is, is told by the name alone: macOS doesn't say who made a file. A file of such a class below any folder called `com.apple.…` counts as Apple's own, also inside another app's folder, where macOS itself keeps such folders.
  - The line is about the set's last finished run.
- Missing Full Disk Access is said as that, not as thousands of unreadable files. restic isn't started for that run.
- Settings that are missing or wrong are said as that, with what is wrong. No set is backed up until they are fixed.
- **A keychain that doesn't give the repository's address or password** is a failure of its own: `Home: no password from the keychain`. Details says why: the keychain is locked, the item isn't there, or macOS refused it, as it does when the app was replaced and its keys weren't saved again. restic isn't started for that run.
  - The app never lets macOS ask the owner for the keychain's password: a backup that waits for an answer at night would hang. A keychain that doesn't answer within 20 seconds counts as one that refused.
  - Pushover's keys are in the same keychain. So this failure shows on the Mac, and the message for the phone waits until the keys can be read again.
- A failure shows in the icon, as a macOS notification, and as a [Pushover](https://pushover.net) message on the phone.
  - With no Pushover keys in the settings, no message is sent.
  - The Pushover message is sent also while the menu bar item is quit. The notification then appears when the menu bar item is opened again: of the messages it missed, the newest of each set.
  - A click on a notification about a backup opens Details for it: what failed or is late, or that it is over by now. That holds also when the click is what starts the menu bar item. A notification about a click that did nothing is about no backup, and a click on it opens nothing.
  - A message that couldn't be sent is tried again at every start of the background program, also during a pause, by whichever set starts first. Of the messages that wait, the phone gets the newest of each set, and one that is older than 7 days is dropped. A message carries the time of the event.
  - While a message for the phone waits, the menu says so in a plain line.
  - The phone's message has none of restic's own words: they can hold the repository's address and its login name, and the message leaves the Mac. For a failure that only restic's words describe, the phone says that the backup failed and that the words are in the menu.
  - A message that Pushover refuses, as with a wrong key, isn't sent again until one of Pushover's keys is saved anew, or for a day. Pushover asks for that.
  - Wrong settings are the exception: they can't reach the phone, because the settings say whether there is Pushover at all. The menu shows wrong settings at once, since the menu bar item reads the settings itself, and each set that tries to run meanwhile is reported once. The good run after them does reach the phone, as "Backing up again".
- A failure that lasts is reported once, not at every run, and once more when a run is good again.
  - After wrong settings were fixed, a failure of another kind is reported once more.
  - One exception: a failure that was reported as "some files couldn't be read", where a backup was still stored, is reported once more if a later run stores nothing at all. Otherwise one file that can never be read would hide every later failure of that set.
- A problem stays in the menu until the set's next good run. After Full Disk Access was granted, "Back Up Now" clears it.
- A cancelled run isn't a failure. Neither is a run that a restart of the Mac cut off. But the gap that such a run leaves is noticed: while no other run ends after it, the set becomes overdue.
- If notifications aren't allowed for the app, the menu says so in a plain line, and Details has a button that opens the page in System Settings.

**What it can't report:** that it isn't running at all. An overdue backup is only noticed while the menu bar item runs. Something outside the Mac should watch that new backups keep arriving, such as an alert on the repository's side. Nor that a program keeps real data in a file that macOS keeps closed: no backup can read it, and only the menu's line names it.

## It shows results from the server's side

- Jobs on the repository's side, such as a cleanup, a test restore and a full read, can each report to a check on a [Healthchecks](https://healthchecks.io) server. The settings name the checks. The app reads their results from Healthchecks with a read-only key, and shows for each whether it passed and when. It never logs in to the server.
- The menu has one line for them: "Server: checks passed", with the time of the newest report, or how many of them passed. Details lists each check with its state and the time of its last report.
- A check that Healthchecks calls down is a problem, with a line of its own: its job reported a failure, or its report is overdue past its grace time. So is a check the settings name that Healthchecks doesn't list. A check inside its grace time, one that never reported and a paused one are said in Details and aren't problems.
- The app sends no notification for any of this: Healthchecks sends its own.
- The background program asks Healthchecks, since only it can read the key. The menu bar item has it ask at its own start, every 15 minutes, when the menu opens, and when that part of the settings changes. When it can't be asked, the last answer stays, and a plain line says since when there is none. That is no problem for the icon.

## Cancel

- **Cancel Backup** stops the running backup, and any set that waits for its turn. That is safe: a cancelled run saves no backup, and the next one reuses what was already sent.

## Pause

- **Pause** stops the backups for a number of days. The menu offers a few lengths, from the settings, and "Other…", which opens a small window with a field for any other. It says when backups would start again. A pause is whole days, from 1 to 365, each 24 hours from the click.
- A run that has started when a pause starts goes on to its end, a waiting one included. Cancel is what stops it.
- A pause ends by itself, and can be ended early by hand. While a pause is on, "End Pause" stands in place of "Pause For", "Back Up Now" isn't offered, and the menu says when the pause ends.
- A pause lasts through a restart of the Mac.
- When a pause ends, every set is backed up right away. If it ends by itself while the menu bar item isn't running, that happens at the next scheduled start of any set. While the settings are wrong, "End Pause" ends the pause and nothing is started.
- A pause also sets a silence in [Grafana](https://grafana.com), for the alerts the settings name. That is for an alert that fires when no new backup has arrived for a while. The silence ends a little after the pause, by a margin from the settings, so the first backups have arrived before the alert looks again.
- Ending the pause early shortens the silence to the same margin. It doesn't remove it at once.
- After any end of a pause the alert stays silent for the margin: also when the pause never had a silence, because Grafana wasn't reached while it was on.
- If Grafana can't be reached when a pause starts, the menu says "The alert isn't silenced", and the app keeps trying. After a request whose answer never came it first asks Grafana for two minutes whether the silence was made after all. If a silence can't be shortened, ended or found again, it says "The alert's silence isn't as it should be", and keeps trying until that silence's own end. Both are problems, with the reason in Details. While the pause is on, the icon still shows the pause.
- No silence stands without the app knowing of it. Before it asks Grafana for one, it notes that; if the answer never comes, it later asks Grafana for a silence with that comment, and makes no other until it knows. That needs a token that may list silences.
- The silence's comment names the Mac by the settings' host name, and says until when.
- A silence is made for the alerts and the Grafana that the settings name at that time. If those change during a pause, the pause has to be ended and started again.
- Without Grafana in the settings, a pause only stops the backups.

## It lists the backups

- A window with every backup the repository has under the settings' host name: its time, its set, and what it stored.
- Not in the first version: browsing a backup and restoring from it.

## It reads a backup and restores from it

The background program can do what a window for getting files back needs. The window isn't built, so for now these are commands for a terminal.

- **It reads a backup:** what is in a folder of it; everything whose name holds a text, without regard to case or to how an accent is written; each version of one file that the backups hold; what is new, changed and gone from one backup to another; and one file's content, into a new file. None of these waits while the repository is locked. A search ends at 5,000 hits in a backup, and says so.
- **Before a restore it says what would happen:** how many files are missing on the Mac, are there unchanged, or are there and different, with the names of those; what is there and not in the backup; and what it will leave alone.
- **A restore brings back what is missing.** Into a new folder it restores everything that was selected. Into a folder that exists it restores what isn't there.
- **It replaces a file only when it is told to, by name,** and only if a backup that is named with it holds that file exactly as it is on the Mac now: the same size, the same date of last change, and nothing else about it changed since, its tags and permissions included. A file that doesn't pass is left alone and named.
- **In a folder that exists no file is ever half written.** The files are restored beside it first and checked there, and then each is moved to its place in one step. A restore that is stopped leaves each file as the old one or the new one. In a new folder a restore that is stopped can leave a file half written.
- Files that were restored are compared with the backup.
- A folder that exists keeps its permissions, its tags and its dates, but for the date that it was last changed when something is put into it.
- While a restore runs, the Mac is kept awake on mains power. While the repository is locked, it waits as long as a backup would. One restore runs at a time.

**It never:**
- removes a file, a link or a folder of the owner's, other than the version of a file that it replaced, which the named backup holds. A version that can't be recognised as that one any more is kept, and the restore says where. From then on nothing in that folder is removed but that version;
- restores over something of another kind, such as a file where the backup has a folder. That is left alone, with everything below it, and named. So is a link that is there and points elsewhere;
- restores into `~/Library`, or over a folder that holds it: apps keep the files there open, and an old one beside newer ones does harm;
- starts a restore whose dry run names anything but what was selected.

**Limits:**
- restic doesn't store a file's creation date, its locked and hidden flags, or access control lists, and it doesn't give a link its date back.
- A program that has a file open while it is replaced goes on writing into the old version. What it writes after the last look is lost.
- A file with a second name (a hard link) is replaced under the one name.
- A folder that exists needs a disk that can move a file without overwriting and exchange two files in one step, as Apple's own format can. On any other disk only a new folder can be restored to.
- A search, a file's versions and a comparison don't see a folder that restic can't load, and then say that they are incomplete.
- A comparison goes by content. It doesn't name a file whose tags, permissions or date alone changed, or a link that points elsewhere.
- Two files of a backup whose names differ in a way that the Mac's disk doesn't tell apart, such as `a.txt` and `A.txt`, aren't restored together: both are named as failed.

## The settings window

"Settings…" in the icon's menu opens it, and Command-comma while that menu or one of the app's windows is open. It opens in the middle of the screen, and stays on it as a whole when another pane makes it higher. It has three panes. Its title is the pane's name, and it opens with the pane that was shown last.

| Pane | What can be changed |
|---|---|
| General | whether the app opens at login; the lengths that a pause offers; how long a backup waits for a locked repository; the repository's address and password, and the name the backups are stored under. The path to restic is only shown |
| Backups | the sets, in a list: one can be added or removed, and for each its name in the menu, its folders, its schedule, what is excluded, and whether files that are only in iCloud are skipped |
| Services | for Healthchecks, Grafana and Pushover: on or off, the address, the checks' names, how long the alert stays silent after a pause, and the keys. Which alerts a pause silences is only shown |

- **When a change counts.** A switch and a pop-up count at once, a text field when it is left, or when the window closes or the app quits. The repository's fields count together, with "Save" below them, since they are tried together first. A schedule, folders and what is excluded are in sheets of their own. A service that isn't set up yet is filled in first and saved when it is switched on. A few values of one kind, such as the lengths of a pause or the names of checks, are a list with + and −.
- **Nothing is saved that the app would refuse.** The reason stands beside the field.
- **While a backup runs or waits,** folders, schedules, the repository, adding and removing are dimmed. A changed schedule is loaded into launchd at once, and only that set's job.
- **Schedules:** every hour, every 2, 3, 4, 6, 8 or 12 hours, or every day. Another one that an installer saved is shown and stays until one of these is picked.
- **A new address or password is tried first:** restic opens the repository with it. If it has no backups under this Mac's name, the window says so, and "Save Anyway" saves it. Closing the window with changes that aren't saved asks first. 
- **The saved address, password and keys are shown,** in the fields where they are changed, each password and key as dots until the eye beside it is clicked. The login that is in the address of a REST server has fields of its own. They are read from the keychain while the window is open, and the background program gives them to ResticBar alone: any other program that asks gets nothing.
- **Another folder or another name starts a history of its own.** The next backup reads every file again. Earlier backups stay in the repository, under their old folders or name. The window says so before it saves.
- **What is excluded** stands in two lists, each with its own + and −: "All Backups", which every set uses, and one for the set itself, also when nothing is in it yet. A list that only some sets use has their names. A new set gets what is excluded from all, and an empty list of its own. An entry is a file or folder that was chosen, or a pattern in restic's form. Beside each stands how much space it takes, measured while the list is open. A click on a column's heading sorts by the name or by the size, and a second one turns it around. That is for reading only: the lists keep the order they have.
  - An entry that restic can't read is refused, and so is one that would leave a backup empty.
  - After an entry was taken off, the window says how much more the next backup gets, and whether there are files that can't be read, or can't be while the screen is locked, which make a backup fail.
- **Removing a set** needs another one to be left. Its backups stay in the repository. If another set leaves that folder out, the window says that nothing backs it up any more.
- **A service that is switched off keeps its values and its key,** so it can be switched on again, until an installer that has it off runs. While a pause's silence is still being looked after, Grafana can't be changed: the app would lose the silence it has there.
- With wrong settings, or none, the window shows what is wrong and nothing can be changed.

## Permissions

- **Full Disk Access** is granted to the app, once, by the owner in System Settings. macOS has no way to grant it from a script. The background program has the app's access, and restic inherits it from the background program. So a new version of restic changes nothing, and nothing has to sign restic.
- Nothing may rest on a permission that an older macOS carried over. After a macOS update, the owner can remove the grant and give it again, and that has to be enough.
- **Notifications** are allowed once by the owner, when macOS asks at the menu bar item's first start. That works for an app signed with a self-signed certificate.
- **Local Network** isn't needed as long as every address in the settings is reached through a VPN or is on the internet: the repository, Healthchecks, Grafana and Pushover. An address on the local network is in "After the first version".

## Settings

- The settings are in the Mac's preferences, under the app's identifier: where restic is, the name the backups are stored under, the sets with their paths, schedules and what is left out, the folders that count as Apple's own besides those the app knows by name, the lengths a pause offers, and the addresses of Healthchecks and Grafana.
- Only the background program saves them. An installer hands it all of them, the settings window one change at a time. It checks them first and saves only when nothing is wrong. So wrong settings never replace right ones.
- The addresses of Healthchecks and Grafana are `https`. A key never follows a redirect to another address.
- A value is the one that was saved last, by an installer or in the window. So each run of an installer puts its own values back, says which, and takes away a set that was added in the window. What was changed since the last install can be printed, so that it can be taken over there. No secret is in that.
- Passwords and keys are in the Mac's login keychain. The settings hold none of them.
  - Only the background program reads them. macOS ties each to the exact build that saved it. So an installer has the new build save them again after every install, and an app that was replaced any other way can't back up.
  - What that is good for: no program can read a key by opening a file, and a copy of the home folder holds the keys only inside the keychain's own encrypted file.
  - What it doesn't do: it doesn't stop a program that already runs as the Mac's user. That can call the background program itself, put another restic in the place the settings name, or change an address in the settings.
- A service that is left out of the settings switches its feature off: no Pushover messages, no results from the server's side, no silence with a pause.

## What it doesn't do

- It doesn't write or check backups itself. restic does.
- It doesn't clear out old backups or test them. That is the repository's side.
- It doesn't detect travel, locations or networks by name.
- The first version has no restore window, and one address for the repository.
- It doesn't make a repository. `restic init` does.
- It doesn't keep the schedule with timers of its own. launchd does.
- It isn't notarized or sold.

**What would make it a failure, even if it works:**
- a backup that stops without anyone hearing of it;
- two schedulers for the same backup at once, this app and another tool;
- a permission that only holds because an older macOS granted it;
- an app bundle put together by hand, where Xcode should build it;
- more small tools around it again: wrappers, hooks and scripts it needs in order to work.

## After the first version

Each gets a specification of its own first. Their order isn't decided.

### Set it up without an installer
- The first start asks for what is needed: where restic is, the repository, the first set. It can make a new repository.
- What the repository's side has to know of a set, for its cleanup, its test restore and its alerts, is set up in one go with the set. Today a set that is added or moved in the app isn't known there.

### Alerts that aren't tied to Grafana
- What a pause silences, and where a failure is reported, can be something else than Grafana and Pushover.

### The backups over the local network
- Before a run the app checks whether the repository's direct address answers. If so it uses that, and otherwise the address through the VPN. The app knows nothing about travel or locations.
- The check has to prove that the right server answers, not only that something does. No login is sent before that. On another network with the same address range, the Mac would otherwise hand the server's login to whatever sits at that address.
- The status then shows which path the last backup took.
- This needs macOS's Local Network permission. Apple says it is recorded for an app and covers a program the app starts, but only promises that macOS tracks it reliably for an app signed with a certificate from Apple. So this starts with a test of its own: that the direct address is reached once the app is allowed, and that this lasts through a new restic and a rebuild of the app.
- The fallback is macOS's system-wide setting `AllowedEthernetLocalNetworkAddresses`, and its twin for Wi-Fi, set by the installer. Every program on the Mac may then reach those addresses, and it takes one restart.
- The repository's server then has to answer on the local network as well.

### A restore window
- Browse a backup, search it, and restore from it. What the background program does for it is in "It reads a backup and restores from it".
