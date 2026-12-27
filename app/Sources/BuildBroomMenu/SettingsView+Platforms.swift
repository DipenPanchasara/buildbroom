import AppKit
import BuildBroomCore
import SwiftUI

/// The sections for Android, Flutter and React Native.
extension SettingsView {
    var androidSection: some View {
        Section("Android") {
            ForEach(CleanerSettings.AndroidStep.allCases) { step in
                Toggle(androidTitle(step), isOn: androidBinding(step))
            }
            Stepper("Older than \(model.settings.androidDays) days", value: $model.settings.androidDays, in: 0...365)
            TextField("Never remove these emulators", text: $model.settings.keepEmulators, prompt: Text("Pixel_9"))
        }
    }

    func androidTitle(_ step: CleanerSettings.AndroidStep) -> String {
        switch step {
        case .gradle: return "Old Gradle versions and caches"
        case .studioCaches: return "Caches of older Android Studio versions"
        case .emulators: return "Unused emulators, with the apps and data on them"
        case .systemImages: return "System images no emulator uses"
        }
    }

    func androidBinding(_ step: CleanerSettings.AndroidStep) -> Binding<Bool> {
        Binding(get: { model.settings.androidSteps.contains(step) },
                set: { if $0 { model.settings.androidSteps.insert(step) } else { model.settings.androidSteps.remove(step) } })
    }

    var flutterSection: some View {
        Section("Flutter") {
            Toggle("Build folders of projects not worked on", isOn: flutterBinding(.build))
            Toggle("Downloaded packages (pub cache)", isOn: flutterBinding(.pubCache))
            Stepper("Idle for more than \(model.settings.flutterDays) days", value: $model.settings.flutterDays, in: 0...365)
        }
    }

    var reactNativeSection: some View {
        Section("React Native") {
            ForEach(CleanerSettings.ReactNativeStep.allCases) { step in
                Toggle(reactNativeTitle(step), isOn: reactNativeBinding(step))
            }
            Stepper("Idle for more than \(model.settings.reactNativeDays) days", value: $model.settings.reactNativeDays, in: 0...365)
        }
    }

    var projectFoldersSection: some View {
        Section("Project folders") {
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

    func reactNativeTitle(_ step: CleanerSettings.ReactNativeStep) -> String {
        switch step {
        case .build: return "Build output of projects not worked on"
        case .dependencies: return "Their node_modules and Pods (needs a lock file)"
        case .metroCache: return "Old Metro caches"
        case .packageCaches: return "npm, Yarn and CocoaPods caches"
        }
    }

    func reactNativeBinding(_ step: CleanerSettings.ReactNativeStep) -> Binding<Bool> {
        Binding(get: { model.settings.reactNativeSteps.contains(step) },
                set: { if $0 { model.settings.reactNativeSteps.insert(step) } else { model.settings.reactNativeSteps.remove(step) } })
    }

    func addProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !model.settings.projectFolders.contains(url.path) {
            model.settings.projectFolders.append(url.path)
        }
    }

    func flutterBinding(_ step: CleanerSettings.FlutterStep) -> Binding<Bool> {
        Binding(get: { model.settings.flutterSteps.contains(step) },
                set: { if $0 { model.settings.flutterSteps.insert(step) } else { model.settings.flutterSteps.remove(step) } })
    }
}
