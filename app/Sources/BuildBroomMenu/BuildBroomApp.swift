import AppKit
import BuildBroomCore
import SwiftUI

struct MenuContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.status.headline())
        if let last = model.status.lastRunLine() { Text(last) }
        Divider()
        if model.isSetUp {
            Button(model.isBusy ? "Working…" : "Run Now…") {
                Task { bringToFront("output"); await model.previewForRun() }
            }.disabled(model.isBusy)
            Button("Choose What to Clean…") {
                model.reloadSettings()
                bringToFront("choose")
                Task { await model.loadItems() }
            }.disabled(model.isBusy)
            Button("Review Branches…") {
                model.reloadSettings()
                bringToFront("branches")
                Task { await model.loadBranches() }
            }.disabled(model.isBusy || !model.settings.tasks.contains(.branches))
            Button("Preview What Would Be Removed…") {
                Task { await model.preview(); bringToFront("output") }
            }.disabled(model.isBusy)
            Button(model.isPaused ? "Resume Schedule" : "Pause Schedule") { model.togglePause() }
            Button("History…") {
                model.loadHistory()
                bringToFront("history")
            }
        } else {
            Button("Set Up…") { model.openSetupInTerminal() }
        }
        Divider()
        Button("Settings…") { bringToFront("settings") }.keyboardShortcut(",")
        Button("Check Setup…") { Task { await model.check(); bringToFront("output") } }
        Button("Open Logs") { model.openLogs() }
        Divider()
        Text(AppVersion.line(Bundle.main.infoDictionary))
        Button("Quit BuildBroom") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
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
    @Environment(\.dismiss) private var dismiss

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
            if model.offersClean {
                HStack {
                    Text("Nothing has been removed yet. Branches are chosen in Review Branches.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.offersClean = false; dismiss() }
                    Button("Clean Now") { model.cleanNow() }.disabled(model.isBusy)
                }
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 320)
    }
}

struct BuildBroomApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(nsImage: MenuBarIcon.image(for: model.status.phase))
        }
        Window("BuildBroom Settings", id: "settings") { SettingsView(model: model) }
            .windowResizability(.contentSize)
        Window("BuildBroom", id: "output") { OutputView(model: model) }
        Window("BuildBroom Choose", id: "choose") { ChooseView(model: model) }
        Window("BuildBroom Branches", id: "branches") { BranchReviewView(model: model) }
        Window("BuildBroom History", id: "history") { HistoryView(model: model) }
    }

    init() {}
}

@main
enum Main {
    static func main() {
        if let index = CommandLine.arguments.firstIndex(of: "--notify"), index + 2 < CommandLine.arguments.count {
            Notifier.send(title: CommandLine.arguments[index + 1], message: CommandLine.arguments[index + 2])
        }
        // `--render-menu-icons out.png` draws the four menu bar states, enlarged.
        if let index = CommandLine.arguments.firstIndex(of: "--render-menu-icons"), index + 1 < CommandLine.arguments.count {
            renderMenuIcons(to: CommandLine.arguments[index + 1])
            return
        }
        // `--render-preview out.png` draws the Run Now list with made-up folders.
        if let index = CommandLine.arguments.firstIndex(of: "--render-preview"), index + 1 < CommandLine.arguments.count {
            renderPreview(to: CommandLine.arguments[index + 1])
            return
        }
        // `--render-history out.png` draws the history window with made-up runs.
        if let index = CommandLine.arguments.firstIndex(of: "--render-history"), index + 1 < CommandLine.arguments.count {
            renderHistory(to: CommandLine.arguments[index + 1])
            return
        }
        // `--render-choose out.png` draws the choose window with made-up items.
        if let index = CommandLine.arguments.firstIndex(of: "--render-choose"), index + 1 < CommandLine.arguments.count {
            RenderChoose.write(to: CommandLine.arguments[index + 1])
            return
        }
        // `--render-branches out.png` draws the branch window with made-up branches.
        if let index = CommandLine.arguments.firstIndex(of: "--render-branches"), index + 1 < CommandLine.arguments.count {
            renderBranches(to: CommandLine.arguments[index + 1])
            return
        }
        // `BuildBroom --render-settings out.png` draws the settings window to a picture and quits, to check the layout.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--render-settings"), index + 1 < arguments.count {
            renderSettings(to: arguments[index + 1])
            return
        }
        BuildBroomApp.main()
    }

    @MainActor
    private static func renderMenuIcons(to path: String) {
        _ = NSApplication.shared
        let phases: [RunStatus.Phase] = [.idle, .paused, .waiting, .notSetUp]
        let row = HStack(spacing: 24) {
            ForEach(0..<phases.count, id: \.self) { index in
                Image(nsImage: MenuBarIcon.image(for: phases[index])).renderingMode(.template).foregroundStyle(.black)
                    .scaleEffect(5).frame(width: 96, height: 96)
            }
        }
        .padding().background(Color.white)
        render(row, width: 500, height: 130, to: path)
    }

    @MainActor
    private static func renderPreview(to path: String) {
        _ = NSApplication.shared
        let model = AppModel()
        model.outputTitle = "What a run would remove"
        model.output = """
        📱 Simulators (unused for 30 days)
            1)     1.2G  iPhone 15 [iOS-18-2]  (runtime-removed-unused-210d)
            2)     890M  iPad Air [iOS-26-0]  (unused-96d)

        🗂  DerivedData (not used for 30 days)
            3)     2.4G  SampleApp-abcdefghijklmnopqrstuvwxyzab  (unused-41d)

        📲 Device symbols (older system versions of the same device)
            4)     5.1G  iPhone15,4 26.1 (23B82)  (older-os-version)

        Found 4 items, about 9.6G.
        """
        model.offersClean = true
        render(OutputView(model: model), width: 640, height: 380, to: path)
    }

    @MainActor
    private static func renderHistory(to path: String) {
        _ = NSApplication.shared
        let model = AppModel()
        model.history = CleanupRun.parse("""
        1797762600\ta\trun\t0\tscheduled
        1797762601\ta\tsimulator\t911360\tiPad Air [iOS-26-0]
        1798367400\tb\trun\t0\tscheduled
        1798367401\tb\tsimulator\t1258291\tiPhone 15 [iOS-18-2]
        1798367402\tb\tderived-data\t2516582\tSampleApp-abcdefghijklmnopqrstuvwxyzab
        1798367403\tb\tdevice-support\t5347737\tiPhone15,4 26.1 (23B82)
        1798367404\tb\tworktree\t184320\tfix-login
        """)
        model.expandedRuns = ["b"]
        render(HistoryView(model: model), width: 620, height: 380, to: path)
    }

    @MainActor
    private static func renderBranches(to path: String) {
        _ = NSApplication.shared
        let model = AppModel()
        model.settings.repositories = ["/Users/me/Projects/App"]
        model.branches = BranchCandidate.parse("local\tfix-login\tabc\t41\t12\nremote\tfix-login\tabc\t41\t12\nremote\tdark-mode\tdef\t38\t20",
                                               repository: "/Users/me/Projects/App").branches
        model.picked = [model.branches[0].id]
        render(BranchReviewView(model: model), width: 620, height: 360, to: path)
    }

    @MainActor
    private static func renderSettings(to path: String) {
        _ = NSApplication.shared
        let model = AppModel()
        var settings = CleanerSettings()
        settings.repositories = ["/Users/me/Projects/App", "/Users/me/Projects/Library"]
        settings.keepBranches = "release"
        model.settings = settings
        render(SettingsView(model: model), width: 560, height: 640, to: path)
    }

    @MainActor
    static func render(_ view: some View, width: Int, height: Int, to path: String) {
        NSApplication.shared.appearance = NSAppearance(named: .aqua)   // the same picture in dark mode
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
    }
}
