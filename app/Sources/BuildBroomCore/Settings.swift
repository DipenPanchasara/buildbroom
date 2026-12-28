import Foundation

/// The settings in `cleanup.conf`. The file is plain `KEY=value` lines; this type reads and writes the same keys
/// as `buildbroom setup`, so the menu bar app and the terminal always agree.
public struct CleanerSettings: Equatable {
    public enum Frequency: String, CaseIterable, Identifiable {
        case daily, weekly, monthly
        public var id: String { rawValue }
    }
    public enum Task: String, CaseIterable, Identifiable {
        case worktrees, branches, xcode, android, flutter
        case reactNative = "react-native"
        public var id: String { rawValue }
    }
    public enum BranchScope: String, CaseIterable, Identifiable {
        case local, remote, both
        public var id: String { rawValue }
    }
    public enum Warning: String, CaseIterable, Identifiable {
        case fullscreen, notification, none
        public var id: String { rawValue }
    }
    /// The steps of the Xcode cleanup, named as `buildbroom xcode` names them.
    public enum XcodeStep: String, CaseIterable, Identifiable {
        case simulators
        case derivedData = "derived-data"
        case deviceSupport = "device-support"
        case spmCache = "spm-cache"
        case compilerCaches = "compiler-caches"
        case documentationCache = "documentation-cache"
        case xcodeLogs = "xcode-logs"
        public var id: String { rawValue }
    }
    /// The steps of the Android cleanup, named as `buildbroom android` names them.
    public enum AndroidStep: String, CaseIterable, Identifiable {
        case gradle
        case studioCaches = "studio-caches"
        case emulators
        case systemImages = "system-images"
        public var id: String { rawValue }
    }
    /// The steps of the Flutter cleanup, named as `buildbroom flutter` names them.
    public enum FlutterStep: String, CaseIterable, Identifiable {
        case build
        case pubCache = "pub-cache"
        public var id: String { rawValue }
    }
    /// The steps of the React Native cleanup, named as `buildbroom react-native` names them.
    public enum ReactNativeStep: String, CaseIterable, Identifiable {
        case build, dependencies
        case metroCache = "metro-cache"
        case packageCaches = "package-caches"
        public var id: String { rawValue }
    }
    public enum XcodeMode: String, CaseIterable, Identifiable {
        case all, standard, custom
        public var id: String { rawValue }
    }

    public var frequency: Frequency = .weekly
    /// Weekly: 0 (Sunday) to 6.
    public var weekdays: Set<Int> = [0]
    /// Monthly: 1 to 28.
    public var dayOfMonth: Int = 1
    public var hour: Int = 10
    public var minute: Int = 0
    /// Android, Flutter and React Native are only cleaned when chosen.
    public var tasks: Set<Task> = [.worktrees, .branches, .xcode]
    public var branchScope: BranchScope = .both
    public var xcodeMode: XcodeMode = .all
    public var xcodeSteps: Set<XcodeStep> = Set(XcodeStep.allCases)
    public var xcodeDays: Int = 30
    public var closeXcode: Bool = true
    public var warning: Warning = .fullscreen
    public var warnSeconds: Int = 120
    public var idleMinutes: Int = 10
    public var retryMinutes: Int = 30
    public var giveUpHours: Int = 24
    public var keepBranches: String = ""
    public var keepWorktrees: String = ""
    public var keepSimulators: String = ""
    public var notify: Bool = true
    public var androidSteps: Set<AndroidStep> = [.gradle, .studioCaches]
    public var androidDays: Int = 30
    public var keepEmulators: String = ""
    public var flutterSteps: Set<FlutterStep> = [.build]
    public var flutterDays: Int = 30
    public var reactNativeSteps: Set<ReactNativeStep> = [.build, .metroCache]
    public var reactNativeDays: Int = 30
    /// Folders searched for Flutter and React Native projects. Empty: the git repositories.
    public var projectFolders: [String] = []
    /// Folders that are not in their usual place; kept as `buildbroom setup` wrote them.
    public var gradleHome: String = ""
    public var androidSDK: String = ""
    public var avdFolder: String = ""
    public var repositories: [String] = []

    public init() {}

    /// Reads the text of a settings file. Unknown keys and bad values are ignored, so a default stays in place.
    public init(configText: String) {
        var values: [String: String] = [:]
        for line in configText.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            values[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        if let v = values["FREQUENCY"], let f = Frequency(rawValue: v) { frequency = f }
        let days = (values["SCHEDULE_DAYS"] ?? "").split(separator: ",").compactMap { Int($0) }
        if frequency == .weekly, !days.isEmpty { weekdays = Set(days.filter { (0...6).contains($0) }) }
        if frequency == .monthly, let d = days.first, (1...28).contains(d) { dayOfMonth = d }
        if let time = values["TIME_OF_DAY"] {
            let parts = time.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) { hour = parts[0]; minute = parts[1] }
        }
        if let v = values["TASKS"] { tasks = Set(v.split(separator: ",").compactMap { Task(rawValue: String($0)) }) }
        if let v = values["BRANCH_SCOPE"], let s = BranchScope(rawValue: v) { branchScope = s }
        if let v = values["XCODE_STEPS"] {
            switch v {
            case "all": xcodeMode = .all
            case "default", "": xcodeMode = .standard
            default:
                xcodeMode = .custom
                xcodeSteps = Set(v.split(separator: ",").compactMap { XcodeStep(rawValue: String($0)) })
            }
        }
        if let v = values["XCODE_DAYS"].flatMap(Int.init) { xcodeDays = v }
        if let v = values["CLOSE_XCODE"] { closeXcode = v != "no" }
        if let v = values["WARNING"], let w = Warning(rawValue: v) { warning = w }
        if let v = values["WARN_SECONDS"].flatMap(Int.init) { warnSeconds = v }
        if let v = values["IDLE_MINUTES"].flatMap(Int.init) { idleMinutes = v }
        if let v = values["RETRY_MINUTES"].flatMap(Int.init) { retryMinutes = max(1, v) }
        if let v = values["GIVE_UP_HOURS"].flatMap(Int.init) { giveUpHours = max(1, v) }
        keepBranches = values["KEEP_BRANCHES"] ?? ""
        keepWorktrees = values["KEEP_WORKTREES"] ?? ""
        keepSimulators = values["KEEP_SIMULATORS"] ?? ""
        if let v = values["NOTIFY"] { notify = v != "no" }
        readPlatforms(values)
        repositories = (values["REPO"] ?? "").split(separator: ",").map(String.init)
    }

    /// The settings of the Android, Flutter and React Native cleanups.
    private mutating func readPlatforms(_ values: [String: String]) {
        if let v = values["ANDROID_STEPS"] {
            androidSteps = v == "all" ? Set(AndroidStep.allCases) : Set(v.split(separator: ",").compactMap { AndroidStep(rawValue: String($0)) })
        }
        if let v = values["ANDROID_DAYS"].flatMap(Int.init) { androidDays = v }
        keepEmulators = values["KEEP_EMULATORS"] ?? ""
        gradleHome = values["GRADLE_HOME_DIR"] ?? ""
        androidSDK = values["ANDROID_SDK_DIR"] ?? ""
        avdFolder = values["AVD_DIR"] ?? ""
        if let v = values["FLUTTER_STEPS"] {
            flutterSteps = v == "all" ? Set(FlutterStep.allCases) : Set(v.split(separator: ",").compactMap { FlutterStep(rawValue: String($0)) })
        }
        if let v = values["FLUTTER_DAYS"].flatMap(Int.init) { flutterDays = v }
        projectFolders = (values["PROJECT_DIRS"] ?? "").split(separator: ",").map(String.init)
        if let v = values["RN_STEPS"] {
            reactNativeSteps = v == "all" ? Set(ReactNativeStep.allCases)
                : Set(v.split(separator: ",").compactMap { ReactNativeStep(rawValue: String($0)) })
        }
        if let v = values["RN_DAYS"].flatMap(Int.init) { reactNativeDays = v }
    }

    /// The text to write to `cleanup.conf`, in the same key order as the terminal installer.
    public var configText: String {
        let days: String
        switch frequency {
        case .daily: days = ""
        case .weekly: days = weekdays.sorted().map(String.init).joined(separator: ",")
        case .monthly: days = String(dayOfMonth)
        }
        let steps: String
        switch xcodeMode {
        case .all: steps = "all"
        case .standard: steps = "default"
        case .custom: steps = XcodeStep.allCases.filter { xcodeSteps.contains($0) }.map(\.rawValue).joined(separator: ",")
        }
        let lines: [(String, String)] = [
            ("FREQUENCY", frequency.rawValue),
            ("SCHEDULE_DAYS", days),
            ("TIME_OF_DAY", String(format: "%02d:%02d", hour, minute)),
            ("TASKS", Task.allCases.filter { tasks.contains($0) }.map(\.rawValue).joined(separator: ",")),
            ("BRANCH_SCOPE", branchScope.rawValue),
            ("XCODE_STEPS", steps),
            ("XCODE_DAYS", String(xcodeDays)),
            ("CLOSE_XCODE", closeXcode ? "yes" : "no"),
            ("WARNING", warning.rawValue),
            ("WARN_SECONDS", String(warnSeconds)),
            ("IDLE_MINUTES", String(idleMinutes)),
            ("RETRY_MINUTES", String(retryMinutes)),
            ("GIVE_UP_HOURS", String(giveUpHours)),
            ("KEEP_BRANCHES", keepBranches),
            ("KEEP_WORKTREES", keepWorktrees),
            ("KEEP_SIMULATORS", keepSimulators),
            ("NOTIFY", notify ? "yes" : "no"),
            ("REPO", repositories.joined(separator: ",")),
            ("ANDROID_STEPS", AndroidStep.allCases.filter { androidSteps.contains($0) }.map(\.rawValue).joined(separator: ",")),
            ("ANDROID_DAYS", String(androidDays)),
            ("KEEP_EMULATORS", keepEmulators),
            ("GRADLE_HOME_DIR", gradleHome),
            ("ANDROID_SDK_DIR", androidSDK),
            ("AVD_DIR", avdFolder),
            ("FLUTTER_STEPS", FlutterStep.allCases.filter { flutterSteps.contains($0) }.map(\.rawValue).joined(separator: ",")),
            ("FLUTTER_DAYS", String(flutterDays)),
            ("PROJECT_DIRS", projectFolders.joined(separator: ",")),
            ("RN_STEPS", ReactNativeStep.allCases.filter { reactNativeSteps.contains($0) }.map(\.rawValue).joined(separator: ",")),
            ("RN_DAYS", String(reactNativeDays))
        ]
        return lines.map { "\($0.0)=\($0.1.replacingOccurrences(of: "\n", with: " "))" }.joined(separator: "\n") + "\n"
    }

    /// What is wrong with these settings, in plain words. Empty when they can be saved.
    public var problems: [String] {
        var out: [String] = []
        if tasks.isEmpty { out.append("Choose at least one thing to clean.") }
        if frequency == .weekly && weekdays.isEmpty { out.append("Choose at least one weekday.") }
        if tasks.contains(.xcode), xcodeMode == .custom, xcodeSteps.isEmpty { out.append("Choose at least one Xcode step.") }
        if tasks.contains(.android), androidSteps.isEmpty { out.append("Choose at least one Android step.") }
        if tasks.contains(.flutter) {
            if flutterSteps.isEmpty { out.append("Choose at least one Flutter step.") }
            if flutterSteps.contains(.build) && projectFolders.isEmpty && repositories.isEmpty {
                out.append("Add a folder that holds your Flutter projects.")
            }
        }
        if tasks.contains(.reactNative) {
            if reactNativeSteps.isEmpty { out.append("Choose at least one React Native step.") }
            if !reactNativeSteps.isDisjoint(with: [.build, .dependencies]) && projectFolders.isEmpty && repositories.isEmpty {
                out.append("Add a folder that holds your React Native projects.")
            }
        }
        if (tasks.contains(.worktrees) || tasks.contains(.branches)) && repositories.isEmpty {
            out.append("Add a git repository for the worktree and branch cleanup.")
        }
        return out
    }
}
