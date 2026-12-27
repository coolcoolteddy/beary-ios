import UIKit

extension Entry {
    // Callbacks can outlive the visible card. Keep identity, time and menu ownership only.
    var cardCallbackBinding: Entry {
        guard isFaceLocked else { return self }
        var binding = Entry()
        binding.id = id
        binding.createdAt = createdAt
        binding.tzName = tzName
        binding.faceLocked = faceLocked
        binding.faceLockedAt = faceLockedAt
        binding.isMine = isMine
        binding.authorId = authorId
        return binding
    }

    var hasSealedMediaSlot: Bool { images?.isEmpty == false }
}

// Synchronous and order-preserving. The data source provides the original
// self-sizing row only after the existing reveal authority has committed.
enum BearySealRows {
    static func anchor(in table: UITableView, paths: [IndexPath], preferred: IndexPath?) -> IndexPath? {
        let visible = Set(table.indexPathsForVisibleRows ?? [])
        let changed = paths.filter { visible.contains($0) }
        return preferred.flatMap { changed.contains($0) ? $0 : nil } ?? changed.min() ?? visible.min()
    }

    static func batch(in table: UITableView, at path: IndexPath?, changes: () -> Void,
                      restore: (IndexPath, CGFloat) -> Void) {
        let offset = path.flatMap { table.cellForRow(at: $0) }.map { $0.frame.minY - table.contentOffset.y }
        UIView.performWithoutAnimation {
            table.beginUpdates()
            changes()
            table.endUpdates()
            table.layoutIfNeeded()
            guard let path, let offset, path.section < table.numberOfSections,
                  path.row < table.numberOfRows(inSection: path.section),
                  !table.isTracking, !table.isDragging, !table.isDecelerating else { return }
            restore(path, offset)
        }
    }
}
