import BuildBroomCore
import SwiftUI

/// Merged branches, none ticked to start with. Only ticked branches are deleted, after a confirmation.
struct BranchReviewView: View {
    @ObservedObject var model: AppModel
    @State private var confirming = false

    private var remoteCount: Int { model.pickedBranches.filter { $0.scope == .remote }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Merged branches").font(.headline)
            Text("Tick the branches to delete. Nothing is ticked for you.").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.settings.repositories, id: \.self) { repository in
                        let rows = model.branches.filter { $0.repository == repository }
                        if !rows.isEmpty {
                            Text(repository).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle).padding(.top, 6)
                            ForEach(rows) { branch in
                                Toggle(isOn: binding(branch)) {
                                    let place = branch.scope == .remote ? "on GitHub" : "on this Mac"
                                    Text(branch.name)
                                    + Text("   \(place) · PR #\(branch.pullRequest) · \(branch.ageDays) days old")
                                        .foregroundColor(.secondary)
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                    }
                    if model.branches.isEmpty && !model.isBusy { Text("No merged branches to show.") }
                    ForEach(model.branchNotes, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Sign in to GitHub…") { model.signInToGitHub() }
                Button("Refresh") { Task { await model.loadBranches() } }.disabled(model.isBusy)
                if model.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Delete \(model.pickedBranches.count) Selected…") { confirming = true }
                    .disabled(model.pickedBranches.isEmpty || model.isBusy)
            }
        }
        .padding()
        .frame(minWidth: 620, minHeight: 360)
        .confirmationDialog("Delete \(model.pickedBranches.count) branches?", isPresented: $confirming) {
            Button("Delete", role: .destructive) { Task { await model.deletePickedBranches() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(remoteCount) of them are on GitHub. The log keeps each commit id, so a branch can be restored.")
        }
    }

    private func binding(_ branch: BranchCandidate) -> Binding<Bool> {
        Binding(
            get: { model.picked.contains(branch.id) },
            set: { on in if on { model.picked.insert(branch.id) } else { model.picked.remove(branch.id) } })
    }
}
