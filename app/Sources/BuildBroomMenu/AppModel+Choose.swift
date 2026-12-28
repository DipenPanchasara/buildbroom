import BuildBroomCore
import Foundation

/// The choose screen: list what could be removed, then remove only what is ticked.
extension AppModel {
    var pickedItems: [CleanupItem] { items.filter { pickedItemIDs.contains($0.id) } }

    func loadItems() async {
        guard !isBusy else { return }
        isBusy = true
        items = []
        pickedItemIDs = []
        let result = await runner.run(["items"])
        show(items: CleanupItem.parse(result.output))
        if !result.succeeded { itemNotes.append("❌ The list is not complete. See Open Logs.") }
        isBusy = false
    }

    /// Ticks what a normal run would remove; the other items start unticked.
    func show(items found: (items: [CleanupItem], notes: [String])) {
        items = found.items
        itemNotes = found.notes
        pickedItemIDs = Set(items.filter { settings.removesByDefault($0) }.map(\.id))
    }

    func pick(_ group: [CleanupItem], _ isOn: Bool) {
        for item in group {
            if isOn { pickedItemIDs.insert(item.id) } else { pickedItemIDs.remove(item.id) }
        }
    }

    func removePickedItems() async {
        let ids = pickedItems.map(\.id)
        guard !isBusy, !ids.isEmpty else { return }
        isBusy = true
        offersClean = false
        show(title: "Cleaning…", "")
        let list = FileManager.default.temporaryDirectory.appendingPathComponent("BuildBroom-chosen-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: list) }
        do {
            try ids.map { "\($0)\n" }.joined().write(to: list, atomically: true, encoding: .utf8)
        } catch {
            itemNotes = ["❌ Could not save the list: \(error.localizedDescription)"]
            isBusy = false
            return
        }
        let result = await runner.run(["remove", list.path])
        isBusy = false
        refresh()
        show(title: result.succeeded ? "Result" : "BuildBroom finished with problems", result.output)
        await loadItems()
    }
}
