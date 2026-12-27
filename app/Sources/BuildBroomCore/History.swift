import Foundation

/// One cleanup and what it removed, read from the record the scripts write.
public struct CleanupRun: Identifiable, Equatable {
    public struct Item: Equatable {
        public let kind: String
        public let sizeKB: Int
        public let name: String
    }

    public let id: String
    public let date: Date
    /// "scheduled", "now" or "by hand".
    public var how: String = "by hand"
    public var items: [Item] = []
    public var problems: [String] = []

    public var sizeKB: Int { items.reduce(0) { $0 + $1.sizeKB } }

    /// Newest first. A line that cannot be read is left out.
    public static func parse(_ text: String) -> [CleanupRun] {
        var runs: [CleanupRun] = []
        var position: [String: Int] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let field = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard field.count == 5, let time = TimeInterval(field[0]), let size = Int(field[3]) else { continue }
            let id = field[1]
            if position[id] == nil {
                position[id] = runs.count
                runs.append(CleanupRun(id: id, date: Date(timeIntervalSince1970: time)))
            }
            guard let index = position[id] else { continue }
            switch field[2] {
            case "run": runs[index].how = field[4]
            case "problem": runs[index].problems.append(field[4])
            default: runs[index].items.append(Item(kind: field[2], sizeKB: size, name: field[4]))
            }
        }
        return runs.reversed()
    }

    public static func read(_ locations: Locations) -> [CleanupRun] {
        parse((try? String(contentsOf: locations.historyFile, encoding: .utf8)) ?? "")
    }

    public static func size(_ kilobytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(kilobytes) * 1024, countStyle: .memory)
    }

    public var summary: String {
        guard !items.isEmpty else { return "Nothing removed" }
        return "\(items.count) \(items.count == 1 ? "item" : "items"), about \(Self.size(sizeKB))"
    }
}
