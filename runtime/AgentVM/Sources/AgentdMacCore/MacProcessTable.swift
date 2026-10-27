import Darwin

/// The kernel's process table, for checking a sweep rather than trusting `kill`.
public enum MacProcessTable {
    /// The live (not zombie) processes whose effective user is `uid`; nil if unreadable.
    public static func livePids(uid: uid_t) -> [pid_t]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: uid)]
        for _ in 0..<4 {  // the table can grow between asking its size and reading it
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else { return nil }
            let capacity = size / MemoryLayout<kinfo_proc>.stride + 32
            var table = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
            size = capacity * MemoryLayout<kinfo_proc>.stride
            if sysctl(&mib, u_int(mib.count), &table, &size, nil, 0) == 0 {
                let count = size / MemoryLayout<kinfo_proc>.stride
                return table.prefix(count).filter { Int32($0.kp_proc.p_stat) != SZOMB }.map { $0.kp_proc.p_pid }
            }
            guard errno == ENOMEM else { return nil }
        }
        return nil
    }

    public static func liveProcessCount(uid: uid_t) -> Int? { livePids(uid: uid)?.count }
}
