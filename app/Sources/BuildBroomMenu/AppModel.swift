import AppKit
import Foundation
import BuildBroomCore
import SwiftUI

/// What the menu bar app knows and does. Every action goes through the `buildbroom` command.
@MainActor
final class AppModel: ObservableObject {
    @Published var status: RunStatus
    @Published var settings: CleanerSettings
    @Published var output: String = ""
    @Published var outputTitle: String = "BuildBroom"
    @Published var isBusy = false
    @Published var saveMessage: String?
    /// The output window shows a preview that "Clean Now" would carry out.
    @Published var offersClean = false
    @Published var branches: [BranchCandidate] = []
    @Published var branchNotes: [String] = []
    @Published var picked: Set<String> = []
    @Published var items: [CleanupItem] = []
    @Published var itemNotes: [String] = []
    @Published var pickedItemIDs: Set<String> = []
    @Published var history: [CleanupRun] = []
    @Published var expandedRuns: Set<String> = []

    let runner: CommandRunner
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

    // MARK: Actions

    /// Run Now starts with the list of what would go; nothing is removed until "Clean Now".
    func previewForRun() async {
        await preview()
        offersClean = true
    }

    func cleanNow() {
        guard !isBusy else { return }
        isBusy = true
        offersClean = false
        show(title: "Cleaning…", "")
        Task {
            let result = await runner.run(["run", "--now", "--yes"])
            isBusy = false
            refresh()
            show(title: result.succeeded ? "Result" : "BuildBroom finished with problems", result.output)
        }
    }

    // MARK: History

    func loadHistory() {
        history = CleanupRun.read(locations)
        // The newest run starts open.
        expandedRuns = Set(history.prefix(1).map(\.id))
    }

    func toggle(_ id: String) {
        if expandedRuns.remove(id) == nil { expandedRuns.insert(id) }
    }

    // MARK: Branches

    var pickedBranches: [BranchCandidate] { branches.filter { picked.contains($0.id) } }

    func loadBranches() async {
        isBusy = true
        var found: [BranchCandidate] = []
        var notes: [String] = []
        for repository in settings.repositories {
            let result = await runner.run(settings.branchListArguments, in: repository)
            let parsed = BranchCandidate.parse(result.output, repository: repository)
            found += parsed.branches
            notes += parsed.notes.map { "\(repository): \($0)" }
        }
        branches = found
        branchNotes = notes
        picked = []
        isBusy = false
    }

    func deletePickedBranches() async {
        let chosen = pickedBranches
        isBusy = true
        var messages: [String] = []
        for repository in settings.repositories {
            let here = chosen.filter { $0.repository == repository }
            guard !here.isEmpty else { continue }
            let result = await runner.run(settings.branchDeleteArguments(here), in: repository)
            messages.append(result.output)
        }
        await loadBranches()
        offersClean = false
        show(title: "Branch cleanup", messages.joined(separator: "\n"))
    }

    /// Signing in is done by GitHub's own tool in Terminal; BuildBroom never sees a password or token.
    func signInToGitHub() {
        runInTerminal("BuildBroom GitHub Sign-in.command", """
        if command -v gh >/dev/null; then gh auth login; else echo "Install the GitHub CLI first: https://cli.github.com"; fi
        """)
    }

    /// Lists what a run would remove, without removing anything.
    func preview() async {
        isBusy = true
        offersClean = false
        let result = await runner.run(["run", "--dry-run"])
        isBusy = false
        show(title: "What a run would remove", result.output)
    }

    func check() async {
        isBusy = true
        offersClean = false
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
        runInTerminal("BuildBroom Setup.command", "\"\(locations.command.path)\" setup")
    }

    private func runInTerminal(_ fileName: String, _ command: String) {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let text = "#!/bin/bash\nclear\n\(command)\necho\nread -n 1 -s -r -p \"Press any key to close.\"\n"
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

    func show(title: String, _ text: String) {
        outputTitle = title
        output = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
