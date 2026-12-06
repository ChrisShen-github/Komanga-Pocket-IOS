struct PocketReaderSpreadLayout {
    private let total: Int
    private var unpairedStarts: [Int] = []

    init(total: Int) {
        self.total = max(0, total)
    }

    var count: Int { total == 0 ? 0 : total / 2 + 1 + unpairedStarts.count }

    func index(containing page: Int) -> Int {
        guard page > 1 else { return 0 }
        let start = page - page % 2
        let earlierSplits = firstSplit { unpairedStarts[$0] >= start }
        let showsSecondPageAlone = page != start && unpairedStarts.indices.contains(earlierSplits)
            && unpairedStarts[earlierSplits] == start
        return start / 2 + earlierSplits + (showsSecondPageAlone ? 1 : 0)
    }

    func pages(at index: Int) -> [Int] {
        if index == 0 { return [1] }
        let earlierSplits = firstSplit { secondIndex(forSplit: $0) >= index }
        if unpairedStarts.indices.contains(earlierSplits), secondIndex(forSplit: earlierSplits) == index {
            return [unpairedStarts[earlierSplits] + 1]
        }
        let page = (index - earlierSplits) * 2
        if page == total || (unpairedStarts.indices.contains(earlierSplits) && unpairedStarts[earlierSplits] == page) {
            return [page]
        }
        return [page, page + 1]
    }

    mutating func separatePairs(containing pages: Set<Int>) {
        var splitStarts = Set(unpairedStarts)
        for page in pages where page > 1 && page <= total {
            let start = page - page % 2
            if start < total { splitStarts.insert(start) }
        }
        if splitStarts.count != unpairedStarts.count { unpairedStarts = splitStarts.sorted() }
    }

    // A split adds one slot immediately after the pair's original slot.
    private func secondIndex(forSplit index: Int) -> Int {
        unpairedStarts[index] / 2 + index + 1
    }

    private func firstSplit(matching predicate: (Int) -> Bool) -> Int {
        var start = 0
        var end = unpairedStarts.count
        while start < end {
            let middle = start + (end - start) / 2
            if predicate(middle) {
                end = middle
            } else {
                start = middle + 1
            }
        }
        return start
    }
}
