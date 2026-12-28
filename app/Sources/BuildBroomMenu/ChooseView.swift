import BuildBroomCore
import SwiftUI

/// Everything that could be removed, grouped, with a tick box for each. Only ticked items are removed.
struct ChooseView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var confirming = false

    private var pickedSize: String { CleanupRun.size(model.pickedItems.reduce(0) { $0 + $1.sizeKB }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Choose what to clean").font(.headline)
            Text("Ticked items are what a normal run removes. Nothing goes until you confirm.").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(CleanupItem.Category.allCases, id: \.self) { category in
                        section(category)
                    }
                    if model.items.isEmpty && !model.isBusy { Text("Nothing to clean up.") }
                    ForEach(model.itemNotes, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Refresh") { Task { await model.loadItems() } }.disabled(model.isBusy)
                if model.settings.tasks.contains(.branches) {
                    Button("Review Branches…") {
                        openWindow(id: "branches")
                        Task { await model.loadBranches() }
                    }.disabled(model.isBusy)
                }
                if model.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Text("\(model.pickedItems.count) ticked, \(pickedSize)").foregroundStyle(.secondary)
                Button("Delete Ticked…") { confirming = true }.disabled(model.pickedItems.isEmpty || model.isBusy)
            }
        }
        .padding()
        .frame(minWidth: 680, minHeight: 420)
        .confirmationDialog("Delete \(model.pickedItems.count) items, about \(pickedSize)?", isPresented: $confirming) {
            Button("Delete", role: .destructive) {
                Task {
                    openWindow(id: "output")
                    await model.removePickedItems()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone from BuildBroom. Emulators go with the apps and data on them.")
        }
    }

    @ViewBuilder
    private func section(_ category: CleanupItem.Category) -> some View {
        let rows = model.items.filter { $0.category == category }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !rows.isEmpty {
            HStack {
                Toggle(isOn: Binding(get: { rows.allSatisfy { model.pickedItemIDs.contains($0.id) } },
                                     set: { model.pick(rows, $0) })) {
                    Text(category.title).font(.subheadline.bold())
                }
                .toggleStyle(.checkbox)
                Spacer()
                Text(CleanupRun.size(rows.reduce(0) { $0 + $1.sizeKB })).foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            ForEach(rows) { item in
                HStack(alignment: .firstTextBaseline) {
                    Toggle(isOn: Binding(get: { model.pickedItemIDs.contains(item.id) },
                                         set: { model.pick([item], $0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                            Text("\(item.reasonText) · \(item.detail)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .help(item.detail)
                    Spacer()
                    Text(CleanupRun.size(item.sizeKB)).monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(.leading, 18)
            }
        }
    }
}
