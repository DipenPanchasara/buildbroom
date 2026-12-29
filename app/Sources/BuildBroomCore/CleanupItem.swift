import Foundation

/// One thing that could be removed, as `buildbroom items` prints it.
public struct CleanupItem: Equatable, Identifiable {
    /// The groups on the choose screen, in the order they are shown.
    public enum Category: String, CaseIterable {
        case simulators, derivedData, compilerCaches, deviceSupport, packageDownloads, documentation, xcodeLogs, worktrees
        case gradle, androidStudio, emulators, systemImages
        case flutterBuilds, pubCache, reactNativeBuilds, dependencies, metroCaches, packageCaches, other

        public var title: String {
            switch self {
            case .simulators: return "Old and unused simulators"
            case .derivedData: return "DerivedData by project"
            case .compilerCaches: return "Compiler caches"
            case .deviceSupport: return "Device symbols of older system versions"
            case .packageDownloads: return "Swift package downloads"
            case .documentation: return "Documentation of older Xcode versions"
            case .xcodeLogs: return "Device logs of older Xcode versions"
            case .worktrees: return "Merged worktrees"
            case .gradle: return "Old Gradle versions and caches"
            case .androidStudio: return "Caches of older Android Studio versions"
            case .emulators: return "Unused emulators (with the apps and data on them)"
            case .systemImages: return "System images no emulator uses"
            case .flutterBuilds: return "Flutter build folders"
            case .pubCache: return "Flutter pub cache"
            case .reactNativeBuilds: return "React Native build folders"
            case .dependencies: return "node_modules and Pods of idle projects"
            case .metroCaches: return "Metro caches"
            case .packageCaches: return "npm, Yarn and CocoaPods caches"
            case .other: return "Other"
            }
        }

        private static let kinds: [String: Category] = [
            "simulator": .simulators, "derived-data": .derivedData, "compiler-caches": .compilerCaches,
            "device-support": .deviceSupport, "spm-cache": .packageDownloads, "worktree": .worktrees,
            "documentation-cache": .documentation, "xcode-logs": .xcodeLogs,
            "gradle-cache": .gradle, "gradle-wrapper": .gradle, "studio-cache": .androidStudio,
            "emulator": .emulators, "system-image": .systemImages, "flutter-build": .flutterBuilds,
            "pub-cache": .pubCache, "rn-build": .reactNativeBuilds, "rn-dependencies": .dependencies,
            "metro-cache": .metroCaches, "package-cache": .packageCaches
        ]

        public init(kind: String) { self = Self.kinds[kind] ?? .other }
    }

    public var kind: String
    public var sizeKB: Int
    public var reason: String
    public var name: String
    /// The project or folder the item belongs to.
    public var detail: String
    /// What `buildbroom remove` takes: the folder's path, or a simulator's identifier.
    public var id: String

    public var category: Category { Category(kind: kind) }

    public var reasonText: String { reason.replacingOccurrences(of: "-", with: " ") }

    /// Splits what the command printed into items and the notes worth showing (skipped steps and warnings).
    public static func parse(_ output: String) -> (items: [CleanupItem], notes: [String]) {
        var items: [CleanupItem] = []
        var seen: Set<String> = []
        var notes: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let field = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if field.count == 7, field[0] == "ITEM", let size = Int(field[2]) {
                guard seen.insert(field[6]).inserted else { continue }
                items.append(CleanupItem(kind: field[1], sizeKB: size, reason: field[3], name: field[4], detail: field[5], id: field[6]))
            } else if ["ℹ️", "⏭️", "⚠️", "❌"].contains(where: { line.hasPrefix($0) }), !line.contains("Nothing was deleted") {
                notes.append(String(line))
            }
        }
        return (items, notes)
    }
}

extension CleanerSettings {
    /// Whether a normal run would remove this item, so the choose screen starts with it ticked.
    public func removesByDefault(_ item: CleanupItem) -> Bool {
        switch item.category {
        case .worktrees: return true
        case .simulators: return xcodeRuns(.simulators)
        case .derivedData: return xcodeRuns(.derivedData)
        case .compilerCaches: return xcodeRuns(.compilerCaches)
        case .deviceSupport: return xcodeRuns(.deviceSupport)
        case .packageDownloads: return xcodeRuns(.spmCache)
        case .documentation: return xcodeRuns(.documentationCache)
        case .xcodeLogs: return xcodeRuns(.xcodeLogs)
        case .gradle: return androidSteps.contains(.gradle)
        case .androidStudio: return androidSteps.contains(.studioCaches)
        case .emulators: return androidSteps.contains(.emulators)
        case .systemImages: return androidSteps.contains(.systemImages)
        case .flutterBuilds: return flutterSteps.contains(.build)
        case .pubCache: return flutterSteps.contains(.pubCache)
        case .reactNativeBuilds: return reactNativeSteps.contains(.build)
        case .dependencies: return reactNativeSteps.contains(.dependencies)
        case .metroCaches: return reactNativeSteps.contains(.metroCache)
        case .packageCaches: return reactNativeSteps.contains(.packageCaches)
        case .other: return false
        }
    }

    private func xcodeRuns(_ step: XcodeStep) -> Bool {
        switch xcodeMode {
        case .all: return true
        case .standard: return [.simulators, .derivedData, .deviceSupport].contains(step)
        case .custom: return xcodeSteps.contains(step)
        }
    }
}
