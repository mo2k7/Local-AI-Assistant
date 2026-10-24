#if os(macOS)
import AppKit
import ApplicationServices
import Foundation

// Accessibility element map for live computer use (wire `Element`, see
// docs/computer-use-live-protocol.md). The builder walks the frontmost window
// (then the menu bar) of one app, keeps visible elements only, and assigns ids
// in traversal order. Ids are valid until the next build: they live in an
// `ElementRegistry` that every build resets.
//
// Caps (C10): at most `maxElements` elements, depth `maxDepth`, `perCallTimeout`
// seconds per AX call, and an overall `budget`. `truncated` is set whenever a
// cap, a timed-out call or the budget cut the list.
//
// Secure text fields (C7): the value of an element whose role or subrole is
// `AXSecureTextField` is never requested. Role and subrole are read first, and
// value-bearing attributes are only asked for once both are known not secure.

/// One element on the wire (`Element` in the protocol doc).
struct LiveElement: Codable, Sendable, Equatable {
    var id: Int
    var role: String
    var subrole: String
    var label: String
    var value: String
    /// `[x, y, w, h]`, screen points, top-left origin of the primary display.
    var frame: [Double]
    var enabled: Bool
    var focused: Bool
    var selected: Bool
    var secure: Bool
    /// `[location, length]` in UTF-16 code units of `value`, or nil.
    var textSelection: [Int]?
    var actions: [String]
    /// Actual traversal ancestry, root first; never reconstructed from labels/frames.
    var ancestry: [String]

    enum CodingKeys: String, CodingKey {
        case id, role, subrole, label, value, frame, enabled, focused, selected, secure, actions, ancestry
        case textSelection = "text_selection"
    }

    /// A secure element never carries a value or a selection (C7), however it
    /// was built: the invariant is enforced here, not left to callers.
    init(
        id: Int, role: String, subrole: String, label: String, value: String, frame: [Double],
        enabled: Bool, focused: Bool, selected: Bool, secure: Bool, textSelection: [Int]?,
        actions: [String], ancestry: [String] = []
    ) {
        self.id = id
        self.role = role
        self.subrole = subrole
        self.label = label
        self.value = secure ? "" : value
        self.frame = frame
        self.enabled = enabled
        self.focused = focused
        self.selected = selected
        self.secure = secure
        self.textSelection = secure ? nil : textSelection
        self.actions = actions
        self.ancestry = ancestry
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(Int.self, forKey: .id),
            role: try c.decode(String.self, forKey: .role),
            subrole: try c.decode(String.self, forKey: .subrole),
            label: try c.decode(String.self, forKey: .label),
            value: try c.decode(String.self, forKey: .value),
            frame: try c.decode([Double].self, forKey: .frame),
            enabled: try c.decode(Bool.self, forKey: .enabled),
            focused: try c.decode(Bool.self, forKey: .focused),
            selected: try c.decode(Bool.self, forKey: .selected),
            secure: try c.decode(Bool.self, forKey: .secure),
            textSelection: try c.decodeIfPresent([Int].self, forKey: .textSelection),
            actions: try c.decode([String].self, forKey: .actions),
            ancestry: try c.decodeIfPresent([String].self, forKey: .ancestry) ?? []
        )
    }

    // Synthesized encoding would drop a nil `text_selection`; the wire carries
    // the key with `null`.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encode(subrole, forKey: .subrole)
        try c.encode(label, forKey: .label)
        try c.encode(secure ? "" : value, forKey: .value)
        try c.encode(frame, forKey: .frame)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(focused, forKey: .focused)
        try c.encode(selected, forKey: .selected)
        try c.encode(secure, forKey: .secure)
        if let textSelection, !secure { try c.encode(textSelection, forKey: .textSelection) }
        else { try c.encodeNil(forKey: .textSelection) }
        try c.encode(actions, forKey: .actions)
        if !ancestry.isEmpty { try c.encode(ancestry, forKey: .ancestry) }
    }

    var frameRect: CGRect {
        guard frame.count == 4 else { return .null }
        return CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
    }

    /// The same element as a JSON-ready dictionary (`NSNull` for no selection),
    /// for payloads assembled as `[String: Any]`.
    var wirePayload: [String: Any] {
        var payload: [String: Any] = [
            "id": id, "role": role, "subrole": subrole, "label": label, "value": secure ? "" : value,
            "frame": frame, "enabled": enabled, "focused": focused, "selected": selected,
            "secure": secure,
            "text_selection": secure ? NSNull() : (textSelection.map { $0 as Any } ?? NSNull()),
            "actions": actions,
        ]
        if !ancestry.isEmpty { payload["ancestry"] = ancestry }
        return payload
    }
}

typealias SecureFieldScan = AXElementMapBuilder.SecureFieldScan

/// The target app's windows as AX lists them (front first): what the secure
/// scan walks and what the capture may include (Ruling 54a).
struct AXWindowListing: @unchecked Sendable {
    struct Entry {
        let element: AXUIElement
        let frame: CGRect
    }
    var windows: [Entry]
    /// False when the window list itself could not be read.
    var complete: Bool
    var frames: [CGRect] { windows.map(\.frame) }
}

struct ElementMap: Sendable, Equatable {
    var elements: [LiveElement]
    var truncated: Bool
    /// `"ax"` or `"canvas"` (C10).
    var tier: String
    /// Ruling 103: an `AXWebArea` was listed with no children, or its
    /// children could not be read. Its tree is not built yet (or not
    /// exposed): no image may be sent for this perceive.
    var webAreaUnbuilt: Bool = false
    /// The perceived window's title ("" when unknown).
    var windowTitle: String = ""
    /// The page URL when the window shows a web page (http/https only, else "").
    var url: String = ""
    /// Native AXFullScreen for this window. Unsupported/unreadable is unknown.
    var windowFullscreen: Bool? = nil
}

/// Maps the ids of the most recent element map back to AX elements. Reset by
/// every build, so an id never resolves to an element from an older perceive.
final class ElementRegistry: @unchecked Sendable {
    static let shared = ElementRegistry()

    private let lock = NSLock()
    private var elements: [AXUIElement] = []
    /// The element as the map listed it (frame at perceive time), by id.
    private var snapshots: [Int: LiveElement] = [:]
    private var pid: pid_t?
    private var epochValue = 0

    init() {}

    /// Advances on every `reset` and `adopt` (Ruling 81): an act captures it
    /// when it starts and treats every id as stale once it changed.
    var epoch: Int {
        lock.lock(); defer { lock.unlock() }
        return epochValue
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        elements.removeAll(keepingCapacity: true)
        snapshots.removeAll(keepingCapacity: true)
        pid = nil
        epochValue += 1
    }

    /// The app the current map was perceived from (I5: input is refused when
    /// another app has come forward since).
    var perceivedPid: pid_t? {
        get { lock.lock(); defer { lock.unlock() }; return pid }
        set { lock.lock(); pid = newValue; lock.unlock() }
    }

    /// The element that had keyboard focus when the map was built, if listed.
    func focusedSnapshot() -> LiveElement? {
        lock.lock(); defer { lock.unlock() }
        return snapshots.values.filter(\.focused).min { $0.id < $1.id }
    }

    /// Registers the next element and returns its id (1-based, traversal order).
    func register(_ element: AXUIElement) -> Int {
        lock.lock(); defer { lock.unlock() }
        elements.append(element)
        return elements.count
    }

    /// Records how the map listed element `listed.id` (for the executor's
    /// "did it move since the screen was read" pre-check).
    func remember(_ listed: LiveElement) {
        lock.lock(); defer { lock.unlock() }
        guard listed.id >= 1, listed.id <= elements.count else { return }
        snapshots[listed.id] = listed
    }

    func snapshot(_ id: Int) -> LiveElement? {
        lock.lock(); defer { lock.unlock() }
        return snapshots[id]
    }

    /// Replaces this registry's contents with `other`'s (ids, snapshots and
    /// perceived pid) in one step: the agent builds a perceive into a scratch
    /// registry and adopts it only when no act is using the current ids.
    func adopt(_ other: ElementRegistry) {
        other.lock.lock()
        let (els, snaps, p) = (other.elements, other.snapshots, other.pid)
        other.lock.unlock()
        lock.lock(); defer { lock.unlock() }
        elements = els
        snapshots = snaps
        pid = p
        epochValue += 1
    }

    /// The smallest listed element whose perceive-time frame contains `point`.
    func snapshot(containing point: CGPoint) -> LiveElement? {
        lock.lock(); defer { lock.unlock() }
        return snapshots.values.filter { $0.frameRect.contains(point) }
            .min { $0.frameRect.width * $0.frameRect.height < $1.frameRect.width * $1.frameRect.height }
    }

    /// The id of `element` in the current map, if it is listed.
    func id(of element: AXUIElement) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return elements.firstIndex { CFEqual($0, element) }.map { $0 + 1 }
    }

    func resolve(_ id: Int) -> AXUIElement? {
        lock.lock(); defer { lock.unlock() }
        guard id >= 1, id <= elements.count else { return nil }
        return elements[id - 1]
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return elements.count
    }
}

// MARK: - AX reading seam

enum AXReadResult {
    /// Attribute name → value for the attributes that had one, and the
    /// attributes whose read failed with a real error. An attribute that is
    /// absent (`kAXErrorNoValue` / `kAXErrorAttributeUnsupported`) is in
    /// neither: it is known not to exist.
    case values([String: AnyObject], errors: [String: AXError])
    /// The whole request failed (element gone, app hung, ...).
    case failed(AXError)
}

/// The only way the builder touches AX, so tests can record what was asked.
protocol AXAttributeReading: Sendable {
    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult
    func actionNames(_ element: AXUIElement) -> [String]
}

/// Real reader: one `AXUIElementCopyMultipleAttributeValues` per request, with
/// the per-call messaging timeout applied to the element first.
struct LiveAXReader: AXAttributeReading {
    let perCallTimeout: Float

    func read(_ element: AXUIElement, _ attributes: [String]) -> AXReadResult {
        AXUIElementSetMessagingTimeout(element, perCallTimeout)
        var raw: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(
            element, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw
        )
        guard err == .success, let array = raw as [AnyObject]?, array.count == attributes.count else {
            return .failed(err == .success ? .failure : err)
        }
        return Self.classify(attributes, array)
    }

    /// Splits a multiple-attribute reply into values and per-attribute errors.
    /// `kAXErrorNoValue` / `kAXErrorAttributeUnsupported` mean "known absent".
    /// An `NSNull` is NOT known absent: it is recorded as `.failure`, so a
    /// text field whose subrole comes back null fails closed (secure).
    static func classify(_ attributes: [String], _ array: [AnyObject]) -> AXReadResult {
        var out: [String: AnyObject] = [:]
        var errors: [String: AXError] = [:]
        for (name, value) in zip(attributes, array) {
            if value is NSNull { errors[name] = .failure; continue }
            if let attrError = attributeError(value) {
                if attrError != .noValue && attrError != .attributeUnsupported { errors[name] = attrError }
                continue
            }
            out[name] = value
        }
        return .values(out, errors: errors)
    }

    func actionNames(_ element: AXUIElement) -> [String] {
        AXUIElementSetMessagingTimeout(element, perCallTimeout)
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    /// Per-attribute failures come back as an `AXValue` of type `.axError`.
    private static func attributeError(_ value: AnyObject) -> AXError? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        // swiftlint:disable:next force_cast
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .axError else { return nil }
        var code = AXError.failure
        _ = AXValueGetValue(axValue, .axError, &code)
        return code
    }
}

// MARK: - Builder

enum AXElementMapBuilder {
    /// Hard ceiling for one build, so a slow or hostile tree cannot stall the
    /// loop. The spec's target for a typical window (AX map + screenshot) is
    /// < 400 ms; this only bounds the worst case.
    static let defaultBudget: TimeInterval = 1.0
    static let maxValueScalars = 200

    /// Element map of `pid`'s frontmost window plus its menu bar. Resets
    /// `registry`. One deadline (`budget`) covers every AX call of the build,
    /// including the tier probe. `reader` is a test seam.
    static func build(
        pid: pid_t,
        maxElements: Int = 400,
        maxDepth: Int = 25,
        perCallTimeout: Float = 0.25,
        budget: TimeInterval = defaultBudget,
        registry: ElementRegistry = .shared,
        reader: (any AXAttributeReading)? = nil,
        screen: CGRect? = nil
    ) -> ElementMap {
        let deadline = Date().addingTimeInterval(budget)
        AXEnablement.prepare(pid: pid, deadline: deadline)
        let reader = reader ?? LiveAXReader(perCallTimeout: perCallTimeout)
        guard Date() < deadline else {
            registry.reset()
            return ElementMap(elements: [], truncated: true, tier: "canvas")
        }
        let app = AXUIElementCreateApplication(pid)
        var cut = false
        let appAttrs = values(reader.read(app, [
            kAXFocusedWindowAttribute, kAXMainWindowAttribute, kAXWindowsAttribute,
            kAXMenuBarAttribute, kAXFocusedUIElementAttribute,
        ]), cut: &cut)
        let window = frontmostWindow(appAttrs, reader: reader, deadline: deadline, cut: &cut)
        let menuBar = appAttrs[kAXMenuBarAttribute].flatMap(asElement)
        var map = walk(window: window, menuBar: menuBar, maxElements: maxElements, maxDepth: maxDepth,
                       deadline: deadline, registry: registry, reader: reader, screen: screen)
        map.truncated = map.truncated || cut
        registry.perceivedPid = pid
        if let window, Date() < deadline {
            let w = values(reader.read(window, [kAXTitleAttribute, kAXDocumentAttribute]), cut: &map.truncated)
            map.windowTitle = scrubIfURL(capped((w[kAXTitleAttribute] as? String) ?? ""))
            map.url = pageURL(in: map, registry: registry, reader: reader, deadline: deadline)
            if map.url.isEmpty { map.url = webURL(w[kAXDocumentAttribute]) }
        }
        if map.tier == "ax" {
            let focused = appAttrs[kAXFocusedUIElementAttribute].flatMap(asElement)
            map.tier = AXEnablement.tier(focused: focused, reader: reader, deadline: deadline)
        }
        return map
    }

    /// Element map of one window (and optionally a menu bar). Resets `registry`.
    /// `tier` is `"canvas"` when there is no window or the window exposes
    /// nothing below itself.
    static func build(
        window: AXUIElement?,
        menuBar: AXUIElement?,
        maxElements: Int = 400,
        maxDepth: Int = 25,
        budget: TimeInterval = defaultBudget,
        registry: ElementRegistry = .shared,
        reader: any AXAttributeReading = LiveAXReader(perCallTimeout: 0.25),
        screen: CGRect? = nil
    ) -> ElementMap {
        walk(window: window, menuBar: menuBar, maxElements: maxElements, maxDepth: maxDepth,
             deadline: Date().addingTimeInterval(budget), registry: registry, reader: reader, screen: screen)
    }

    private static func walk(
        window: AXUIElement?, menuBar: AXUIElement?, maxElements: Int, maxDepth: Int,
        deadline: Date, registry: ElementRegistry, reader: any AXAttributeReading, screen: CGRect? = nil
    ) -> ElementMap {
        registry.reset()
        if let window {
            var windowPid: pid_t = 0
            if AXUIElementGetPid(window, &windowPid) == .success { registry.perceivedPid = windowPid }
        }
        var walk = Walk(
            reader: reader, registry: registry, maxElements: maxElements, maxDepth: maxDepth,
            deadline: deadline, screen: screen ?? screenBounds()
        )
        if let window {
            walk.visitWindow(window)
        }
        let fromWindow = walk.elements.count
        if let menuBar, !walk.stopped {
            walk.visitMenuBar(menuBar)
        }
        // Without a window, or with a window whose tree is empty (just the
        // window itself), the model has to work from the screenshot.
        let tier = window == nil || (fromWindow <= 1 && !walk.truncated) ? "canvas" : "ax"
        return ElementMap(elements: walk.elements, truncated: walk.truncated, tier: tier,
                          webAreaUnbuilt: walk.webAreaUnbuilt, windowFullscreen: walk.windowFullscreen)
    }

    /// The page URL of the first listed web area (Safari and Chromium expose
    /// `AXURL` there), or "".
    private static func pageURL(
        in map: ElementMap, registry: ElementRegistry, reader: any AXAttributeReading, deadline: Date
    ) -> String {
        guard let area = map.elements.first(where: { $0.role == "AXWebArea" }),
              let element = registry.resolve(area.id), Date() < deadline else { return "" }
        return webURL(values(reader.read(element, ["AXURL"]))["AXURL"])
    }

    /// `value` as a scrubbed http(s) URL with a host, else "". Other schemes
    /// (file:, javascript:, app-specific) are never reported.
    ///
    /// The URL goes to the model, so it is rebuilt from its parts: user and
    /// password and the fragment are dropped; scheme, host, port and path are
    /// kept; query keys are kept, but the value of any key that looks like a
    /// secret (see `secretQueryKeyParts`, case-insensitive substring) becomes
    /// `REDACTED`. The result is capped at 2048 characters.
    static func webURL(_ value: AnyObject?) -> String {
        let text: String
        if let u = value as? URL { text = u.absoluteString }
        else if let s = value as? String { text = s }
        else { return "" }
        guard var comps = URLComponents(string: text),
              let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else { return "" }
        comps.user = nil
        comps.password = nil
        comps.fragment = nil
        redactSecrets(&comps)
        guard let rebuilt = comps.string else { return "" }
        return rebuilt.count <= maxURLLength ? rebuilt : String(rebuilt.prefix(maxURLLength))
    }

    static let maxURLLength = 2048

    /// Ruling 54c / U1 / Ruling 75: every whitespace-separated token of `text`
    /// that contains `://` is scrubbed, whatever comes before it (compound
    /// schemes like `jdbc:mysql://`, URLs inside longer text):
    /// - a token that `URLComponents` parses cleanly as an http(s) URL with a
    ///   host keeps its path; user info and fragment go, secret query values
    ///   become `REDACTED` (`webURL`);
    /// - any other token loses, after each `://`, the user info (up to the
    ///   LAST `@` in the rest of the token: a password may contain `@`, `#`,
    ///   `?` or `/`) and everything from the first `?` or `#` after it.
    /// Text without `://` (prose, file paths) is returned unchanged.
    static func scrubIfURL(_ text: String) -> String {
        guard text.contains("://") else { return text }
        var out = ""
        var token = ""
        func flush() {
            if !token.isEmpty { out += token.contains("://") ? scrubToken(token) : token }
            token = ""
        }
        for ch in text {
            if ch.isWhitespace { flush(); out.append(ch) } else { token.append(ch) }
        }
        flush()
        return out.count <= maxURLLength ? out : String(out.prefix(maxURLLength))
    }

    private static func scrubToken(_ token: String) -> String {
        let lower = token.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"),
           let comps = URLComponents(string: token), let scheme = comps.scheme?.lowercased(),
           scheme == "http" || scheme == "https", let host = comps.host, !host.isEmpty {
            let scrubbed = webURL(token as NSString)
            if !scrubbed.isEmpty { return scrubbed }
        }
        return stripEveryAuthority(token)
    }

    /// Fail-closed strip of a token: after each `://`, drop everything up to
    /// the LAST `@` in the rest of the token (L1/N2: a raw `#`, `?`, `/` or `@`
    /// in a password can't hide user info; over-stripping a path that happens
    /// to hold an `@` is the safe failure), then everything from the first `?`
    /// or `#`.
    static func stripEveryAuthority(_ token: String) -> String {
        var result = ""
        var rest = Substring(token)
        while let sep = rest.range(of: "://") {
            result += rest[..<sep.upperBound]
            var after = rest[sep.upperBound...]
            if let at = after.lastIndex(of: "@") { after = after[after.index(after: at)...] }
            if let cut = after.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                result += after[..<cut]
                return result
            }
            rest = after
        }
        result += rest
        return result
    }

    /// Query values become `REDACTED` when the key looks secret, or (L2/N1)
    /// when any percent-decoded form of the value (decoded to a fixpoint, at
    /// most 4 rounds) holds a nested URL (`://`) or an embedded `key=value`
    /// pair (split on `?`, `&`, `;`) whose key looks secret.
    private static func redactSecrets(_ comps: inout URLComponents) {
        guard let items = comps.percentEncodedQueryItems else { return }
        comps.percentEncodedQueryItems = items.map { item in
            guard let value = item.value else { return item }
            let key = (item.name.removingPercentEncoding ?? item.name).lowercased()
            return isSecretKey(key) || valueNeedsRedaction(value) ? URLQueryItem(name: item.name, value: "REDACTED")
                                                                   : item
        }
    }

    private static func isSecretKey(_ key: String) -> Bool {
        secretQueryKeyParts.contains(where: key.lowercased().contains)
    }

    /// A raw (percent-encoded) query value hiding a URL or a secret pair in
    /// any of its decoded forms. A value that still changes after 4 decodes
    /// is redacted (fail closed).
    private static func valueNeedsRedaction(_ value: String) -> Bool {
        var form = value
        for round in 0...4 {
            if form.contains("://") { return true }
            for part in form.split(omittingEmptySubsequences: false, whereSeparator: { "?&;".contains($0) }) {
                guard let eq = part.firstIndex(of: "=") else { continue }   // a bare word is not a pair
                if isSecretKey(String(part[..<eq])) { return true }
            }
            // Ruling 103: a value that can't be decoded (stray `%`, invalid
            // UTF-8 such as `%FF` / Latin-1 `%E9`) is redacted: fail closed.
            guard let next = form.removingPercentEncoding else { return true }
            guard next != form else { return false }
            if round == 4 { return true }
            form = next
        }
        return true
    }

    /// A query key containing any of these (lowercased) has its value redacted.
    static let secretQueryKeyParts: [String] = [
        "token", "code", "key", "sig", "signature", "secret", "password", "pass", "pwd", "session",
        "sess", "auth", "jwt", "otp", "access", "refresh", "apikey", "api_key", "credential",
        "sid", "ticket", "pin", "csrf", "bearer", "cred", "nonce",
    ]

    // MARK: Secure-field scan

    /// Secure text fields found by `secureFieldScan`, for redaction only.
    /// `complete` is false when the scan ran out of time or a read failed:
    /// then some secure field may be missing from `frames`.
    struct SecureFieldScan: Sendable, Equatable {
        var frames: [CGRect]
        var complete: Bool
        /// Every window-like frame the scan walked (its windows plus AXSheet,
        /// AXDrawer, AXPopover, AXMenu nodes). The image may only contain these
        /// (Ruling 70).
        var walked: [CGRect] = []
        /// Ruling 103 follow-up: the (uncapped) scan walked an `AXWebArea`
        /// with no children. Withholds the image even when the capped map
        /// never reached it. (Failed children already make the scan incomplete.)
        var unbuiltWebArea = false
    }

    /// `pid`'s windows as AX lists them, front to back, on screen and not
    /// minimised, with their frames (one read for the list plus one per
    /// window). `complete` is false when the list itself could not be read:
    /// a failed request, an `AXWindows` error, or no value at all.
    static func listWindows(pid: pid_t, perCallTimeout: Float = 0.25) -> AXWindowListing {
        listWindows(app: AXUIElementCreateApplication(pid), reader: LiveAXReader(perCallTimeout: perCallTimeout))
    }

    /// `listWindows`' own deadline (W3).
    static let windowListBudget: TimeInterval = 0.3

    /// Incomplete (W3) when: the list can't be read; it has more than
    /// `maxWindows` entries; any window's position or size can't be read; or
    /// the deadline trips. Minimised and off-screen windows are skipped.
    static func listWindows(app: AXUIElement, reader: any AXAttributeReading, maxWindows: Int = 32,
                            budget: TimeInterval = windowListBudget, screen: CGRect? = nil) -> AXWindowListing {
        let deadline = Date().addingTimeInterval(budget)
        let incomplete = AXWindowListing(windows: [], complete: false)
        guard case let .values(v, errors) = reader.read(app, [kAXWindowsAttribute]),
              errors[kAXWindowsAttribute] == nil, let raw = v[kAXWindowsAttribute], raw is [AnyObject] else {
            return incomplete
        }
        let all = asElements(raw)
        guard all.count <= maxWindows else { return incomplete }
        let screen = screen ?? screenBounds()
        var entries: [AXWindowListing.Entry] = []
        for window in all {
            guard Date() < deadline else { return incomplete }
            guard case let .values(w, werrors) = reader.read(window, [kAXPositionAttribute, kAXSizeAttribute,
                                                                     kAXMinimizedAttribute]) else { return incomplete }
            if (w[kAXMinimizedAttribute] as? Bool) == true { continue }
            guard werrors[kAXPositionAttribute] == nil, werrors[kAXSizeAttribute] == nil,
                  let frame = rect(w) else { return incomplete }
            guard frame.width > 0, frame.height > 0, frame.intersects(screen) else { continue }
            entries.append(AXWindowListing.Entry(element: window, frame: frame))
        }
        return AXWindowListing(windows: entries, complete: true)
    }

    /// Every secure text field in `pid`'s windows (no element cap), reading
    /// only role, subrole, frame and children — never a value. Fails closed
    /// like the map: a text-entry element with an unknown subrole counts, and
    /// an unreadable window list makes the scan incomplete. `app` is a test seam.
    static func secureFieldScan(
        pid: pid_t, budget: TimeInterval = 0.5, perCallTimeout: Float = 0.25,
        reader: (any AXAttributeReading)? = nil, app: AXUIElement? = nil, screen: CGRect? = nil
    ) -> SecureFieldScan {
        let deadline = Date().addingTimeInterval(budget)
        let reader = reader ?? LiveAXReader(perCallTimeout: perCallTimeout)
        let listing = listWindows(app: app ?? AXUIElementCreateApplication(pid), reader: reader, screen: screen)
        return secureFieldScan(listing: listing, deadline: deadline, reader: reader)
    }

    /// Scans exactly the windows in `listing` (front first).
    static func secureFieldScan(
        listing: AXWindowListing, budget: TimeInterval, reader: any AXAttributeReading
    ) -> SecureFieldScan {
        secureFieldScan(listing: listing, deadline: Date().addingTimeInterval(budget), reader: reader)
    }

    private static func secureFieldScan(
        listing: AXWindowListing, deadline: Date, reader: any AXAttributeReading
    ) -> SecureFieldScan {
        guard listing.complete else { return SecureFieldScan(frames: [], complete: false) }
        return secureFieldScan(windows: listing.windows.map(\.element), deadline: deadline, reader: reader)
    }

    static func secureFieldScan(
        windows: [AXUIElement], budget: TimeInterval, reader: any AXAttributeReading
    ) -> SecureFieldScan {
        secureFieldScan(windows: windows, deadline: Date().addingTimeInterval(budget), reader: reader)
    }

    private static func secureFieldScan(
        windows: [AXUIElement], deadline: Date, reader: any AXAttributeReading
    ) -> SecureFieldScan {
        let asked = [kAXRoleAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
                     kAXChildrenAttribute]
        var frames: [CGRect] = []
        var walked: [CGRect] = []
        var unbuiltWebArea = false
        func incomplete() -> SecureFieldScan {
            SecureFieldScan(frames: frames, complete: false, walked: walked, unbuiltWebArea: unbuiltWebArea)
        }
        // Depth-first over the whole tree. No subtree is pruned by an
        // ancestor's frame (some apps report wrong container frames); the
        // annotator clips the found frames to the image at the end.
        var stack: [(element: AXUIElement, depth: Int)] = windows.reversed().map { ($0, 0) }
        while let (element, depth) = stack.popLast() {
            guard Date() < deadline else { return incomplete() }
            guard case let .values(v, errors) = reader.read(element, asked) else { return incomplete() }
            let role = v[kAXRoleAttribute] as? String ?? ""
            let subroleValue = v[kAXSubroleAttribute]
            let subrole = subroleValue as? String ?? ""
            let subroleUnknown = errors[kAXSubroleAttribute] != nil || (subroleValue != nil && !(subroleValue is String))
            let roleUnknown = errors[kAXRoleAttribute] != nil || !(v[kAXRoleAttribute] is String)
            let frame = rect(v)
            if let frame, frame.width > 0, frame.height > 0, depth == 0 || Self.windowLikeRoles.contains(role) {
                walked.append(frame)
            }
            let secure = role == secureRole || subrole == secureRole
                || (textEntryRoles.contains(role) && subroleUnknown)
            let frameErrored = errors[kAXPositionAttribute] != nil || errors[kAXSizeAttribute] != nil
            if secure || roleUnknown {
                // Unknown role: it may be a password field. Redact what we can
                // see of it; if its frame could not be read we cannot, so the
                // scan is incomplete.
                // An absent or zero-size frame can't be redacted either.
                guard !frameErrored, let frame, frame.width > 0, frame.height > 0 else { return incomplete() }
                frames.append(frame)
                continue    // the whole frame is redacted; no need to look inside
            }
            // Children we could not list may hold a password field.
            if errors[kAXChildrenAttribute] != nil { return incomplete() }
            let kids = asElements(v[kAXChildrenAttribute])
            if role == "AXWebArea", kids.isEmpty { unbuiltWebArea = true }
            guard !kids.isEmpty else { continue }
            guard depth < 64 else { return incomplete() }
            for kid in kids.reversed() { stack.append((kid, depth + 1)) }
        }
        return SecureFieldScan(frames: frames, complete: true, walked: walked, unbuiltWebArea: unbuiltWebArea)
    }

    /// Nodes that the window server may draw as separate windows.
    static let windowLikeRoles: Set<String> = ["AXSheet", "AXDrawer", "AXPopover", "AXMenu"]

    /// Re-reads one element as the map lists it (same role, label, value and
    /// secure rules), whether or not it is on screen. For the executor's
    /// pre-check (Ruling 6 compares role/label) and its `after` (C4). Nil when
    /// the element is gone or unreadable. Ancestry is empty: only a full traversal
    /// observes that metadata; a single-element read must not reuse stale ancestry.
    static func describe(
        _ element: AXUIElement, id: Int,
        reader: any AXAttributeReading = LiveAXReader(perCallTimeout: 0.25)
    ) -> LiveElement? {
        guard case let .node(node) = readNode(element, clip: nil, reader: reader) else { return nil }
        return node.liveElement(id: id)
    }

    // MARK: Single-element read

    /// What the builder knows about one element.
    struct NodeInfo {
        let element: AXUIElement
        let role: String
        let subrole: String
        let label: String
        let value: String
        let frame: CGRect?
        let enabled: Bool
        let focused: Bool
        let selected: Bool
        let secure: Bool
        let textSelection: [Int]?
        let actions: [String]
        let children: [AXUIElement]
        /// The children read errored (Ruling 103).
        var childrenFailed = false

        func liveElement(id: Int) -> LiveElement {
            let f = frame ?? .zero
            return LiveElement(
                id: id, role: role, subrole: subrole, label: AXElementMapBuilder.scrubIfURL(label),
                value: secure ? "" : AXElementMapBuilder.scrubIfURL(value),
                frame: [f.origin.x, f.origin.y, f.width, f.height].map(Double.init),
                enabled: enabled, focused: focused, selected: selected, secure: secure,
                textSelection: secure ? nil : textSelection, actions: actions
            )
        }
    }

    enum NodeRead {
        case node(NodeInfo)
        /// Outside the clip (off-window / scrolled away): skip it and its subtree.
        case pruned
        /// The request failed (element gone, call timed out, ...).
        case failed(AXError)
        /// Readable but without a role: nothing to list.
        case unnamed
        /// The deadline passed before the read finished; nothing is listed.
        case outOfTime
    }

    // Read in two steps so a secure field's value is never requested.
    static let baseAttributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXChildrenAttribute,
    ]
    static let secureRole = "AXSecureTextField"
    /// Roles whose value is selectable text (they get `text_selection`).
    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]
    /// Roles that can hold typed text, password fields included. For these the
    /// secure decision fails closed: an errored subrole read means secure.
    static let textEntryRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField",
    ]
    /// Roles that carry no useful value.
    static let noValueRoles: Set<String> = [
        "AXWindow", "AXWebArea", "AXButton", "AXMenuBarItem", "AXMenuItem", "AXLink", "AXImage",
        "AXRow",
    ]
    /// Actions every element advertises; listing them only costs the model tokens.
    static let noiseActions: Set<String> = ["AXScrollToVisible", "AXShowDefaultUI", "AXShowAlternateUI"]

    /// Reads one element: geometry and role first, so an element outside
    /// `clip` costs one call. Value-bearing attributes are requested only once
    /// role and subrole show the element is not secure (C7), failing closed:
    /// a text-entry element whose subrole read errored is treated as secure.
    ///
    /// With a `deadline`, every AX call is preceded by a deadline check, so a
    /// read overshoots it by at most one call (≤ the per-call timeout).
    static func readNode(
        _ element: AXUIElement, clip: CGRect?, reader: any AXAttributeReading, deadline: Date? = nil
    ) -> NodeRead {
        func outOfTime() -> Bool { deadline.map { Date() >= $0 } ?? false }
        if outOfTime() { return .outOfTime }
        let base: [String: AnyObject]
        let errors: [String: AXError]
        switch reader.read(element, baseAttributes) {
        case let .values(v, errs): base = v; errors = errs
        case let .failed(err): return .failed(err)
        }
        guard let role = base[kAXRoleAttribute] as? String else { return .unnamed }
        let frame = rect(base)
        if let clip, let frame, frame.width > 0, frame.height > 0, !frame.intersects(clip) { return .pruned }

        let subroleValue = base[kAXSubroleAttribute]
        let subrole = (subroleValue as? String) ?? ""
        // Subrole unknown = a real read error, or a value that is not a string.
        let subroleUnknown = errors[kAXSubroleAttribute] != nil || (subroleValue != nil && !(subroleValue is String))
        let secure = role == secureRole || subrole == secureRole
            || (textEntryRoles.contains(role) && subroleUnknown)

        var value = ""
        var textSelection: [Int]?
        if !secure, !noValueRoles.contains(role), !Walk.containerRoles.contains(role) {
            if outOfTime() { return .outOfTime }
            var asked = [kAXValueAttribute as String]
            let isText = textRoles.contains(role)
            if isText { asked.append(kAXSelectedTextRangeAttribute) }
            let extra = values(reader.read(element, asked))
            value = wireValue(extra[kAXValueAttribute])
            if isText { textSelection = range(extra[kAXSelectedTextRangeAttribute]) }
        }

        var label = ""
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute] {
            if let s = base[key] as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { label = capped(t); break }
            }
        }
        if label.isEmpty, role == kAXStaticTextRole {
            label = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if outOfTime() { return .outOfTime }
        let actions = reader.actionNames(element).filter { !noiseActions.contains($0) }

        return .node(NodeInfo(
            element: element, role: role, subrole: subrole, label: label, value: value,
            frame: frame,
            enabled: (base[kAXEnabledAttribute] as? Bool) ?? true,
            focused: (base[kAXFocusedAttribute] as? Bool) ?? false,
            selected: (base[kAXSelectedAttribute] as? Bool) ?? false,
            secure: secure, textSelection: textSelection, actions: actions,
            children: asElements(base[kAXChildrenAttribute]),
            childrenFailed: errors[kAXChildrenAttribute] != nil
        ))
    }

    // MARK: Value conversion

    /// Wire text for an AX value: strings capped at 200 Unicode scalars,
    /// numbers/booleans as their digits ("0"/"1"), anything else "".
    static func wireValue(_ raw: AnyObject?) -> String {
        guard let raw else { return "" }
        let text: String
        if let s = raw as? String {
            text = s
        } else if let a = raw as? NSAttributedString {
            text = a.string
        } else if CFGetTypeID(raw) == CFBooleanGetTypeID() {
            // swiftlint:disable:next force_cast
            text = CFBooleanGetValue((raw as! CFBoolean)) ? "1" : "0"
        } else if let n = raw as? NSNumber {
            text = n.stringValue
        } else if let u = raw as? URL {
            text = u.absoluteString
        } else {
            return ""
        }
        return capped(text)
    }

    static func capped(_ text: String) -> String {
        guard text.unicodeScalars.count > maxValueScalars else { return text }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text.unicodeScalars.prefix(maxValueScalars))
        return String(view)
    }

    // MARK: Helpers

    static func values(_ result: AXReadResult) -> [String: AnyObject] {
        if case let .values(v, _) = result { return v }
        return [:]
    }

    /// Like `values(_:)`, and sets `cut` when the request timed out (a hung
    /// app answers `kAXErrorCannotComplete` after the messaging timeout).
    static func values(_ result: AXReadResult, cut: inout Bool) -> [String: AnyObject] {
        if case let .failed(err) = result, err == .cannotComplete { cut = true }
        return values(result)
    }

    static func asElement(_ value: AnyObject) -> AXUIElement? {
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        // swiftlint:disable:next force_cast
        return (value as! AXUIElement)
    }

    static func asElements(_ value: AnyObject?) -> [AXUIElement] {
        guard let array = value as? [AnyObject] else { return [] }
        return array.compactMap(asElement)
    }

    /// Focused window, else main window, else the first on-screen window.
    private static func frontmostWindow(
        _ attrs: [String: AnyObject], reader: any AXAttributeReading, deadline: Date, cut: inout Bool
    ) -> AXUIElement? {
        if let w = attrs[kAXFocusedWindowAttribute].flatMap(asElement) { return w }
        if let w = attrs[kAXMainWindowAttribute].flatMap(asElement) { return w }
        let screen = screenBounds()
        for w in asElements(attrs[kAXWindowsAttribute]) {
            guard Date() < deadline else { cut = true; return nil }
            let v = values(reader.read(w, [kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute]), cut: &cut)
            if (v[kAXMinimizedAttribute] as? Bool) == true { continue }
            if let r = rect(v), r.width > 0, r.height > 0, r.intersects(screen) { return w }
        }
        return nil
    }

    static func rect(_ v: [String: AnyObject]) -> CGRect? {
        guard let p = v[kAXPositionAttribute], let s = v[kAXSizeAttribute],
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        // swiftlint:disable force_cast
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        // swiftlint:enable force_cast
        return CGRect(origin: point, size: size)
    }

    static func range(_ value: AnyObject?) -> [Int]? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(value as! AXValue, .cfRange, &r),
              r.location >= 0, r.length >= 0, r.location < Int(Int32.max) else { return nil }
        return [r.location, r.length]
    }

    /// Union of all active displays, in global top-left-origin points.
    static func screenBounds() -> CGRect {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return CGDisplayBounds(CGMainDisplayID())
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return CGDisplayBounds(CGMainDisplayID())
        }
        return ids.prefix(Int(count)).map(CGDisplayBounds).reduce(CGRect.null) { $0.union($1) }
    }
}

// MARK: - Traversal

private struct Walk {
    let reader: any AXAttributeReading
    let registry: ElementRegistry
    let maxElements: Int
    let maxDepth: Int
    let deadline: Date
    let screen: CGRect

    var elements: [LiveElement] = []
    var truncated = false
    var stopped = false
    /// Ruling 103: a web area with no (readable) children was met.
    var webAreaUnbuilt = false
    var windowFullscreen: Bool?

    init(reader: any AXAttributeReading, registry: ElementRegistry, maxElements: Int, maxDepth: Int,
         deadline: Date, screen: CGRect) {
        self.reader = reader
        self.registry = registry
        self.maxElements = max(0, maxElements)
        self.maxDepth = max(0, maxDepth)
        self.deadline = deadline
        self.screen = screen
    }

    typealias NodeInfo = AXElementMapBuilder.NodeInfo

    /// Structural roles: walked through, listed only if they offer an action.
    static let containerRoles: Set<String> = [
        "AXGroup", "AXScrollArea", "AXSplitGroup", "AXSplitter", "AXLayoutArea", "AXLayoutItem",
        "AXUnknown", "AXToolbar", "AXList", "AXOutline", "AXTable", "AXColumn", "AXBrowser",
        "AXTabGroup", "AXGrowArea", "AXMatte", "AXRuler", "AXRulerMarker", "AXSheet", "AXDrawer",
        "AXMenuBar", "AXMenu", "AXApplication", "AXCell", "AXScrollBar", "AXValueIndicator",
    ]
    /// Always listed when visible, whatever their label or actions.
    static let targetRoles: Set<String> = [
        "AXWindow", "AXWebArea", "AXTextField", "AXTextArea", "AXComboBox", "AXButton",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXLink",
        "AXMenuBarItem", "AXMenuItem", "AXDisclosureTriangle", "AXIncrementor", "AXColorWell",
        "AXDateField", "AXRow", "AXSegment",
    ]
    /// Not subtrees worth walking (scroll actions cover them).
    static let prunedRoles: Set<String> = ["AXScrollBar"]
    /// Clip children to these roles' frames (content outside them is scrolled away).
    static let clippingRoles: Set<String> = ["AXScrollArea", "AXWebArea", "AXWindow"]

    /// False (and the walk stops, flagged) once the deadline has passed.
    private mutating func inTime() -> Bool {
        guard Date() < deadline else { truncated = true; stopped = true; return false }
        return true
    }

    mutating func visitWindow(_ window: AXUIElement) {
        // Only a native window attribute is evidence. Page text, menu labels and
        // full-display geometry cannot claim fullscreen. Read even without pixels.
        if inTime(), case let .values(attrs, errors) = reader.read(window, [kAXRoleAttribute, "AXFullScreen"]),
           errors["AXFullScreen"] == nil, attrs[kAXRoleAttribute] as? String == "AXWindow",
           let raw = attrs["AXFullScreen"], CFGetTypeID(raw) == CFBooleanGetTypeID() {
            windowFullscreen = (raw as? NSNumber)?.boolValue
        }
        visit(window, depth: 0, clip: screen)
    }

    /// Top-level menu bar items; an open menu's items are listed too. Closed
    /// menus (hundreds of hidden items) are never descended into.
    mutating func visitMenuBar(_ menuBar: AXUIElement) {
        guard inTime() else { return }
        let bar = AXElementMapBuilder.values(reader.read(menuBar, [kAXChildrenAttribute]), cut: &truncated)
        for item in AXElementMapBuilder.asElements(bar[kAXChildrenAttribute]) {
            guard !stopped else { return }
            guard let node = read(item, clip: screen), let emitted = emit(node, clip: screen) else { continue }
            guard emitted.selected else { continue }   // menu open
            for menu in node.children {
                guard inTime() else { return }
                let m = AXElementMapBuilder.values(reader.read(menu, [kAXChildrenAttribute]), cut: &truncated)
                for entry in AXElementMapBuilder.asElements(m[kAXChildrenAttribute]) {
                    guard !stopped else { return }
                    if let n = read(entry, clip: screen) { _ = emit(n, clip: screen) }
                }
            }
        }
    }

    private mutating func visit(_ element: AXUIElement, depth: Int, clip: CGRect, ancestry: [String] = []) {
        guard !stopped, let node = read(element, clip: clip) else { return }
        _ = emit(node, clip: clip, ancestry: ancestry)
        if node.role == "AXWebArea", node.children.isEmpty || node.childrenFailed { webAreaUnbuilt = true }
        // A secure element's subtree is never walked: a web password input
        // can carry text children whose own AXValue would expose the secret.
        guard !stopped, !node.secure, !Self.prunedRoles.contains(node.role), !node.children.isEmpty else { return }
        guard depth < maxDepth else { truncated = true; return }
        var childClip = clip
        if Self.clippingRoles.contains(node.role), let frame = node.frame, frame.width > 0, frame.height > 0 {
            childClip = clip.intersection(frame)
        }
        for child in node.children {
            visit(child, depth: depth + 1, clip: childClip, ancestry: ancestry + [node.role])
            if stopped { return }
        }
    }

    /// One element within the budget; nil when pruned, gone or out of time.
    private mutating func read(_ element: AXUIElement, clip: CGRect) -> NodeInfo? {
        switch AXElementMapBuilder.readNode(element, clip: clip, reader: reader, deadline: deadline) {
        case let .node(node): return node
        case .outOfTime:
            truncated = true; stopped = true
            return nil
        case let .failed(err):
            // A timed-out call (hung app) loses this subtree: flag it. An
            // element that vanished mid-read is simply skipped.
            if err == .cannotComplete { truncated = true }
            return nil
        case .pruned, .unnamed: return nil
        }
    }

    /// Lists `node` if it is a visible target. Returns the listed element.
    private mutating func emit(_ node: NodeInfo, clip: CGRect, ancestry: [String] = []) -> LiveElement? {
        guard let frame = node.frame, frame.width > 0, frame.height > 0, frame.intersects(clip) else { return nil }
        guard isTarget(node) else { return nil }
        guard elements.count < maxElements else {
            truncated = true; stopped = true; return nil
        }
        var el = node.liveElement(id: registry.register(node.element))
        el.ancestry = ancestry.count <= 64 ? ancestry : []
        registry.remember(el)
        elements.append(el)
        return el
    }

    private func isTarget(_ node: NodeInfo) -> Bool {
        if node.secure || Self.targetRoles.contains(node.role) { return true }
        if !node.actions.isEmpty { return true }
        if Self.containerRoles.contains(node.role) { return false }
        if node.role == kAXStaticTextRole { return !node.value.isEmpty }
        return !node.label.isEmpty
    }
}
#endif
