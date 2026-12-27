import Foundation

/// Where BuildBroom keeps its files. Everything can be pointed elsewhere, so tests never touch the real ones.
public struct Locations {
    public var supportDirectory: URL
    public var logDirectory: URL

    public init(supportDirectory: URL, logDirectory: URL) {
        self.supportDirectory = supportDirectory
        self.logDirectory = logDirectory
    }

    public static var standard: Locations {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Locations(
            supportDirectory: home.appendingPathComponent("Library/Application Support/BuildBroom"),
            logDirectory: home.appendingPathComponent("Library/Logs/BuildBroom"))
    }

    public var configFile: URL { supportDirectory.appendingPathComponent("cleanup.conf") }
    public var pauseFile: URL { supportDirectory.appendingPathComponent("paused") }
    public var stateFile: URL { logDirectory.appendingPathComponent("scheduled-cleanup.state") }
    public var historyFile: URL { logDirectory.appendingPathComponent("history.tsv") }
    public var command: URL { supportDirectory.appendingPathComponent("bin/buildbroom") }
}

/// What the menu shows: whether it is set up, paused or waiting, and how the last run went.
public struct RunStatus: Equatable {
    public enum Phase: Equatable {
        case notSetUp
        case paused
        /// A run started and its Xcode step is waiting for a safe moment.
        case waiting
        case idle
    }

    public var phase: Phase
    public var nextRun: Date?
    public var lastSuccess: Date?
    public var lastResult: String?

    public init(phase: Phase, nextRun: Date? = nil, lastSuccess: Date? = nil, lastResult: String? = nil) {
        self.phase = phase; self.nextRun = nextRun; self.lastSuccess = lastSuccess; self.lastResult = lastResult
    }

    public static func read(_ locations: Locations, now: Date = Date(), calendar: Calendar = .current) -> RunStatus {
        let fm = FileManager.default
        guard let configText = try? String(contentsOf: locations.configFile, encoding: .utf8) else {
            return RunStatus(phase: .notSetUp)
        }
        let settings = CleanerSettings(configText: configText)
        let state = parseState((try? String(contentsOf: locations.stateFile, encoding: .utf8)) ?? "")
        let phase: Phase
        if fm.fileExists(atPath: locations.pauseFile.path) { phase = .paused }
        else if state["pending_since"] != nil { phase = .waiting }
        else { phase = .idle }
        return RunStatus(
            phase: phase,
            nextRun: settings.nextRun(after: now, calendar: calendar),
            lastSuccess: (state["last_run"] ?? state["last_success"]).flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) },
            lastResult: state["last_result"])
    }

    static func parseState(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            out[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        return out
    }

    /// The first line of the menu.
    public func headline(now: Date = Date()) -> String {
        switch phase {
        case .notSetUp: return "Not set up yet"
        case .paused: return "Paused"
        case .waiting: return "Waiting for a safe moment to close Xcode"
        case .idle:
            guard let next = nextRun else { return "No run scheduled" }
            return "Next run: " + next.formatted(date: .abbreviated, time: .shortened)
        }
    }

    /// The second line: when it last finished and what it removed.
    public func lastRunLine(now: Date = Date()) -> String? {
        guard let last = lastSuccess else { return nil }
        let relative = RelativeDateTimeFormatter().localizedString(for: last, relativeTo: now)
        return "Last run \(relative)" + (lastResult.map { ": \($0)" } ?? "")
    }
}
