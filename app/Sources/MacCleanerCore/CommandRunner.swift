import Foundation

public struct CommandResult {
    public var exitCode: Int32
    public var output: String
    public var succeeded: Bool { exitCode == 0 }
}

/// Runs the `maccleaner` command and returns what it printed. The app never repeats the cleanup logic.
public struct CommandRunner {
    public var locations: Locations

    public init(locations: Locations = .standard) { self.locations = locations }

    public var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: locations.command.path) }

    public func run(_ arguments: [String], in directory: String? = nil) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: runBlocking(arguments, in: directory))
            }
        }
    }

    public func runBlocking(_ arguments: [String], in directory: String? = nil) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [locations.command.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        // An app started at login has a short PATH; git and gh may come from Homebrew, MacPorts or Nix.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "\(home)/.local/bin",
                               "\(home)/.nix-profile/bin", "/run/current-system/sw/bin",
                               "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        // There is nowhere to type a password here, so git must fail instead of waiting.
        environment["GIT_TERMINAL_PROMPT"] = "0"
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch {
            return CommandResult(exitCode: 127, output: "Could not start maccleaner: \(error.localizedDescription)")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandResult(exitCode: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// Saves the settings and rewrites the schedule from them.
    public func apply(_ settings: CleanerSettings) async -> CommandResult {
        do {
            try FileManager.default.createDirectory(at: locations.supportDirectory, withIntermediateDirectories: true)
            try settings.configText.write(to: locations.configFile, atomically: true, encoding: .utf8)
        } catch {
            return CommandResult(exitCode: 1, output: "Could not save the settings: \(error.localizedDescription)")
        }
        return await run(["configure", "--yes"])
    }
}
