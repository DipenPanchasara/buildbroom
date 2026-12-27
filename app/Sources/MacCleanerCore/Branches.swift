import Foundation

/// A branch whose pull request is merged, as `maccleaner branches --list` prints it.
public struct BranchCandidate: Equatable, Hashable, Identifiable {
    public enum Scope: String { case local, remote }

    public var repository: String
    public var scope: Scope
    public var name: String
    public var sha: String
    public var pullRequest: String
    public var ageDays: String

    public var id: String { "\(repository) \(pick)" }
    /// What `maccleaner branches --pick` takes. Git does not allow ":" in a branch name.
    public var pick: String { "\(scope.rawValue):\(name):\(sha)" }

    /// Splits what the command printed into branches and other lines (warnings and errors).
    public static func parse(_ output: String, repository: String) -> (branches: [BranchCandidate], notes: [String]) {
        var branches: [BranchCandidate] = []
        var notes: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if fields.count == 5, let scope = Scope(rawValue: fields[0]) {
                branches.append(BranchCandidate(repository: repository, scope: scope, name: fields[1], sha: fields[2],
                                                pullRequest: fields[3], ageDays: fields[4]))
            } else {
                notes.append(String(line))
            }
        }
        return (branches, notes)
    }
}

extension CleanerSettings {
    /// The options every `maccleaner branches` call takes from the settings.
    private var branchOptions: [String] {
        var out: [String] = []
        if branchScope == .local { out.append("--local") }
        if branchScope == .remote { out.append("--remote") }
        for name in keepBranches.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
            out += ["--keep", name]
        }
        return out
    }

    public var branchListArguments: [String] { ["branches", "--list"] + branchOptions }

    /// Deletes exactly the picked branches; the app has already asked for confirmation.
    public func branchDeleteArguments(_ picked: [BranchCandidate]) -> [String] {
        ["branches"] + branchOptions + picked.flatMap { ["--pick", $0.pick] }
    }
}
