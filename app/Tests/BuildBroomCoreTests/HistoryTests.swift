import XCTest
@testable import BuildBroomCore

final class HistoryTests: XCTestCase {
    func testRunsAreNewestFirstAndSizesAddUp() {
        let runs = CleanupRun.parse("""
        1798000000\ta\trun\t0\tscheduled
        1798000001\ta\tsimulator\t2048\tOld phone
        1798000002\ta\tderived-data\t1024\tApp-x
        1798000003\ta\tproblem\t0\tWorktree cleanup failed
        broken line
        1798000900\tb\tworktree\t512\tfix (/tmp/fix)
        """)
        XCTAssertEqual(runs.map(\.id), ["b", "a"])
        XCTAssertEqual(runs[0].how, "by hand")
        XCTAssertEqual(runs[1].how, "scheduled")
        XCTAssertEqual(runs[1].sizeKB, 3072)
        XCTAssertEqual(runs[1].problems, ["Worktree cleanup failed"])
    }

    func testARunThatRemovedNothingSaysSo() {
        XCTAssertEqual(CleanupRun.parse("1\ta\trun\t0\tnow").first?.summary, "Nothing removed")
    }
}

final class AndroidSettingsTests: XCTestCase {
    func testAndroidIsOffUntilChosen() {
        XCTAssertFalse(CleanerSettings().tasks.contains(.android))
        XCTAssertEqual(CleanerSettings(configText: "TASKS=xcode").androidSteps, [.gradle, .studioCaches])
    }

    func testAndroidSettingsSurviveSaving() {
        var settings = CleanerSettings(configText: "TASKS=android\nANDROID_STEPS=all\nGRADLE_HOME_DIR=/Volumes/x/gradle")
        settings.keepEmulators = "Pixel_9"
        XCTAssertEqual(CleanerSettings(configText: settings.configText), settings)
        XCTAssertEqual(settings.androidSteps.count, 4)
    }
}

final class FlutterSettingsTests: XCTestCase {
    func testFlutterIsOffUntilChosenAndSurvivesSaving() {
        XCTAssertFalse(CleanerSettings().tasks.contains(.flutter))
        let settings = CleanerSettings(configText: "TASKS=flutter\nFLUTTER_STEPS=all\nPROJECT_DIRS=/a,/b")
        XCTAssertEqual(settings.projectFolders, ["/a", "/b"])
        XCTAssertEqual(CleanerSettings(configText: settings.configText), settings)
        XCTAssertTrue(settings.problems.isEmpty)
    }
}

final class ReactNativeSettingsTests: XCTestCase {
    func testReactNativeIsOffUntilChosenAndSurvivesSaving() {
        XCTAssertFalse(CleanerSettings().tasks.contains(.reactNative))
        let settings = CleanerSettings(configText: "TASKS=react-native\nRN_STEPS=all\nPROJECT_DIRS=/a")
        XCTAssertEqual(settings.tasks, [.reactNative])
        XCTAssertEqual(settings.reactNativeSteps.count, 4)
        XCTAssertEqual(CleanerSettings(configText: settings.configText), settings)
    }
}
