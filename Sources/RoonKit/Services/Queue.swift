import Foundation

/// One `subscribe_queue` body: a full `items` snapshot (the `Subscribed`
/// frame) and/or incremental `changes` (the `Changed` frames). The change
/// shape follows Roon's node-roon-api-transport; `remove` and `insert` match
/// frames captured from a real Core (`subscribe_queue_live_changed.json` in
/// the test fixtures).
struct QueueUpdate: Decodable {
    struct Change: Decodable {
        let operation: String
        let index: Int?
        let count: Int?
        let items: [QueueItem]?
    }
    let items: [QueueItem]?
    let changes: [Change]?
}

/// Applies a snapshot or incremental changes. Unknown operations and
/// out-of-range indexes are ignored; a remove past the end is clamped.
func applyQueueUpdate(_ update: QueueUpdate, to items: [QueueItem]) -> [QueueItem] {
    var result = update.items ?? items
    for change in update.changes ?? [] {
        guard let index = change.index, index >= 0 else { continue }
        switch change.operation {
        case "remove":
            guard index < result.count else { continue }
            let end = min(result.count, index + max(change.count ?? 1, 0))
            result.removeSubrange(index..<end)
        case "insert":
            guard index <= result.count, let new = change.items else { continue }
            result.insert(contentsOf: new, at: index)
        default:
            continue
        }
    }
    return result
}
