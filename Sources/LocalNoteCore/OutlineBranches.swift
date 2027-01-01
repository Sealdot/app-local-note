import Foundation

/// The flat list is in preorder. Swap two adjacent, complete sibling ranges so
/// item identities, child order, origins and completion states are untouched.
public enum OutlineBranches {
    static func end(in items: [OutlineItem], at index: Int) -> Int {
        var end = index + 1
        while end < items.count && items[end].depth > items[index].depth { end += 1 }
        return end
    }

    private static func siblings(
        in items: [OutlineItem], id: UUID, direction: Int
    ) -> (Range<Int>, Range<Int>)? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let depth = items[index].depth
        let end = self.end(in: items, at: index)
        switch direction {
        case -1:
            guard let previous = items[..<index].lastIndex(where: { $0.depth <= depth }),
                  items[previous].depth == depth else { return nil }
            return (previous..<index, index..<end)
        case 1:
            guard end < items.count, items[end].depth == depth else { return nil }
            return (index..<end, end..<self.end(in: items, at: end))
        default:
            return nil
        }
    }

    public static func canMove(in items: [OutlineItem], id: UUID, direction: Int) -> Bool {
        siblings(in: items, id: id, direction: direction) != nil
    }

    @discardableResult
    public static func move(
        in document: inout DayDocument, id: UUID, direction: Int, now: Date = Date()
    ) -> Bool {
        guard let (left, right) = siblings(in: document.items, id: id, direction: direction) else {
            return false
        }
        let reordered = document.items[right] + document.items[left]
        document.items.replaceSubrange(left.lowerBound..<right.upperBound, with: reordered)
        document.updatedAt = now
        return true
    }

    public static func canFold(in items: [OutlineItem], id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].kind == .checkbox, items[index].checked,
              !items[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let end = self.end(in: items, at: index)
        guard end > index + 1 else { return false }
        return items[(index + 1)..<end].allSatisfy { child in
            guard !child.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return child.kind == .checkbox ? child.checked : child.manualStrikethrough
        }
    }
}

/// Ephemeral display state only. Keep the collapsed children for comparison so
/// edits (including undo of a child edit) reveal new content even if still done.
/// A group move leaves the exact same children in place under each parent.
public struct OutlineFolds: Equatable {
    private var children: [UUID: [OutlineItem]] = [:]

    public init() {}

    public func hiddenCount(for id: UUID) -> Int { children[id]?.count ?? 0 }

    @discardableResult
    public mutating func fold(id: UUID, in items: [OutlineItem]) -> Bool {
        guard OutlineBranches.canFold(in: items, id: id),
              let index = items.firstIndex(where: { $0.id == id }),
              !children.values.contains(where: { $0.contains(where: { $0.id == id }) }) else { return false }
        let end = OutlineBranches.end(in: items, at: index)
        let descendants = Array(items[(index + 1)..<end])
        // Expanding an outer fold should reveal every row named by its count.
        for child in descendants { children[child.id] = nil }
        children[id] = descendants
        return true
    }

    public mutating func expand(_ id: UUID) { children[id] = nil }

    public mutating func reconcile(with items: [OutlineItem]) {
        guard !children.isEmpty else { return }
        var retained: [UUID: [OutlineItem]] = [:]
        for (index, item) in items.enumerated() {
            guard let original = children[item.id], item.kind == .checkbox, item.checked,
                  !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let end = OutlineBranches.end(in: items, at: index)
            if items[(index + 1)..<end].elementsEqual(original) {
                retained[item.id] = original
            }
        }
        children = retained
    }

    public func visibleItems(in items: [OutlineItem]) -> [OutlineItem] {
        guard !children.isEmpty else { return items }
        var result: [OutlineItem] = []
        var index = 0
        while index < items.count {
            let item = items[index]
            result.append(item)
            index += 1 + hiddenCount(for: item.id)
        }
        return result
    }

    /// Reveal only folds whose hidden rows intersect the range. Selecting or
    /// copying the visible parent alone should not select its children.
    public mutating func reveal(from first: UUID, through last: UUID, in items: [OutlineItem]) {
        guard !children.isEmpty,
              let a = items.firstIndex(where: { $0.id == first }),
              let b = items.firstIndex(where: { $0.id == last }) else { return }
        let range = min(a, b)...max(a, b)
        for (index, item) in items.enumerated() where children[item.id] != nil {
            if range.overlaps((index + 1)...(index + hiddenCount(for: item.id))) {
                expand(item.id)
            }
        }
    }

    /// Return true when the first destructive gesture was used for disclosure.
    /// Include folds below an expanded ancestor, and the potential new parent
    /// when indenting directly after a closed branch.
    @discardableResult
    public mutating func discloseBeforeChanging(
        ids: Set<UUID>, in items: [OutlineItem], indenting: Bool = false
    ) -> Bool {
        guard !children.isEmpty, !ids.isEmpty else { return false }
        let before = children.count
        var affectedEnd = 0
        for (index, item) in items.enumerated() {
            if ids.contains(item.id), index >= affectedEnd {
                affectedEnd = OutlineBranches.end(in: items, at: index)
            }
            guard let hidden = children[item.id] else { continue }
            let receivesIndent = indenting && items.indices.contains(index + hidden.count + 1)
                && ids.contains(items[index + hidden.count + 1].id)
                && items[index + hidden.count + 1].depth == item.depth
            if index < affectedEnd || receivesIndent || hidden.contains(where: { ids.contains($0.id) }) {
                expand(item.id)
            }
        }
        return before != children.count
    }
}
