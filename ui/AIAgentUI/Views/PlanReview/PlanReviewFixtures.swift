//
//  PlanReviewFixtures.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): fixture plans for Previews and tests only (DEBUG). They are
//  built as the live wire delivers them (a `files propose` ToolCall and a pending "Apply file
//  changes" card ToolCall), so previews run through the same parser as the app.
//  Sources: reference/PlanReview.logic.md (the School plan).
//

#if DEBUG
import CoreGraphics
import Foundation

enum PlanReviewFixtures {
    static let home = "/Users/mo"
    static let school = "/Users/mo/Documents/School"
    static let fall = "/Users/mo/Documents/School/Fall 2026"
    static let planID = "plan-3f9a1c2b7d4e"
    static let approvalID = "approval-6d1f0c2e-8a4b-4f4e-9b1e-2c7d5a9e0f31"
    static let now = Date(timeIntervalSince1970: 1_792_000_000)

    private struct Course {
        let code: String
        let name: String
        var folder: String { "\(code) – \(name)" }
    }

    private static let phys = Course(code: "PHYS 210", name: "Thermal Physics")
    private static let math = Course(code: "MATH 221", name: "Linear Algebra")
    private static let cpsc = Course(code: "CPSC 110", name: "Computation and Programming")
    private static let engl = Course(code: "ENGL 112", name: "University Writing")
    private static let econ = Course(code: "ECON 101", name: "Microeconomics")
    private static let dirs = ["", "", "old stuff", "", "Canvas downloads", "", "Untitled Folder", ""]

    private static func pad(_ n: Int) -> String { String(format: "%02d", n) }

    private static func src(_ name: String, _ i: Int) -> String {
        let dir = dirs[i % dirs.count]
        return dir.isEmpty ? "\(school)/\(name)" : "\(school)/\(dir)/\(name)"
    }

    private static func dest(_ course: Course, _ sub: String, _ name: String) -> String {
        sub.isEmpty ? "\(fall)/\(course.folder)/\(name)" : "\(fall)/\(course.folder)/\(sub)/\(name)"
    }

    /// The 48-change School plan: moves, renames, two copies and six items to Trash (high risk).
    static func schoolPlan(includeTrash: Bool = true) -> (ops: [PlanReviewOp], reasons: [Int: String]) {
        var ops: [PlanReviewOp] = []
        var reasons: [Int: String] = [:]
        func add(_ kind: PlanReviewOpKind, _ from: String, _ to: String?, why: String) {
            reasons[ops.count] = why
            ops.append(PlanReviewOp(kind: kind, source: from, destination: to))
        }
        let topics = ["Temperature", "Ideal Gases", "First Law", "Heat Engines", "Entropy", "Free Energy",
                      "Phase Changes", "Kinetic Theory", "Boltzmann Factor", "Heat Capacity", "Second Law",
                      "Carnot Cycle"]
        for (n0, topic) in topics.enumerated() {
            let n = n0 + 1, clean = "Lecture \(pad(n)) – \(topic).pdf"
            let messy = [3, 5, 8, 11].contains(n)
            add(.move, src(messy ? "L\(n) \(topic.lowercased()) slides FINAL.pdf" : clean, n),
                dest(phys, "Lectures", clean),
                why: messy ? "The title slide reads “PHYS 210 · Lecture \(n) · \(topic)”. Renamed to match the other lectures."
                    : "Name and title slide match PHYS 210 lecture \(n).")
        }
        for n in [3, 6] {
            add(.move, src("New Recording \(n * 3 + 11).m4a", n), dest(phys, "Lectures", "Lecture \(pad(n)) – Recording.m4a"),
                why: "Recorded during the PHYS 210 lecture slot. Matched to lecture \(n) by date and length.")
        }
        for n in 1...8 {
            let clean = "Assignment \(pad(n)).pdf"
            let before = n == 2 ? "hw2_math_v2 final.pdf" : n == 5 ? "MATH221 HW5 (submitted).pdf" : clean
            add(.move, src(before, n + 2), dest(math, "Assignments", clean),
                why: before == clean ? "Matches MATH 221 assignment \(n)." : "The header reads “MATH 221 · Assignment \(n)”.")
        }
        for n in 1...6 {
            let clean = "Lab \(pad(n)) – Report.docx"
            add(.move, src(n == 3 ? "lab3report_draft3.docx" : clean, n + 4), dest(cpsc, "Labs", clean),
                why: "Lab report \(n). The first page names CPSC 110.")
        }
        for e in 1...3 {
            for d in 1...2 {
                let clean = "Essay \(e) – Draft \(d).docx"
                add(.move, src(e == 2 && d == 2 ? "essay2 draft2 REAL.docx" : clean, e + d), dest(engl, "Drafts", clean),
                    why: "Draft \(d) of essay \(e) for ENGL 112.")
            }
        }
        let econTopics = ["Supply and Demand", "Elasticity", "Consumer Choice", "Production", "Costs",
                          "Perfect Competition"]
        for (n0, topic) in econTopics.enumerated() {
            let n = n0 + 1, clean = "Reading \(pad(n)) – \(topic).pdf"
            add(.move, src(n == 4 ? "production_reading.pdf" : clean, n + 1), dest(econ, "Readings", clean),
                why: "Assigned reading on \(topic.lowercased()) from the ECON 101 syllabus.")
        }
        for course in [phys, math] {
            add(.copy, "\(school)/Academic Calendar 2026–27.pdf", dest(course, "", "Academic Calendar 2026–27.pdf"),
                why: "Each course folder gets its own copy of the calendar. The original stays where it is.")
        }
        if includeTrash {
            for (dup, original) in [("Lecture 03 – First Law (1).pdf", "Lecture 03 – First Law.pdf"),
                                    ("Lecture 07 – Phase Changes (1).pdf", "Lecture 07 – Phase Changes.pdf")] {
                add(.delete, "\(school)/old stuff/\(dup)", nil,
                    why: "Exact duplicate of \(original) (same SHA-256). The original is in the plan.")
            }
            add(.delete, "\(school)/~$say 1 draft.docx", nil,
                why: "Lock file left behind when Word quit unexpectedly. Word recreates it when needed.")
            for name in ["syllabus.pdf.crdownload", "PS4_solutions.pdf.crdownload"] {
                add(.delete, "\(school)/Canvas downloads/\(name)", nil,
                    why: "Unfinished Chrome download, 0 KB. The complete file is already in the plan.")
            }
            add(.delete, "\(school)/Untitled.rtf", nil, why: "Empty document, 0 KB, never edited.")
        }
        return (ops, reasons)
    }

    /// 220 changes (more than the backend's 100-op limit): performance previews only.
    static func largePlan() -> [PlanReviewOp] {
        let courses = [phys, math, cpsc, engl, econ]
        var ops: [PlanReviewOp] = []
        for i in 0..<210 {
            let course = courses[i % 5], n = i / 5 + 1
            let clean = "Lecture \(pad(n)) – Part \(i % 3 + 1).pdf"
            ops.append(PlanReviewOp(kind: .move, source: src(i % 4 == 0 ? "lec\(n)_\(i).pdf" : clean + "", i),
                                    destination: dest(course, ["Lectures", "Readings", "Exams"][i % 3], clean)))
        }
        for i in 0..<10 {
            ops.append(PlanReviewOp(kind: .delete, source: "\(school)/old stuff/copy \(i) (1).pdf", destination: nil))
        }
        return ops
    }

    // MARK: Wire shapes

    static func jsonQuoted(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// `FileChanges.diff_lines`.
    static func diffLines(_ ops: [PlanReviewOp]) -> [String] {
        ops.map { op in
            op.kind == .delete
                ? "DELETE \(jsonQuoted(op.source)) → Trash"
                : "\(op.kind.rawValue.uppercased()) \(jsonQuoted(op.source)) → \(jsonQuoted(op.destination ?? "")) (conflict: \(op.overwritePolicy))"
        }
    }

    /// The `files propose` call as the app receives it. The result is cut at 1,200 characters,
    /// like the backend's summary, so a long plan's id is only in `plan_ready`.
    static func proposalToolCall(_ ops: [PlanReviewOp], proposedAt: Date = now.addingTimeInterval(-120)) -> ToolCall {
        let arguments: [String: ArgumentValue] = [
            "action": "propose",
            "ops": .array(ops.map { op in
                var fields: [String: ArgumentValue] = ["op": .string(op.kind.rawValue), "from": .string(op.source)]
                if let destination = op.destination { fields["to"] = .string(destination) }
                return .dictionary(fields)
            }),
        ]
        let content = (["\(ops.count) file change(s)", ""] + diffLines(ops).map { "- " + $0 }
                       + ["\nPlan: `\(planID)`. Approval is required before applying."]).joined(separator: "\n")
        return ToolCall(name: "files", arguments: arguments, status: .success,
                        result: String(content.prefix(1200)), timestamp: proposedAt)
    }

    /// The pending T0 card `files apply` raises for these ops.
    static func applyCardToolCall(_ ops: [PlanReviewOp], approvalID: String = approvalID) -> ToolCall {
        let high = ops.contains(where: \.isHighRisk)
        return ToolCall(name: "files", arguments: [
            "approval_id": .string(approvalID),
            "title": "Apply file changes",
            "detail": .string(diffLines(ops).joined(separator: "\n")),
            "reasons": ["Apply the exact reviewed file-operation plan"],
            "risk": .string(high ? "high" : "medium"),
            "offers_always": false,
            "requires_owner_auth": false,
        ], status: .pending, result: "Apply file changes")
    }

    /// The finished `files apply` call.
    static func applyToolCall(applied: Int, failed: Int = 0, skipped: Int = 0) -> ToolCall {
        ToolCall(name: "files", arguments: ["action": "apply", "plan_id": .string(planID)], status: .success,
                 result: "**Operations Applied** — plan `\(planID)`\nApplied: \(applied) | Failed: \(failed) | Skipped: \(skipped)")
    }

    static func failedApplyToolCall() -> ToolCall {
        ToolCall(name: "files", arguments: ["action": "apply", "plan_id": .string(planID)], status: .failed,
                 error: "Files changed after proposal; create and review a new plan")
    }

    // MARK: Models

    enum State: String, CaseIterable {
        case waiting, pending, auth, applying, done, failed, declined, tree, trashFilter, noMatch, medium,
             differs, why, large, largeTree
    }

    @MainActor
    static func model(_ state: State) -> PlanReviewModel {
        let school = schoolPlan(includeTrash: state != .medium)
        let ops = state == .large || state == .largeTree ? largePlan() : school.ops
        let toolCall = proposalToolCall(ops)
        let proposal = PlanReviewParser.proposal(from: toolCall, planID: planID)!
        let model = PlanReviewModel(
            proposal: proposal, taskTitle: "Organize School folder", fileInspector: PlanReviewFixtureInspector(),
            home: home, reasons: state == .why ? school.reasons : [:], now: { now })
        let authenticator = PlanReviewFixtureAuthenticator(result: state == .auth ? nil : true)
        let responder = PlanReviewFixtureResponder(suspends: state == .applying || state == .declined)
        switch state {
        case .waiting, .large, .largeTree:
            break
        case .differs:
            model.attachApplyCard(toolCall: applyCardToolCall(Array(ops.dropLast(3))), responder: responder,
                                  authenticator: authenticator)
        default:
            model.attachApplyCard(toolCall: applyCardToolCall(ops), responder: responder, authenticator: authenticator)
        }
        switch state {
        case .auth, .applying:
            model.approve()
        case .done:
            model.approve()
            model.applyFinished(applyToolCall(applied: ops.count))
        case .failed:
            model.approve()
            model.applyFinished(failedApplyToolCall())
        case .declined:
            model.cancel()
        case .tree, .largeTree:
            model.viewMode = .tree
        case .trashFilter:
            model.filter = .trash
            model.selection = model.visibleChanges.first?.id
        case .noMatch:
            model.query = "zzz"
        default:
            break
        }
        return model
    }
}

/// Disk lookups with fixed answers (sizes by index, nothing in "Fall 2026" exists yet).
struct PlanReviewFixtureInspector: PlanReviewFileInspecting {
    func info(atPath path: String) async -> PlanReviewFileInfo {
        let name = (path as NSString).lastPathComponent
        let empty = name.hasSuffix(".crdownload") || name.hasPrefix("Untitled") || name.hasPrefix("~$")
        let seed = path.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFF }
        let bytes = empty ? (name.hasPrefix("~$") ? 162 : 0) : Int64(60 + seed % 24_000) * 1024
        return PlanReviewFileInfo(exists: true, isFolder: false, size: bytes,
                                  modified: PlanReviewFixtures.now.addingTimeInterval(-Double(seed % 40) * 86_400))
    }

    func folderExists(atPath path: String) async -> Bool {
        !path.contains("/Fall 2026")
    }

    func thumbnail(atPath path: String, side: CGFloat, scale: CGFloat) async -> PlanReviewThumbnail? { nil }
}

/// Touch ID that succeeds, fails, or (nil) never answers.
@MainActor
final class PlanReviewFixtureAuthenticator: ApprovalOwnerAuthenticating {
    let result: Bool?
    private(set) var prompts = 0
    private(set) var cancels = 0

    init(result: Bool?) { self.result = result }

    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        prompts += 1
        if let result { completion(result) }
    }

    func cancel() { cancels += 1 }
}

/// Records each `tool.confirm`; `suspends` keeps the answer in flight (Previews of "sending").
@MainActor
final class PlanReviewFixtureResponder: ApprovalResponding {
    struct Call: Equatable {
        let approvalId: String
        let decision: String
        let ownerAuthenticated: Bool
    }

    let suspends: Bool
    private(set) var calls: [Call] = []

    init(suspends: Bool = false) { self.suspends = suspends }

    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        calls.append(Call(approvalId: approvalId, decision: decision, ownerAuthenticated: ownerAuthenticated))
        if suspends { try await Task.sleep(nanoseconds: .max / 2) }
    }
}
#endif
