import AppKit
import Foundation
import MacCleanerCore
import SwiftUI

/// What the menu bar app knows and does. Every action goes through the `maccleaner` command.
@MainActor
final class AppModel: ObservableObject {
    @Published var status: RunStatus
    @Published var settings: CleanerSettings
    @Published var output: String = ""
    @Published var outputTitle: String = "MacCleaner"
    @Published var isBusy = false
    @Published var saveMessage: String?

    private let runner: CommandRunner
    private let locations: Locations
    private var timer: Timer?

    init(locations: Locations = .standard) {
        self.locations = locations
        self.runner = CommandRunner(locations: locations)
        self.status = RunStatus.read(locations)
        self.settings = Self.loadSettings(locations)
    }

    /// Reads the status now and again every 30 seconds, so the menu is never stale.
    func startRefreshing() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() { status = RunStatus.read(locations) }

    private static func loadSettings(_ locations: Locations) -> CleanerSettings {
        (try? String(contentsOf: locations.configFile, encoding: .utf8)).map(CleanerSettings.init(configText:)) ?? CleanerSettings()
    }

    var isSetUp: Bool { status.phase != .notSetUp }
    var isPaused: Bool { status.phase == .paused }

    /// The menu bar symbol: it changes when paused or waiting.
    var iconName: String {
        switch status.phase {
        case .paused: return "pause.circle"
        case .waiting: return "clock"
        case .notSetUp: return "questionmark.circle"
        case .idle: return "sparkles"
        }
    }

    // MARK: Actions

    func runNow() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            let result = await runner.run(["run", "--now"])
            isBusy = false
            refresh()
            if !result.succeeded { show(title: "MacCleaner could not finish", result.output) }
        }
    }

    /// Lists what a run would remove, without removing anything.
    func preview() async {
        isBusy = true
        let result = await runner.run(["run", "--dry-run"])
        isBusy = false
        show(title: "What a run would remove", result.output)
    }

    func check() async {
        isBusy = true
        let result = await runner.run(["check"])
        isBusy = false
        show(title: "Setup check", result.output)
    }

    func togglePause() {
        Task {
            _ = await runner.run([isPaused ? "resume" : "pause"])
            refresh()
        }
    }

    func openLogs() { Task { _ = await runner.run(["logs"]) } }

    /// The terminal wizard checks the Mac and offers fixes, so first-time setup happens there.
    func openSetupInTerminal() {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("MacCleaner Setup.command")
        let text = "#!/bin/bash\nclear\n\"\(locations.command.path)\" setup\necho\nread -n 1 -s -r -p \"Press any key to close.\"\n"
        try? text.write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        NSWorkspace.shared.open(script)
    }

    func reloadSettings() {
        settings = Self.loadSettings(locations)
        saveMessage = nil
    }

    func saveSettings() async {
        let problems = settings.problems
        guard problems.isEmpty else { saveMessage = problems.joined(separator: " "); return }
        isBusy = true
        let result = await runner.apply(settings)
        isBusy = false
        refresh()
        if result.succeeded {
            saveMessage = "Saved. The schedule is \(settings.scheduleSummary)."
        } else {
            saveMessage = "Could not apply the settings:\n" + result.output.split(separator: "\n").suffix(6).joined(separator: "\n")
        }
    }

    private func show(title: String, _ text: String) {
        outputTitle = title
        output = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
