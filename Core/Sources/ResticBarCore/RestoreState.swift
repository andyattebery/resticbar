import Foundation

/// Every state the one restore of the window can be in. SPEC's table "What the window shows in each state" has a row for
/// each. `of` says which one it is, and `screen` what each part of the window shows in it: nothing else decides either.
public enum RestoreState: Equatable {
    /// No restore runs, none is unfinished, and none was run since the app started or the last one was dismissed.
    case none
    /// It runs and restic hasn't begun to write: starting, or waiting for a locked repository. "Cancel Restore" stops at
    /// once. `recordStands`: the record of one that didn't finish is known, as when a finish has just started.
    case starting(RestoreActivity, recordStands: Bool)
    /// It runs and files are written or checked. "Cancel Restore" asks first.
    case writing(RestoreActivity, recordStands: Bool)
    /// It ended, and everything that was selected is there.
    case restored(RestoreActivity)
    /// It ended, nothing failed, and something was left alone.
    case leftAlone(RestoreActivity)
    /// It was stopped before a file was written. Nothing is in the folder, and there is nothing to finish.
    case stoppedEarly(RestoreActivity)
    /// It couldn't start: the repository, the settings, the keychain, or the helper refused.
    case didNotStart(RestoreActivity)
    /// Its record stands: it didn't finish. `ranHere` is the restore as this start of the app ran it, when it did.
    case unfinished(RestoreRecord, ranHere: RestoreActivity?)
    /// The same, after "Resume Restore" was refused: it can only be dismissed.
    case cannotBeFinished(RestoreRecord, why: String, ranHere: RestoreActivity?)
    /// It ended badly and has no record: the last restore, to be dismissed.
    case endedBadly(RestoreActivity)

    /// Which state it is. `activity` is the restore that this start of the app ran, running or over, `record` that of the
    /// one that didn't finish, and `refused` why "Resume Restore" was refused. The first rule that applies counts: a
    /// restore that runs comes before a record, since a finish has one too, and a record before what the app ran itself.
    public static func of(activity: RestoreActivity?, record: RestoreRecord?, refused: String?) -> RestoreState {
        if let activity, activity.isRunning, activity.cancelAsksFirst { return .writing(activity, recordStands: record != nil) }
        if let activity, activity.isRunning { return .starting(activity, recordStands: record != nil) }
        // A finish that ended well: the helper has removed the record, and the window may not have read that yet.
        if let activity, activity.isFinish, activity.endedWell, record.map({ $0.place == activity.place }) ?? false { return .restored(activity) }
        // What this start of the app ran belongs to the record only when it was into the record's folder.
        let ranHere = record.flatMap { record in activity.flatMap { $0.place == record.place ? $0 : nil } }
        if let record, let refused { return .cannotBeFinished(record, why: refused, ranHere: ranHere) }
        if let record { return .unfinished(record, ranHere: ranHere) }
        guard let activity else { return .none }
        if activity.endedWell { return .restored(activity) }
        if activity.leavesNothing { return .stoppedEarly(activity) }
        guard let report = activity.report else { return .didNotStart(activity) }
        let harmless: [RestoreReport.Kind] = [.leftAlone, .restored]
        if activity.alert == nil, report.groups.allSatisfy({ harmless.contains($0.kind) }) { return .leftAlone(activity) }
        return .endedBadly(activity)
    }
}

extension RestoreState {
    /// The page has nothing of its own to list for a restore that didn't finish: the folder is to be looked at.
    public var wantsLook: Bool {
        switch self {
        case .unfinished(_, let ranHere), .cannotBeFinished(_, _, let ranHere): return ranHere?.report == nil
        default: return false
        }
    }

    /// What "Dismiss" asks first: only of a restore that could still be finished, since that is what is lost with its record.
    public func dismissQuestion(home: String) -> RestoreActivity.Question? {
        guard case .unfinished(let record, _) = self else { return nil }
        let name = record.items.count == 1 ? "“\(RestoreNotice.name(record))”" : RestoreNotice.name(record)
        return RestoreActivity.Question(title: "Dismiss the unfinished restore of \(name)?",
                                        text: "You won’t be able to resume it. The files restored so far will stay in “\(PathText.shortened(record.place, home: home))”.",
                                        keep: "Cancel", stop: "Dismiss")
    }
}

/// What every part of the window shows of the restore in one state.
public struct RestoreScreen: Equatable {
    /// What stands below the page's labelled values.
    public enum Body: Equatable {
        case nothing
        case report(RestoreReport)
        /// Of a restore from before this start of the app, until its folder was looked at: what was selected.
        case selected([RestoreNotice.Selected])
    }

    /// The panel's and the page's name. nil: no panel, no page.
    public var title: String?
    /// The panel's short line.
    public var line: String
    /// The panel has a warning sign: it waits for a choice.
    public var asksForAChoice: Bool
    /// The panel and the page have a bar, with this share when it is known.
    public var showsBar: Bool
    public var share: Double?
    /// The restore's name beneath the page's title.
    public var name: String
    /// The page's labelled values.
    public var facts: [BackupSidebar.Fact]
    public var body: Body
    /// The page's toolbar, in this order.
    public var toolbar: [BackupsFlow.PageAction]
    /// "Cancel Restore" asks first.
    public var cancelAsksFirst: Bool
    /// No other restore can start: "Restore…" is grey, with this as its tooltip.
    public var blocksRestore: String?
    /// The page opens by itself when the restore ends in this state.
    public var opensPage: Bool
}

extension RestoreState {
    static let runningTooltip = "Another restore is in progress"
    static let unfinishedTooltip = "Resume or dismiss the unfinished restore first"

    /// What the window shows in this state. `source` is the backup that the restore is from, in words. There is no
    /// `default` here, so that a new state doesn't compile until each part of the window has its answer.
    /// `looked` is what the folder of a restore that didn't finish holds now, when it was looked at: it stands where this
    /// start of the app has no report of its own.
    public func screen(home: String, from source: String?, looked: RestoreReport? = nil, now: Date, calendar: Calendar, locale: Locale) -> RestoreScreen {
        /// A restore that this start of the app ran: its own words, and its report once it is over.
        func ran(_ activity: RestoreActivity, toolbar: [BackupsFlow.PageAction], blocks: String? = nil) -> RestoreScreen {
            RestoreScreen(title: activity.panelTitle, line: activity.panelLine(now: now, calendar: calendar, locale: locale), asksForAChoice: false,
                          showsBar: activity.isRunning, share: activity.isRunning ? activity.share : nil, name: activity.name,
                          facts: activity.facts(now: now, calendar: calendar, locale: locale, from: source),
                          body: activity.report.map { .report($0) } ?? .nothing, toolbar: toolbar, cancelAsksFirst: activity.cancelAsksFirst,
                          blocksRestore: blocks, opensPage: activity.report?.opensByItself ?? false)
        }
        /// One that didn't finish: what its record says, whatever this start of the app knows of it, and below that the
        /// report if there is one.
        func recorded(_ record: RestoreRecord, refused: String?, ranHere: RestoreActivity?, toolbar: [BackupsFlow.PageAction]) -> RestoreScreen {
            RestoreScreen(title: "Unfinished Restore", line: RestoreNotice.panelLine(record), asksForAChoice: true, showsBar: false, share: nil,
                          name: RestoreNotice.name(record),
                          facts: RestoreNotice.facts(record, home: home, from: source, refused: refused, counts: (ranHere?.report ?? looked)?.countsText, error: ranHere?.errorWords,
                                                     calendar: calendar, locale: locale),
                          body: (ranHere?.report ?? looked).map { .report($0) } ?? .selected(RestoreNotice.selected(record, home: home)), toolbar: toolbar,
                          cancelAsksFirst: false, blocksRestore: RestoreState.unfinishedTooltip, opensPage: ranHere?.report?.opensByItself ?? false)
        }
        switch self {
        case .none:
            return RestoreScreen(title: nil, line: "", asksForAChoice: false, showsBar: false, share: nil, name: "", facts: [], body: .nothing, toolbar: [],
                                 cancelAsksFirst: false, blocksRestore: nil, opensPage: false)
        case .starting(let activity, let recordStands):
            return ran(activity, toolbar: [.cancel], blocks: recordStands ? RestoreState.unfinishedTooltip : RestoreState.runningTooltip)
        case .writing(let activity, let recordStands):
            return ran(activity, toolbar: [.cancel], blocks: recordStands ? RestoreState.unfinishedTooltip : RestoreState.runningTooltip)
        case .restored(let activity):
            return ran(activity, toolbar: [.showInFinder, .dismiss])
        case .leftAlone(let activity):
            return ran(activity, toolbar: [.dismiss])
        case .stoppedEarly(let activity):
            return ran(activity, toolbar: [.dismiss])
        case .didNotStart(let activity):
            return ran(activity, toolbar: [.dismiss])
        case .unfinished(let record, let ranHere):
            return recorded(record, refused: nil, ranHere: ranHere, toolbar: [.finish, .dismiss])
        case .cannotBeFinished(let record, let why, let ranHere):
            return recorded(record, refused: why, ranHere: ranHere, toolbar: [.dismiss])
        case .endedBadly(let activity):
            return ran(activity, toolbar: [.dismiss])
        }
    }
}
