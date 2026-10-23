#if os(macOS)
import Darwin
import Foundation

/// The sandbox rights one computer-use `run_shell` gets beyond the default
/// profile (Ruling 75, protocol C19): the backend's classifier works them out,
/// the SHELL card shows them (`shell_rights`), the latch binds them to the
/// command, and the act carries them (`action.rights`).
struct ShellRunRights: Sendable, Equatable {
    var network = false
    var extraWritePaths: [String] = []
    var allowOpen = false
    /// Ruling 77f: a plain `git init`/`git clone` run as this argv (no shell).
    var gitArgv: [String] = []

    static let none = ShellRunRights()

    /// Ruling 75b: a rights set is small enough to be shown IN FULL on one
    /// card, one path per line (the backend refuses anything larger before any
    /// card: `actions.MAX_SHELL_WRITE_PATHS` and friends).
    static let maxPaths = 8
    static let maxPathBytes = 512
    static let maxTotalPathBytes = 2048

    static let malformedRefusal = "the command's rights are malformed; nothing was run"
    static let tooLargeRefusal = "the command's rights are too large to show in full on the approval card "
        + "(at most 8 paths outside the allowed folders, 512 bytes each, 2 KB in all); nothing was run. "
        + "Split the command into smaller steps"
    static let unsafePathRefusal = "a path in the command's rights has a control, format, invisible or "
        + "combining character; nothing was run"

    var elevated: Bool { network || !extraWritePaths.isEmpty || allowOpen || !gitArgv.isEmpty }

    static let maxGitArgv = 16

    /// A missing / null object is `.none`.
    static func parse(_ raw: Any?) -> ShellRunRights? {
        if case .success(let rights) = validated(raw) { return rights }
        return nil
    }

    /// The rights, or why they are refused (each reason ends "nothing was run").
    static func validated(_ raw: Any?) -> Result<ShellRunRights, Refusal> {
        guard let raw, !(raw is NSNull) else { return .success(.none) }
        guard let object = raw as? [String: Any],
              Set(object.keys).isSubset(of: ["network", "extra_write_paths", "allow_open", "git_argv"])
        else { return .failure(Refusal(malformedRefusal)) }
        func flag(_ key: String) -> Bool? {
            guard let value = object[key], !(value is NSNull) else { return false }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        guard let network = flag("network"), let allowOpen = flag("allow_open") else {
            return .failure(Refusal(malformedRefusal))
        }
        var paths: [String] = []
        if let value = object["extra_write_paths"], !(value is NSNull) {
            guard let list = value as? [String] else { return .failure(Refusal(malformedRefusal)) }
            guard list.count <= maxPaths, list.allSatisfy({ $0.utf8.count <= maxPathBytes }),
                  list.reduce(0, { $0 + $1.utf8.count }) <= maxTotalPathBytes
            else { return .failure(Refusal(tooLargeRefusal)) }
            guard list.allSatisfy({ $0.hasPrefix("/") }) else { return .failure(Refusal(malformedRefusal)) }
            guard list.allSatisfy(isAcceptablePath) else { return .failure(Refusal(unsafePathRefusal)) }
            paths = list
        }
        var argv: [String] = []
        if let value = object["git_argv"], !(value is NSNull) {
            guard let list = value as? [String] else { return .failure(Refusal(malformedRefusal)) }
            guard list.count <= maxGitArgv, list.allSatisfy({ $0.utf8.count <= maxPathBytes }) else {
                return .failure(Refusal(tooLargeRefusal))
            }
            guard list.first == "git", list.allSatisfy({ element in
                !element.isEmpty && ShellApprovalLatch.isAcceptableCommand(element)
                    && !element.unicodeScalars.contains(where: { $0 == "\t" || $0 == "\n" })
            }) else { return .failure(Refusal(unsafePathRefusal)) }
            argv = list
        }
        return .success(ShellRunRights(network: network, extraWritePaths: paths, allowOpen: allowOpen,
                                       gitArgv: argv))
    }

    struct Refusal: Error, Equatable {
        let text: String
        init(_ text: String) { self.text = text }
    }

    /// Ruling 75b: an approvable path is absolute, at most `maxPathBytes`, passes
    /// every scalar rule of `ShellApprovalLatch.isAcceptableCommand` (no control,
    /// format / bidi / invisible, separator, variation selector, unassigned …)
    /// and ALSO has no tab or newline and no component that starts with a
    /// combining mark: what the card shows is exactly the path latched.
    static func isAcceptablePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= maxPathBytes,
              ShellApprovalLatch.isAcceptableCommand(path),
              !path.unicodeScalars.contains(where: { $0 == "\t" || $0 == "\n" }) else { return false }
        for component in path.unicodeScalars.split(separator: "/") {
            guard let first = component.first else { continue }
            switch first.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return false
            default: continue
            }
        }
        return true
    }

    /// The bytes the latch binds to the command: the flags, then each path in
    /// order, NUL-separated (paths can't contain NUL) — one entry per path,
    /// exactly the card's path lines.
    var latchKey: [UInt8] {
        var key = Array("n\(network ? 1 : 0)o\(allowOpen ? 1 : 0)".utf8)
        for path in extraWritePaths {
            key.append(0)
            key += Array(path.utf8)
        }
        if !gitArgv.isEmpty {            // 0x01 never occurs in a path or argument
            key.append(1)
            for element in gitArgv {
                key.append(0)
                key += Array(element.utf8)
            }
        }
        return key
    }

    static let writesHeading = "Writes outside allowed folders (one path per line):"
    static let gitArgvHeading = "Creates a repository, running git without a shell (one argument per line):"

    /// The lines a SHELL card shows (the backend's wording, Ruling 75): each
    /// path on its own line, verbatim, never joined.
    var cardLines: [String] {
        var lines: [String] = []
        if network { lines.append("Needs: network access") }
        if !extraWritePaths.isEmpty {
            lines.append(Self.writesHeading)
            lines += extraWritePaths
        }
        if allowOpen { lines.append("Opens apps or files (open)") }
        if !gitArgv.isEmpty {
            lines.append(Self.gitArgvHeading)
            lines += gitArgv
        }
        return lines
    }
}

/// App-side, fail-closed gate for `run_shell` (Rulings 55b, 68, X2, 75). The
/// executor runs a command only when this latch holds that EXACT command,
/// compared as UTF-8 bytes (never Swift `String` equality, which treats
/// canonically equivalent strings as equal), together with exactly the
/// rights the owner saw on the card (`ShellRunRights.latchKey`): a different
/// rights set finds no approval.
///
/// - `.once`: consumed by the first run of that command.
/// - `.task`: kept until `clearAll()` (session end, Stop, kill switch).
/// Commands containing NUL, other C0 controls (except tab and newline) or DEL
/// are never approved and never consumed.
final class ShellApprovalLatch: @unchecked Sendable {
    static let shared = ShellApprovalLatch()

    enum Scope: String, Sendable { case once, task }

    private let lock = NSLock()
    private var once: [[UInt8]: Int] = [:]
    private var task: Set<[UInt8]> = []

    init() {}

    /// Rulings 68 + 77, checked per Unicode scalar: no NUL, no C0 control other
    /// than `\t` / `\n`, no DEL, no C1 control (U+0080–009F), no line or
    /// paragraph separator (U+2028/2029), no format character (general category
    /// Cf: bidi controls, zero-width characters, U+FEFF, U+00AD, tag
    /// characters, …), no combining grapheme joiner (U+034F) and no variation
    /// selector (U+FE00–FE0F, U+E0100–E01EF), and (Ruling 78) no
    /// default-ignorable code point, no unassigned / private-use / surrogate
    /// scalar and no U+180B–180F. These either change what the shell runs or
    /// hide what the owner approved. Letters of any script stay allowed.
    static func isAcceptableCommand(_ command: String) -> Bool {
        !command.unicodeScalars.contains { scalar in
            let v = scalar.value
            if v < 0x20 { return v != 0x09 && v != 0x0A }
            if v == 0x7F || (0x80...0x9F).contains(v) { return true }
            if v == 0x2028 || v == 0x2029 || v == 0x034F { return true }
            if (0xFE00...0xFE0F).contains(v) || (0xE0100...0xE01EF).contains(v) { return true }
            if (0x180B...0x180F).contains(v) { return true }                // Ruling 78: Mongolian FVS / MVS
            let props = scalar.properties
            if props.isDefaultIgnorableCodePoint { return true }
            switch props.generalCategory {
            case .format, .unassigned, .privateUse, .surrogate: return true
            default: return false
            }
        }
    }

    /// The owner clicked "Allow" on the SHELL guard card for `command`.
    /// False (nothing recorded) for an unacceptable command.
    @discardableResult
    func approve(_ command: String, rights: ShellRunRights = .none, scope: Scope,
                 token: OverlayApprovalToken) -> Bool {
        guard token.isGenuine else { return false }      // Ruling 94: a forged / bit-cast token
        guard Self.isAcceptableCommand(command) else { return false }
        let key = Self.key(command, rights)
        lock.lock(); defer { lock.unlock() }
        switch scope {
        case .once: once[key, default: 0] += 1
        case .task: task.insert(key)
        }
        return true
    }

    /// True (and a `.once` approval used up) when exactly these bytes, with
    /// exactly these rights, are approved.
    func consume(_ command: String, rights: ShellRunRights = .none) -> Bool {
        guard Self.isAcceptableCommand(command) else { return false }
        let key = Self.key(command, rights)
        lock.lock(); defer { lock.unlock() }
        if task.contains(key) { return true }
        guard let n = once[key], n > 0 else { return false }
        once[key] = n > 1 ? n - 1 : nil
        return true
    }

    private static func key(_ command: String, _ rights: ShellRunRights) -> [UInt8] {
        Array(command.utf8) + [0] + rights.latchKey
    }

    func clearAll() {
        lock.lock(); defer { lock.unlock() }
        once.removeAll()
        task.removeAll()
    }
}

/// What is left of computer use's first shell runner: since S7 every
/// `run_shell` runs in the chat shell's sandboxed engine (`ComputerUseShell` →
/// `ShellSession`), so this only names the shared approval note, the
/// fail-closed disclaim error and the spawn seams (`DisclaimedSpawn`).
enum ShellRunner {
    // MARK: Ruling 99 — no inherited TCC grants (shared with ShellSession: DisclaimedSpawn)

    /// Shown on every shell approval (the panel, and the live SHELL guard card).
    static let permissionNote = ComputerUseApprovalRequest.shellPermissionNote

    static let disclaimUnavailableError = "shell commands are disabled: could not drop inherited permissions"

    typealias Disclaim = DisclaimedSpawn.Disclaim
    typealias GroupKiller = DisclaimedSpawn.GroupKiller

    /// `responsibility_spawnattrs_setdisclaim`, resolved at run time, or nil.
    static func disclaimFunction() -> UnsafeMutableRawPointer? { DisclaimedSpawn.disclaimFunction() }

    /// The real disclaim: -1 when the symbol is missing (fail closed).
    static let systemDisclaim: Disclaim = DisclaimedSpawn.systemDisclaim
}
#endif
