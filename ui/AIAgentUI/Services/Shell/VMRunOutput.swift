import Foundation

/// A VM run's output path (agent environment): raw chunks from the lane go into one
/// RunCollector as they arrive, so the drawer streams live, and the model's text is one
/// redaction pass over the exact raw capture when the run ends (Ruling 62h), the same as
/// a host run. Chunks are ingested in arrival order on the collector's serial queue;
/// `finish` runs after every chunk already handed over.
final class VMRunOutput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.aiagent.shell.vm-collect")
    let collector: RunCollector

    init(cap: Int, forward: (@Sendable (String) -> Void)?, redactor: ShellRedactor = .shared) {
        collector = RunCollector(cap: cap, forward: forward, capture: false, detectPrompts: false,
                                 queue: queue, redactor: redactor, completion: { _ in })
    }

    func ingest(_ data: Data) {
        let bytes = [UInt8](data)
        queue.async { [collector] in collector.ingest(bytes[...]) }
    }

    func finish(_ end: RunCollector.End) {
        queue.sync { collector.finish(end) }
    }
}
