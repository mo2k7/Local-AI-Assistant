import Foundation

/// Hands out free lanes; callers wait when every lane is busy, or when the governor's
/// limit (`setLimit`) says fewer may run at once.
actor LanePool {
    private var free: [Int] = []
    private var inUse = 0
    private var limit = Int.max
    private var waiters: [CheckedContinuation<Int, Never>] = []

    func reset(count: Int) {
        free = Array((0..<count).reversed())
        inUse = 0
        wake()
    }

    /// At most `value` lanes run at once (at least one). A lower limit lets running
    /// commands finish; it only holds back the next ones.
    func setLimit(_ value: Int) {
        limit = max(1, value)
        wake()
    }

    func acquire() async -> Int {
        if inUse < limit, let lane = free.popLast() {
            inUse += 1
            return lane
        }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func release(_ lane: Int) {
        inUse = max(0, inUse - 1)
        free.append(lane)
        wake()
    }

    var running: Int { inUse }

    private func wake() {
        while !waiters.isEmpty, inUse < limit, let lane = free.popLast() {
            inUse += 1
            waiters.removeFirst().resume(returning: lane)
        }
    }
}
