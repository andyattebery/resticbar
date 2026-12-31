import XCTest
@testable import ResticBarCore

final class HelperAnswerTests: XCTestCase {
    func testEachEnd() {
        XCTAssertEqual(HelperAnswer(end: .exit(0)), .done)
        XCTAssertEqual(HelperAnswer(end: .exit(11), said: ["x"]), .locked)
        // The mistake is named, in the app's own words: restic's can hold the repository's address.
        XCTAssertEqual(HelperAnswer(end: .exit(10), said: ["Fatal: repository does not exist"]), .noRepository)
        XCTAssertEqual(HelperAnswer(end: .exit(12), said: ["Fatal: wrong password"]), .wrongPassword)
        XCTAssertEqual(HelperAnswer.noRepository.problem, HelperAnswer.Problem(title: "There is no repository at the address in the settings.", words: "", canTryAgain: true))
        XCTAssertEqual(HelperAnswer.wrongPassword.problem, HelperAnswer.Problem(title: "The repository's password is wrong.", words: "", canTryAgain: true))
        XCTAssertEqual(HelperAnswer(end: .exit(41), said: ["a mistake"]), .badSettings)
        XCTAssertEqual(HelperAnswer(end: .exit(42), said: ["the keychain is locked", " "]), .keychain("the keychain is locked"))
        XCTAssertEqual(HelperAnswer(end: .exit(130), said: ["signal interrupt received"]), .stopped)
        XCTAssertEqual(HelperAnswer(end: .signal(9)), .failed("resticbar-helper was ended by signal 9"))
        XCTAssertEqual(HelperAnswer(end: .notStarted("no such file")), .failed("resticbar-helper could not be started: no such file"))
        XCTAssertEqual(HelperAnswer(end: .exit(7)), .failed("resticbar-helper ended with exit code 7"))
    }

    func testARefusalHasTheWhyOfItsLine() {
        let lines = [HelperLine(.phase), HelperLine(.refused, why: "~/Restored/x is there already")]
        XCTAssertEqual(HelperAnswer(end: .exit(43), lines: lines, said: ["other words"]), .refused("~/Restored/x is there already"))
        XCTAssertEqual(HelperAnswer(end: .exit(43), said: ["the request isn't right"]), .refused("the request isn't right"))
    }

    func testAnyOtherEndHasResticsLastWordsReadable() {
        let said = ["Load(<config/0000000000>, 0, 0) failed: dial tcp: connection refused",
                    #"{"message_type":"exit_error","code":1,"message":"Fatal: unable to open config file"}"#, ""]
        XCTAssertEqual(HelperAnswer(end: .exit(1), said: said), .failed("Fatal: unable to open config file"))
    }

    func testWhatTheWindowSays() {
        XCTAssertNil(HelperAnswer.done.problem)
        XCTAssertNil(HelperAnswer.stopped.problem)
        XCTAssertEqual(HelperAnswer.locked.problem?.title, "The repository is locked right now. Try again in a while.")
        XCTAssertEqual(HelperAnswer.locked.problem?.canTryAgain, true)
        XCTAssertEqual(HelperAnswer.failed("words").problem, HelperAnswer.Problem(title: "The repository couldn't be read.", words: "words", canTryAgain: true))
        XCTAssertEqual(HelperAnswer.refused("why").problem, HelperAnswer.Problem(title: "This can't be done.", words: "why", canTryAgain: false))
        XCTAssertEqual(HelperAnswer.keychain("why").problem?.words, "why")
        XCTAssertEqual(HelperAnswer.badSettings.problem?.title, "The settings are wrong.")
    }

    func testTheArguments() throws {
        XCTAssertEqual(HelperAnswer.list(backup: "0123abcd", paths: ["/a", "/a/b c"]), ["list", "0123abcd", "/a", "/a/b c"])
        XCTAssertEqual(BackupCall(arguments: HelperAnswer.list(backup: "0123abcd", paths: ["/a"])), .list(backup: "0123abcd", paths: ["/a"]))
        XCTAssertEqual(BackupCall(arguments: HelperAnswer.search(text: "-a b", backups: ["0123abcd", "4567abcd"])), .search(text: "-a b", backups: ["0123abcd", "4567abcd"]))
        XCTAssertEqual(BackupCall(arguments: HelperAnswer.fetch(backup: "0123abcd", file: "/a/b c", size: 0, target: "/t/b c")),
                       .fetch(backup: "0123abcd", file: "/a/b c", size: 0, target: "/t/b c"))
        XCTAssertEqual(BackupCall(arguments: HelperAnswer.restoreCheck), .restore(writes: false))
        XCTAssertEqual(BackupCall(arguments: HelperAnswer.restoreWrite), .restore(writes: true))
        XCTAssertEqual(BackupCall(arguments: HelperAnswer.restoreLook), .restoreLook)
        XCTAssertNil(BackupCall(arguments: ["restore", "look", "x"]))
        let request = RestoreRequest(backup: "0123abcd", items: ["/data/alex/notes/a \"b\".txt"], place: "/data/alex/Restored/x")
        let input = HelperAnswer.input(request)
        XCTAssertFalse(input.contains("\n"))
        XCTAssertEqual(try RestoreRequest.read(Data(input.utf8)), request)
    }

    func testAStopThatReachedTheHelperAtItsStartIsAStop() {
        XCTAssertEqual(HelperAnswer(end: .signal(SIGINT)), .stopped)
        XCTAssertNil(HelperAnswer(end: .signal(SIGINT)).problem)
        XCTAssertEqual(HelperAnswer(end: .signal(SIGKILL)), .failed("resticbar-helper was ended by signal 9"))
    }
}
