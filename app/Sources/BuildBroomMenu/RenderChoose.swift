import AppKit
import BuildBroomCore
import SwiftUI

/// The choose window with made-up items, for the README screenshot.
enum RenderChoose {
    @MainActor
    static func write(to path: String) {
        NSApplication.shared.appearance = NSAppearance(named: .aqua)   // the same picture at any time of day
        let model = AppModel()
        var settings = CleanerSettings()
        settings.tasks = [.xcode, .worktrees, .branches, .reactNative]
        model.settings = settings
        let rows = [
            "simulator\t1258291\truntime-removed-unused-210d\tiPhone 15 [iOS-18-2]\t6A1F\t6A1F",
            "simulator\t911360\tunused-96d\tiPad Air [iOS-26-0]\t9C2B\t9C2B",
            "derived-data\t2516582\tunused-41d\tWeatherApp\t/Users/me/Projects/Weather/WeatherApp.xcodeproj\tA",
            "derived-data\t1782579\tunused-77d\tNotes\t/Users/me/Projects/Notes/Notes.xcworkspace\tB",
            "device-support\t5347737\tolder-os-version\tiPhone15,4 26.1 (23B82)\t/Users/me/Library/Developer/Xcode/iOS DeviceSupport\tC",
            "documentation-cache\t1048576\tolder-version-unused-64d\tDocumentation for Xcode 26.3\t/Users/me/Library/Developer/Xcode/DocumentationCache\tF",
            "xcode-logs\t30720\tolder-version-unused-400d\tDevice logs of Xcode 11.3\t/Users/me/Library/Developer/Xcode/iOS Device Logs\tG",
            "worktree\t184320\tmerged-and-clean\tfix-login\t/Users/me/Projects/App-fix-login\tD",
            "rn-dependencies\t655360\tunused-88d\tShop/node_modules\t/Users/me/Projects/Shop/node_modules\tE"
        ]
        model.show(items: CleanupItem.parse(rows.map { "ITEM\t\($0)" }.joined(separator: "\n")))
        Main.render(ChooseView(model: model).background(Color(nsColor: .windowBackgroundColor)), width: 720, height: 600, to: path)
    }
}
