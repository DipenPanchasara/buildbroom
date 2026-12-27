import BuildBroomCore
import SwiftUI

/// Past runs and what each one removed.
struct HistoryView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("History").font(.headline)
            if model.history.isEmpty {
                Text("No runs recorded yet.").foregroundStyle(.secondary)
                Spacer()
            } else {
                let total = model.history.reduce(0) { $0 + $1.sizeKB }
                Text("About \(CleanupRun.size(total)) removed in \(model.history.count) runs.").foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.history) { run in
                            row(run)
                            Divider()
                        }
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 520, minHeight: 320)
    }

    @ViewBuilder
    private func row(_ run: CleanupRun) -> some View {
        let open = model.expandedRuns.contains(run.id)
        Button { model.toggle(run.id) } label: {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 12)
                VStack(alignment: .leading) {
                    Text("\(run.date.formatted(date: .abbreviated, time: .shortened)) · \(run.how)")
                    Text(run.summary).font(.callout).foregroundStyle(.secondary)
                    ForEach(run.problems, id: \.self) { Text($0).font(.callout).foregroundStyle(.orange) }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open {
            ForEach(run.items.indices, id: \.self) { index in
                let item = run.items[index]
                HStack {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.kind + (item.sizeKB > 0 ? " · " + CleanupRun.size(item.sizeKB) : "")).foregroundStyle(.secondary)
                }
                .font(.callout).padding(.leading, 24)
            }
        }
    }
}
