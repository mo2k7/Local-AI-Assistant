import Foundation

/// Hands out free lanes; callers wait when every lane is busy.
actor LanePool {
    private var free: [Int] = []
    private var waiters: [CheckedContinuation<Int, Never>] = []

    func reset(count: Int) {
        free = Array((0..<count).reversed())
    }

    func acquire() async -> Int {
        if let lane = free.popLast() { return lane }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func release(_ lane: Int) {
        if waiters.isEmpty { free.append(lane) } else { waiters.removeFirst().resume(returning: lane) }
    }
}
