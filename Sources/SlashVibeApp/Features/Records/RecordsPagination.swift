/// Zero-based pagination with fixed slots for page numbers, gaps and reserved space.
struct RecordsPagination {
    let count: Int
    let current: Int

    init(total: Int, pageSize: Int, page: Int) {
        precondition(pageSize > 0)
        count = max(1, (max(0, total) + pageSize - 1) / pageSize)
        current = min(max(0, page), count - 1)
    }

    enum Slot: Equatable {
        case page(Int)
        case ellipsis
        case empty
    }

    func slots(capacity: Int) -> [Slot] {
        precondition(capacity >= 5 && capacity.isMultiple(of: 2) == false)
        if count <= capacity {
            let leading = (capacity - count) / 2
            return Array(repeating: .empty, count: leading)
                + (0..<count).map(Slot.page)
                + Array(repeating: .empty, count: capacity - count - leading)
        }
        if current <= capacity - 4 {
            return (0..<(capacity - 2)).map(Slot.page) + [.ellipsis, .page(count - 1)]
        }
        if current >= count - (capacity - 3) {
            return [.page(0), .ellipsis] + ((count - capacity + 2)..<count).map(Slot.page)
        }
        let middleCount = capacity - 4
        let start = current - middleCount / 2
        return [.page(0), .ellipsis]
            + (start..<(start + middleCount)).map(Slot.page)
            + [.ellipsis, .page(count - 1)]
    }
}
