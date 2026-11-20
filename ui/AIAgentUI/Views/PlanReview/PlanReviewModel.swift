//
//  PlanReviewModel.swift
//  AIAgentUI
//
//  Plan review 1b "Folders, list and inspector" (redesign T04): the window's state.
//
//  Decisions (CONFLICTS C18, BACKEND.md R4):
//  - Approve never applies anything itself. It answers the pending T0 "Apply file changes"
//    card that `files apply` raises, through that card's own `ApprovalCardModel` (the model
//    `ApprovalCardHost` uses: one answer, `tool.confirm` via `IPCClient.confirmApproval`,
//    Touch ID or password first when the host requires it or the risk is high).
//  - Plan Mode accepts an approval only as a typed reply in the chat that matches its approval
//    pattern (`state_machine.py` `_PLAN_MODE_APPROVAL_PATTERN`); there is no structured approval
//    tied to a plan id or digest. The window does not send such a prompt for the owner (that
//    would approve whatever plan is live, not the one on screen). Until the card is pending,
//    Approve is disabled and the window says why.
//  - While the card is pending the window draws the card's ops (its `detail` is the exact,
//    digest-pinned diff), so what the owner sees is exactly what Approve allows. If the
//    detail can't be read, Approve stays off here and the card in the chat is the place to answer.
//  - Cancel denies the pending card, or just closes the window.
//  - Per-file include/exclude, drag-to-retarget, rename and "revise in words" have no IPC (R4).
//    They are drawn disabled; nothing in the plan is changed locally.
//

import Combine
import CoreGraphics
import Foundation

@MainActor
final class PlanReviewModel: ObservableObject {

    enum ViewMode: String, CaseIterable, Sendable { case list, tree }

    enum Filter: String, CaseIterable, Sendable { case all, move, rename, copy, trash }

    /// The overlay sheet (the prototype's `phase`).
    enum Sheet: Equatable {
        /// Touch ID / password is up for this plan's card.
        case auth
        /// Allowed; the backend is applying.
        case applying
        /// The `files apply` call ended.
        case finished(PlanReviewApplyOutcome)
        /// Denied (Cancel Plan, a failed Touch ID, the host's timeout).
        case declined
    }

    /// The banner under the filter bar.
    enum Banner: Equatable {
        /// No apply card yet: the agent asks before it applies.
        case waitingForAgent
        /// The card's changes differ from the proposal; the list shows the card's.
        case cardDiffers
        /// The card's detail couldn't be read; answer it in the chat.
        case cardUnreadable
    }

    // MARK: Inputs

    let proposal: PlanReviewProposal
    /// The task the plan is for (the chat's prompt title), when the caller knows it.
    let taskTitle: String?
    private let fileInspector: PlanReviewFileInspecting
    private let home: String
    private let now: () -> Date

    /// Closes the window (T13 presents it).
    var onClose: (() -> Void)?
    /// Stops the running request (T13 wires the app's existing Stop). Nil hides Stop.
    var onStop: (() -> Void)?

    // MARK: State

    @Published private(set) var plan: PlanReviewPlan
    @Published private(set) var source: PlanReviewSource = .proposal
    @Published private(set) var applyCard: ApprovalCardModel?
    /// The card's ops, or nil when no card is attached or its detail couldn't be read.
    @Published private(set) var cardOps: [PlanReviewOp]?

    @Published var viewMode: ViewMode = .list
    @Published var filter: Filter = .all
    @Published var query = ""
    /// `"all"` or a `PlanReviewGroup.id`.
    @Published var selectedGroup = PlanReviewModel.allGroupsKey
    @Published var selection: Int?
    @Published private(set) var dismissedBanner: Banner?

    @Published private(set) var fileInfo: [String: PlanReviewFileInfo] = [:]
    /// Destination folders that already exist (nil until read). Others get a "New" badge.
    @Published private(set) var existingFolders: Set<String>?
    @Published private(set) var thumbnail: (path: String, image: PlanReviewThumbnail)?
    @Published private(set) var outcome: PlanReviewApplyOutcome?
    /// "Reopen Plan" after a denial: back to the review (the card is answered, so Approve stays off).
    @Published private(set) var declinedSheetDismissed = false
    @Published var treeOpen: [PlanReviewTree.Side: Set<String>] = [:]
    @Published var treeShowsAll: Set<PlanReviewTree.Side> = []

    static let allGroupsKey = "all"

    /// The answer this window sent (`nil` when the card was answered elsewhere).
    private var sentChoice: ApprovalChoice?
    private var cardObservation: AnyCancellable?
    private var diskTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?

    init(
        proposal: PlanReviewProposal,
        taskTitle: String? = nil,
        fileInspector: PlanReviewFileInspecting = LivePlanReviewFileInspector(),
        home: String = NSHomeDirectory(),
        reasons: [Int: String] = [:],
        now: @escaping () -> Date = Date.init
    ) {
        self.proposal = proposal
        self.taskTitle = taskTitle
        self.fileInspector = fileInspector
        self.home = home
        self.now = now
        self.reasons = reasons
        self.plan = PlanReviewPlan(ops: proposal.ops, home: home, reasons: reasons)
        self.selection = visibleChanges.first?.id
    }

    /// From the live `files propose` call; nil when it isn't one or its ops can't be read.
    convenience init?(
        proposalToolCall: ToolCall,
        planID: String? = nil,
        taskTitle: String? = nil,
        fileInspector: PlanReviewFileInspecting = LivePlanReviewFileInspector()
    ) {
        guard let proposal = PlanReviewParser.proposal(from: proposalToolCall, planID: planID) else {
            return nil
        }
        self.init(proposal: proposal, taskTitle: taskTitle, fileInspector: fileInspector)
    }

    /// Per-op reasons. Empty from the live backend (STUB(T04): BACKEND.md R4); fixtures only.
    private let reasons: [Int: String]

    // MARK: Apply card

    /// Attach the pending "Apply file changes" card's model, the same instance the chat card
    /// answers through (one decision path). Pass nil to detach. Keep it attached after it is
    /// answered so the window can show the result.
    func attachApplyCard(_ card: ApprovalCardModel?) {
        guard card !== applyCard else { return }
        cardObservation = nil
        sentChoice = nil
        declinedSheetDismissed = false
        applyCard = card
        if let card, card.request.title == PlanReviewParser.applyCardTitle {
            cardOps = PlanReviewParser.ops(fromApplyDetail: card.request.detail)
            cardObservation = card.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        } else {
            applyCard = nil
            cardOps = nil
        }
        rebuildPlan()
    }

    /// Builds the card's model from the live pending tool call and attaches it. Returns false
    /// (and attaches nothing) when the call isn't the `files apply` card. Prefer
    /// `attachApplyCard(_:)` with the chat card's own model when the host can share it.
    @discardableResult
    func attachApplyCard(
        toolCall: ToolCall,
        responder: ApprovalResponding,
        authenticator: ApprovalOwnerAuthenticating = ApprovalOwnerAuthenticators.live()
    ) -> Bool {
        guard PlanReviewParser.isFilesApplyCard(toolCall),
              let request = ApprovalCardModel.Request(toolCall: toolCall) else { return false }
        if applyCard?.request.approvalId == request.approvalId { return true }
        attachApplyCard(ApprovalCardModel(request: request, authenticator: authenticator, responder: responder))
        return true
    }

    /// The `files apply` call ended (success or failure). Ignored unless this plan's card was
    /// allowed, and when the plan id is known, unless the call names it.
    /// The task the plan's apply runs in (seam for tests).
    var latestTaskID: @MainActor () -> UUID? = { TaskEventRouter.shared.latestTaskID }

    func applyFinished(_ toolCall: ToolCall) {
        guard PlanReviewParser.isFilesApply(toolCall), toolCall.status.isComplete,
              wasAllowed, outcome == nil else { return }
        if let planID = proposal.planID, case .string(let called)? = toolCall.arguments["plan_id"],
           called != planID { return }
        let elapsed = applyCard?.answeredAt.map { now().timeIntervalSince($0) }
        if toolCall.status == .success {
            let counts = PlanReviewApplyOutcome.parseCounts(toolCall.result ?? "")
            outcome = PlanReviewApplyOutcome(kind: .applied(counts: counts), elapsed: elapsed,
                                             taskID: latestTaskID())
        } else {
            let message = toolCall.error ?? toolCall.result ?? ""
            outcome = PlanReviewApplyOutcome(kind: .failed(message), elapsed: elapsed)
        }
    }

    private var wasAllowed: Bool {
        guard let phase = applyCard?.phase else { return false }
        switch phase {
        case .answered(.once), .answered(.always): return true
        case .resolvedByHost(.allowOnce), .resolvedByHost(.alwaysAllow): return true
        case .sending: return sentChoice == .once
        default: return false
        }
    }

    // MARK: Decisions

    /// Approve is live only while this plan's card waits for an answer and its exact
    /// changes are on screen.
    var canApprove: Bool {
        guard let card = applyCard, cardOps != nil, sheet == nil, !plan.changes.isEmpty else { return false }
        return card.phase == .awaitingDecision
    }

    /// Answers the card: Allow Once (Touch ID / password first when needed, by the card's model).
    func approve() {
        guard canApprove, let card = applyCard else { return }
        sentChoice = .once
        card.choose(.once)
    }

    /// Denies the pending card (also while Touch ID is up), or closes the window.
    func cancel() {
        if let card = applyCard {
            switch card.phase {
            case .awaitingDecision, .authenticating:
                sentChoice = .deny
                declinedSheetDismissed = false
                card.choose(.deny)
                return
            default:
                break
            }
        }
        onClose?()
    }

    /// Cancel on the Touch ID sheet: back to the review, nothing sent.
    func cancelOwnerAuth() {
        applyCard?.cancelOwnerAuth()
    }

    func reopen() {
        declinedSheetDismissed = true
    }

    func close() {
        onClose?()
    }

    func stop() {
        onStop?()
    }

    // MARK: Derived: sheet, risk, approve

    var sheet: Sheet? {
        if let outcome { return .finished(outcome) }
        guard let card = applyCard else { return nil }
        switch card.phase {
        case .awaitingDecision:
            return nil
        case .authenticating:
            return .auth
        case .sending:
            switch sentChoice {
            case .once?, .always?: return .applying
            case .deny?: return declinedSheetDismissed ? nil : .declined
            case nil: return nil
            }
        case .answered(.once), .answered(.always), .resolvedByHost(.allowOnce), .resolvedByHost(.alwaysAllow):
            return .applying
        case .answered(.deny), .resolvedByHost(.deny), .resolvedByHost(.timedOut):
            return declinedSheetDismissed ? nil : .declined
        }
    }

    var banner: Banner? {
        let current: Banner?
        if applyCard == nil {
            current = .waitingForAgent
        } else if cardOps == nil {
            current = .cardUnreadable
        } else if let cardOps, !PlanReviewParser.cardMatchesProposal(cardOps, proposal.ops) {
            current = .cardDiffers
        } else {
            current = nil
        }
        return current == dismissedBanner ? nil : current
    }

    func dismissBanner() {
        dismissedBanner = banner
    }

    /// High when the card says so, or (before the card) by the backend's own rule.
    var isHighRisk: Bool {
        if let card = applyCard { return card.risk == .high }
        return plan.isHighRisk
    }

    /// Approve asks for Touch ID or the password first.
    var approveNeedsOwnerAuth: Bool {
        applyCard?.needsOwnerAuth ?? plan.isHighRisk
    }

    var approveLabel: String { PlanReviewCopy.approve(plan.count) }

    var approveHelp: String {
        if applyCard == nil { return PlanReviewCopy.approveWaitingHelp }
        if cardOps == nil { return PlanReviewCopy.approveUnreadableHelp }
        if approveNeedsOwnerAuth { return PlanReviewCopy.approveTouchIDHelp }
        return PlanReviewCopy.approveHelp
    }

    var riskLabel: String { isHighRisk ? "High risk" : "Medium risk" }

    var riskText: String {
        PlanReviewCopy.riskText(high: isHighRisk, trash: plan.trashCount, overwrites: plan.overwriteCount,
                                root: plan.sourceRootDisplay, staysInside: plan.staysInsideSourceRoot)
    }

    /// "48 of 48 selected · 12.3 MB" (the size once every source has been read).
    var selectionSummary: String {
        var text = "\(plan.count) of \(plan.count) selected"
        if let bytes = knownSourceBytes { text += " · " + PlanReviewFormat.size(bytes: bytes) }
        return text
    }

    private var knownSourceBytes: Int64? {
        var total: Int64 = 0
        for change in plan.changes {
            guard let info = fileInfo[change.sourcePath] else { return nil }
            total += info.size ?? 0
        }
        return total
    }

    /// The step pills: Clarify · Discover · Propose · Approve · Apply.
    var currentStep: Int {
        switch sheet {
        case .applying?: return 4
        case .finished?: return 5
        default: return 3
        }
    }

    // MARK: Derived: list

    func count(for filter: Filter) -> Int {
        plan.changes.filter { Self.fits($0, filter) }.count
    }

    /// Chips with at least one change ("All" always).
    var chips: [Filter] {
        Filter.allCases.filter { $0 == .all || count(for: $0) > 0 }
    }

    /// The middle list: filter, text and sidebar folder applied, in sidebar order.
    var visibleChanges: [PlanReviewChange] {
        let order = plan.groupOrder
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return plan.changes.filter { change in
            Self.fits(change, filter)
                && (selectedGroup == Self.allGroupsKey || change.groupKey == selectedGroup)
                && (q.isEmpty || change.afterName.lowercased().contains(q)
                    || change.beforeName.lowercased().contains(q))
        }.sorted { a, b in
            let ga = order[a.groupKey] ?? 0, gb = order[b.groupKey] ?? 0
            if ga != gb { return ga < gb }
            if a.sub != b.sub { return a.sub.localizedStandardCompare(b.sub) == .orderedAscending }
            return a.afterName.localizedStandardCompare(b.afterName) == .orderedAscending
        }
    }

    var selectedChange: PlanReviewChange? {
        selection.flatMap { id in plan.changes.first { $0.id == id } }
    }

    /// Arrow keys in the list (wraps, like the prototype).
    func moveSelection(by step: Int) {
        let ids = visibleChanges.map(\.id)
        guard !ids.isEmpty else { return }
        let index = selection.flatMap { ids.firstIndex(of: $0) }
        let next = index.map { ($0 + step + ids.count) % ids.count } ?? 0
        select(ids[next])
    }

    func select(_ id: Int) {
        guard selection != id else { return }
        selection = id
        loadThumbnail()
    }

    /// The window's clock ("proposed 2 min ago").
    var currentDate: Date { now() }

    /// A row's folder button: the short folder name and the sub-folder ("PHYS 210 / Lectures").
    func shortDestinationLabel(_ change: PlanReviewChange) -> String {
        guard change.category != .trash, let group = plan.group(change.groupKey) else { return "Trash" }
        return group.shortLabel + " / " + (change.sub.isEmpty ? PlanReviewCopy.folderRoot : change.sub)
    }

    /// The inspector's folder ("PHYS 210 – Thermal Physics / Lectures").
    func destinationLabel(_ change: PlanReviewChange) -> String {
        guard change.category != .trash, let group = plan.group(change.groupKey) else { return "Trash" }
        return group.label + " / " + (change.sub.isEmpty ? PlanReviewCopy.folderRoot : change.sub)
    }

    /// A path with the home folder shortened to "~", escaped for display.
    func displayPath(_ path: String) -> String {
        ApprovalDisplayText.visible(PlanReviewPlan.abbreviate(path, home: home))
    }

    func sizeText(_ change: PlanReviewChange) -> String {
        guard let info = fileInfo[change.sourcePath], info.exists else { return "" }
        if info.isFolder { return "Folder" }
        return info.size.map(PlanReviewFormat.size(bytes:)) ?? ""
    }

    static func fits(_ change: PlanReviewChange, _ filter: Filter) -> Bool {
        switch filter {
        case .all: return true
        case .move: return change.category == .move || change.category == .rename
        case .rename: return change.category == .rename
        case .copy: return change.category == .copy
        case .trash: return change.category == .trash
        }
    }

    // MARK: Tree

    func tree(_ side: PlanReviewTree.Side) -> [PlanReviewTree.Row] {
        let changes = visibleChanges
        let open = treeOpen[side] ?? PlanReviewTree.defaultOpen(side: side, plan: plan, changes: changes)
        return PlanReviewTree.rows(
            side: side, plan: plan, changes: changes, open: open,
            existingFolders: existingFolders, showAll: treeShowsAll.contains(side))
    }

    func toggleFolder(_ key: String, side: PlanReviewTree.Side) {
        var open = treeOpen[side] ?? PlanReviewTree.defaultOpen(side: side, plan: plan, changes: visibleChanges)
        if open.contains(key) { open.remove(key) } else { open.insert(key) }
        treeOpen[side] = open
    }

    func showAllRows(_ side: PlanReviewTree.Side) {
        treeShowsAll.insert(side)
    }

    // MARK: Disk (read-only)

    /// Reads attributes of the plan's own sources and whether its destination folders exist.
    /// Never writes; never opens a file. The returned task is for tests and renders.
    @discardableResult
    func loadDiskInfo() -> Task<Void, Never> {
        diskTask?.cancel()
        let inspector = fileInspector
        let sources = Array(Set(plan.changes.map(\.sourcePath)))
        let folders = Array(Set(plan.changes.compactMap { change -> String? in
            guard change.category != .trash, let destination = change.destinationPath else { return nil }
            return (destination as NSString).deletingLastPathComponent
        }).union(plan.groups.compactMap(\.path)).union(PlanReviewTree.ancestorFolders(of: plan)))
        let task = Task { [weak self] in
            var infos: [String: PlanReviewFileInfo] = [:]
            for path in sources {
                if Task.isCancelled { return }
                infos[path] = await inspector.info(atPath: path)
            }
            var existing: Set<String> = []
            for folder in folders {
                if await inspector.folderExists(atPath: folder) { existing.insert(folder) }
            }
            guard !Task.isCancelled else { return }
            self?.fileInfo = infos
            self?.existingFolders = existing
        }
        diskTask = task
        loadThumbnail()
        return task
    }

    private func loadThumbnail() {
        thumbnailTask?.cancel()
        guard let change = selectedChange else { return }
        let path = change.sourcePath
        if thumbnail?.path == path { return }
        let inspector = fileInspector
        thumbnailTask = Task { [weak self] in
            let image = await inspector.thumbnail(atPath: path, side: 272, scale: 2)
            guard !Task.isCancelled, let self else { return }
            self.thumbnail = image.map { (path, $0) }
        }
    }

    func thumbnailImage(for change: PlanReviewChange) -> CGImage? {
        thumbnail?.path == change.sourcePath ? thumbnail?.image.image : nil
    }

    // MARK: Private

    private func rebuildPlan() {
        let ops: [PlanReviewOp]
        if applyCard != nil, let cardOps {
            ops = cardOps
            source = .applyCard
        } else {
            ops = proposal.ops
            source = .proposal
        }
        // Reasons belong to the proposal's ops; keep them only when the card matches it.
        let keepReasons = source == .proposal || PlanReviewParser.cardMatchesProposal(ops, proposal.ops)
        let rebuilt = PlanReviewPlan(ops: ops, home: home, reasons: keepReasons ? reasons : [:])
        guard rebuilt != plan else { return }
        plan = rebuilt
        if selection.map({ $0 >= rebuilt.count }) ?? true {
            selection = visibleChanges.first?.id
        }
        treeOpen = [:]
        loadDiskInfo()
    }
}
