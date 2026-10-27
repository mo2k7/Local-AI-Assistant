import Foundation

/// A local APFS snapshot of the startup disk (`tmutil localsnapshot`) before a risky Full
/// Access change, so the owner can roll back from Time Machine.
public enum RestorePoints {
    /// The snapshot name from tmutil's output ("Created local snapshot with date: X").
    public static func name(fromOutput text: String) -> String? {
        guard let range = text.range(of: "Created local snapshot with date: ") else { return nil }
        let date = text[range.upperBound...].prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        guard !date.isEmpty, date.allSatisfy({ $0.isNumber || $0 == "-" }) else { return nil }
        return "com.apple.TimeMachine.\(date).local"
    }

    public static func create(runner: ProcessRunner) -> (String?, String?) {
        let reply = runner.run(.init(executable: "/usr/bin/tmutil", argv: ["tmutil", "localsnapshot"],
                                     environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], cwd: "/",
                                     timeout: 120), runId: "restore-point-\(UUID().uuidString)")
        let text = String(decoding: reply.stdout + reply.stderr, as: UTF8.self)
        guard reply.exitCode == 0, let name = name(fromOutput: text) else {
            return (nil, "the restore point couldn't be made: " + (reply.error ?? text.prefix(200).description))
        }
        return (name, nil)
    }
}
