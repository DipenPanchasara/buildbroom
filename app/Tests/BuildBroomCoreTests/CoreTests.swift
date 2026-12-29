import XCTest
@testable import BuildBroomCore

final class SettingsTests: XCTestCase {
    func testDefaultsRoundTripThroughTheConfigText() {
        let original = CleanerSettings()
        XCTAssertEqual(CleanerSettings(configText: original.configText), original)
    }

    func testReadsTheKeysTheTerminalInstallerWrites() {
        let text = """
        FREQUENCY=weekly
        SCHEDULE_DAYS=1,4
        TIME_OF_DAY=08:30
        TASKS=worktrees,xcode
        BRANCH_SCOPE=local
        XCODE_STEPS=derived-data,spm-cache
        XCODE_DAYS=14
        CLOSE_XCODE=no
        WARNING=notification
        NOTIFY=no
        REPO=/a,/b
        """
        let s = CleanerSettings(configText: text)
        XCTAssertEqual(s.weekdays, [1, 4])
        XCTAssertEqual(s.hour, 8)
        XCTAssertEqual(s.minute, 30)
        XCTAssertEqual(s.tasks, [.worktrees, .xcode])
        XCTAssertEqual(s.branchScope, .local)
        XCTAssertEqual(s.xcodeMode, .custom)
        XCTAssertEqual(s.xcodeSteps, [.derivedData, .spmCache])
        XCTAssertEqual(s.xcodeDays, 14)
        XCTAssertFalse(s.closeXcode)
        XCTAssertEqual(s.warning, .notification)
        XCTAssertFalse(s.notify)
        XCTAssertEqual(s.repositories, ["/a", "/b"])
    }

    func testBadValuesKeepTheDefaults() {
        let s = CleanerSettings(configText: "FREQUENCY=hourly\nTIME_OF_DAY=99:99\nWARNING=loud\nRETRY_MINUTES=0")
        XCTAssertEqual(s.frequency, .weekly)
        XCTAssertEqual(s.hour, 10)
        XCTAssertEqual(s.warning, .fullscreen)
        XCTAssertEqual(s.retryMinutes, 1)
    }

    func testMonthlyKeepsTheDayOfMonth() {
        var s = CleanerSettings()
        s.frequency = .monthly
        s.dayOfMonth = 15
        XCTAssertEqual(CleanerSettings(configText: s.configText).dayOfMonth, 15)
        XCTAssertTrue(s.configText.contains("SCHEDULE_DAYS=15"))
    }

    func testValuesCannotInjectExtraLines() {
        var s = CleanerSettings()
        s.keepBranches = "release\nNOTIFY=no"
        XCTAssertTrue(CleanerSettings(configText: s.configText).notify)
    }

    func testProblemsAreReportedInPlainWords() {
        var s = CleanerSettings()
        XCTAssertEqual(s.problems.count, 1, "repositories are missing")
        s.repositories = ["/repo"]
        XCTAssertTrue(s.problems.isEmpty)
        s.tasks = []
        XCTAssertEqual(s.problems, ["Choose at least one thing to clean."])
        s.tasks = [.xcode]
        s.xcodeMode = .custom
        s.xcodeSteps = []
        XCTAssertEqual(s.problems, ["Choose at least one Xcode step."])
    }
}

final class ScheduleTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testWeeklyPicksTheNearestChosenDay() {
        var s = CleanerSettings()
        s.frequency = .weekly
        s.weekdays = [1, 4]            // Monday and Thursday
        s.hour = 8; s.minute = 30
        // 2027-01-05 is a Tuesday: the next run is Thursday the 7th.
        XCTAssertEqual(s.nextRun(after: date(2027, 1, 5, 12), calendar: calendar), date(2027, 1, 7, 8, 30))
        // Before the time on a chosen day, it runs that same day.
        XCTAssertEqual(s.nextRun(after: date(2027, 1, 7, 7), calendar: calendar), date(2027, 1, 7, 8, 30))
    }

    func testDailyRollsToTomorrowAfterTheTime() {
        var s = CleanerSettings()
        s.frequency = .daily
        s.hour = 9; s.minute = 0
        XCTAssertEqual(s.nextRun(after: date(2027, 1, 5, 9, 30), calendar: calendar), date(2027, 1, 6, 9))
    }

    func testMonthlyUsesTheDayOfMonth() {
        var s = CleanerSettings()
        s.frequency = .monthly
        s.dayOfMonth = 3
        s.hour = 6; s.minute = 0
        XCTAssertEqual(s.nextRun(after: date(2027, 1, 5, 0), calendar: calendar), date(2027, 2, 3, 6))
    }

    func testNoWeekdayMeansNoRun() {
        var s = CleanerSettings()
        s.weekdays = []
        XCTAssertNil(s.nextRun(after: Date(), calendar: calendar))
    }

    func testSummaryReadsLikeTheInstaller() {
        var s = CleanerSettings()
        s.weekdays = [1, 4]
        s.hour = 8; s.minute = 5
        XCTAssertEqual(s.scheduleSummary, "every Monday, Thursday at 08:05")
    }
}

final class StatusTests: XCTestCase {
    private var dir: URL!
    private var locations: Locations!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("support"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("logs"), withIntermediateDirectories: true)
        locations = Locations(supportDirectory: dir.appendingPathComponent("support"),
                              logDirectory: dir.appendingPathComponent("logs"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func installConfig() throws {
        try CleanerSettings().configText.write(to: locations.configFile, atomically: true, encoding: .utf8)
    }

    func testNotSetUpWithoutAConfigFile() {
        XCTAssertEqual(RunStatus.read(locations).phase, .notSetUp)
        XCTAssertEqual(RunStatus.read(locations).headline(), "Not set up yet")
    }

    func testIdleShowsTheNextRun() throws {
        try installConfig()
        let status = RunStatus.read(locations)
        XCTAssertEqual(status.phase, .idle)
        XCTAssertNotNil(status.nextRun)
        XCTAssertTrue(status.headline().hasPrefix("Next run:"))
    }

    func testPausedWinsOverEverythingElse() throws {
        try installConfig()
        try "pending_since=1".write(to: locations.stateFile, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: locations.pauseFile.path, contents: Data())
        XCTAssertEqual(RunStatus.read(locations).phase, .paused)
        XCTAssertEqual(RunStatus.read(locations).headline(), "Paused")
    }

    func testPendingRunShowsAsWaiting() throws {
        try installConfig()
        try "pending_since=1700000000".write(to: locations.stateFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(RunStatus.read(locations).phase, .waiting)
    }

    func testLastRunLineShowsTheResult() throws {
        try installConfig()
        let now = Date()
        let state = "last_success=\(Int(now.timeIntervalSince1970) - 7200)\nlast_result=Removed 3 worktrees. Freed 12 GB."
        try state.write(to: locations.stateFile, atomically: true, encoding: .utf8)
        let line = RunStatus.read(locations, now: now).lastRunLine(now: now)
        XCTAssertNotNil(line)
        XCTAssertTrue(line!.hasSuffix("Removed 3 worktrees. Freed 12 GB."))
    }
}

final class BranchTests: XCTestCase {
    func testListOutputIsSplitIntoBranchesAndNotes() {
        let parsed = BranchCandidate.parse("Could not fetch\nremote\tdone\tabc\t4\t2\n", repository: "/r")
        XCTAssertEqual(parsed.branches.map(\.pick), ["remote:done:abc"])
        XCTAssertEqual(parsed.notes, ["Could not fetch"])
    }

    func testDeleteArgumentsNameOnlyThePickedBranches() {
        var settings = CleanerSettings()
        settings.branchScope = .local
        settings.keepBranches = "one, two"
        let picked = BranchCandidate.parse("local\tdone\tabc\t4\t2", repository: "/r").branches
        XCTAssertEqual(settings.branchDeleteArguments(picked),
                       ["branches", "--local", "--keep", "one", "--keep", "two", "--pick", "local:done:abc"])
        XCTAssertFalse(settings.branchDeleteArguments(picked).contains("--apply"))
    }
}

final class CleanupItemTests: XCTestCase {
    func testItemsAndNotesAreReadFromTheCommand() {
        let found = CleanupItem.parse("""
        🧹 BuildBroom Xcode Cleanup (dry-run)
        ITEM\tderived-data\t10\tunused-41d\tApp\t/p/App.xcodeproj\t/d/App-abc
        ITEM\tderived-data\t10\tunused-41d\tApp\t/p/App.xcodeproj\t/d/App-abc
        ⏭️  Gradle skipped: a Gradle daemon is running.
        ℹ️  Nothing was deleted.
        """)
        XCTAssertEqual(found.items.map(\.id), ["/d/App-abc"])
        XCTAssertEqual(found.items.first?.category, .derivedData)
        XCTAssertEqual(found.notes, ["⏭️  Gradle skipped: a Gradle daemon is running."])
    }

    func testOnlyWhatARunRemovesStartsTicked() {
        var settings = CleanerSettings()
        settings.xcodeMode = .standard
        let item = { (kind: String) in CleanupItem(kind: kind, sizeKB: 1, reason: "r", name: "n", detail: "d", id: kind) }
        XCTAssertTrue(settings.removesByDefault(item("derived-data")))
        XCTAssertFalse(settings.removesByDefault(item("spm-cache")))
        for kind in ["documentation-cache", "xcode-logs"] {
            XCTAssertNotEqual(item(kind).category, .other)
            settings.xcodeMode = .standard
            XCTAssertFalse(settings.removesByDefault(item(kind)))
            settings.xcodeMode = .all
            XCTAssertTrue(settings.removesByDefault(item(kind)))
        }
        XCTAssertFalse(settings.removesByDefault(item("emulator")))
        XCTAssertFalse(settings.removesByDefault(item("rn-dependencies")))
        XCTAssertFalse(settings.removesByDefault(item("something-new")))
    }
}
