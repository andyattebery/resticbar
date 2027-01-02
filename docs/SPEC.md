# ResticBar: what it does

ResticBar is a menu bar app for macOS. It runs [restic](https://restic.net) backups on a schedule, shows what they are doing, and says what went wrong. restic writes and checks the backups. ResticBar starts restic, watches it and reports.

**The goal: ResticBar stands on its own.** Anyone who uses restic on a Mac should be able to use it. An installer, such as a playbook, is one way to configure it, and never needed.

**The rule that keeps it so:** ResticBar knows this Mac and the restic repository. It sends reports out, and reads or controls no other system. What else should happen around a backup belongs to whoever gets the report, or to a script of the owner's.

It isn't there yet. What is still missing:
- A Mac without settings gets its first ones from an installer. From then on nearly everything can be changed in the app.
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
| It tells a URL of each successful backup | yes |
| Cancel | yes |
| Pause, with a script of the owner's | yes |
| The window with the backups: every backup, its folders, a search by name, a look at a file, and a restore into a new folder | yes |
| It reads a backup and restores from it, in the background program | yes |
| It has a settings window | yes |
| It can be set up without an installer | no |

A change that builds a part changes its row.

## Words

- **Repository:** the restic repository the backups go to. The app has one.
- **Set:** paths that are backed up together, on a schedule of their own. Two sets are usual: the home folder every hour, and one folder that changes a lot once a day. All sets go to the same repository under the same host name, and are told apart by their paths.
- **Settings:** everything that belongs to a particular Mac: the name its backups are stored under, the sets, and the pause script. They are in the Mac's preferences, under the app's identifier. An installer saves them, and so does the settings window. Nothing about a particular Mac or network is in the app itself.
- **Secrets:** the repository's address, which can hold a login, its password, and Pushover's two keys. They are in the Mac's login keychain. An installer or the settings window hands them over, and only the background program saves and reads them. It hands them to the settings window, so that the owner can see them.
- **Ping URL:** an address that a set calls after each successful backup.
- **Pause script:** a program of the owner's that is run when a pause starts and when it ends. It is no part of the app.
- **Installer:** whatever puts the app in place and hands it settings and secrets, such as a playbook. There needn't be one.
- **Background program:** what macOS's launchd starts when a set is due. It runs restic.
- **Menu bar item:** what the owner sees and clicks.

## It runs the backups

- launchd starts the background program for each set on the set's schedule, for example at every full hour, or every day at 12:30. launchd keeps the schedule, so a run missed during sleep is made up at the next wake. The app has no timers of its own for this.
- A set's schedule can be empty. launchd then never starts that set by itself: it is backed up when the owner clicks "Back Up Now", and when a pause is ended or noticed to be over. That is for an installer that puts the app in place before it takes the schedule over from another tool. While every schedule is empty and the menu bar item is quit, nothing starts the background program: a pause that runs out isn't noticed, and a message for the phone isn't tried again, until the menu bar item runs or a set is started. The menu has a plain line for each set without a schedule: `Home: backs up manually`.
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
- The window with the backups restores into a new folder, and so do the commands of "It reads a backup and restores from it" in a terminal. From that folder the owner puts a file back where it was, in Finder.
- restic gets the address and the password from the background program directly: neither is in a file, in restic's arguments or in its environment.
- It works where the login keychain is open, as in a terminal on the Mac itself. Over ssh the keychain is usually locked, and the command is refused.

## It shows the status

A menu bar item with a menu, and windows behind it:

```
 ◉   the icon: idle · backing up · problem · paused
┌─────────────────────────────────────────────────────────┐
│ ⚠ Home: 2 files couldn’t be read…                       │
├─────────────────────────────────────────────────────────┤
│ Backing up Home: 42%, about 3 minutes left              │
│ Cancel Backup                                           │
│ Pause For                                            ▸  │  1 Day · 3 Days · 7 Days · Other…
├─────────────────────────────────────────────────────────┤
│ Latest Backup                                 (heading) │
│ Home: today at 3:00 PM                                  │
│ Containers: today at 12:30 PM · waiting                 │
│ Browse Backups                    (window)              │
│ Unfinished restore…               (window)              │
├─────────────────────────────────────────────────────────┤
│ Containers: backs up manually                           │
├─────────────────────────────────────────────────────────┤
│ About ResticBar                                         │
│ Settings…                                   ⌘, (window) │
│ Quit ResticBar                              ⌘Q          │
└─────────────────────────────────────────────────────────┘
```

- It is a Mac menu: a click on an item closes it, "Pause For" has a submenu, and a line that can't be clicked is grey. A line that can be clicked and ends in "…" has more behind it, in a window or an alert. In a grey line it says that something goes on, as `Preparing to back up Home…` does in Time Machine's menu. "Browse Backups" has none, since it needs nothing more: as Time Machine's own item for its window.
- Its order: a problem first, when there is one; then what goes on now, with what stops or starts it; then the last backups, with the window for all of them, and directly below that the one line about a restore, with "Cancel Restore" while it runs; then what is no problem and still asks for a look.
- **A line is there only when something follows from it.** How a restore ended isn't said in the menu once the owner has seen it. On most days the menu has neither a problem nor one of the plain lines.
- While a backup runs: which set, the percentage, up to 99, and the time left, as restic reports them. When files have grown since restic counted them, it has no time left to show. A set that waits for another says so on its own line.
- For each set, under the heading "Latest Backup": when that was. The time is the repository's own: the newest backup it lists for the set. The app asks after every run. If the repository couldn't be asked then, and the Mac has had a good backup since the repository last answered, the line shows the time of that one, by the Mac's own record.
- Times and dates follow the Mac's own format: `today at 3:00 PM`, or `today at 15:00` where 24-Hour Time is turned on in System Settings, and `Dec 31, 2025 at 8:34 AM` or `31 Dec 2025 at 08:34` for a day more than six days away. The words around them are English. That holds for the menu, the windows and the messages. Only the name of a folder that a restore makes has a fixed form, `2026-01-05 15-04`.
- "Back Up Now" stands in place of "Cancel Backup" while no set runs or waits. It backs up every set, one after the other.
  - It can't be clicked while the settings are wrong, while launchd has no job for any set, or while the background program is still finishing its last run: launchd would start nothing then.
  - A few seconds after a click, the menu says so if a set shows no sign of having started. macOS can accept a start and still refuse to launch the background program. The click has closed the menu, so a click that did nothing, on "Back Up Now", on a duration of a pause or on "End Pause", is also said in a notification. The menu's line goes once that backup shows a sign of having started after all, or once the pause is on, or over; or with the next such click.
- The icon shows one state: backing up, else paused, else a problem, else idle. Each has a shape of its own. VoiceOver says it too: "ResticBar, backing up". What the problem is, is in the menu, and a click on it leads to what can be done about it ("What a problem opens").
- **A backup that is overdue is a problem:** `Home: backup overdue`. A set's next backup is due at the first start of its schedule after its last run ended, and not before the schedule's longest gap has passed since that end: an hour for a set that runs every hour, a day for one that runs daily. When that time has passed, no run has ended since, and the Mac has been awake for 90 minutes since the menu bar item first saw it, the set is overdue. A shorter wait could be wrong just after the Mac wakes: launchd makes up for a missed start then.
  - A run that is cut off, by a restart or a crash, or that finds wrong settings, is no end of a backup. A cancelled one is. A new or changed schedule counts from the time its job was written.
  - It isn't said during a pause, of a set without a schedule, or where the menu already says why nothing starts: wrong settings, a set that isn't scheduled, background activity that is turned off. After any of these the 90 minutes begin again, as they do when the menu bar item is opened.
  - It isn't said while a run of the set is live, or waits for its turn. So a run that hangs isn't overdue.
  - It comes once as a notification on the Mac, and not on the phone: the menu bar item finds it, so nobody does while that is quit. The set's next finished run clears it, a cancelled one too.
- When the backups can't start, the menu says why, and that is a problem:
  - a set is "not scheduled": launchd has no job for it. A click on it opens the settings window, which can load it. That is another thing than a set that "backs up manually": no clock starts its job, which is a plain line and no problem. A set can have both lines;
  - a set's "new schedule not applied": launchd has another schedule than the settings, as when the app was quit while a new one was saved. A click on it opens the settings window, which can try again;
  - "Background App Activity is turned off": a set's job was turned off in System Settings' Background App Activity list, where the jobs are listed under the background program's name. The alert behind the line has a button that opens that page. launchd has no such job until it is turned on again; macOS then loads it again by itself.
- The menu bar item opens at login. A setting turns that off. If the owner turns it off in System Settings instead, that stands.
- While a pause is on, the first line says until when, and "End Pause" stands in place of "Pause For" and "Back Up Now".
- **While one of its windows is open, ResticBar is in the Dock and has a menu bar,** as other apps have, also while that window is minimised. With no window open it is only the icon in the menu bar. An alert alone doesn't bring it there. Quit, from any of its menus or with Cmd-Q, takes the icon away too. The backups go on. Cmd-Q and Command-comma also work in the icon's open menu.
- **Opened again while it runs,** from Spotlight or Finder, the app opens the window "Backups", unless one of its windows is there already: macOS hides icons in the menu bar when it runs out of room.
- "About ResticBar" shows the version. Every version that is installed has a number of its own.

## It shows errors from the Mac's side

- A run that failed, with the reason:
  - files that couldn't be read, by name. restic still stores a backup of everything else, and that backup is listed;
  - a repository that stayed locked;
  - a wrong password;
  - no repository at the address;
  - a folder of the set that isn't there, or a backup without a file in it;
  - a server that wasn't reached, with why: `The repository can’t be reached: connection refused.` restic keeps trying for about 15 minutes before it gives up;
  - any other failure, in restic's own words.
- **Apple's own files that macOS keeps closed aren't a failure.** macOS closes some files to every program but the one that made them, and others to everybody at times: as tested, while the screen is locked. restic can't read those, whatever its access. Such a file doesn't count as a failure when all of this holds: restic was refused when it opened the file (`operation not permitted`); it is a file under `~/Library`; a folder on its path below `~/Library`, or its own name, starts with `com.apple.` or `group.com.apple.`, or it is inside a folder that the settings list as Apple's own; and macOS gives its data protection class as 1, 2 or 6.
  - These files show in the settings window, with what else belongs to the set: a row "Skipped" that is there only when there are some, as `2 protected macOS files`, with a button that opens a sheet. There they stand in a table, each with its name, its folder and why it was skipped: `Only for the app that created it` or `Unavailable while the Mac is locked`. The menu doesn't have them, the icon doesn't change, and there is no notification and no Pushover message.
  - A run in which only such files couldn't be read is a good run. A run with other unreadable files as well is a failure for those alone, and its message names only those.
  - Every other unreadable file is a failure: a file of such a class with no such name on its path and in no listed folder, such a file outside `~/Library`, a file without permission, a folder that can't be listed.
  - Whose a file is, is told by the name alone: macOS doesn't say who made a file. A file of such a class below any folder called `com.apple.…` counts as Apple's own, also inside another app's folder, where macOS itself keeps such folders.
  - The row is about the set's last finished run.
- Missing Full Disk Access is said as that, not as thousands of unreadable files. restic isn't started for that run.
- Settings that are missing or wrong are said as that, with what is wrong. No set is backed up until they are fixed.
- **A keychain that doesn't give the repository's address or password** is a failure of its own: `Home: keychain couldn’t be read`. The alert says why: the keychain is locked or didn't answer, the item isn't there, or macOS refused it, as it does when the app was replaced and its keys weren't saved again. restic isn't started for that run.
  - The app never lets macOS ask the owner for the keychain's password: a backup that waits for an answer at night would hang. A keychain that doesn't answer within 20 seconds counts as one that refused.
  - Pushover's keys are in the same keychain. So this failure shows on the Mac, and the message for the phone waits until the keys can be read again.
- A failure shows in the icon, as a macOS notification, and as a [Pushover](https://pushover.net) message on the phone.
  - With no Pushover keys in the settings, no message is sent.
  - The Pushover message is sent also while the menu bar item is quit. The notification then appears when the menu bar item is opened again: of the messages it missed, the newest of each set.
  - A click on a notification opens what a click on the menu's line about that backup would, as things are now. When that is over by now, the window "Backups" opens, with the newest backup on top. That holds also when the click is what starts the menu bar item. A notification about a click that did nothing is about no backup, and a click on it opens nothing.
  - A message that couldn't be sent is tried again at every start of the background program, also during a pause, by whichever set starts first. Of the messages that wait, the phone gets the newest of each set, and one that is older than 7 days is dropped. A message carries the time of the event.
  - The menu has a plain line about a message for the phone that hasn't been sent in two cases only: Pushover refused one less than a day ago, or none has got through for a day, also when newer messages have taken the place of older ones meanwhile. What a message is about is in the menu anyway.
  - The phone's message has none of restic's own words: they can hold the repository's address and its login name, and the message leaves the Mac. For a failure that only restic's words describe, the phone says that the backup failed and to see ResticBar on the Mac.
  - A message that Pushover refuses, as with a wrong key, isn't sent again until one of Pushover's keys is saved anew, or for a day. Pushover asks for that.
  - Wrong settings are the exception: they can't reach the phone, because the settings say whether there is Pushover at all. The menu shows wrong settings at once, since the menu bar item reads the settings itself, and each set that tries to run meanwhile is reported once. The good run after them does reach the phone, as "Backup succeeded".
- A failure that lasts is reported once, not at every run, and once more when a run is good again.
  - After wrong settings were fixed, a failure of another kind is reported once more.
  - One exception: a failure that was reported as "some files couldn't be read", where a backup was still stored, is reported once more if a later run stores nothing at all. Otherwise one file that can never be read would hide every later failure of that set.
- A problem stays in the menu until the set's next good run. After Full Disk Access was granted, "Back Up Now" clears it.
- A cancelled run isn't a failure. Neither is a run that a restart of the Mac cut off. But the gap that such a run leaves is noticed: while no other run ends after it, the set becomes overdue.
- If notifications aren't allowed for the app, the menu has "Turn On Notifications…", which opens the page in System Settings. That is no problem for the icon.

### What a problem opens

| The problem | What a click on it opens |
|---|---|
| Files couldn't be read | the window with those files ("The files that couldn't be read") |
| The repository is locked, the server wasn't reached, or restic failed in another way; the keychain is locked or didn't answer | an alert, with "Back Up Now" |
| A backup is overdue | an alert that says when it was due, with "Back Up Now" |
| The repository's password is incorrect, there is no repository at the address, or the keychain doesn't have the password or the address, or refuses it | an alert, with "Open Settings…", which opens General |
| A folder of the backup is gone, or the backup has no file in it | an alert, with "Open Settings…", which opens Backups at that backup |
| The pause script failed | an alert, with "Open Settings…", which opens General |
| No Full Disk Access, or background activity is turned off | an alert, with "Open System Settings…", which opens that page |
| The settings are wrong | the settings window, which says what is wrong and how it is put right |
| A backup isn't scheduled, or its new schedule isn't applied | the settings window at that backup, which has "Try Again" |

- **An alert** is macOS's own. Its title says what happened, as `“Home” couldn’t be backed up.`, and its text why, in one sentence, as `The repository is locked.` Where only restic's words say why, it has those, up to 600 characters, and the log has the rest. Both can be selected and copied. Since when a backup fails isn't in it: "Latest Backup" in the menu says when the last one was.
- It has the button for the next step, which Return takes, and "Cancel", which Esc takes.
- **Where nothing can be done at the moment it has "OK" alone.** "Back Up Now" can't work while a pause is on, while a backup runs or waits, or while launchd has no job for that backup.
- When it is closed and nothing else opens, the app that somebody was in is in front again, and what is typed goes there.
- There is one alert at a time. While it is open, the app's windows and menus wait for its answer, as in any Mac app. A click on a notification closes it and opens what that one is about. Backups and restores go on, and it holds up no logout and no restart.

### The files that couldn't be read

```
┌──────────────────────────────────────────────────────────────┐
│ ● ● ●  Home Backup                       [folder] [Exclude ⌄] │
│        11 files couldn’t be read                             │
├──────────────────────────────────────────────────────────────┤
│ Latest Backup  today at 6:20 PM, without these files         │
│ Failing Since  today at 2:50 PM                              │
├──────────────────────────────────────────────────────────────┤
│ Name ▴         │ Folder                │ Reason              │
│ archive.zip    │ ~/Documents           │ Permission denied   │
│ store.sqlite   │ ~/Library/…/Caches    │ Input/output error  │
└──────────────────────────────────────────────────────────────┘
```

- **The table** has a row for each file, with its name, its folder and restic's reason. For a file that macOS keeps closed the reason is `Only for the app that created it` or `Unavailable while the Mac is locked`. A click on a heading sorts by it, and a second one turns the order round. The columns can be made wider, and their widths are remembered. A name or a folder that is too long is cut in its middle, and its tooltip has all of it. The first 500 files have a row, and the last line says how many more there are: `and 4,712 more`.
- Several rows can be selected. Copy takes their whole paths.
- **"Show in Finder",** the button with the folder, shows the selected files in their folder. For files of several folders it is dimmed, since each folder would open a window. For a file that is gone it shows the folder.
- **"Exclude"** is a menu with what can be excluded, by the selected files: these files; their folder, when they are all in one; and every file of their kind, when their names end alike, in that folder or, for files of several folders, in the whole backup. Each choice opens the list `Excluded from Home` that the settings window has, with the new entries in the backup's own part of it, selected. There an entry can be edited into any pattern, and more can be added. Nothing is changed before "Save". A folder that the backup itself starts at isn't offered: without it nothing would be left.
- **What is excluded by now isn't in the table,** and the line beneath the title says how many that is: `11 files couldn’t be read, 6 now excluded`. When it is every file, the table says `All Files Excluded`.
- **The window stays current.** A good backup empties it: `No Unreadable Files`. A later failure of another kind, such as a locked repository, stored no backup, so the files of the latest one stay.
- There is one window for all backups, with the one that was clicked last. While its sheet has entries that aren't saved, a click on another backup's line only brings it to the front. Both commands are also in the File menu, where they are grey while nothing is selected, and in the menu of a right-click on a row, which leaves out what doesn't apply.
- It opens at 720 × 400 points in the middle of the screen, and later at the size and place it was left, also after a quit.

**What it can't report:** that it isn't running at all. An overdue backup is only noticed while the menu bar item runs. Something outside the Mac should notice when successful backups stop: the ping URL is for that. Nor that a program keeps real data in a file that macOS keeps closed: no backup can read it, and only the settings window and the log name it.

## It tells a URL of each successful backup

- Each set can have a **ping URL**. After each successful backup the background program sends one request to it, and at no other time: not when a backup starts, fails or is cancelled, and not while a pause is on.
- That is what a monitor needs that raises the alarm when the pings stop, such as [Healthchecks](https://healthchecks.io), Uptime Kuma or Dead Man's Snitch. So the owner hears of it also when the Mac is off, or when ResticBar is gone.
- Each set has a URL of its own. With one for two sets, the one that runs every hour would hide that the other has stopped.
- The request is a `GET`, and the address is `https`. It can have a query. A redirect isn't followed, and counts as a failure.
- It is the last thing that a run does, and takes 20 seconds at most. Whether it works changes nothing about the backup. A ping that failed isn't tried again: the next successful backup sends the next one.
- **When the last ping failed,** the settings window says so below the field, with the reason: `Last ping failed: server returned 404`. The menu doesn't say it: whoever waits for the ping does. Healthchecks answers an address without a check with 200 and the words "OK (not found)". That counts as a failure too: `check not found`.
- Whoever knows a ping URL can send pings to it. So it is in no log, no state file, no error and no notification. It is in the settings, and `settings changes` prints it with them.

## Cancel

- **Cancel Backup** stops the running backup, and any set that waits for its turn. That is safe: a cancelled run saves no backup, and the next one reuses what was already sent.

## Pause

- **Pause** stops the backups for a number of days. The menu offers a few durations, from the settings, and "Other…", which opens a small window with a field for any other. It says when backups would start again. A pause is whole days, from 1 to 365, each 24 hours from the click.
- A run that has started when a pause starts goes on to its end, a waiting one included. Cancel is what stops it.
- A pause ends by itself, and can be ended early by hand. While a pause is on, "End Pause" stands in place of "Pause For", "Back Up Now" isn't offered, and the menu says when the pause ends.
- A pause lasts through a restart of the Mac.
- When a pause ends, every set is backed up right away. If it ends by itself while the menu bar item isn't running, that happens at the next scheduled start of any set. While the settings are wrong, "End Pause" ends the pause and nothing is started.
- **A pause can run a script of the owner's.** That is for whatever else should know of a pause, such as an alert that fires when no new backup arrives. It can be any program. The settings name it, and ResticBar runs it twice:
  - when a pause starts, as `<script> paused 2026-01-08T15:00:00Z`, with the time at which the pause will end, in UTC;
  - when a pause ends, by itself or by hand, as `<script> resumed`. The other backups are started first.
- It is run once for each start and once for each end, and not again when it fails. One end isn't told: that of a pause which ran out and was replaced by a new one before anybody had noticed.
- It has 60 seconds. Then it is stopped, with whatever it has started. An exit code of 0 means that it worked. One that was cut off, as by a restart of the Mac, counts as failed: `The script was interrupted.`
- **When it didn't work** the menu says `Pause script failed`. That is a problem, and the alert has the last line that the script printed, or why it couldn't be run. After a pause's start it stands while that pause is on, and after a pause's end for a day. The next time the script works it goes. While the pause is on, the icon still shows the pause. When the menu bar item had the script run, there is a notification too.
- **The script doesn't get ResticBar's Full Disk Access,** and it is run only if nobody but the owner can change it: the file and its folder belong to the owner or to the system, and nobody else may write to them.
- A script that is gone stops no backup. The next pause says that it can't be found.
- When the menu bar item isn't running, the background program notices a pause's end at the next scheduled start, and runs the script then.

## The window with the backups

"Browse Backups" in the menu opens it, or brings it forward. A click on the menu's line about a restore opens it at that restore's page.

```
┌─────────────┬────────────────────────────────────────────────────┐
│ ● ● ●  [▯]  │ ‹ ›  notes            [eye]  [Restore…]  [Search]  │
│             │      Home, Jan 5, 2026 at 3:00 PM                  │
│ Home        │ Files    │ Size      │ Added     │ ID              │
│ ▾ Today     │ 686,825  │ 119.0 GB  │ 278.0 MB  │ 0123abcd        │
│     3:00 PM ├────────────────────────────────────────────────────┤
│     2:00 PM │ Name        Date Modified           Size  On This Mac │
│ ▸ Yesterday │ ▾ drafts    Yesterday at 9:12 AM        --          │
│   Sat, Jan 3│     intro.md Jan 3, 2026 at 3:02 PM    4 KB         │
│ Containers  │   plan.md   Today at 1:40 PM           11 KB  Different │
│   Yesterday │   old.txt   Jan 1, 2026 at 8:00 AM     2 KB  Missing │
│             ├────────────────────────────────────────────────────┤
│             │ Home ▸ Projects ▸ notes                   4 items  │
└─────────────┴────────────────────────────────────────────────────┘
```

- **The sidebar** has every backup the repository has under the settings' host name, in a section for each set, newest first. Backups whose paths no set has are in a section named by their paths.
  - A day with several backups is one row that opens to its hours, and stands for its newest backup. While it is open, the picked backup's own hour is the row that shows as picked, the newest's too. A day has a calendar's page with its date on it, and an hour a small clock that shows its time: an outline before noon, filled from noon on.
  - A section can be closed. Which sections and days are open is remembered, and so is the sidebar's width. The toolbar's button hides the sidebar.
  - While the results of a search of all backups show, it has only the backups with results. Beside a restore's page that lies over them it has the same, once there are any ("Search by name").
- **The toolbar** has the sidebar's button, Back and Forward as one control with a line between them, the title, "Quick Look" as the picture of an eye, "Restore…" as an ordinary button with its name, and at its end the search field.
- **The window's title** is the folder that is shown, as in a Finder window, with the picked backup beneath it. Until a folder is shown it is "Backups". Over the results of a search it is `Searching “Home”`, in Finder's words, and beneath it stands the backup that they are from, or `All Home Backups` while no backup has any.
- **What the picked backup stored** is in a band right under the toolbar, each value under its label: files, size, what was added, and its identifier, which can be copied.
- **The folders** of the picked backup are a table like Finder's list view: Name, Date Modified, Size, On This Mac.
  - Folders and files have the Mac's own pictures, as in Finder, a file's by the ending of its name.
  - As in Finder, the names are in the text's own colour and everything beside them is grey, and so is each heading but the one that the list is sorted by. "Name" stands above the names. A date is `Today at 1:40 PM`, `Yesterday at 9:12 AM` or the whole date with its time, and a size is `4 KB`, `1.3 MB` or `Zero bytes`.
  - A triangle opens a folder in place. A double-click on a folder makes it the folder that is shown, and one on a file opens it in Quick Look. "Open" (Command-O) and Command-Down do the same with the one row that is selected, and a firm press on a file with the trackpad looks at it, as in Finder.
  - After a move to a folder above, by "Enclosing Folder", Back or a click on the path, the row that leads back is selected and in view, as in Finder. Picking another backup is no such move.
  - Typing selects the row whose name begins so, by the names alone.
  - A click on a column's header sorts by it, dates and sizes with the newest and the largest first, as in Finder, and a second click turns the order round. Names sort as in Finder. What has no value in a column, as a folder has no size and most rows no word under "On This Mac", comes last whichever way the column is sorted. After a click on a header the selected row is in view, or the top of the list. The columns' widths and the order are remembered. A double-click on the line between two headings makes the column as wide as its longest value. The columns can be dragged into another order, but "Name" stays the first, as in Finder.
  - **On This Mac** compares an item with the Mac as it is now, by its path: `Missing` when nothing is there, `Different` for a file whose size or date of last change differs or where something of another kind is, and nothing otherwise. A folder is only ever `Missing`.
  - Several rows can be selected. Copy, in the Edit menu or a right-click, takes their whole paths. Closing a folder takes what was selected inside it out of the selection.
- **The path** of the folder that is shown is below the table, where Finder has its path bar, in the Mac's own path control. While one row is selected it leads on to that one, as in Finder. A click on a folder in it goes there. Too long, the folders in the middle are cut short, and its tooltip has all of it. At the end of that line is the count of the list's rows, as Finder counts them, those of folders that are opened in place too: `5 items`, or `2 of 5 selected`.
- **Flipping through time.** Picking another backup of the same set shows the same folder in that backup, with the same folders opened and the same rows selected, as far as that backup has them. If it doesn't have the folder, the nearest folder above it is shown, and a line says so. A backup of another set shows the same folder if it has it, and its own top folder otherwise. The click counts at once: Back, or a double-click on a folder, shows that folder in the picked backup, also while its first one is still being read.
- A folder that another set backs up says so in a line, with a link to that set's backup nearest in time.
- **When it opens** for the first time, it shows the newest backup of the first set, at that set's top folder. Opened again while the app runs, it shows the folder it showed last, in the newest backup of that set. If the list of backups can't be read then, or a row is clicked before it is read, the window stays with the backup it has.
- **The list of backups is read again** when the window opens, on "Reload", after a restore, and when a backup of a set has ended while the window is open. A new backup doesn't change which one is picked. If the picked one is gone, as after a cleanup, the one nearest in time takes its place, and a line says so.
- **Waiting.** Until a folder is read, what was shown stays, with a small spinner at the end of the path's line. It is there too while a search goes on and a folder is looked at. After three seconds of reading a line with a Stop button appears. Esc and Command-Period stop too, while the list shows a folder. A stop ends the reading of a folder, and the reading of the list of backups when nothing else is being read. A reading of the list that was stopped isn't started again by itself for the same backup: "Reload" reads it. Stopped before the first list was read, a line says that the backups weren't read, with "Try Again".
- **When the repository can't be asked,** a line above the table says so in plain words, with "Try Again". A locked repository, a wrong password and an address without a repository are each named as that. For anything else restic's own words stand beneath. What was read stays on screen.
- An empty folder, and a repository without backups, say so in the middle of the table.
- What was read is kept while the window is open, and nothing of a backup is kept on disk but the copies for Quick Look ("A look at a file"), which go with the window.
- The window opens at 1040 × 640 points in the middle of the screen, is never smaller than 880 × 420, and opens again at the size and place it was left, also after a quit.

**Its menu commands,** while it is in front, in Finder's places: File has "Open" (Command-O), "Close", "Quick Look" (Command-Y) and "Show in Enclosing Folder"; Edit has "Find" (Command-F), below "Select All"; View has "Reload" (Command-R) and the sidebar; Go has "Back" (Command-[), "Forward" (Command-]) and "Enclosing Folder" (Command-Up). The menu "Restore" has "Restore…" (Shift-Command-R), "Show Current Restore", and everything that a restore's page has in its toolbar: "Cancel Restore", "Resume Restore", "Show in Finder" and "Dismiss". Back and Forward go through the folders that were shown and the results of a search, not through the backups. A command that can't apply is grey, as all of Go, "Open", "Restore…" and "Quick Look" are on a restore's page. While Quick Look's window is open, its command is "Close Quick Look", as in Finder. While that window has the keyboard, the others are grey.

### Search by name

- **The search field,** at the toolbar's end, takes a part of a file's or a folder's name, and Return starts the search, or as soon as the list of backups is there. The text is taken as it is: `*`, `?` and `[` are letters like any other, and upper and lower case are alike, as are the two ways to write an accent. No name has a `/`, so a text with one finds nothing.
- **Where it looks.** Return searches the backup that is shown. With the results, and only with them, a line under the toolbar has two choices, in the style of Finder's: "This Backup" and "All Home Backups", by the set's title. A click on the other one searches there at once, and another text that is typed over the results is searched where the picked one says.
- **The results take the folders' place** as they are found: a list with the columns Name, Folder, Date Modified, Size and On This Mac. A click on a header sorts it, as in the folders' table.
- **After a search of all backups the sidebar has only the backups with results,** as they are found, below their set's title, and the list has the results of the one that is picked there. That is the newest until another one is clicked, or a result is selected or right-clicked. A click on another one shows its results, with the same rows selected, as far as it has them. A day with one such backup stands for that one. For a search of all a sidebar that is hidden shows itself, and the set's section opens. With a folder on screen it has every backup again.
- **A click on a backup stays with the search,** while its results are on screen and also when a restore's page lies over them. After a search of all backups it shows that backup's results. "This Backup" is the one that is picked in the sidebar: a click on another one searches that one for the text in the field, or shows again at once what was found in it before. The rows that are selected are selected there too, as soon as they are found.
- **What leaves the search** is an empty field, Esc, Back, "Show in Enclosing Folder", a double-click on a folder and a click on the path. The first three lead back to the folder from before the search, in the backup that was picked last, in the folders or for "This Backup": if that is another one than before, the folder shows as it was, and then as that backup has it, as after a click on it there. A click beside the results of all backups shows that one's results and picks no other.
- The set's top folder, and what is above it, isn't among the results: there would be nowhere to go on from it.
- **One backup takes seconds, all of them minutes.** The newest is searched first, alone, and then as many of the others at once as fit into an eighth of the Mac's memory and half of its cores.
- **The search goes on while a folder is looked at,** and Back brings its results back. "Stop" keeps what was found, and "Continue" goes on with the backups that are left. When a backup can't be read, the search ends with a line that says why, and "Try Again" goes on the same way.
- Return on the same text shows the results that are there, and searches only backups that have come since. The way back to the other choice searches nothing twice either.
- After Return, and after Esc in the field, the keyboard is in the list, so the arrow keys and the space bar work at once. Command-F goes back to the field.
- An empty field ends the search. What was found is kept for the same text typed again, with the choice that it was found with, until the window closes: the last search of all backups, and the last twelve of one backup. Nothing of it is kept on disk.

**What can be done with a result,** in the toolbar, the menus and a right-click:

| | Nothing is selected | One | Several |
|---|---|---|---|
| "Restore…" | grey: `Select items to restore` | from the backup whose results show | the same |
| "Quick Look" | grey | a file, from that backup. Grey for a folder and for a link | grey |
| "Open" | grey | a folder is shown, and a file opens in Quick Look. Grey for a link | grey |
| "Show in Enclosing Folder" | grey | its folder in that backup, with the result selected and in view | grey |

Below the results is the path of the one that is selected, and a click on a folder in it shows that folder in the same backup. At the end of that line is the count: `12 items`, or `1 of 12 selected`. A double-click on a folder among the results shows it, and one on a file opens it in Quick Look.

### A look at a file

- "Quick Look", the space bar or a double-click show the selected file in macOS's own Quick Look window, before anything is restored. It is for one file at a time, not for a folder or a link.
- The background program fetches the file from the backup first. The same file opens at once the next time, until the window closes.
- **It is for the file that is selected, as in Finder.** With another row, or the same row in another backup, it goes over to that file. The up and down arrow keys do that in its own window too: they go through the list behind it, or through the backups if the sidebar had the keyboard. A file has to be fetched, all of it, however big it is: so what it showed stays until the next one is there, and who goes past many files with the arrow keys fetches only the one where they rest. With a folder, a link, several rows or none selected it keeps what it has.
- The space bar closes it again, whatever is selected, and so do the eye, Command-Y and Esc in its window. However it is closed, a file that is on its way meanwhile doesn't open any more.
- The copies are in the Mac's temporary folder, which no backup reads, and only the owner can read them. They can't be written to: Quick Look can hand one to another program, and what that saved there would be lost. They are deleted when the window closes and when the app quits, and what a crash left at the app's next start.

### A restore from the window

- **"Restore…"**, in the toolbar, the menu "Restore" and a right-click on a row, is for the selected rows, or for the folder that is shown when nothing is selected. Over the results of a search it is for selected results alone. It opens a sheet on the window.
- **The sheet** says what is restored, how many files and how much, from which backup, and where to. Until the background program has counted, a spinner stands in the counts' place and "Restore" is grey. What would be skipped is listed behind a triangle. Return restores, Esc cancels.
- **The place is always a new folder,** `~/Restored/<the backup's time> <the set's title>`, as `2026-01-05 15-04 Home`, with a number behind it while a folder of that name exists. Nothing that exists is touched. A `/` or a `:` in a set's title becomes a `-`, and backups that belong to no set get `Backup`.
- **The sheet closes when the restore starts.** From then on the restore has a panel at the bottom of the sidebar, where Mail has its activity: "Current Restore", a bar, and one short line. The lines: `Preparing to restore…`, `Restoring 120 of 214 files`, `Verifying restored files…`. A count never passes its total, whatever restic reports. While restic says nothing for 10 seconds, as when the repository is locked: `Waiting since 8:31 AM`, and on the page `Waiting for the repository since 8:31 AM`. While it runs, the panel has a small button that cancels it. With the sidebar hidden, the toolbar has a button with the panel's name in its place, and the menu "Restore" has "Show Current Restore", "Show Unfinished Restore" or "Show Last Restore", by the panel's name; without a restore it is a grey "Show Restore".
- **A click on the panel shows the restore's own page** in the place of a backup's folders, as a click on a backup shows that backup. The window's title is then the panel's name, "Current Restore", "Unfinished Restore" or "Last Restore", with the restore's name beneath it. The page has what is known of the restore as labelled values at its upper left, and no sentence that describes a state: `Status`, as `Restoring 120 of 214 files`; `To`, the folder; `From`, the backup, as `Home, Jan 5, 2026 at 3:00 PM`; and `Error` after one, with restic's own words, or where there are none the plain reason, as `The repository is locked. Try again later.` A restore that was stopped before a file was written says so there, as a value. What the picked backup stored isn't shown there, and no backup shows as picked. A click on any backup, also the one that was shown before, brings the folders back, or the search whose results lie beneath the page. Esc closes the page, and what was there before it shows again: the folders, or the results of a search.
- **The page's toolbar** has what can be done with that restore, as pictures, each with its name as its tooltip: "Cancel Restore" while it runs, a square; afterwards "Resume Restore" for a restore that didn't finish, a circular arrow as Safari's downloads have it, or "Show in Finder" after a good end, and always "Dismiss", an X. The X means that alone: the restore goes from the window, and what was restored stays. "Resume Restore" shows the page, wherever it was chosen. Back, Forward and "Restore…" aren't in the toolbar on that page.
- The menu has the restore's line, and "Cancel Restore". Closing the window doesn't stop a restore. The icon doesn't change for one.
- **"Cancel Restore"** stops at once while the restore hasn't begun to write. Once files are being written, it asks first: it can be resumed later, and until then files may be incomplete.
- **At the end** the panel says "Last Restore" with a short line, as `Restored 214 files`, and the menu has the whole one, as `Restored 214 files to ~/Restored/2026-01-05 15-04 Home`, until the window has been in front: who has the window in front when the restore ends has it there, and the menu has no line. The page has the short one as its `Status`, and the folder as `To`. Finder shows the new folder by itself only when the window is in front. The panel stays until "Dismiss", or until the next restore takes its place.
- **The report** is on the restore's page once it has ended: a table, as the folders have one, with the columns Name, Folder, Size and Status. The table has these four columns in every state; only its rows differ.
  - **Folder** is where the file came from: its own folder in the backup, as `~/Projects/notes`. Where it was restored to is the value `To` above the table, once.
  - **Size** is a file's size in the backup. What has none, as a link, has `--`.
  - **Status** says how the file ended, and after a colon what more is known of it, in one form for every row: `Restored`, `Failed: no space left on device`, `Skipped: unsupported file type`. The table starts sorted by it. That order isn't the alphabet's: what needs a look comes first, in the order failed, not restored, incomplete, not verified, skipped, and the restored last; within one kind, by the text.
  - **After a stop while files were written,** the status says what is known of each file without reading it: `Restored: attributes not set` for one whose content restic had written by then, `Not restored` for every other, and `Restored: not verified` when restic had ended and only its check was cut short. restic sets dates and permissions at its end, which a stop doesn't reach, so the restore counts as unfinished, and "Resume Restore" reads the files all. The same is said of each file when restic ended by itself before its end, and `Error` has restic's last words.
  - **After a resumed restore that was stopped,** a file that it didn't get to has `Not verified`: the restore before it may have restored it, and this run doesn't know. A resumed restore that is refused, or that ends before restic has said anything of a file, leaves the report of the restore before it on the page.
  - **There are no groups and no headings in it.** How many files ended in which way is a value above the table, `Files`, as `6 not restored, 6 restored`, in the same order as a sort by status. A file that is there and wasn't compared with the backup counts as not verified, not as restored. Of what was restored the first 1,000 files have a row, and the table's last line says how many more there are.
  - A click on a column's header sorts the rows by it, sizes with the largest first, and a second click turns the order round, as in the folders' table: names as in Finder, and what has no value in the column last either way. A name or a folder that is too long is cut in its middle, and its tooltip has all of it.
  - Rows can be selected, and Copy takes the restored files' whole paths.
  - The page opens by itself when the report has anything but what was restored. A restore that ended while its files were being written, without saying how, says so, and not that it didn't start.
- **A restore that can't start,** or that ended with an error that names no file, says what and why in an alert, and the page keeps the line.
- **One restore runs at a time.**

### What each status means

The table's Status is short on purpose. This is what stands behind each text.

| Status | What the background program found |
|---|---|
| `Restored` | restic wrote the file and set its date and permissions, ended by itself, and its check of the file against the backup passed |
| `Restored: attributes not set` | restic had written the file's whole content when it was stopped or ended early. It sets dates and permissions for all files in a last pass, which it didn't reach |
| `Restored: not verified` | the file is there with the backup's size, and nothing has compared its content with the backup: restic was stopped during its check, or the app looked at the folder after a restart, which reads no content |
| `Incomplete` | after a restart, the file in the folder has another size than the backup's |
| `Not restored` | restic hadn't written the file's whole content when it was stopped or ended early, so the file is missing or cut short; or, after a restart, the file isn't in the folder |
| `Not verified` | "Resume Restore" was stopped before it got to this file. The restore before it may have written it; this run didn't look |
| `Failed: …` | the file couldn't be restored. After the colon are restic's own words, or one of the background program's: `not restored` (restic never named the file), `doesn’t match backup` (what is there is of another kind or size than the backup's), `not verified` (after an error of restic's, a second comparison didn't call the file unchanged), `name conflict` (the backup has two names that this disk takes for one file), and `folder was replaced` (the folder being restored to was exchanged for another meanwhile, so nobody knows where restic wrote) |
| `Skipped: unsupported file type` | the backup has a socket there. restic stores that there was one and can't make it |

### A restore that didn't finish

A restore into a new folder that was stopped, or that ended with the app, can leave a file half written. The background program keeps a record of such a restore.

- The sidebar's panel says "Unfinished Restore", with a warning sign, and the menu has a line, until the owner chooses. The restore's page has its values: `Status: Unfinished`, how many files and how much, the folder, the backup, and when it started. `Files` is how many files the restore was to bring; when there is a report, it says how they ended instead: `Files: 6 not restored, 6 restored`. When the restore itself ended with an error, `Error` has its words. Below them is the report. When the app that ran the restore has quit since, the same table, with the same four columns, says what the restore's folder holds now: the background program looks at it whenever the page is shown, and each file's status is `Not restored`, `Incomplete` (a file of another size than the backup's), or `Restored: not verified` (a file of the backup's size, or a link). That look reads no file's content and writes nothing. Until it has answered, and when the repository can't be asked, the table lists what was selected, with `--` under Size and nothing under Status; Copy takes the paths in the backup there. It is never an alert.
- **"Resume Restore"**, in the page's toolbar, runs the same restore again over that folder alone. It doesn't wait for a locked repository: it says that the repository is locked, and can be clicked again. Every file there is read, one that isn't as the backup has it is written again, and each gets its date and permissions. A file that was changed in that folder since is put back as the backup has it. That takes about as long as the restore.
- If something of another kind stands in that folder where the backup has a file or a folder, the restore isn't resumed, and the page says why: restic would delete it.
- **"Dismiss"**, beside it, asks first, since the restore can't be resumed afterwards: `Dismiss the unfinished restore of “notes”?`, with "Cancel" and "Dismiss". It removes the record and nothing else, and the panel and the page go with it. The files that were restored stay in their folder. A restore that can't be resumed anyway is dismissed without the question.
- Until one of the two is chosen, no other restore starts, and "Restore…" is grey.
- **A record that can't be read,** because its file is damaged or of another version, is said too: a notice in the window and a line in the menu, `Restore record is damaged`, with where the file is. "Dismiss" gives the file another name and keeps it. A new restore puts it aside the same way and goes on; it never writes over it, and is refused if the file can't be put aside or can't even be opened.

### Quitting during a restore

- A restore stops when the app quits. "Quit" asks first: `Quit and stop the restore?`, with "Cancel" and "Stop and Quit". Neither answers Return, and Esc cancels.
- At a logout, a restart or a shutdown there is no question: the restore stops, and the sidebar says "Unfinished Restore" the next time.
- The same holds where the app ends without this question, as after the settings window's own question about changes that aren't saved: the restore stops, and the sidebar says "Unfinished Restore" the next time.

### What the window shows in each state

**The folders' side.** One of these at a time, from the first that applies.

| State | What shows |
|---|---|
| The window has just opened and the list of backups isn't read yet | an empty sidebar, and a small spinner at the end of the path's line |
| The list was stopped before it was ever read | a line `The backups couldn’t be loaded.` with "Try Again" |
| The repository has no backups | `No Backups` in the middle of the table |
| A backup or a folder is being read | what was shown before stays, with the spinner. After three seconds a line `Loading backup…` with "Stop" |
| A folder of a backup is shown | the title is the folder, the backup stands beneath it, what it stored is in the band, the table has its rows, and the path with the count is below |
| The folder is empty | `This folder is empty` in the middle of the table |
| The repository can't be asked | a line above the table that says why, with "Try Again". What was read stays |
| The picked backup is gone, as after a cleanup | the one nearest in time is shown, and a line says so |
| The backup doesn't have the folder that was shown | the nearest folder above it is shown, and a line says so |
| The folder is one that another set backs up | a line with a link to that set's backup nearest in time |

**A search.** "The scope bar" is the line under the toolbar with the two choices.

| State | The scope bar | The sidebar | The list | The title, and beneath it |
|---|---|---|---|---|
| Nothing is in the field | none | every backup, with the one that is shown picked | the folder | the folder, its backup |
| Something is typed, and Return isn't pressed | none | the same | the folder, with what the backup stored above it | the folder, its backup |
| One backup is searched | the choices, a spinner, Stop | every backup, with that one picked | the results as they come | `Searching “Home”`, the backup |
| All backups are searched | the choices, a bar, `12 of 87 backups`, Stop | the set's title, and below it the backups with results as they are found, one of them picked | the picked one's results as they come | `Searching “Home”`, and the picked backup, or `All Home Backups` while none has results |
| Done | the choices | the same | the results, or `No results for “budget”` in the middle | the same |
| Stopped | the choices, `Stopped at 12 of 87 backups`, Continue. For one backup `Stopped`, Continue | the same | the results so far | the same |
| A backup couldn't be read | the choices, `Stopped at 12 of 87 backups` | the same | the results so far, and above them a line that says why, with "Try Again" | the same |
| A backup has more than 5,000 results, or restic couldn't load a folder of it | as the search stands | the same | above the results `Showing the first 5,000 results of each backup.` or `Some folders couldn’t be searched. Results may be incomplete.` | the same |
| The text is changed, and Return isn't pressed | as the search stands | the same | the results of the text before | the same |
| A folder is looked at meanwhile: after "Show in Enclosing Folder", a double-click on a folder, a click on the path or Back | none. While the search goes on, the small spinner at the end of the path's line | every backup, with the folder's picked | the folder, with what its backup stored above it. Back or Forward goes to the results, as to a folder | the folder, its backup |
| A restore's page is looked at meanwhile | none: the page isn't about a backup. The search goes on | as it was, none picked. While a search of all has found nothing yet, every backup | the page. A click on a backup brings the results back, and so do Esc, and Return in the field | the page's |
| A new backup arrives | the total stays as it was. Return on the same text searches the new one too | unchanged, until that one is searched and has results | unchanged | unchanged |
| A cleanup removed backups | the total without them | without them. If the picked one is gone, the newest with results is picked, and nothing is selected | the picked one's results. When one backup is searched and that one is gone, `This backup is no longer available` stands in the middle | the same |

With results on screen, or beneath a restore's page, a click on a backup never leads to its folders: "A click on a backup stays with the search". Above results there is neither what a backup stored nor a line about a picked backup that is gone. A line about a folder stands there only when one that was asked for couldn't be read.

**Quick Look.**

| State | What shows |
|---|---|
| The file is being fetched | a small spinner at the end of the path's line. After three seconds a line above the list: `Loading “movie.mov”…`, a bar, `120.0 MB of 461.0 MB`, and "Stop" |
| It is there | macOS's own Quick Look window, with the file's name |
| Another file is selected | the file before, until the other one is there. Before the first one is there, the other one is fetched in its place |
| It couldn't be fetched | a line above the list: `“movie.mov” couldn’t be read.`, why, and "Try Again". It shows only where that file is selected, and goes when another row is |
| The window with the backups is closed, or the app quits | Quick Look closes, and the copies are deleted |

**The keys.**

| The keyboard is | Esc, or Command-Period | The space bar |
|---|---|---|
| in the search field | empties it, which ends the search | a space |
| in the list, with results | stops a folder that is on its way from them, else a search that runs, else brings the folder back | opens Quick Look, or closes it |
| in the list, with a folder | stops a reading of folders or of the list of backups. The search isn't touched | the same |
| on a restore's page | closes the page | nothing |
| in Quick Look's window | closes it, and stops a fetch | the same, and so does Command-Y |
| anywhere but in the search field, while a file is fetched for Quick Look | stops the fetch, before anything else | nothing, or closes Quick Look if it is open |

**A restore.** There is at most one, and the sidebar's panel is its place. "Page" is what a click on the panel shows in the place of the folders. Each row from "No restore" down to "A finish was refused", but the sheet's three, is a case of the test `RestoreStatesTests`.

| State | The sidebar's panel | The restore's page | The page's toolbar | "Restore…" | The icon's menu |
|---|---|---|---|---|---|
| No restore | none | none | | can be chosen while a backup's folders show, or results are selected | no line about a restore |
| The sheet is open and still counts | as before the sheet | | | the sheet's "Restore" is grey, with a spinner | |
| The sheet has counted | as before the sheet | | | the sheet's "Restore" answers Return | |
| The sheet's check refused or failed | as before the sheet | | | the sheet says why, and its "Restore" is grey | |
| Running, restic hasn't begun | "Current Restore", a bar without a share, `Preparing to restore…`, a stop button | `Status: Preparing to restore…`, `To`, `From`, and a bar | "Cancel Restore", which stops at once | grey | the line, and "Cancel Restore" |
| Running, waiting for a locked repository for 10 seconds or more | "Current Restore", `Waiting since 8:31 AM` | `Status: Waiting for the repository since 8:31 AM` | "Cancel Restore", which stops at once | grey | the line, and "Cancel Restore" |
| Running, files are written or checked | "Current Restore", the bar with its share, `Restoring 120 of 214 files` or `Verifying restored files…` | the same | "Cancel Restore", which asks first | grey | the line, and "Cancel Restore" |
| Ended well | "Last Restore", `Restored 214 files` | `Status: Restored 214 files`, `To`, `From`, and the report with the files. Finder shows the folder by itself if the window is in front | "Show in Finder", "Dismiss" | can be chosen | the line, until the window has been in front |
| Ended, and something was skipped | "Last Restore", `Some items were skipped` | opens by itself; `Files` says how many were restored and how many skipped, and the table has each with its status | "Dismiss" | can be chosen | the line, until the window has been in front |
| Stopped before a file was written | "Last Restore", `Stopped` | `Status: Stopped`, and `Files: None restored` | "Dismiss". Nothing was written, so there is nothing to resume. A resumed restore that is stopped this early isn't this state: its folder holds what the restore before it wrote | can be chosen | the line, until the window has been in front |
| It couldn't start: a locked repository, no repository, a wrong password, the settings, the keychain, or it was refused | "Last Restore", `Not started` | `Status: Not started`, and `Error` with why: restic's own words, or the plain reason. An alert on the window says it too | "Dismiss" | can be chosen | the line, until the window has been in front |
| It didn't finish: stopped while files were written, a file failed, an error that names no file, or the background program ended. Its record stands | "Unfinished Restore", `“notes”`, a warning sign | `Status: Unfinished`, `Files`, `Size`, `To`, `From`, `Started`, and the report, with how the files ended as `Files: 6 not restored, 6 restored`; after a stop while files were written each file's status says whether it was restored; `Error` with the restore's own last words, when it ended with an error. The page opens by itself when the report lists anything but restored files; after an error that names no file, or when the background program ended, an alert says so and the page stays closed | "Resume Restore", "Dismiss", which asks first | grey: no other restore starts | `Unfinished restore…` |
| The same, found at a later start of the app | "Unfinished Restore", as above | as above. The table says what the folder holds now, file by file, by a look that reads no content: it asks restic for the backup's listing and looks at each file's kind and size; until that has answered, what was selected | "Resume Restore", "Dismiss", which asks first | grey | `Unfinished restore…` |
| An unfinished restore is resumed | "Current Restore", as any running restore | as any running restore | "Cancel Restore" | grey | the line, and "Cancel Restore" |
| It can't be resumed | "Unfinished Restore" | `Status: Can’t be resumed`, and `Error` with why | "Dismiss" | grey | `Unfinished restore…` |
| It ended badly and has no record, as when that couldn't be written | "Last Restore", with how it ended: `Unfinished`, `Failed`, `Interrupted` or `1 file couldn’t be restored` | that as its `Status`, and the report if there is one | "Dismiss" | can be chosen | the line, until the window has been in front |
| The record can't be read | as the restore beside it has it, or none | | | can be chosen: a new restore puts the file aside | `Restore record is damaged…` A notice above the table has "Dismiss" |

Besides these: with the sidebar hidden, the toolbar has a button with the panel's name; while another of the app's windows is in front, the window's menu commands are grey; and "Quit" during a running restore asks first.

## It reads a backup and restores from it

The background program does what the window with the backups needs. Each of these is a command for a terminal too.

- **It reads a backup:** what is in a folder of it; everything whose name holds a text, without regard to case or to how an accent is written; and one file's content, into a new file. None of these waits while the repository is locked. A search goes through several backups at once, ends at 5,000 results in a backup, and says so.
- **Before a restore it says what would happen:** how many files are selected and how much that is, and what of it will be left alone.
- **A restore goes into a new folder,** and restores everything that was selected. Only "Resume Restore" goes over a folder that exists: that of the restore it finishes.
- A restore that is stopped can leave a file half written.
- Files that were restored are compared with the backup.
- While a restore runs, the Mac is kept awake on mains power. While the repository is locked, it waits as long as a backup would. One restore runs at a time.

**It never:**
- restores into a folder that exists, other than that of a restore it finishes;
- restores into `~/Library`, or over a folder that holds it: apps keep the files there open, and an old one beside newer ones does harm;
- starts a restore whose dry run names anything but what was selected.

**Limits:**
- restic doesn't store a file's creation date, its locked and hidden flags, or access control lists, and it doesn't give a link its date back.
- A search doesn't see a folder that restic can't load, and then says that it is incomplete.
- Two files of a backup whose names differ in a way that the Mac's disk doesn't tell apart, such as `a.txt` and `A.txt`, aren't restored together: both are named as failed.

## The settings window

"Settings…" in the icon's menu opens it, and Command-comma while that menu or one of the app's windows is open. It opens in the middle of the screen, and stays on it as a whole when another pane makes it higher. It has three panes. Its title is the pane's name, and it opens with the pane that was shown last.

| Pane | What can be changed |
|---|---|
| General | whether the app opens at login; the durations that a pause offers, and its script; how long a backup waits for a locked repository; the repository's address and password, and the name the backups are stored under. The path to restic is only shown |
| Backups | the sets, in a list: one can be added or removed, and for each its name, its folders, its schedule, what is excluded, whether files that are only in iCloud are skipped, and its ping URL. Apple's own files that its last run couldn't read are only shown |
| Notifications | the messages for the phone: whether Pushover is on, and its two keys |

- **When a change counts.** A switch and a pop-up count at once, a text field when it is left, or when the window closes or the app quits. The repository's fields count together, with "Save" below them, since they are tried together first. A schedule, folders and what is excluded are in sheets of their own. Pushover's keys are filled in first and saved when it is turned on. The durations of a pause are a list with + and −. The list of folders and the two of what is excluded also take what is dragged into them from Finder, as Time Machine's list does.
- **What can be typed into has a border,** and all these fields of a pane begin and end at the same place. An address that doesn't fit is cut in the middle, and the whole of it is in the tooltip.
- **Nothing is saved that the app would refuse.** The reason stands beside the field.
- **While a backup runs or waits,** folders, schedules, the repository, adding and removing are dimmed. A changed schedule is loaded into launchd at once, and only that set's job.
- **Schedules:** every hour, every 2, 3, 4, 6, 8 or 12 hours, or every day. Another one that an installer saved is shown and stays until one of these is picked.
- **A new address or password is tried first:** restic opens the repository with it. If it has no backups under this Mac's name, the window says so, and "Save Anyway" saves it. Closing the window with changes that aren't saved asks first. 
- **The saved address, password and keys are shown,** in the fields where they are changed, each password and key as dots until the eye beside it is clicked. The login that is in the address of a REST server has fields of its own. They are read from the keychain while the window is open, and the background program gives them to ResticBar alone: any other program that asks gets nothing.
- **Another folder or another name starts a history of its own.** The next backup reads every file again. Earlier backups stay in the repository, under their old folders or name. The window says so before it saves.
- **The pause script** is chosen with "Choose…", and "Remove" takes it away. The button beside them shows how the script is called, as the help of a command-line tool would: its two calls, and what each argument means. A file that can't be run is refused, and so is one that somebody else can change.
- **What is excluded** stands in a sheet with two lists, each with its own + and −: "All Backups", which every set uses, and one for the set itself, also when nothing is in it yet. A list that only some sets use has their names. A new set gets what is excluded from all, and an empty list of its own. An item is a file or folder that was chosen, or a pattern in restic's form. Beside each stands how much space it takes, measured while the list is open. A click on a column's heading sorts by the name or by the size, and a second one turns it around. That is for reading only: the lists keep the order they have.
  - An item that restic can't read is refused, and so is one that would leave a backup empty.
  - After an item was taken off, the window says how much more the next backup gets, and whether there are files that can't be read, or can't be while the Mac is locked, which make a backup fail.
- **Removing a set** needs another one to be left. Its backups stay in the repository. If another set leaves that folder out, the window says that nothing backs it up any more.
- **Pushover that is turned off keeps its keys,** so it can be turned on again, until an installer that has it off runs.
- **While the settings are wrong** there are no panes, and nothing can be changed. The window says `Backups are stopped until these errors are fixed.`, then what is wrong, one line for each mistake, and how it is put right: with the `defaults` command and the app's identifier, or by running the installer again.
  - The window itself can't save a wrong setting: it checks each change together with all the others first. So such settings come from outside. Two of the errors need no change of a setting at all: restic was uninstalled, or a list of what is excluded was deleted.
  - When restic is all that is missing, it says `Backups are stopped until restic is found.`, with the path to restic and how to install it.
  - Without any settings it only says so.

## Permissions

- **Full Disk Access** is granted to the app, once, by the owner in System Settings. macOS has no way to grant it from a script. The background program has the app's access, and restic inherits it from the background program. So a new version of restic changes nothing, and nothing has to sign restic.
- Nothing may rest on a permission that an older macOS carried over. After a macOS update, the owner can remove the grant and give it again, and that has to be enough.
- **Notifications** are allowed once by the owner, when macOS asks at the menu bar item's first start. That works for an app signed with a self-signed certificate.
- **Local Network** isn't needed as long as every address in the settings is reached through a VPN or is on the internet: the repository, the ping URLs and Pushover. An address on the local network is in "After the first version".

## Settings

- The settings are in the Mac's preferences, under the app's identifier: where restic is, the name the backups are stored under, the sets with their paths, schedules and what is left out, the folders that count as Apple's own besides those the app knows by name, the durations a pause offers, the pause script, and each set's ping URL.
- Only the background program saves them. An installer hands it all of them, the settings window one change at a time. It checks them first and saves only when nothing is wrong. So wrong settings never replace right ones.
- A ping URL is `https`. Neither a ping nor a key ever follows a redirect to another address.
- A value is the one that was saved last, by an installer or in the window. So each run of an installer puts its own values back, says which, and takes away a set that was added in the window. What was changed since the last install can be printed, so that it can be taken over there. No secret is in that.
- Passwords and keys are in the Mac's login keychain. The settings hold none of them.
  - Only the background program reads them. macOS ties each to the exact build that saved it. So an installer has the new build save them again after every install, and an app that was replaced any other way can't back up.
  - What that is good for: no program can read a key by opening a file, and a copy of the home folder holds the keys only inside the keychain's own encrypted file.
  - What it doesn't do: it doesn't stop a program that already runs as the Mac's user. That can call the background program itself, put another restic in the place the settings name, or change an address in the settings.
- What is left out of the settings is off: no Pushover messages, no pings, no script with a pause.

## What it doesn't do

- It doesn't write or check backups itself. restic does.
- It doesn't clear out old backups or test them. That is the repository's side.
- It doesn't detect travel, locations or networks by name.
- It has one address for the repository.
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

### Cleanup and checks from the Mac
- Today the repository's side clears out old backups and tests them. Where there is no such side, as with a repository in a cloud, ResticBar could run restic's `forget`, `prune` and `check` on a schedule of their own.

### Keys for repositories in a cloud
- restic takes the keys for S3, Backblaze B2 and others from its environment. ResticBar has no place for them yet, so such a repository can't be used.

### The backups over the local network
- Before a run the app checks whether the repository's direct address answers. If so it uses that, and otherwise the address through the VPN. The app knows nothing about travel or locations.
- The check has to prove that the right server answers, not only that something does. No login is sent before that. On another network with the same address range, the Mac would otherwise hand the server's login to whatever sits at that address.
- The status then shows which path the last backup took.
- This needs macOS's Local Network permission. Apple says it is recorded for an app and covers a program the app starts, but only promises that macOS tracks it reliably for an app signed with a certificate from Apple. So this starts with a test of its own: that the direct address is reached once the app is allowed, and that this lasts through a new restic and a rebuild of the app.
- The fallback is macOS's system-wide setting `AllowedEthernetLocalNetworkAddresses`, and its twin for Wi-Fi, set by the installer. Every program on the Mac may then reach those addresses, and it takes one restart.
- The repository's server then has to answer on the local network as well.
