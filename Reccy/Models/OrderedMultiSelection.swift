import Foundation

nonisolated enum OrderedSelectionIntent: Equatable, Sendable {
    case replace
    case toggle
    case extend(additive: Bool)
}

/// Standard Mac multi-selection state for an ordered collection of identifiers.
/// Keeping the anchor separate from the primary item preserves conventional
/// Shift-click range extension after a discontiguous Command-click selection.
nonisolated struct OrderedMultiSelection<ID: Hashable & Sendable>: Equatable, Sendable {
    typealias Intent = OrderedSelectionIntent

    var selectedIDs: Set<ID> = []
    var primaryID: ID?
    var anchorID: ID?

    mutating func select(_ id: ID, from orderedIDs: [ID], intent: Intent) {
        guard let targetIndex = orderedIDs.firstIndex(of: id) else { return }

        switch intent {
        case .replace:
            selectedIDs = [id]
            primaryID = id
            anchorID = id

        case .toggle:
            if selectedIDs.remove(id) != nil {
                if primaryID == id {
                    primaryID = orderedIDs.first(where: selectedIDs.contains)
                }
                if selectedIDs.isEmpty {
                    anchorID = nil
                } else if anchorID == id {
                    anchorID = primaryID
                }
            } else {
                selectedIDs.insert(id)
                primaryID = id
                anchorID = id
            }

        case let .extend(additive):
            let anchorIndex = anchorID.flatMap { orderedIDs.firstIndex(of: $0) }
                ?? primaryID.flatMap { orderedIDs.firstIndex(of: $0) }
                ?? targetIndex
            let bounds = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            let rangeIDs = Set(orderedIDs[bounds])
            selectedIDs = additive ? selectedIDs.union(rangeIDs) : rangeIDs
            primaryID = id
            anchorID = orderedIDs[anchorIndex]
        }
    }

    mutating func selectAll(_ orderedIDs: [ID]) {
        selectedIDs = Set(orderedIDs)
        guard !orderedIDs.isEmpty else {
            primaryID = nil
            anchorID = nil
            return
        }
        if let primaryID, selectedIDs.contains(primaryID) {
            anchorID = primaryID
        } else {
            primaryID = orderedIDs[0]
            anchorID = orderedIDs[0]
        }
    }

    mutating func reconcile(with orderedIDs: [ID], selectsFirstIfEmpty: Bool = false) {
        let validIDs = Set(orderedIDs)
        selectedIDs.formIntersection(validIDs)

        if let primaryID, !validIDs.contains(primaryID) {
            self.primaryID = orderedIDs.first(where: selectedIDs.contains)
        }
        if let anchorID, !validIDs.contains(anchorID) {
            self.anchorID = primaryID
        }

        guard selectedIDs.isEmpty else {
            if primaryID == nil {
                primaryID = orderedIDs.first(where: selectedIDs.contains)
            }
            return
        }

        guard selectsFirstIfEmpty, let first = orderedIDs.first else {
            primaryID = nil
            anchorID = nil
            return
        }
        selectedIDs = [first]
        primaryID = first
        anchorID = first
    }

    mutating func clear(keepingPrimary: Bool = false) {
        selectedIDs.removeAll()
        if !keepingPrimary {
            primaryID = nil
        }
        anchorID = nil
    }
}
