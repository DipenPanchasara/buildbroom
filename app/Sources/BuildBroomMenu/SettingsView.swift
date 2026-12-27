import AppKit
import BuildBroomCore
import SwiftUI

/// Every setting that `buildbroom setup` asks, in one window.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    private let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                scheduleSection
                tasksSection
                if model.settings.tasks.contains(.worktrees) || model.settings.tasks.contains(.branches) { repositoriesSection }
                if model.settings.tasks.contains(.xcode) { xcodeSection }
                if model.settings.tasks.contains(.android) { androidSection }
                if model.settings.tasks.contains(.flutter) { flutterSection }
                noticesSection
                timingSection
            }
            .formStyle(.grouped)
            footer
        }
        .frame(width: 560, height: 640)
    }

    // MARK: Sections

    private var scheduleSection: some View {
        Section("When") {
            Picker("Run", selection: $model.settings.frequency) {
                ForEach(CleanerSettings.Frequency.allCases) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            if model.settings.frequency == .weekly {
                HStack {
                    Text("On")
                    Spacer()
                    ForEach(0..<7, id: \.self) { day in
                        Toggle(weekdayNames[day], isOn: weekdayBinding(day)).toggleStyle(.button)
                    }
                }
            }
            if model.settings.frequency == .monthly {
                Stepper("On day \(model.settings.dayOfMonth) of the month", value: $model.settings.dayOfMonth, in: 1...28)
            }
            DatePicker("At", selection: timeBinding, displayedComponents: .hourAndMinute)
            if let next = model.settings.nextRun(after: Date()) {
                Text("Next run: " + next.formatted(date: .complete, time: .shortened))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var tasksSection: some View {
        Section("Clean") {
            Toggle("Git worktrees whose branch is already in main", isOn: taskBinding(.worktrees))
            Toggle("Merged branches (listed; you choose which to delete)", isOn: taskBinding(.branches))
            Toggle("Xcode leftovers (DerivedData, device symbols, caches)", isOn: taskBinding(.xcode))
            Toggle("Android leftovers (Gradle versions and caches)", isOn: taskBinding(.android))
            Toggle("Flutter build folders of idle projects", isOn: taskBinding(.flutter))
        }
    }

    private var repositoriesSection: some View {
        Section("Git repositories") {
            ForEach(model.settings.repositories, id: \.self) { path in
                HStack {
                    Image(systemName: "folder")
                    Text(path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.settings.repositories.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(path)")
                }
            }
            Button("Add Repository…", action: addRepository)
            if model.settings.tasks.contains(.branches) {
                Picker("Branches", selection: $model.settings.branchScope) {
                    Text("Local and remote").tag(CleanerSettings.BranchScope.both)
                    Text("Local only").tag(CleanerSettings.BranchScope.local)
                    Text("Remote only").tag(CleanerSettings.BranchScope.remote)
                }
            }
            TextField("Never remove these branches", text: $model.settings.keepBranches, prompt: Text("release, hotfix"))
        }
    }

    private var xcodeSection: some View {
        Section("Xcode") {
            Picker("Steps", selection: $model.settings.xcodeMode) {
                Text("Everything, including caches").tag(CleanerSettings.XcodeMode.all)
                Text("Standard (no caches)").tag(CleanerSettings.XcodeMode.standard)
                Text("Choose…").tag(CleanerSettings.XcodeMode.custom)
            }
            if model.settings.xcodeMode == .custom {
                ForEach(CleanerSettings.XcodeStep.allCases) { step in
                    Toggle(stepTitle(step), isOn: stepBinding(step)).padding(.leading, 12)
                }
            }
            Stepper("Older than \(model.settings.xcodeDays) days", value: $model.settings.xcodeDays, in: 0...365)
            Toggle("May close Xcode when I am away", isOn: $model.settings.closeXcode)
            if model.settings.closeXcode {
                Picker("Warn me with", selection: $model.settings.warning) {
                    Text("A full-screen countdown").tag(CleanerSettings.Warning.fullscreen)
                    Text("A notification").tag(CleanerSettings.Warning.notification)
                    Text("Nothing").tag(CleanerSettings.Warning.none)
                }
            }
            TextField("Never remove these simulators", text: $model.settings.keepSimulators, prompt: Text("iPhone 17 Pro"))
        }
    }

    private var androidSection: some View {
        Section("Android") {
            ForEach(CleanerSettings.AndroidStep.allCases) { step in
                Toggle(androidTitle(step), isOn: androidBinding(step))
            }
            Stepper("Older than \(model.settings.androidDays) days", value: $model.settings.androidDays, in: 0...365)
            TextField("Never remove these emulators", text: $model.settings.keepEmulators, prompt: Text("Pixel_9"))
        }
    }

    private func androidTitle(_ step: CleanerSettings.AndroidStep) -> String {
        switch step {
        case .gradle: return "Old Gradle versions and caches"
        case .studioCaches: return "Caches of older Android Studio versions"
        case .emulators: return "Unused emulators, with the apps and data on them"
        case .systemImages: return "System images no emulator uses"
        }
    }

    private func androidBinding(_ step: CleanerSettings.AndroidStep) -> Binding<Bool> {
        Binding(get: { model.settings.androidSteps.contains(step) },
                set: { if $0 { model.settings.androidSteps.insert(step) } else { model.settings.androidSteps.remove(step) } })
    }

    private var flutterSection: some View {
        Section("Flutter") {
            Toggle("Build folders of projects not worked on", isOn: flutterBinding(.build))
            Toggle("Downloaded packages (pub cache)", isOn: flutterBinding(.pubCache))
            Stepper("Idle for more than \(model.settings.flutterDays) days", value: $model.settings.flutterDays, in: 0...365)
            ForEach(model.settings.projectFolders, id: \.self) { path in
                HStack {
                    Image(systemName: "folder")
                    Text(path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { model.settings.projectFolders.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(path)")
                }
            }
            Button("Add Project Folder…", action: addProjectFolder)
        }
    }

    private func addProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !model.settings.projectFolders.contains(url.path) {
            model.settings.projectFolders.append(url.path)
        }
    }

    private func flutterBinding(_ step: CleanerSettings.FlutterStep) -> Binding<Bool> {
        Binding(get: { model.settings.flutterSteps.contains(step) },
                set: { if $0 { model.settings.flutterSteps.insert(step) } else { model.settings.flutterSteps.remove(step) } })
    }

    private var noticesSection: some View {
        Section("Notices") {
            Toggle("Notify me when a run starts and finishes", isOn: $model.settings.notify)
        }
    }

    private var timingSection: some View {
        Section {
            DisclosureGroup("Timing") {
                Stepper("Away from the Mac for \(model.settings.idleMinutes) min before Xcode may close",
                        value: $model.settings.idleMinutes, in: 0...120)
                Stepper("Countdown of \(model.settings.warnSeconds) seconds",
                        value: $model.settings.warnSeconds, in: 0...600, step: 10)
                Stepper("Retry every \(model.settings.retryMinutes) min while waiting",
                        value: $model.settings.retryMinutes, in: 1...240, step: 5)
                Stepper("Give up after \(model.settings.giveUpHours) h of waiting",
                        value: $model.settings.giveUpHours, in: 1...168)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = model.saveMessage {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            let problems = model.settings.problems
            if !problems.isEmpty {
                Text(problems.joined(separator: " ")).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Button("Revert") { model.reloadSettings() }
                Spacer()
                Button("Save and Apply") { Task { await model.saveSettings() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isBusy || !problems.isEmpty || !model.isSetUp)
            }
            if !model.isSetUp {
                Text("Run Set Up from the menu first; it checks this Mac and installs the schedule.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding()
    }

    // MARK: Bindings and helpers

    private func taskBinding(_ task: CleanerSettings.Task) -> Binding<Bool> {
        Binding(get: { model.settings.tasks.contains(task) },
                set: { on in if on { model.settings.tasks.insert(task) } else { model.settings.tasks.remove(task) } })
    }

    private func weekdayBinding(_ day: Int) -> Binding<Bool> {
        Binding(get: { model.settings.weekdays.contains(day) },
                set: { on in if on { model.settings.weekdays.insert(day) } else { model.settings.weekdays.remove(day) } })
    }

    private func stepBinding(_ step: CleanerSettings.XcodeStep) -> Binding<Bool> {
        Binding(get: { model.settings.xcodeSteps.contains(step) },
                set: { on in if on { model.settings.xcodeSteps.insert(step) } else { model.settings.xcodeSteps.remove(step) } })
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { Calendar.current.date(from: DateComponents(hour: model.settings.hour, minute: model.settings.minute)) ?? Date() },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                model.settings.hour = parts.hour ?? 10
                model.settings.minute = parts.minute ?? 0
            })
    }

    private func stepTitle(_ step: CleanerSettings.XcodeStep) -> String {
        switch step {
        case .simulators: return "Simulators that are unused or have no runtime"
        case .derivedData: return "Old DerivedData copies"
        case .deviceSupport: return "Device symbols of older iOS versions"
        case .spmCache: return "Swift package download cache"
        case .compilerCaches: return "Compiler and SDK caches"
        }
    }

    private func addRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose git repositories to clean"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !model.settings.repositories.contains(url.path) {
            model.settings.repositories.append(url.path)
        }
    }
}
