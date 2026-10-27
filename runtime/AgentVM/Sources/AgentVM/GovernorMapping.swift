import Foundation

/// How the backend's concurrency governor shapes the agent's VM (agent environment, I3).
/// The governor's limit is in slot weight, and a VM command weighs one slot, so the limit
/// is how many lanes may run at once; when it drops (memory pressure, heat, low power) the
/// VM also gives memory back to the Mac through its balloon, in proportion.
public enum GovernorMapping {
    /// The memory the VM keeps at least, whatever the limit.
    public static let minimumMemory: UInt64 = 1 << 30

    public static func lanes(limit: Double, laneCount: Int) -> Int {
        guard laneCount > 0 else { return 0 }
        guard limit.isFinite, limit >= 1 else { return 1 }
        return min(laneCount, Int(limit.rounded(.down)))
    }

    /// The balloon target: the configured memory scaled by the share of lanes allowed,
    /// never below `minimumMemory` (or the configured size, if smaller), in whole MiB.
    public static func memory(limit: Double, laneCount: Int, configured: UInt64) -> UInt64 {
        let allowed = lanes(limit: limit, laneCount: laneCount)
        guard laneCount > 0, allowed < laneCount else { return configured }
        let scaled = configured / UInt64(laneCount) * UInt64(allowed)
        let target = max(min(minimumMemory, configured), scaled)
        return target / (1 << 20) * (1 << 20)
    }
}
