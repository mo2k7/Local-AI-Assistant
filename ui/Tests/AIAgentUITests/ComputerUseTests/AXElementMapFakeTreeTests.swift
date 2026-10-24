#if os(macOS)
import ApplicationServices
import Foundation
import Testing
@testable import AIAgentApp

// Trust-independent element-map tests. The tree is a fake behind the
// `AXAttributeReading` seam, so these run even when the test process is not
// trusted for Accessibility (Review Focus #3 must never be skipped).
// Element identities are AX application tokens for pids that do not exist:
// nothing is ever sent to them, the builder only hands them to the fake.

/// An in-memory AX tree. Thread-compatible for the single-threaded builder.
final class FakeAXTree: AXAttributeReading, @unchecked Sendable {
    struct Node {
        var attrs: [String: AnyObject]
        var errors: [String: AXError] = [:]
        var actions: [String] = []
    }

    private var nodes: [(element: AXUIElement, node: Node)] = []
    private var nextPid: pid_t = 970_000
    /// Seconds every read and action-name call takes (simulates a slow app).
    var delay: TimeInterval = 0
    private(set) var requests: [(element: AXUIElement, attributes: [String])] = []
    private(set) var actionRequests: [AXUIElement] = []

    static func frame(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [String: AnyObject] {
        var p = CGPoint(x: x, y: y), s = CGSize(width: w, height: h)
        return [
            kAXPositionAttribute: AXValueCreate(.cgPoint, &p)!,
            kAXSizeAttribute: AXValueCreate(.cgSize, &s)!,
        ]
    }

    /// Adds a node and returns its identity token.
    @discardableResult
    func add(role: String, subrole: String? = nil, title: String? = nil, value: String? = nil,
             frame: (Double, Double, Double, Double) = (110, 110, 100, 24),
             children: [AXUIElement] = [], actions: [String] = [],
             errors: [String: AXError] = [:], extra: [String: AnyObject] = [:]) -> AXUIElement {
        nextPid += 1
        let token = AXUIElementCreateApplication(nextPid)
        var attrs = Self.frame(frame.0, frame.1, frame.2, frame.3)
        attrs[kAXRoleAttribute] = role as NSString
        if let subrole { attrs[kAXSubroleAttribute] = subrole as NSString }
        if let title { attrs[kAXTitleAttribute] = title as NSString }
        if let value { attrs[kAXValueAttribute] = value as NSString }
        if !children.isEmpty { attrs[kAXChildrenAttribute] = children as CFArray }
        for (k, v) in extra { attrs[k] = v }
        nodes.append((token, Node(attrs: attrs, errors: errors, actions: actions)))
        return token
    }

    func update(_ element: AXUIElement, _ change: (inout Node) -> Void) {
        guard let i = nodes.firstIndex(where: { CFEqual($0.element, element) }) else { return }
        change(&nodes[i].node)
    }

    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult {
        requests.append((element, attributes))
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        guard let node = nodes.first(where: { CFEqual($0.element, element) })?.node else {
            return .failed(.invalidUIElement)
        }
        var out: [String: AnyObject] = [:]
        var errs: [String: AXError] = [:]
        for name in attributes {
            if let e = node.errors[name] { errs[name] = e } else if let v = node.attrs[name] { out[name] = v }
        }
        return .values(out, errors: errs)
    }

    func actionNames(_ element: AXUIElement) -> [String] {
        actionRequests.append(element)
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        return nodes.first(where: { CFEqual($0.element, element) })?.node.actions ?? []
    }

    func attributesRequested(for element: AXUIElement) -> Set<String> {
        Set(requests.filter { CFEqual($0.element, element) }.flatMap(\.attributes))
    }

    func wasTouched(_ element: AXUIElement) -> Bool {
        requests.contains { CFEqual($0.element, element) } || actionRequests.contains { CFEqual($0, element) }
    }
}

private let valueBearing: Set<String> = [
    "AXValue", "AXSelectedText", "AXSelectedTextRange", "AXSelectedTextRanges",
    "AXNumberOfCharacters", "AXVisibleCharacterRange", "AXStringForRange", "AXAttributedStringForRange",
]

private func json(_ map: ElementMap) throws -> String {
    String(decoding: try JSONEncoder().encode(map.elements), as: UTF8.self)
}

@Test func fakeTreeSingleReadPreservesFieldsWithoutInventingAncestry() throws {
    let tree = FakeAXTree()
    let button = tree.add(role: "AXButton", title: "Fixture", actions: ["AXPress"])
    let group = tree.add(role: "AXGroup", frame: (100, 100, 300, 200), children: [button])
    let window = tree.add(role: "AXWindow", frame: (100, 100, 400, 300), children: [group])
    let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: ElementRegistry(),
                                        reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    var mapped = try #require(map.elements.first { $0.label == "Fixture" })
    #expect(mapped.ancestry == ["AXWindow", "AXGroup"])
    let current = try #require(AXElementMapBuilder.describe(button, id: mapped.id, reader: tree))
    #expect(current.ancestry.isEmpty)
    mapped.ancestry = []
    #expect(current == mapped)
}

@Test func fakeTreeSecureFieldValueIsNeverRead() throws {
    let tree = FakeAXTree()
    let secure = tree.add(role: "AXTextField", subrole: "AXSecureTextField", title: "Password",
                          value: "s3cret-fake", frame: (120, 150, 200, 24))
    let plain = tree.add(role: "AXTextField", value: "visible-text", frame: (120, 190, 200, 24))
    let window = tree.add(role: "AXWindow", title: "Fake", frame: (100, 100, 400, 300), children: [secure, plain])

    let registry = ElementRegistry()
    let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: registry, reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))

    let el = try #require(map.elements.first { $0.secure })
    #expect(el.value == "")
    #expect(el.textSelection == nil)
    #expect(!tree.attributesRequested(for: secure).isEmpty)
    #expect(tree.attributesRequested(for: secure).isDisjoint(with: valueBearing))
    #expect(tree.attributesRequested(for: plain).contains("AXValue"))
    #expect(map.elements.contains { $0.value == "visible-text" })
    #expect(try !json(map).contains("s3cret-fake"))
}

@Test func fakeTreeSubroleReadErrorIsTreatedAsSecure() throws {
    let tree = FakeAXTree()
    let field = tree.add(role: "AXTextField", value: "maybe-a-password", frame: (120, 150, 200, 24),
                         errors: [kAXSubroleAttribute: .cannotComplete])
    let window = tree.add(role: "AXWindow", title: "Fake", frame: (100, 100, 400, 300), children: [field])

    let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: ElementRegistry(), reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let el = try #require(map.elements.first { $0.role == "AXTextField" })
    #expect(el.secure)
    #expect(el.value == "")
    #expect(tree.attributesRequested(for: field).isDisjoint(with: valueBearing))
    #expect(try !json(map).contains("maybe-a-password"))
}

@Test func fakeTreeSecureFieldDescendantsNeverRead() throws {
    let tree = FakeAXTree()
    let child = tree.add(role: "AXStaticText", value: "child-secret-text", frame: (125, 152, 80, 18))
    let secure = tree.add(role: "AXTextField", subrole: "AXSecureTextField", frame: (120, 150, 200, 24),
                          children: [child])
    let window = tree.add(role: "AXWindow", title: "Fake", frame: (100, 100, 400, 300), children: [secure])

    let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: ElementRegistry(), reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    #expect(map.elements.contains { $0.secure })
    // The secure node's children were read (the graft is really there) ...
    #expect(tree.attributesRequested(for: secure).contains("AXChildren"))
    // ... and its descendant was never asked anything.
    #expect(!tree.wasTouched(child))
    #expect(try !json(map).contains("child-secret-text"))
}

@Test func nullSubroleCountsAsUnknownAndFailsClosed() throws {
    // The live reader records an NSNull attribute as an error, not as absent ...
    let attrs = [kAXRoleAttribute, kAXSubroleAttribute]
    guard case let .values(v, errors) = LiveAXReader.classify(attrs, ["AXTextField" as NSString, NSNull()]) else {
        Issue.record("classify failed"); return
    }
    #expect(v[kAXRoleAttribute] as? String == "AXTextField")
    #expect(v[kAXSubroleAttribute] == nil)
    #expect(errors[kAXSubroleAttribute] != nil)

    // ... so a text field whose subrole came back null is treated as secure.
    let tree = FakeAXTree()
    let field = tree.add(role: "AXTextField", value: "null-subrole-secret", frame: (120, 150, 200, 24),
                         errors: [kAXSubroleAttribute: errors[kAXSubroleAttribute] ?? .failure])
    let window = tree.add(role: "AXWindow", title: "Fake", frame: (100, 100, 400, 300), children: [field])
    let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: ElementRegistry(), reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let el = try #require(map.elements.first { $0.role == "AXTextField" })
    #expect(el.secure)
    #expect(!tree.attributesRequested(for: field).contains("AXValue"))
    #expect(try !json(map).contains("null-subrole-secret"))
}

@Test func deadlineIsHardWithPerCallStalls() throws {
    // Every call stalls for one full per-call timeout (0.25 s). The window
    // costs 2 calls (0.5 s); each text field costs 3 (base, value, actions).
    // With a 0.55 s budget the first field starts in time, so the deadline
    // trips in the middle of its read: the build must still return within
    // budget + one per-call timeout, not finish the field's other calls.
    let tree = FakeAXTree()
    var fields: [AXUIElement] = []
    for i in 0..<20 {
        fields.append(tree.add(role: "AXTextField", value: "v\(i)",
                               frame: (110 + Double(i % 4) * 90, 110 + Double(i / 4) * 30, 80, 24)))
    }
    let window = tree.add(role: "AXWindow", title: "Slow", frame: (100, 100, 400, 300), children: fields)
    tree.delay = 0.25

    let budget = 0.55
    let started = Date()
    let map = AXElementMapBuilder.build(window: window, menuBar: nil, budget: budget, registry: ElementRegistry(), reader: tree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let elapsed = Date().timeIntervalSince(started)
    let limit = budget + 0.25 + 0.1
    #expect(elapsed <= limit, "window build took \(elapsed)s")
    #expect(map.truncated)
}

@Test func pidBuildChecksDeadlineBeforeAppRead() throws {
    // No time left once prepare() returns: the app element is never read.
    let tree = FakeAXTree()
    let app = AXUIElementCreateApplication(965_000)
    let appTree = AppTokenTree(base: tree, app: app, attrs: [:])
    let map = AXElementMapBuilder.build(pid: 965_000, budget: 0, registry: ElementRegistry(), reader: appTree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    #expect(appTree.appReads == 0)
    #expect(map.truncated)
    #expect(map.elements.isEmpty)
}

@Test func prepareMarksPreparedOnlyWhenEverySetWasAttempted() {
    let pid: pid_t = 964_000
    let state = launchedState()
    let attempted = Calls()
    // Deadline already passed: nothing attempted, pid not marked.
    #expect(!AXEnablement.prepare(pid: pid, attributes: ["AXManualAccessibility", "AXEnhancedUserInterface"],
                                  deadline: AXEnablement.uptime() - 1, state: state) { name in attempted.add(name); return true })
    #expect(!AXEnablement.isPrepared(pid, state: state))
    // With time, both are attempted and the pid is marked once.
    #expect(AXEnablement.prepare(pid: pid, attributes: ["AXManualAccessibility", "AXEnhancedUserInterface"],
                                 deadline: nil, state: state) { name in attempted.add(name); return true })
    #expect(AXEnablement.isPrepared(pid, state: state))
    #expect(attempted.all == ["AXManualAccessibility", "AXEnhancedUserInterface"])
    #expect(!AXEnablement.prepare(pid: pid, attributes: ["AXManualAccessibility"], deadline: nil, state: state) { _ in true })
}

@Test func deadlineIsHardOnThePidPathToo() throws {
    // App element, window fallback loop, walk, menu bar, title/url and tier
    // probe all sit under the one deadline.
    let tree = FakeAXTree()
    var buttons: [AXUIElement] = []
    for i in 0..<20 { buttons.append(tree.add(role: "AXButton", title: "p\(i)", actions: ["AXPress"])) }
    // Several off-screen windows first, so the frontmost-window fallback loop
    // has to read each of them before it reaches an on-screen one.
    let offscreen = (0..<6).map { tree.add(role: "AXWindow", title: "off\($0)", frame: (-9000, -9000, 400, 300)) }
    let w1 = tree.add(role: "AXWindow", title: "One", frame: (100, 100, 400, 300), children: buttons)
    let bar = tree.add(role: "AXMenuBar", frame: (0, 0, 800, 24),
                       children: (0..<10).map { tree.add(role: "AXMenuBarItem", title: "m\($0)", frame: (Double($0) * 40, 0, 36, 24)) })
    let pid: pid_t = 969_999   // no such process: prepare() is a no-op, nothing is sent
    let app = AXUIElementCreateApplication(pid)
    let appTree = AppTokenTree(base: tree, app: app, attrs: [
        kAXWindowsAttribute: (offscreen + [w1]) as CFArray,
        kAXMenuBarAttribute: bar,
    ])
    tree.delay = 0.25

    let started = Date()
    let map = AXElementMapBuilder.build(pid: pid, budget: 0.3, registry: ElementRegistry(), reader: appTree, screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let elapsed = Date().timeIntervalSince(started)
    let limit = 0.3 + 0.25 + 0.1
    #expect(elapsed <= limit, "pid build took \(elapsed)s")
    #expect(map.truncated)
}

/// Answers for one extra token (the application element) on top of a fake tree.
private final class AppTokenTree: AXAttributeReading, @unchecked Sendable {
    let base: FakeAXTree
    let app: AXUIElement
    let attrs: [String: AnyObject]
    init(base: FakeAXTree, app: AXUIElement, attrs: [String: AnyObject]) {
        self.base = base; self.app = app; self.attrs = attrs
    }
    private let lock = NSLock()
    private var reads = 0
    var appReads: Int { lock.lock(); defer { lock.unlock() }; return reads }
    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult {
        guard CFEqual(element, app) else { return base.read(element, attributes) }
        lock.lock(); reads += 1; lock.unlock()
        if base.delay > 0 { Thread.sleep(forTimeInterval: base.delay) }
        var out: [String: AnyObject] = [:]
        for name in attributes { if let v = attrs[name] { out[name] = v } }
        return .values(out, errors: [:])
    }
    func actionNames(_ element: AXUIElement) -> [String] { base.actionNames(element) }
}
#endif
