import AppKit
import MacCleanerCore
import SwiftUI

struct MenuContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.status.headline())
        if let last = model.status.lastRunLine() { Text(last) }
        Divider()
        if model.isSetUp {
            Button(model.isBusy ? "Working…" : "Run Now") { model.runNow() }.disabled(model.isBusy)
            Button("Preview What Would Be Removed…") {
                Task { await model.preview(); bringToFront("output") }
            }.disabled(model.isBusy)
            Button(model.isPaused ? "Resume Schedule" : "Pause Schedule") { model.togglePause() }
        } else {
            Button("Set Up…") { model.openSetupInTerminal() }
        }
        Divider()
        Button("Settings…") { bringToFront("settings") }.keyboardShortcut(",")
        Button("Check Setup…") { Task { await model.check(); bringToFront("output") } }
        Button("Open Logs") { model.openLogs() }
        Divider()
        Button("Quit MacCleaner") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }

    private func bringToFront(_ id: String) {
        model.refresh()
        if id == "settings" { model.reloadSettings() }
        openWindow(id: id)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

struct OutputView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.outputTitle).font(.headline)
            ScrollView {
                Text(model.output.isEmpty ? "Nothing to show." : model.output)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .padding()
        .frame(minWidth: 560, minHeight: 320)
    }
}

struct MacCleanerApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.iconName)
        }
        Window("MacCleaner Settings", id: "settings") { SettingsView(model: model) }
            .windowResizability(.contentSize)
        Window("MacCleaner", id: "output") { OutputView(model: model) }
    }

    init() {}
}

@main
enum Main {
    static func main() {
        // `MacCleaner --render-settings out.png` draws the settings window to a picture and quits, to check the layout.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--render-settings"), index + 1 < arguments.count {
            renderSettings(to: arguments[index + 1])
            return
        }
        MacCleanerApp.main()
    }

    @MainActor
    private static func renderSettings(to path: String) {
        _ = NSApplication.shared
        let model = AppModel()
        var settings = CleanerSettings()
        settings.repositories = ["/Users/me/Projects/App", "/Users/me/Projects/Library"]
        settings.keepBranches = "release"
        model.settings = settings
        let host = NSHostingView(rootView: SettingsView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
    }
}
