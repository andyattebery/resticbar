import XCTest
@testable import ResticBarCore

final class RestoreActivityTests: XCTestCase {
    private let place = "/data/alex/Restored/2026-12-26 14-00 Home"
    private let start = at("2026-12-28T08:31:00Z")

    private func activity() -> RestoreActivity { RestoreActivity(name: "notes", place: place, home: WindowTest.home) }

    private func phase(_ phase: HelperLine.Phase) -> HelperLine {
        var line = HelperLine(.phase)
        line.phase = phase
        return line
    }

    private func progress(files: Int, of total: Int, bytes: Int = 0, totalBytes: Int = 0) -> HelperLine {
        var line = HelperLine(.progress)
        line.files = files
        line.totalFiles = total
        line.bytes = bytes
        line.totalBytes = totalBytes
        return line
    }

    private func result(_ result: HelperLine.Result, _ path: String, why: String? = nil) -> HelperLine {
        var line = HelperLine(.result, path: path, why: why)
        line.result = result
        return line
    }

    private func end(failed: Int = 0, unfinished: Int = 0, leftAlone: Int = 0, restored: Int = 0) -> HelperLine {
        var line = HelperLine(.end)
        line.failed = failed
        line.unfinished = unfinished
        line.leftAlone = leftAlone
        line.replaced = 0
        line.restored = restored
        return line
    }

    private func line(_ activity: RestoreActivity, after seconds: TimeInterval = 0) -> String {
        activity.line(now: start.addingTimeInterval(seconds), calendar: WindowTest.calendar, locale: WindowTest.locale)
    }

    func testTheLineWhileItRuns() {
        var running = activity()
        XCTAssertEqual(line(running), "Starting the restore")
        running.take(phase(.preparing), now: start)
        XCTAssertEqual(line(running), "Starting the restore")
        XCTAssertNil(running.share)
        XCTAssertFalse(running.cancelAsksFirst)
        // The helper says "waiting" before every start of restic. Only after 10 seconds does it read as a wait.
        running.take(phase(.waiting), now: start)
        XCTAssertEqual(line(running, after: 9.9), "Starting the restore")
        // Said again every 5 seconds: the wait began at the first.
        running.take(phase(.waiting), now: start.addingTimeInterval(5))
        XCTAssertEqual(line(running, after: 10), "The restore hasn't started. Waiting since \(TimeText.clock(start, calendar: WindowTest.calendar, locale: WindowTest.locale)). It starts by itself.")
        XCTAssertFalse(running.cancelAsksFirst)
        XCTAssertNil(running.share)
        running.take(phase(.restoring), now: start.addingTimeInterval(60))
        XCTAssertEqual(line(running, after: 60), "Restoring")
        XCTAssertNil(running.share)
        XCTAssertTrue(running.cancelAsksFirst)
        running.take(progress(files: 120, of: 214, bytes: 250, totalBytes: 1000), now: start.addingTimeInterval(61))
        XCTAssertEqual(line(running, after: 61), "Restoring 120 of 214 files")
        XCTAssertEqual(running.share, 0.25)
        running.take(phase(.checking), now: start.addingTimeInterval(70))
        XCTAssertEqual(line(running, after: 70), "Checking the restored files")
        XCTAssertTrue(running.cancelAsksFirst)
        XCTAssertNil(running.report)
        // A second start of restic waits anew.
        running.take(phase(.waiting), now: start.addingTimeInterval(80))
        XCTAssertEqual(line(running, after: 85), "Starting the restore")
        XCTAssertFalse(running.cancelAsksFirst)
    }

    func testTheShareWithoutBytesGoesByFiles() {
        var running = activity()
        running.take(phase(.restoring), now: start)
        running.take(progress(files: 1, of: 4), now: start)
        XCTAssertEqual(running.share, 0.25)
        XCTAssertEqual(line(running), "Restoring 1 of 4 files")
        running.take(progress(files: 0, of: 0), now: start)
        XCTAssertNil(running.share)
    }

    func testTheQuestions() {
        let running = activity()
        XCTAssertEqual(running.quitQuestion, RestoreActivity.Question(
            title: "Quit and stop the restore?",
            text: "The restore of “notes” stops with ResticBar. A file that is being written may be left incomplete. You can finish the restore later.",
            keep: "Cancel", stop: "Stop and Quit"))
        XCTAssertEqual(running.cancelQuestion.title, "Stop the restore of “notes”?")
        XCTAssertTrue(running.cancelQuestion.text.contains("may be left incomplete") && running.cancelQuestion.text.contains("finish the restore later"))
    }

    func testAGoodEnd() {
        var good = activity()
        good.take(phase(.restoring), now: start)
        for index in 0..<3 { good.take(result(.restored, place + "/notes/file\(index).txt"), now: start) }
        good.take(end(restored: 3), now: start)
        XCTAssertTrue(good.isRunning)
        good.ended(.done)
        XCTAssertFalse(good.isRunning)
        XCTAssertFalse(good.cancelAsksFirst)
        XCTAssertTrue(good.endedWell)
        XCTAssertNil(good.alert)
        XCTAssertEqual(line(good), "Restored 3 files to ~/Restored/2026-12-26 14-00 Home")
        XCTAssertEqual(good.report?.groups.map { $0.count }, [3])
        XCTAssertEqual(good.report?.opensByItself, false)
        XCTAssertEqual(good.report?.groups[0].rows[0], RestoreReport.Row(id: 0, name: "file0.txt", folder: "~/Restored/2026-12-26 14-00 Home/notes", reason: "Restored",
                                                                         path: place + "/notes/file0.txt"))
    }

    /// A file's row says where it came from in the backup, and its size there. Where it was restored to is what Copy takes.
    func testARowHasTheFilesOwnFolderInTheBackupAndItsSize() {
        var ended = activity()
        var one = result(.restored, place + "/blobs/1.bin")
        one.source = "/data/alex/Big/blobs/1.bin"
        one.size = 10_000_000
        ended.take(one, now: start)
        // A link has no size.
        var link = result(.restored, place + "/blobs/link")
        link.source = "/data/alex/Big/blobs/link"
        ended.take(link, now: start)
        // A backup of a folder that isn't in the home folder.
        var other = result(.restored, place + "/etc/hosts")
        other.source = "/private/etc/hosts"
        other.size = 0
        ended.take(other, now: start)
        ended.take(end(restored: 3), now: start)
        ended.ended(.done)
        let rows = ended.report?.groups[0].rows ?? []
        XCTAssertEqual(rows, [RestoreReport.Row(id: 0, name: "1.bin", folder: "~/Big/blobs", reason: "Restored", path: place + "/blobs/1.bin", size: 10_000_000),
                              RestoreReport.Row(id: 1, name: "link", folder: "~/Big/blobs", reason: "Restored", path: place + "/blobs/link", size: nil),
                              RestoreReport.Row(id: 2, name: "hosts", folder: "/private/etc", reason: "Restored", path: place + "/etc/hosts", size: 0)])
        XCTAssertEqual(rows.map { $0.sizeText }, [TimeText.size(10_000_000), "--", TimeText.size(0)])
        XCTAssertEqual(ended.report?.countsText, "3 restored")
    }

    /// After a stop while files were written, the helper says of each file whether its content was written.
    func testAStoppedRestoreSaysOfEachFileHowItEndedAndCountsThem() {
        var stopped = activity()
        stopped.take(phase(.restoring), now: start)
        for (name, why) in [("1.bin", "written"), ("2.bin", "notWritten"), ("3.bin", "written"), ("4.bin", "unchecked")] {
            stopped.take(result(.unfinished, place + "/blobs/" + name, why: why), now: start)
        }
        stopped.take(end(unfinished: 4), now: start)
        stopped.ended(.stopped)
        // A file that is there and wasn't compared with the backup counts as not verified, not as restored.
        XCTAssertEqual(stopped.report?.countsText, "1 not restored, 1 not verified, 2 restored")
        XCTAssertEqual(stopped.report?.groups[0].rows.map { $0.reason },
                       ["Restored: attributes not set", "Not restored", "Restored: attributes not set", "Restored: not verified"])
        // None of them written is a count too.
        var none = activity()
        none.take(result(.unfinished, place + "/blobs/1.bin", why: "notWritten"), now: start)
        none.take(end(unfinished: 1), now: start)
        none.ended(.stopped)
        XCTAssertEqual(none.report?.countsText, "1 not restored")
        // A restic that ended by itself without its summary: every file failed, the helper says the same of each, and
        // restic's last words are what the page has as its error.
        var died = activity()
        died.take(result(.failed, place + "/blobs/1.bin", why: "written"), now: start)
        died.take(result(.failed, place + "/blobs/2.bin", why: "notWritten"), now: start)
        died.take(end(failed: 2), now: start)
        died.ended(.failed("signal: killed"))
        XCTAssertEqual(died.report?.countsText, "1 not restored, 1 restored")
        XCTAssertEqual(died.report?.groups[0].rows.map { $0.reason }, ["Restored: attributes not set", "Not restored"])
        XCTAssertEqual(died.errorWords, "signal: killed")
        XCTAssertNil(died.alert)
        // A failure with restic's own reason is counted as failed, with the reason as it came.
        var failed = activity()
        failed.take(result(.failed, place + "/blobs/1.bin", why: "no space left"), now: start)
        failed.take(result(.unfinished, place + "/blobs/3.bin"), now: start)
        failed.take(end(failed: 1, unfinished: 1), now: start)
        failed.ended(.failed("exit code 1"))
        XCTAssertEqual(failed.report?.countsText, "1 failed, 1 not restored")
        XCTAssertEqual(failed.report?.groups[0].rows.map { $0.reason }, ["Failed: no space left"])
        // A finish that was stopped didn't get to every file, and of those it knows nothing: they are not verified.
        var finish = RestoreActivity(name: "notes", place: place, home: WindowTest.home, isFinish: true)
        finish.take(result(.unfinished, place + "/blobs/1.bin", why: "written"), now: start)
        finish.take(result(.unfinished, place + "/blobs/2.bin", why: "notReached"), now: start)
        finish.take(end(unfinished: 2), now: start)
        finish.ended(.stopped)
        XCTAssertEqual(finish.report?.countsText, "1 not verified, 1 restored")
        XCTAssertEqual(finish.report?.groups[0].rows.map { $0.reason }, ["Restored: attributes not set", "Not verified"])
    }

    /// A finish goes over a folder that holds what the restore before it wrote.
    func testAFinishThatSaysNothingOfAnyFileLeavesWhatWasKnown() {
        var first = activity()
        first.take(phase(.restoring), now: start)
        first.take(result(.unfinished, place + "/blobs/1.bin", why: "written"), now: start)
        first.take(end(unfinished: 1), now: start)
        first.ended(.stopped)
        func finish(_ lines: [HelperLine], _ answer: HelperAnswer, place: String? = nil, isFinish: Bool = true) -> RestoreActivity {
            var one = RestoreActivity(name: "notes", place: place ?? self.place, home: WindowTest.home, isFinish: isFinish)
            lines.forEach { one.take($0, now: start) }
            one.ended(answer)
            return one
        }
        // Stopped at its start, refused, or ended before restic wrote: no word on any file. It isn't "nothing was restored".
        for answer in [HelperAnswer.stopped, .refused("already exists"), .locked, .failed("resticbar-helper was ended by signal 9")] {
            let ended = finish([], answer)
            XCTAssertFalse(ended.leavesNothing, "\(answer)")
            // The restore before it stays, with what the finish said as its error.
            let kept = ended.keeping(first)
            XCTAssertEqual(kept.report, first.report, "\(answer)")
            XCTAssertEqual(kept.place, first.place)
            XCTAssertEqual(kept.errorWords, ended.errorWords, "\(answer)")
            // Without a restore before it that this start of the app ran, it is all there is.
            XCTAssertEqual(ended.keeping(nil), ended)
        }
        XCTAssertTrue(finish([], .stopped, isFinish: false).leavesNothing)
        // A finish that said how the files went is what is known now.
        let stoppedAgain = finish([result(.unfinished, place + "/blobs/1.bin", why: "written"), end(unfinished: 1)], .stopped)
        XCTAssertEqual(stoppedAgain.keeping(first), stoppedAgain)
        // So is one that ended after restic had begun to write, though it named no file: the folder has changed.
        let killed = finish([phase(.restoring)], .failed("resticbar-helper was ended by signal 9"))
        XCTAssertEqual(killed.keeping(first), killed)
        // And one that said something before it ended early, as of a file that an earlier restore kept aside.
        let said = finish([HelperLine(.keptAside, path: "/data/alex/Projects/plan.md")], .stopped)
        XCTAssertEqual(said.keeping(first), said)
        XCTAssertEqual(finish([], .locked).keeping(first).errorWords, "The repository is locked right now. Try again in a while.")
        XCTAssertNil(finish([], .stopped).keeping(first).errorWords)
        // The newest word counts: where the restore before it ended with an error of its own, the finish's stands.
        var died = activity()
        died.take(result(.failed, place + "/blobs/1.bin", why: "written"), now: start)
        died.take(end(failed: 1), now: start)
        died.ended(.failed("signal: killed"))
        XCTAssertEqual(died.errorWords, "signal: killed")
        XCTAssertEqual(finish([], .refused("already exists")).keeping(died).errorWords, "already exists")
        XCTAssertEqual(finish([], .stopped).keeping(died).errorWords, "signal: killed")
        // Only a finish, only over the same folder, and only a restore that is over and has a report.
        let other = finish([], .stopped, isFinish: false)
        XCTAssertEqual(other.keeping(first), other)
        let elsewhere = finish([], .stopped, place: "/data/alex/Restored/other")
        XCTAssertEqual(elsewhere.keeping(first), elsewhere)
        XCTAssertEqual(finish([], .stopped).keeping(activity()), finish([], .stopped))
        XCTAssertEqual(finish([], .stopped).keeping(finish([], .stopped, isFinish: false)), finish([], .stopped))
    }

    /// The page's `Error`: restic's own words, and where there are none the plain reason.
    func testTheErrorsWords() {
        func ended(_ lines: [HelperLine], _ answer: HelperAnswer) -> String? {
            var one = activity()
            lines.forEach { one.take($0, now: start) }
            one.ended(answer)
            return one.errorWords
        }
        XCTAssertEqual(ended([], .locked), "The repository is locked right now. Try again in a while.")
        XCTAssertEqual(ended([], .wrongPassword), "The repository's password is wrong.")
        XCTAssertEqual(ended([], .keychain("the keychain is locked")), "the keychain is locked")
        XCTAssertEqual(ended([], .refused("it is a link")), "it is a link")
        // The helper named the files and then ended badly: its last words, with or without a failed file.
        XCTAssertEqual(ended([result(.failed, place + "/a", why: "chmod"), end(failed: 1)], .failed("Fatal: There were 1 errors")), "Fatal: There were 1 errors")
        XCTAssertEqual(ended([result(.restored, place + "/a"), end(restored: 1)], .failed("Fatal: There were 1 errors")), "Fatal: There were 1 errors")
        XCTAssertEqual(ended([result(.restored, place + "/a"), end(restored: 1)], .locked), "The repository is locked right now. Try again in a while.")
        XCTAssertNil(ended([result(.restored, place + "/a"), end(restored: 1)], .done))
        XCTAssertNil(ended([], .stopped))
    }

    /// A row's status is one text in one form: how the file ended, then a colon and what more is known.
    func testAStatusIsHowItEndedAndAfterAColonWhatMoreIsKnown() {
        func status(_ kind: RestoreReport.Kind, _ why: String?) -> String { RestoreReport.status(kind, why: why) }
        XCTAssertEqual(status(.restored, nil), "Restored")
        XCTAssertEqual(status(.replaced, nil), "Replaced")
        XCTAssertEqual(status(.failed, "no space left on device"), "Failed: no space left on device")
        XCTAssertEqual(status(.failed, nil), "Failed")
        XCTAssertEqual(status(.leftAlone, "cantBeRestored"), "Skipped: unsupported file type")
        XCTAssertEqual(status(.leftAlone, "otherKind"), "Skipped: already exists")
        XCTAssertEqual(status(.leftAlone, nil), "Skipped")
        XCTAssertEqual(status(.keptAside, "now at ~/x"), "Kept aside: now at ~/x")
        XCTAssertEqual(status(.leftover, nil), "Left over")
        // After a restic that didn't reach its end, stopped or not: what is known of the file, whichever group it is in.
        for kind in [RestoreReport.Kind.unfinished, .failed] {
            XCTAssertEqual(status(kind, "written"), "Restored: attributes not set")
            XCTAssertEqual(status(kind, "unchecked"), "Restored: not verified")
            XCTAssertEqual(status(kind, "notWritten"), "Not restored")
            XCTAssertEqual(status(kind, "notReached"), "Not verified")
            // By a look at the folder later.
            XCTAssertEqual(status(kind, "notThere"), "Not restored")
            XCTAssertEqual(status(kind, "partlyThere"), "Incomplete")
            XCTAssertEqual(status(kind, "wholeSize"), "Restored: not verified")
            XCTAssertEqual(status(kind, "there"), "Restored: not verified")
        }
        XCTAssertEqual(status(.unfinished, nil), "Not restored")
        XCTAssertEqual(status(.unfinished, "interrupted"), "Not restored: interrupted")
    }

    func testTheReportsRowsSortByEachColumn() {
        func row(_ id: Int, _ name: String, _ folder: String, _ size: Int?, _ reason: String) -> RestoreReport.Row {
            RestoreReport.Row(id: id, name: name, folder: folder, reason: reason, path: "/x/" + name, size: size)
        }
        let rows = [row(0, "file10.txt", "~/b", 300, "Not restored"), row(1, "File2.txt", "~/a", 2000, ""), row(2, "link", "~/a", nil, "Restored: not verified"),
                    row(3, "file1.txt", "~/b", 300, ""), row(4, "file1.txt", "~/a", 5, "Not restored")]
        func order(_ column: RestoreReport.Column, _ ascending: Bool) -> [Int] {
            RestoreReport.sorted(rows, by: RestoreReport.Sort(column: column, ascending: ascending)).map { $0.id }
        }
        // Names as Finder sorts them: 2 before 10, and capitals among the others. Two of one name: by folder.
        XCTAssertEqual(order(.name, true), [4, 3, 1, 0, 2])
        XCTAssertEqual(order(.name, false), [2, 0, 1, 3, 4])
        // Alike in the column: by name, both ways.
        XCTAssertEqual(order(.folder, true), [4, 1, 2, 3, 0])
        XCTAssertEqual(order(.folder, false), [3, 0, 4, 1, 2])
        // What has no size is last both ways.
        XCTAssertEqual(order(.size, true), [4, 3, 0, 1, 2])
        XCTAssertEqual(order(.size, false), [1, 3, 0, 4, 2])
        // And so is what has no status.
        XCTAssertEqual(order(.status, true), [4, 0, 2, 3, 1])
        XCTAssertEqual(order(.status, false), [2, 4, 0, 3, 1])
        // As the table starts: by status.
        XCTAssertEqual(RestoreReport.sorted(rows, by: RestoreReport.Sort()).map { $0.id }, order(.status, true))
        XCTAssertEqual(RestoreReport.Column.allCases.map { $0.title }, ["Name", "Folder", "Size", "Status"])
        // By status: what needs a look first and the restored last, not by the alphabet, and within a kind by the text.
        let kinds = ["Restored", "Skipped: unsupported file type", "Skipped: already exists", "Replaced", "Not verified", "Failed: no space", "Incomplete", "Left over", "Kept aside: now at ~/x",
                     "Not restored", "Restored: attributes not set"].enumerated().map { row($0.offset, "f", "~", 1, $0.element) }
        XCTAssertEqual(RestoreReport.sorted(kinds, by: RestoreReport.Sort(column: .status)).map { $0.reason },
                       ["Failed: no space", "Not restored", "Incomplete", "Not verified", "Skipped: already exists", "Skipped: unsupported file type", "Kept aside: now at ~/x", "Left over",
                        "Replaced", "Restored", "Restored: attributes not set"])
        // The table's rows are every group's, and its last line says how many more files there are than rows.
        let report = RestoreReport(groups: [RestoreReport.Group(kind: .failed, count: 1, rows: [rows[0]]),
                                            RestoreReport.Group(kind: .restored, count: 213_061, rows: [rows[1], rows[3]])])
        XCTAssertEqual(report.rows.map { $0.id }, [0, 1, 3])
        XCTAssertEqual(report.moreText, "and \(213_059.formatted()) more")
        XCTAssertNotEqual(213_059.formatted(), "213059")
        XCTAssertNil(RestoreReport(groups: [RestoreReport.Group(kind: .restored, count: 2, rows: [rows[1], rows[3]])]).moreText)
        // The counts by how the files ended: all of the restored, also those without a row; a failed or unfinished file
        // by its own status, and one without a row as its group has it. In a set order, whatever the groups' order.
        XCTAssertEqual(report.countsText, "1 not restored, \(213_061.formatted()) restored")
        let every = RestoreReport(groups: [RestoreReport.Group(kind: .restored, count: 5, rows: []), RestoreReport.Group(kind: .leftover, count: 1, rows: []),
                                           RestoreReport.Group(kind: .keptAside, count: 2, rows: []), RestoreReport.Group(kind: .leftAlone, count: 3, rows: []),
                                           RestoreReport.Group(kind: .replaced, count: 4, rows: []), RestoreReport.Group(kind: .unfinished, count: 7, rows: [rows[2]]),
                                           RestoreReport.Group(kind: .failed, count: 2, rows: [])])
        XCTAssertEqual(every.countsText, "2 failed, 6 not restored, 1 not verified, 3 skipped, 2 kept aside, 1 left over, 4 replaced, 5 restored")
        // Of the unfinished, each by its own status, in the set order.
        func unfinished(_ id: Int, _ status: String) -> RestoreReport.Row { RestoreReport.Row(id: id, name: "f", folder: "~", reason: status, path: "/x/f") }
        let stopped = RestoreReport(groups: [RestoreReport.Group(kind: .unfinished, count: 5, rows: [
            unfinished(0, "Restored: attributes not set"), unfinished(1, "Not verified"), unfinished(2, "Incomplete"), unfinished(3, "Not restored"), unfinished(4, "Restored: not verified")])])
        XCTAssertEqual(stopped.countsText, "1 not restored, 1 incomplete, 2 not verified, 1 restored")
        XCTAssertNil(RestoreReport(groups: []).countsText)
    }

    func testTheReportsGroupsInTheirOrder() {
        var ended = activity()
        ended.take(result(.restored, place + "/a.txt"), now: start)
        ended.take(result(.leftAlone, place + "/socket", why: "cantBeRestored"), now: start)
        ended.take(result(.unfinished, place + "/u.bin", why: "interrupted"), now: start)
        ended.take(result(.failed, place + "/f.bin", why: "chmod: no such file or directory"), now: start)
        var aside = HelperLine(.keptAside, path: "/data/alex/Projects/notes/plan.md")
        aside.now = "/data/alex/Library/Application Support/ResticBar/state/restoring/x/plan.md"
        ended.take(aside, now: start)
        ended.take(HelperLine(.leftover, path: "/data/alex/Library/Application Support/ResticBar/state/restoring/old"), now: start)
        ended.take(end(failed: 1, unfinished: 1, leftAlone: 1, restored: 1), now: start)
        ended.ended(.failed("exit code 1"))
        let report = ended.report
        XCTAssertEqual(report?.groups.map { $0.kind }, [.failed, .unfinished, .leftAlone, .keptAside, .leftover, .restored])
        XCTAssertEqual(report?.groups.map { $0.count }, [1, 1, 1, 1, 1, 1])
        XCTAssertEqual(report?.opensByItself, true)
        XCTAssertEqual(report?.groups[0].rows[0].reason, "Failed: chmod: no such file or directory")
        XCTAssertEqual(report?.groups[2].rows[0].reason, "Skipped: unsupported file type")
        XCTAssertEqual(report?.groups[3].rows[0].reason, "Kept aside: now at ~/Library/Application Support/ResticBar/state/restoring/x/plan.md")
        XCTAssertEqual(report?.groups[3].rows[0].folder, "~/Projects/notes")
        XCTAssertFalse(ended.endedWell)
        XCTAssertNil(ended.alert)
        XCTAssertEqual(line(ended), "The restore of “notes” didn't finish: 1 file may be incomplete")
        // Each row has a number of its own.
        XCTAssertEqual(Set(report?.groups.flatMap { $0.rows.map { $0.id } } ?? []).count, 6)
    }

    func testFailedFilesAloneAndThingsLeftAlone() {
        var failed = activity()
        failed.take(result(.restored, place + "/a.txt"), now: start)
        failed.take(result(.failed, place + "/f.bin", why: "x"), now: start)
        failed.take(end(failed: 1, restored: 1), now: start)
        failed.ended(.failed("x"))
        XCTAssertEqual(line(failed), "Restored 1 file to ~/Restored/2026-12-26 14-00 Home. 1 file couldn't be restored")
        var alone = activity()
        alone.take(result(.leftAlone, place + "/socket", why: "cantBeRestored"), now: start)
        alone.take(end(leftAlone: 1, restored: 2), now: start)
        alone.ended(.done)
        XCTAssertFalse(alone.endedWell)
        XCTAssertEqual(alone.report?.opensByItself, true)
        XCTAssertEqual(line(alone), "Restored 2 files to ~/Restored/2026-12-26 14-00 Home. Some items were skipped")
    }

    func testOfTheRestoredAThousandRowsAreKept() {
        var big = activity()
        for index in 0..<1200 { big.take(result(.restored, place + "/file\(index)"), now: start) }
        for index in 0..<51 { big.take(result(.failed, place + "/bad\(index)", why: "x"), now: start) }
        for index in 0..<50 { big.take(result(.leftAlone, place + "/alone\(index)", why: "otherKind"), now: start) }
        big.take(end(failed: 51, leftAlone: 50, restored: 700_000), now: start)
        big.ended(.failed("x"))
        let groups = big.report?.groups ?? []
        XCTAssertEqual(groups.map { $0.rows.count }, [51, 50, 1000])
        XCTAssertEqual(groups.map { $0.more }, [0, 0, 699_000])
        XCTAssertEqual(groups.map { $0.count }, [51, 50, 700_000])
        XCTAssertEqual(big.report?.rows.count, 1101)
        XCTAssertEqual(big.report?.moreText, "and \(699_000.formatted()) more")
    }

    func testARestoreThatIsRefusedOrNeverStartsIsAnAlert() {
        var refused = activity()
        refused.take(phase(.preparing), now: start)
        refused.take(HelperLine(.leftover, path: "/data/alex/Library/Application Support/ResticBar/state/restoring/old"), now: start)
        refused.ended(.refused("another restore is running"))
        XCTAssertEqual(refused.alert, HelperAnswer.Problem(title: "“notes” can't be restored.", words: "another restore is running", canTryAgain: false))
        XCTAssertFalse(refused.endedWell)
        // At any end, also a refused one, the report.
        XCTAssertEqual(refused.report?.groups.map { $0.kind }, [.leftover])
        XCTAssertEqual(line(refused), "The restore of “notes” didn't start")

        var locked = activity()
        locked.take(phase(.waiting), now: start)
        locked.ended(.locked)
        XCTAssertEqual(locked.alert?.title, "The restore of “notes” didn't start. The repository is locked right now. Try again in a while.")
        XCTAssertNil(locked.report)

        var silent = activity()
        silent.ended(.done)
        XCTAssertEqual(silent.alert?.title, "The restore of “notes” ended without saying how.")
        XCTAssertFalse(silent.endedWell)
    }

    func testAStopIsNoAlert() {
        var waiting = activity()
        waiting.take(phase(.waiting), now: start)
        waiting.ended(.stopped)
        XCTAssertNil(waiting.alert)
        XCTAssertTrue(waiting.wasStopped)
        XCTAssertFalse(waiting.endedWell)
        XCTAssertEqual(line(waiting), "The restore of “notes” was stopped")
        // Stopped while it wrote: the end says what isn't finished.
        var writing = activity()
        writing.take(result(.unfinished, place + "/a.bin", why: "interrupted"), now: start)
        writing.take(result(.unfinished, place + "/b.bin", why: "interrupted"), now: start)
        writing.take(end(unfinished: 2), now: start)
        writing.ended(.stopped)
        XCTAssertNil(writing.alert)
        XCTAssertEqual(writing.report?.opensByItself, true)
        XCTAssertEqual(line(writing), "The restore of “notes” didn't finish: 2 files may be incomplete")
    }

    // MARK: - what the fresh read found

    func testAnErrorThatNamesNoFileIsNoGoodEnd() {
        var bad = activity()
        bad.take(phase(.restoring), now: start)
        for index in 0..<2 { bad.take(result(.restored, place + "/notes/file\(index).txt"), now: start) }
        bad.take(end(restored: 2), now: start)
        // The helper kept the record and ended with restic's exit code.
        bad.ended(.failed("Fatal: There were 1 errors"))
        XCTAssertFalse(bad.endedWell)
        XCTAssertFalse(bad.showsInFinder(windowInFront: true))
        XCTAssertEqual(bad.alert?.title, "An error was reported during the restore of “notes”, so it doesn't count as finished.")
        XCTAssertEqual(bad.alert?.words, "Fatal: There were 1 errors")
        XCTAssertEqual(line(bad), "The restore of “notes” to ~/Restored/2026-12-26 14-00 Home ended with an error")
    }

    func testFilesNamedAfterARepositoryThatNeverLetTheRestoreBeginSayWhy() {
        // Something was put into the waiting folder, so the helper names each file, and ends with restic's exit code 11.
        var locked = activity()
        locked.take(result(.failed, place + "/notes/a.txt", why: "interrupted"), now: start)
        locked.take(end(failed: 1), now: start)
        locked.ended(.locked)
        XCTAssertFalse(locked.endedWell)
        XCTAssertEqual(locked.alert?.title, "The restore of “notes” didn't start. The repository is locked right now. Try again in a while.")
        // A file that failed in a restore that ran has no such alert.
        var ran = activity()
        ran.take(result(.failed, place + "/notes/a.txt", why: "no space left"), now: start)
        ran.take(end(failed: 1), now: start)
        ran.ended(.failed("Fatal: There were 1 errors"))
        XCTAssertNil(ran.alert)
    }

    func testTheSidebarsPanelHasAShortLine() {
        let calendar = WindowTest.calendar, locale = WindowTest.locale
        var one = activity()
        XCTAssertEqual(one.panelTitle, "Current Restore")
        one.take(phase(.restoring), now: start)
        one.take(progress(files: 120, of: 214), now: start)
        XCTAssertEqual(one.panelLine(now: start, calendar: calendar, locale: locale), "Restoring 120 of 214 files")
        one.take(result(.restored, place + "/notes/a.txt"), now: start)
        one.take(end(restored: 214), now: start)
        one.ended(.done)
        XCTAssertEqual(one.panelTitle, "Last Restore")
        XCTAssertEqual(one.panelLine(now: start, calendar: calendar, locale: locale), "Restored 214 files")
        var stopped = activity()
        stopped.ended(.stopped)
        XCTAssertEqual(stopped.panelLine(now: start, calendar: calendar, locale: locale), "Stopped")
        // Stopped before a file was written, also after restic had begun: nothing is left of it.
        XCTAssertTrue(stopped.leavesNothing)
        var early = activity()
        early.take(phase(.restoring), now: start)
        XCTAssertFalse(early.leavesNothing)
        early.ended(.stopped)
        XCTAssertTrue(early.leavesNothing)
        XCTAssertEqual(early.facts(now: start, calendar: calendar, locale: locale, from: "Home, Dec 26").map { "\($0.label): \($0.value)" },
                       ["Status: Stopped", "To: ~/Restored/2026-12-26 14-00 Home", "From: Home, Dec 26",
                        "Files: None restored"])
        XCTAssertEqual(one.facts(now: start, calendar: calendar, locale: locale, from: nil).map { "\($0.label): \($0.value)" },
                       ["Status: Restored 214 files", "To: ~/Restored/2026-12-26 14-00 Home", "Files: 214 restored"])
        XCTAssertFalse(one.leavesNothing)
        var half = activity()
        half.take(result(.unfinished, place + "/notes/a.txt"), now: start)
        half.take(end(unfinished: 1), now: start)
        half.ended(.stopped)
        XCTAssertEqual(half.panelLine(now: start, calendar: calendar, locale: locale), "Didn't finish")
        XCTAssertFalse(half.leavesNothing)
        // Never begun, and ended while files were being written: the second isn't "didn't start".
        var never = activity()
        never.ended(.locked)
        XCTAssertEqual(never.panelLine(now: start, calendar: calendar, locale: locale), "Didn't start")
        XCTAssertFalse(never.leavesNothing)
        var killed = activity()
        killed.take(phase(.restoring), now: start)
        killed.ended(.failed("resticbar-helper was ended by signal 9"))
        XCTAssertEqual(killed.panelLine(now: start, calendar: calendar, locale: locale), "Ended before it had finished")
        XCTAssertEqual(line(killed), "The restore of “notes” ended before it had finished")
        XCTAssertEqual(killed.alert?.title, "The restore of “notes” ended before it had finished. The repository couldn't be read.")
        XCTAssertFalse(killed.leavesNothing)
        XCTAssertEqual(killed.facts(now: start, calendar: calendar, locale: locale, from: "Home, Dec 26").map { "\($0.label): \($0.value)" },
                       ["Status: Ended before it had finished", "To: ~/Restored/2026-12-26 14-00 Home", "From: Home, Dec 26", "Error: resticbar-helper was ended by signal 9"])
        XCTAssertFalse(killed.endedWell)
        var errored = activity()
        errored.take(result(.restored, place + "/notes/a.txt"), now: start)
        errored.take(end(restored: 1), now: start)
        errored.ended(.failed("Fatal: There were 1 errors"))
        XCTAssertEqual(errored.panelLine(now: start, calendar: calendar, locale: locale), "Ended with an error")
        var alone = activity()
        alone.take(result(.leftAlone, place + "/notes/a.txt", why: "otherKind"), now: start)
        alone.take(end(leftAlone: 1, restored: 2), now: start)
        alone.ended(.done)
        XCTAssertEqual(alone.panelLine(now: start, calendar: calendar, locale: locale), "Some items were skipped")
        // While it waits, the sidebar has the short form.
        var waiting = activity()
        waiting.take(phase(.waiting), now: start)
        XCTAssertEqual(waiting.panelLine(now: start.addingTimeInterval(11), calendar: calendar, locale: locale),
                       "Waiting since " + TimeText.clock(start, calendar: calendar, locale: locale))
        XCTAssertEqual(waiting.placeText, "~/Restored/2026-12-26 14-00 Home")
        var failed = activity()
        failed.take(result(.failed, place + "/notes/a.txt", why: "no space left"), now: start)
        failed.take(end(failed: 1, restored: 3), now: start)
        failed.ended(.failed("Fatal: There were 1 errors"))
        XCTAssertEqual(failed.panelLine(now: start, calendar: calendar, locale: locale), "1 file couldn't be restored")
    }

    func testFinderShowsTheFolderOnlyAfterAGoodEndWithTheWindowInFront() {
        var good = activity()
        good.take(result(.restored, place + "/notes/a.txt"), now: start)
        XCTAssertFalse(good.showsInFinder(windowInFront: true))
        good.take(end(restored: 1), now: start)
        good.ended(.done)
        XCTAssertTrue(good.showsInFinder(windowInFront: true))
        XCTAssertFalse(good.showsInFinder(windowInFront: false))
    }

    func testNumbersNeverPassTheirTotals() {
        var odd = activity()
        odd.take(phase(.restoring), now: start)
        odd.take(progress(files: 300, of: 214, bytes: 9000, totalBytes: 4000), now: start)
        XCTAssertEqual(line(odd), "Restoring 214 of 214 files")
        XCTAssertEqual(odd.share, 1)
        odd.take(progress(files: -3, of: 214, bytes: -1, totalBytes: 4000), now: start)
        XCTAssertEqual(line(odd), "Restoring 0 of 214 files")
        XCTAssertEqual(odd.share, 0)
    }
}
