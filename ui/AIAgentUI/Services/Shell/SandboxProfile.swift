#if os(macOS)
import Darwin
import Foundation

/// Builds the `sandbox-exec` (SBPL) profile the chat shell runs under. The
/// sandbox is the backstop that holds even when the command classifier
/// misjudges a command.
///
/// Rule order matters: in SBPL a LATER matching rule wins. The profile is
///  1. `(allow default)`: reads, exec, IPC (the shell must work normally);
///  2. `(deny file-write*)`: no writes at all ...
///  3. ... except `writeRoots`, the temporary folder, `/dev/null`, `/dev/tty`,
///     the shell's own PTY and its already-open descriptors;
///  4. `deniedWrites` (sensitive home paths), the `.git` entry, EVERYTHING under
///     any `.git`, and `.envrc`/`.direnv` (C2) are denied again, inside the roots too;
///  4b. Ruling 77j: inside a `.git`, only the ALLOWLIST of what ordinary git work
///     writes (objects, refs, logs, index, HEAD, merge/rebase state, …) is
///     re-allowed, and only inside the writable folders; then step 4's home and
///     auto-run denies again, plus alternates, the `objects` entries and symlinks;
///  5. `extraWritePaths` (approved by the owner) are re-allowed: a folder (or
///     a path that doesn't exist yet) as a subtree, an existing file exactly;
///  5b. Ruling 77: steps 4–4b are emitted AGAIN (a folder grant counting as a
///     writable folder), so a subtree grant never re-opens a protected path
///     beneath it (`D/.ssh`, `D/.zshrc`, `D/Library`, `D/repo/.git/config`, …);
///     then only the git argv runs re-open a repository file: the new `<dest>/.git`
///     of a `git init`/`clone` (allowlist + its config) or an existing
///     repository's exact `config`/`config.lock` (Rulings 77f, 77g); an exactly
///     named protected home FILE is re-allowed alone, as a regular file;
///  5c. Ruling 84a: a file, folder or symlink named `HEAD` (any case) anywhere but git's own
///     HEAD locations is denied, and no folder that can hold one is unlinked (renamed or
///     removed), after every allow, for every run (no rights, a grant, the network, a git
///     config or init/clone run), so no run can plant a bare repository's `HEAD`;
///  6. `hardDeniedWrites` (the session's control folder) are denied last, so
///     nothing can re-allow them;
///  7. no other terminal is read/write-able, only the shell's own pty (I5);
///  8. no signalling outside this sandbox (I4) and no Apple Events;
///  9. `(deny mach-lookup)` with an allowlist of only the services the tools
///     need — so cfprefsd, LaunchServices, securityd, the pasteboard,
///     nsurlsessiond and launchd stay out of reach (Ruling 29);
/// 10. `(deny network*)` unless `allowNetwork`.
///
/// Every path is resolved to its real path (the kernel matches resolved
/// paths: `/var` is `/private/var`) and escaped for an SBPL string literal, so
/// a path with a quote or backslash can't break out of the profile.
enum SandboxProfile {
    /// The last path component that stands for "every top-level dot entry of
    /// the parent folder" (`~/.zshrc`, `~/.ssh`, …) in `deniedWrites`.
    static let dotEntriesComponent = ".*"

    /// `<folder>/.*`: denies writes to every top-level dot entry of `folder`.
    static func dotEntries(in folder: URL) -> URL {
        folder.appendingPathComponent(dotEntriesComponent, isDirectory: false)
    }

    /// The owner's sensitive home paths: top-level dotfiles (shell profiles
    /// included), `~/.ssh`, `~/.config` and `~/Library` (Keychains,
    /// LaunchAgents, preferences). Ruling 84c (83e, + addendum): the `~/Library` deny leaves
    /// out what lies INSIDE `~/Library/Mobile Documents/com~apple~CloudDocs` and inside
    /// each `~/Library/CloudStorage/<provider>/`, so a grant there is an ordinary one: the
    /// `.git`, auto-run and `HEAD` denies still apply, and those folders themselves (and the
    /// app containers in Mobile Documents) stay protected.
    static func defaultDeniedWrites(home: URL) -> [URL] {
        [dotEntries(in: home),
         home.appendingPathComponent(".ssh", isDirectory: true),
         home.appendingPathComponent(".config", isDirectory: true),
         home.appendingPathComponent("Library", isDirectory: true)]
    }

    /// Ruling 84c (83e, + addendum): iCloud Drive and file-provider storage hold the owner's
    /// documents and nothing in them runs automatically. Inside iCloud Drive itself
    /// (`Mobile Documents/com~apple~CloudDocs`, not the app containers beside it) and inside
    /// one provider's folder (`CloudStorage/<provider>/`) of a denied `Library` folder, a
    /// write is not a protected-home write; those folders' own entries stay protected.
    static let iCloudDriveFolder = "Mobile Documents/com~apple~CloudDocs"
    static let cloudStorageFolder = "CloudStorage"

    /// `path` (lowercased, normalised like `root`) lies strictly inside a carve-out of the
    /// denied folder `root` (a `Library` folder).
    static func isInsideLibraryCarveOut(_ path: String, deniedRoot root: String) -> Bool {
        guard (root as NSString).lastPathComponent.lowercased() == "library" else { return false }
        if path.hasPrefix(root + "/" + iCloudDriveFolder.lowercased() + "/") { return true }
        let storage = root + "/" + cloudStorageFolder.lowercased() + "/"
        guard path.hasPrefix(storage) else { return false }
        let rest = path.dropFirst(storage.count)                 // "<provider>/..."
        guard let slash = rest.firstIndex(of: "/") else { return false }
        return slash != rest.startIndex && rest.index(after: slash) != rest.endIndex
    }

    /// The carve-outs inside a `Library` folder, as a regex fragment after `<Library>/`.
    static var libraryCarveOutSource: String {
        "(" + ci(regexEscape(iCloudDriveFolder)) + "|" + ci(cloudStorageFolder) + "/[^/]+)/"
    }

    /// The fixed cache is not a protected-home grant. This is separate from the
    /// document carve-out regex: its write allowance requires an app-validated root.
    static func isInsideToolCache(_ path: String, deniedRoot root: String) -> Bool {
        guard (root as NSString).lastPathComponent.lowercased() == "library" else { return false }
        let cache = root.lowercased() + "/caches/com.aiagent.shell"
        return path.lowercased() == cache || path.lowercased().hasPrefix(cache + "/")
    }

    /// Ruling 84a (final rule): a path whose last component is `HEAD` (ASCII, any case) ...
    static var headNameSource: String { "/" + ci("HEAD") + "$" }

    /// ... may only be one of git's own exact HEAD locations in a git folder (`.git`,
    /// `*.git`, `worktrees/<n>`, `modules/**`): `<gitdir>/HEAD`, `logs/HEAD`,
    /// `refs/remotes/<r>/HEAD` or `logs/refs/remotes/<r>/HEAD`. Anywhere else (outside every
    /// git folder, or elsewhere inside one: `refs/heads/x/HEAD`, `objects/zz/HEAD`,
    /// `sequencer/head`, …) it is denied, so a HEAD exists only where git puts it.
    static var headHomeSource: String {
        let head = ci("HEAD")
        let remote = "/[^/]+/" + head
        return gitBlanketSource + gitSubfolderSource + "(" + head + "|" + ci("logs/") + head + "|"
            + ci("refs/remotes") + remote + "|" + ci("logs/refs/remotes") + remote + ")$"
    }

    /// One regex can't say "not one of these": the sandbox's regex engine mismatches a negated
    /// class of more than one character after a loop (probed), so the profile uses
    /// `require-not`.
    static var headDenyFilter: String {
        "(require-all (regex \(quote(headNameSource))) (require-not (regex \(quote(headHomeSource)))))"
    }

    /// Ruling 84a: the profile denies writing `path` (as written; the kernel-resolved path in
    /// the sandbox) because of its `HEAD` name. Pure path logic, the backend's
    /// `classifier.head_write_denied` twin (pinned by grant_rules.json `head_name_paths`).
    static func headWriteDenied(_ path: String) -> Bool {
        let range = NSRange(path.startIndex..., in: path)
        return headNamePattern?.firstMatch(in: path, range: range) != nil
            && headHomePattern?.firstMatch(in: path, range: range) == nil
    }

    private static let headNamePattern = try? NSRegularExpression(pattern: headNameSource)
    private static let headHomePattern = try? NSRegularExpression(pattern: headHomeSource)

    /// Ruling 84a (final rule): every folder that can hold one of those HEAD locations can't
    /// be unlinked (a rename's source, or rmdir), so no HEAD git put there is carried out of a
    /// git folder: a git folder itself (`*.git`, `worktrees/<n>`, any folder under
    /// `modules/`, and the `worktrees`/`modules` folders), and in each `logs`, `logs/refs`,
    /// `logs/refs/remotes`, `logs/refs/remotes/<r>`, `refs`, `refs/remotes`,
    /// `refs/remotes/<r>`. Folders only (git's lockfile rename over a ref FILE is an unlink
    /// of it); writes inside them stay allowed. Cost: a removed remote's empty folder stays.
    /// (`<gitdir>/HEAD` itself isn't covered: replacing it is an unlink of it, so every HEAD
    /// update would fail, and it can only be moved to a name `headDenyFilter` allows.)
    static var gitHeadFolderSources: [String] {
        let names = ["logs", "logs/refs", "logs/refs/remotes", "refs", "refs/remotes"].map { ci(regexEscape($0)) }
        let remotes = ["logs/refs/remotes", "refs/remotes"].map { ci(regexEscape($0)) + "/[^/]+" }
        return [gitEntrySource,
                gitBlanketSource + "(" + ci("worktrees") + "(/[^/]+)?|" + ci("modules") + "(/[^/]+)*)$",
                gitBlanketSource + gitSubfolderSource + "(" + (names + remotes).joined(separator: "|") + ")$"]
    }

    static var gitHeadFolderFilter: String {
        "(require-all (require-any " + gitHeadFolderSources.map { "(regex \(quote($0)))" }.joined(separator: " ")
            + ") (vnode-type DIRECTORY))"
    }

    /// Mach services bash and the standard CLI tools need. Derived empirically
    /// (ShellMachLookupTests): with everything else denied, `ls -l`, `whoami`
    /// and `id` need user/group name resolution; the rest work with none.
    static let baseMachServices = [
        "com.apple.system.opendirectoryd.libinfo",
        "com.apple.system.opendirectoryd.membership",
        "com.apple.sysmond",                      // I8: pgrep/process listing
    ]

    /// Expands an ASCII string into a case-insensitive SBPL regex fragment.
    /// `(?i)` is NOT honoured by the sandbox's regex engine (it fails OPEN), and
    /// the fs is case-insensitive (APFS), so `.GIT/config` would otherwise be a
    /// write to the real `.git/config` that a lowercase pattern misses.
    static func ci(_ s: String) -> String {
        s.map { c -> String in
            if c.isLetter, let lower = c.lowercased().first, let upper = c.uppercased().first, lower != upper {
                return "[\(lower)\(upper)]"
            }
            return String(c)
        }.joined()
    }

    /// C2 (Rulings 48, 57) and Ruling 77j: what the OWNER's own tools read or run from
    /// a repo or directory. Denied as writes anywhere under the roots (case-insensitive,
    /// matching the kernel-resolved path):
    /// - the `.git` entry ITSELF (`/\.git$`) — so it can't be created, renamed
    ///   (source or dest), deleted, symlinked or replaced by a gitfile;
    /// - EVERYTHING under any `.git` (`gitBlanketSource`), except the allowlist of
    ///   what ordinary git work writes (`gitAllowSources`), re-allowed only inside
    ///   writable folders; config, config.worktree, hooks, info, commondir, gitdir,
    ///   worktrees, modules and every unknown name stay denied (Ruling 77j replaced
    ///   the earlier name DENYLIST, which missed config.worktree);
    /// - `.envrc` / `.direnv` (direnv).
    /// Ruling 84a closes the old residual (a bare repository NOT named `*.git`): it needs a
    /// `HEAD`, and no run may create one outside git's own HEAD locations (`headDenyFilter`).
    static var otherAutorunRegexSources: [String] {
        [gitEntrySource, #"/\."# + ci("envrc") + "$", #"/\."# + ci("direnv") + "(/|$)"]
    }

    /// Ruling 78b: a git folder is ANY path component ending in `.git` (a working copy's
    /// `.git`, and bare repositories named `proj.git`, whose hooks run on the owner's push).
    /// Its entry itself: never created, renamed, replaced or removed.
    static var gitEntrySource: String { #"\."# + ci("git") + "$" }

    /// Anything under any git folder (denied first; the allowlist is re-allowed after it).
    static var gitBlanketSource: String { #"\."# + ci("git") + "/" }

    /// Ruling 78b: inside a git folder, a linked worktree's admin folder `worktrees/<n>/`
    /// and a submodule's git folder `modules/**/` get the same allowlist (their config,
    /// config.worktree, commondir, gitdir and hooks stay denied: not on it).
    static var gitSubfolderSource: String {
        "((" + ci("worktrees") + "/[^/]+|" + ci("modules") + "(/[^/]+)+)/)?"
    }

    /// Ruling 81f: how APFS folds names, for the characters that fold to ASCII letters
    /// (identical to the backend's `classifier.apfs_fold`). İ and ı don't fold to i.
    static let apfsFoldTable: [Unicode.Scalar: String] = [
        "\u{017F}": "s", "\u{212A}": "k", "\u{00DF}": "ss", "\u{1E9E}": "ss", "\u{FB00}": "ff",
        "\u{FB01}": "fi", "\u{FB02}": "fl", "\u{FB03}": "ffi", "\u{FB04}": "ffl", "\u{FB05}": "st",
        "\u{FB06}": "st",
    ]

    /// `text` with ASCII letters lowercased and the letters APFS folds to ASCII replaced.
    static func apfsFold(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            if let folded = apfsFoldTable[scalar] {
                out += folded
            } else if (0x41...0x5A).contains(scalar.value) {
                out.unicodeScalars.append(Unicode.Scalar(scalar.value + 0x20)!)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Ruling 78b: `path` is a git folder (a component ending in `.git`) or inside one.
    static func isInsideGitDir(_ path: String) -> Bool {
        let folded = apfsFold(path)
        return folded.hasSuffix(".git") || folded.contains(".git/")
    }

    /// Ruling 77j: the folders (and everything in them) ordinary git work writes inside
    /// a `.git`, and the files (each also with a `.lock` suffix). Identical to the
    /// backend's `classifier.GIT_WRITABLE_DIRS` / `GIT_WRITABLE_FILES` (pinned by
    /// tests/fixtures/shell/grant_rules.json "git_internal_paths").
    static let gitWritableDirs = ["objects", "refs", "logs", "rebase-merge", "rebase-apply", "sequencer", "rr-cache"]
    static let gitWritableFiles = [
        "index", "HEAD", "ORIG_HEAD", "FETCH_HEAD", "MERGE_HEAD", "MERGE_MSG", "MERGE_MODE", "MERGE_RR",
        "MERGE_AUTOSTASH", "AUTO_MERGE", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "COMMIT_EDITMSG",
        "SQUASH_MSG", "TAG_EDITMSG", "packed-refs", "packed-refs.new", "shallow", "gc.log", "gc.pid",
    ]

    /// The allowlist as regexes, one per entry (case-insensitive by character classes:
    /// SBPL's `(?i)` fails open; one long string doesn't parse: "Error reading string").
    /// Files numbered by git: `BISECT_*`, `index.stash.<pid>` (stash) and
    /// `next-index-<pid>.lock` (a partial commit).
    static var gitAllowSources: [String] {
        let prefix = gitBlanketSource + gitSubfolderSource
        let lock = #"(\."# + ci("lock") + ")?$"
        let files = gitWritableFiles.map { ci(regexEscape($0)) }
            + [ci("BISECT_") + "[A-Za-z_]+", ci("index") + #"\."# + ci("stash") + #"\.[0-9]+"#,
               ci("next-index-") + "[0-9]+"]
        return gitWritableDirs.map { prefix + ci(regexEscape($0)) + "(/|$)" } + files.map { prefix + $0 + lock }
    }

    /// Denied again inside the allowlisted `objects`: alternates files, and the
    /// `objects` and `objects/info` entries themselves (so a prepared folder holding an
    /// alternates file can't be renamed into place).
    static var gitInnerDenySources: [String] {
        gitObjectsDenySources + gitConfigLikeSources + [gitInfoDirSource, gitNonASCIISource]
    }

    /// Alternates files and the `objects` / `objects/info` entries themselves.
    static var gitObjectsDenySources: [String] {
        let objects = gitBlanketSource + gitSubfolderSource + ci("objects")
        return [objects + "/" + ci("info") + "/(" + ci("alternates") + "|" + ci("http-alternates") + ")$",
                objects + "(/" + ci("info") + ")?$"]
    }

    /// 78b addendum: what git reads as configuration or runs, at ANY depth under a git
    /// folder (so no allowlisted folder, e.g. `modules/m/refs/x/`, can be dressed up as a
    /// git folder a planted gitfile points at): `config`, `config.worktree`, `commondir`,
    /// `gitdir` and anything in or named `hooks`.
    static var gitConfigLikeSources: [String] {
        let anyDepth = gitBlanketSource + "(.*/)?"
        return [anyDepth + "(" + ["config", "config.worktree", "commondir", "gitdir"].map { ci(regexEscape($0)) }
                    .joined(separator: "|") + ")$",
                anyDepth + ci("hooks") + "(/|$)"]
    }

    /// 78b addendum: anything in or named `info` at any depth (the git folder's own info:
    /// attributes, exclude, sparse-checkout); `objects/info` is re-allowed after it.
    static var gitInfoDirSource: String { gitBlanketSource + "(.*/)?" + ci("info") + "(/|$)" }

    /// 81f addendum: no name with a non-ASCII byte anywhere under a git folder. The sandbox
    /// folds ſ, Kelvin K, ﬁ/ﬀ/… and ß to ASCII BEFORE it matches (probed by the lane S
    /// review), so this deny fires only for letters that don't fold (é, İ, Ω, …); a folded
    /// name (`alternateſ`, `conﬁg`, `hooKs`) is judged by the ASCII rules, as APFS names it,
    /// and so still can't reach a protected name. `gitDirWriteAllowed` (and the backend's
    /// twin) deny every non-ASCII name as written: stricter than the sandbox, the safe
    /// direction (a card or refusal where the sandbox would allow the write).
    static var gitNonASCIISource: String { gitBlanketSource + ".*[^ -~]" }

    /// What git writes in `objects/info` (packs, commit-graph, commit-graphs/…), re-allowed
    /// after the `info` deny; alternates and the config-like names are denied again after.
    static var gitObjectsInfoSource: String {
        gitBlanketSource + gitSubfolderSource + ci("objects") + "/" + ci("info") + "/([^/]+|"
            + ci("commit-graphs") + "/[^/]+)$"
    }

    static var gitInnerDenyFilters: [String] {
        gitInnerDenySources.map { "(regex \(quote($0)))" }
            + ["(require-all (regex \(quote(gitBlanketSource))) (vnode-type SYMLINK))"]
    }

    /// Denied again after the `objects/info` re-allow.
    static var gitSecondDenyFilters: [String] {
        (gitObjectsDenySources + gitConfigLikeSources + [gitNonASCIISource]).map { "(regex \(quote($0)))" }
            + ["(require-all (regex \(quote(gitBlanketSource))) (vnode-type SYMLINK))"]
    }

    static func gitObjectsInfoRule(areas: [String]) -> String? {
        guard !areas.isEmpty else { return nil }
        return "(allow file-write* (require-all (require-any " + areas.joined(separator: " ")
            + ") (regex \(quote(gitObjectsInfoSource)))))"
    }

    /// The allowlist, re-allowed only inside `areas` (subpath filters of writable folders).
    static func gitAllowRule(areas: [String]) -> String? {
        guard !areas.isEmpty else { return nil }
        return "(allow file-write* (require-all (require-any " + areas.joined(separator: " ")
            + ") (require-any " + gitAllowSources.map { "(regex \(quote($0)))" }.joined(separator: " ") + ")))"
    }

    /// Ruling 77j: whether a run may write `path` (kernel-resolved) as far as `.git` goes:
    /// true outside any `.git`, true for an allowlisted path inside one, false for
    /// everything else there and for the `.git` entry itself. Pure path logic (the same
    /// patterns as the profile; the backend's `classifier.git_dir_write_allowed` twin is
    /// pinned by tests/fixtures/shell/grant_rules.json).
    static func gitDirWriteAllowed(_ rawPath: String) -> Bool {
        // 81f addendum: a non-ASCII name under a git folder is denied as written; everything
        // else is judged APFS-folded. The sandbox itself folds ſ/K/ﬁ/ß to ASCII before it
        // matches, so for those letters this is stricter than the profile (the safe way).
        let rawRange = NSRange(rawPath.startIndex..., in: rawPath)
        if gitNonASCIIPattern?.firstMatch(in: rawPath, range: rawRange) != nil { return false }
        let path = apfsFold(rawPath)                     // Ruling 81f
        let range = NSRange(path.startIndex..., in: path)
        func matches(_ regex: NSRegularExpression?) -> Bool { regex?.firstMatch(in: path, range: range) != nil }
        if matches(gitEntryPattern) { return false }
        guard matches(gitBlanketPattern) else { return true }
        // The profile's rules in order (a later match wins).
        var allowed = gitAllowPatterns.contains(where: matches)
        if gitInnerDenyPatterns.contains(where: matches) { allowed = false }
        if matches(gitObjectsInfoPattern) { allowed = true }
        if gitSecondDenyPatterns.contains(where: matches) { allowed = false }
        return allowed
    }

    private static let gitNonASCIIPattern = try? NSRegularExpression(pattern: gitNonASCIISource,
                                                                     options: [.dotMatchesLineSeparators])
    private static let gitObjectsInfoPattern = try? NSRegularExpression(pattern: gitObjectsInfoSource)
    private static let gitSecondDenyPatterns: [NSRegularExpression?] =
        (gitObjectsDenySources + gitConfigLikeSources).map { try? NSRegularExpression(pattern: $0) }

    private static let gitEntryPattern = try? NSRegularExpression(pattern: gitEntrySource)
    private static let gitBlanketPattern = try? NSRegularExpression(pattern: gitBlanketSource)
    private static let gitAllowPatterns: [NSRegularExpression?] = gitAllowSources.map {
        try? NSRegularExpression(pattern: $0)
    }
    private static let gitInnerDenyPatterns: [NSRegularExpression?] = gitInnerDenySources.map {
        try? NSRegularExpression(pattern: $0)
    }

    /// A repository/dir auto-run path (C2, Ruling 77j): a `.git` entry, anything under a
    /// `.git` outside the allowlist, `.envrc`, `.direnv`.
    static func isAutorunProtected(_ url: URL) -> Bool {
        guard let real = canonicalPath(url.path) else { return false }
        return !gitDirWriteAllowed(real)
            || otherAutorunPatterns.contains { $0.firstMatch(in: real, range: NSRange(real.startIndex..., in: real)) != nil }
    }

    /// Every `.git` entry itself (any case).
    static var gitEntryDenyRegex: String { "(regex \(quote(gitEntrySource)))" }

    /// The path's last component is `.git` (any case).
    static func isGitDirectory(_ url: URL) -> Bool {
        (canonicalPath(url.path) ?? url.path).split(separator: "/").last?.lowercased() == ".git"
    }
    /// Added only for an approved network run: DNS and TLS trust evaluation.
    static let networkMachServices = [
        "com.apple.dnssd.service",
        "com.apple.trustd",
        "com.apple.trustd.agent",
    ]
    /// Added only for an approved `open` run (Ruling 27): LaunchServices.
    static let launchServicesMachServices = [
        "com.apple.coreservices.launchservicesd",
        "com.apple.coreservices.quarantine-resolver",
    ]
    static let launchServicesMachRegex = #"^com\.apple\.lsd\."#

    static func make(writeRoots: [URL], deniedWrites: [URL], extraWritePaths: [URL], allowNetwork: Bool,
                     allowOpen: Bool = false, tempDirectory: URL? = nil, ttyPath: String? = nil,
                     hardDeniedWrites: [URL] = [], gitCreation: URL? = nil,
                     gitConfigWrites: [URL] = [], toolCacheRoot: URL? = nil, networkProxyPort: Int? = nil,
                     resolvedWriteRoots: [String] = []) -> String {
        var lines = ["(version 1)", "(allow default)", "(deny file-write*)"]

        var allowed: [String] = []
        var areas: [String] = []                        // writable folders (subpaths)
        for root in writeRoots { areas += allowFilters(root, directory: true) }
        // Already canonical (resolved once, when the run was accepted), used verbatim: the
        // kernel matches a write by its real path, so a root later swapped for a symlink
        // can't point these grants anywhere else (slice B `write_roots`).
        for path in resolvedWriteRoots where path.hasPrefix("/") { areas.append("(subpath \(quote(path)))") }
        let temp = tempDirectory ?? FileManager.default.temporaryDirectory
        areas += allowFilters(temp, directory: true)
        allowed += areas
        for device in ["/dev/null", "/dev/tty", "/dev/stdout", "/dev/stderr"] {
            allowed.append("(literal \(quote(device)))")
        }
        allowed.append("(regex #\"^/dev/fd/[0-9]+$\")")       // descriptors the shell already holds
        if let ttyPath, ttyPath.hasPrefix("/dev/") {
            allowed.append("(literal \(quote(canonicalPath(ttyPath) ?? ttyPath)))")
        }
        lines.append("(allow file-write* " + allowed.joined(separator: " ") + ")")

        // Sensitive home paths plus (C2, Ruling 48) the repo/dir files the OWNER's
        // unsandboxed tools read or run — EVERYTHING under any `.git` (Ruling 77j) and
        // direnv — anywhere under the roots. The regex matches the path the kernel
        // checks (already resolved), so a symlink can't dodge it.
        let denied = deniedWrites.flatMap { denyFilters($0, carveOuts: true) } + Self.otherAutorunRegexSources.map { "(regex \(quote($0)))" }
        let gitBlanket = "(regex \(quote(Self.gitBlanketSource)))"
        func cacheWork() {
            // The app validates this fixed root before every run. Re-allow only its contents
            // after the Library deny, retaining the existing git/direnv rules. A malformed or
            // redirected root fails closed rather than issuing a broader filesystem allow.
            if let cache = toolCacheRoot {
                // NSString.standardizingPath strips /private from existing /private/var
                // paths on macOS. Compare the already-canonical, fixed spelling directly.
                let exact = cache.path
                let expected = deniedWrites.filter { $0.lastPathComponent == "Library" }.compactMap {
                    canonicalPath($0.deletingLastPathComponent().path).map { $0 + "/" + ShellToolCaches.relativePath }
                }
                if expected.contains(exact), canonicalPath(cache.path) == exact {
                    let cacheAreas = allowFilters(cache, directory: true)
                    lines.append("(allow file-write* " + cacheAreas.joined(separator: " ") + ")")
                    let autorun = Self.otherAutorunRegexSources.map { "(regex \(quote($0)))" }
                    func denyCache(_ filters: [String]) {
                        lines.append("(deny file-write* (require-all (require-any " + cacheAreas.joined(separator: " ")
                                     + ") (require-any " + filters.joined(separator: " ") + ")))")
                    }
                    denyCache(autorun + [gitBlanket])
                    if let allow = Self.gitAllowRule(areas: cacheAreas) { lines.append(allow) }
                    denyCache(autorun + Self.gitInnerDenyFilters)
                    if let info = Self.gitObjectsInfoRule(areas: cacheAreas) { lines.append(info) }
                    denyCache(autorun + Self.gitSecondDenyFilters)
                    // A command may populate the cache, not chmod, rename, or replace its root.
                    lines.append("(deny file-write* " + allowFilters(cache, directory: false).joined(separator: " ") + ")")
                } else {
                    lines.append("(deny process-exec)")
                }
            }
        }
        // Ruling 77j: then ONLY the allowlist inside a `.git` (objects, refs, logs, index,
        // HEAD, merge/rebase state, …), and only inside writable folders; then the home
        // and auto-run denies again (so the allowlist never reaches into `~/.ssh` …) and
        // the inner denies (alternates, the objects entries, symlinks). Later rules win.
        func gitWork(in areas: [String]) {
            lines.append("(deny file-write* " + (denied + [gitBlanket]).joined(separator: " ") + ")")
            if let allow = Self.gitAllowRule(areas: areas) { lines.append(allow) }
            lines.append("(deny file-write* " + (denied + Self.gitInnerDenyFilters).joined(separator: " ") + ")")
            if let info = Self.gitObjectsInfoRule(areas: areas) { lines.append(info) }
            lines.append("(deny file-write* " + (denied + Self.gitSecondDenyFilters).joined(separator: " ") + ")")
            cacheWork() // Re-open only this cache after each Library deny, before explicit git grants.
        }
        gitWork(in: areas)

        // extraWritePaths (approved, per run) may re-allow a specific denied
        // path, never anything inside a `.git` (Ruling 77j).
        // A `.git` is never granted here: only a NEW one, below (Ruling 77d).
        let extraPaths = extraWritePaths.filter { !isGitDirectory($0) }
        let extra = extraPaths.flatMap { allowFilters($0, directory: isGrantFolder($0)) }
        if !extraWritePaths.isEmpty || gitCreation != nil || !gitConfigWrites.isEmpty {
            if !extra.isEmpty { lines.append("(allow file-write* " + extra.joined(separator: " ") + ")") }
            // Ruling 77: a grant never re-opens anything protected beneath it; a folder
            // grant gets ordinary git work in its repositories, like the roots (77j).
            gitWork(in: areas + extraPaths.filter(isGrantFolder).flatMap { allowFilters($0, directory: true) })
            // … unless that exact protected path is the one the owner approved
            // (Ruling 77b): re-allowed EXACTLY (literal), never as a subtree. The one
            // exception is a new repository's `.git` (git init / clone, Rulings
            // 48/57). Ruling 77f: ONLY the argv `git init`/`git clone` run (`gitCreation`)
            // gets that grant, and only for a `.git` that does not exist when it starts (an
            // existing repository only ever gets its exact `.git/config`, Rulings
            // 60/67). Ruling 77j: it fills the new `.git` with the allowlist plus its own
            // config (regular files), nothing else. Its ENTRY may only be created, as a
            // directory (77e), never unlinked, renamed or replaced (77d).
            let protectedExtras = extraWritePaths.filter { isProtected($0, deniedWrites: deniedWrites) }
            var lexists: Bool {
                var st = stat()
                return gitCreation.map { lstat($0.path, &st) == 0 } ?? true
            }
            let newGitDirs = gitCreation.flatMap { isGitDirectory($0) && !lexists ? [$0] : nil } ?? []
            let gitDirs = newGitDirs.flatMap { allowFilters($0, directory: true) }
            if !gitDirs.isEmpty {
                let entries = newGitDirs.flatMap { allowFilters($0, directory: false) }
                if let allow = Self.gitAllowRule(areas: gitDirs) { lines.append(allow) }
                lines.append("(deny file-write* " + Self.gitInnerDenyFilters.joined(separator: " ") + ")")
                if let info = Self.gitObjectsInfoRule(areas: gitDirs) { lines.append(info) }
                lines.append("(deny file-write* " + Self.gitSecondDenyFilters.joined(separator: " ") + ")")
                // The new repository's own top-level config (and its lock), regular files only.
                let configs = newGitDirs.flatMap { git in
                    ["config", "config.lock"].flatMap { allowFilters(git.appendingPathComponent($0), directory: false) }
                }.map { "(require-all \($0) (vnode-type REGULAR-FILE))" }
                lines.append("(allow file-write* " + configs.joined(separator: " ") + ")")
                // git init makes `objects` and `objects/info` (created as directories only).
                let objectDirs = newGitDirs.flatMap { git in
                    ["objects", "objects/info"].flatMap { allowFilters(git.appendingPathComponent($0), directory: false) }
                }
                lines.append("(allow file-write-create " + objectDirs.map {
                    "(require-all \($0) (vnode-type DIRECTORY))" }.joined(separator: " ") + ")")
                // git init's own probes, removed again before it ends: `tXXXXXX` (a file,
                // then a symlink: core.symlinks) and `ä` (core.precomposeunicode).
                let probes = newGitDirs.compactMap { canonicalPath($0.path) }.flatMap { git in
                    // (SBPL regexes have no `{n}`: it silently never matches.)
                    ["(regex \(quote("^" + regexEscape(git) + "/t" + String(repeating: "[A-Za-z0-9]", count: 6) + "$")))"]
                        + ["\u{E4}", "a\u{308}"].map { "(literal \(quote(git + "/" + $0)))" }
                }
                lines.append("(allow file-write* " + probes.joined(separator: " ") + ")")
                lines.append("(deny file-write* " + (entries + [gitEntryDenyRegex]).joined(separator: " ") + ")")
                // Ruling 77e: the entry may only be created as a DIRECTORY (never a
                // symlink, a file or a gitfile).
                lines.append("(allow file-write-create " + entries.map {
                    "(require-all \($0) (vnode-type DIRECTORY))"
                }.joined(separator: " ") + ")")
            }
            // Ruling 77g (J1): a repository's config only through the git argv run, as
            // REGULAR FILES (config and its lock; never a symlink). No other run writes
            // either (Ruling 77j M4: config.lock is outside the allowlist).
            let configFiles = gitConfigWrites.flatMap { config in
                [config, config.deletingLastPathComponent().appendingPathComponent("config.lock")]
                    .flatMap { allowFilters($0, directory: false) }
                    .map { "(require-all \($0) (vnode-type REGULAR-FILE))" }
            }
            if !configFiles.isEmpty { lines.append("(allow file-write* " + configFiles.joined(separator: " ") + ")") }
            // Exactly named protected home paths (Ruling 77b; 77g M8): a folder's
            // contents are writable but never its entry (no rename, unlink or
            // replace); a file only as a regular file. Repository auto-run files
            // never get one here. (Ruling 77j M3: the engine refuses a protected
            // FOLDER grant before it gets here; this stays as the profile's backstop.)
            let exactPaths = protectedExtras.filter { !isGitDirectory($0) && !isAutorunProtected($0) }
            for path in exactPaths {
                let literal = allowFilters(path, directory: false)
                guard !literal.isEmpty else { continue }
                if isDirectory(path) {
                    lines.append("(allow file-write* " + allowFilters(path, directory: true).joined(separator: " ") + ")")
                    lines.append("(deny file-write* " + literal.joined(separator: " ") + ")")
                } else {
                    lines.append("(allow file-write* " + literal.map {
                        "(require-all \($0) (vnode-type REGULAR-FILE))" }.joined(separator: " ") + ")")
                }
            }
        }

        // Ruling 84a: after every allow above, for every kind of run: a `HEAD` only at git's own
        // HEAD locations (git init/clone write theirs inside the new `.git`), and no folder
        // that can hold one is renamed or removed.
        lines.append("(deny file-write* " + Self.headDenyFilter + ")")
        lines.append("(deny file-write-unlink " + Self.gitHeadFolderFilter + ")")

        let hard = hardDeniedWrites.flatMap { denyFilters($0) }
        if !hard.isEmpty { lines.append("(deny file-write* " + hard.joined(separator: " ") + ")") }
        // A-17: moving an ancestor would relocate protected code outside its deny.
        // Deny unlink/rename of those exact ancestors; sibling contents stay writable.
        var hardAncestors = Set<String>()
        for url in hardDeniedWrites {
            for spelling in spellings([canonicalPath(url.path), lexical(url.path)]) {
                var parent = URL(fileURLWithPath: spelling).deletingLastPathComponent()
                while parent.path != "/" && !parent.path.isEmpty {
                    hardAncestors.insert(parent.path)
                    parent.deleteLastPathComponent()
                }
            }
        }
        if !hardAncestors.isEmpty {
            lines.append("(deny file-write-unlink " + hardAncestors.sorted().map {
                "(literal \(quote($0)))"
            }.joined(separator: " ") + ")")
        }

        // I5: no other terminal is readable or writable (keystroke theft), only
        // the shell's own pty.
        let ownTty = ttyPath.flatMap { $0.hasPrefix("/dev/") ? (canonicalPath($0) ?? $0) : nil }
        lines.append("(deny file-read* (regex #\"^/dev/ttys[0-9]+$\") (literal \"/dev/ptmx\"))")
        lines.append("(deny file-write* (regex #\"^/dev/ttys[0-9]+$\") (literal \"/dev/ptmx\"))")
        if let ownTty {
            lines.append("(allow file-read* (literal \(quote(ownTty))))")
            lines.append("(allow file-write* (literal \(quote(ownTty))))")
        }

        // I4: no signalling processes outside this sandbox (e.g. `kill -9 -1`);
        // in-shell kills of the session's own jobs still work.
        lines.append("(deny signal)")
        lines.append("(allow signal (target same-sandbox))")

        lines.append("(deny appleevent-send)")

        // Ruling 29: deny all mach-lookups, then allow only the services the
        // tools need. This keeps LaunchServices/lsd (unless `open` is
        // approved), cfprefsd (defaults), securityd / SecurityServer
        // (Keychain), nsurlsessiond, the pasteboard and launchd job
        // submission out of reach by default — later rules win in SBPL.
        lines.append("(deny mach-lookup)")
        var machGlobal = Self.baseMachServices
        if allowNetwork && networkProxyPort == nil { machGlobal += Self.networkMachServices }
        if allowOpen { machGlobal += Self.launchServicesMachServices }
        var machAllow = machGlobal.map { "(global-name \(quote($0)))" }
        if allowOpen { machAllow.append("(global-name-regex \(quote(Self.launchServicesMachRegex)))") }
        lines.append("(allow mach-lookup " + machAllow.joined(separator: " ") + ")")

        // Ruling 76e: an approved network run may serve on loopback (dev servers). SBPL can't
        // narrow binding or accepting to loopback: its `(local ip "localhost:*")` filter also
        // matches a bind to 0.0.0.0 and a connection arriving on a LAN address (probed with
        // sandbox-exec), so a network run's profile leaves the network open, as before.
        if let port = networkProxyPort {
            lines.append("(deny network*)")
            if allowNetwork && (1...65535).contains(port) {
                lines.append("(allow network-outbound (remote ip \"localhost:\(port)\"))")
            }
        } else if !allowNetwork { lines.append("(deny network*)") }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Filters

    /// Allow rules use the resolved path only (that is what the kernel checks).
    /// A path whose real location can't be determined is not allowed at all.
    private static func allowFilters(_ url: URL, directory: Bool) -> [String] {
        guard url.isFileURL, let real = canonicalPath(url.path) else { return [] }
        return [directory ? "(subpath \(quote(real)))" : "(literal \(quote(real)))"]
    }

    /// Deny rules cover the resolved path AND the path as given, so a symlink
    /// in either never opens a hole. `carveOuts`: a denied `Library` folder leaves out what
    /// lies inside iCloud Drive and inside each CloudStorage provider's folder (Ruling 84c),
    /// in every spelling.
    private static func denyFilters(_ url: URL, carveOuts: Bool = false) -> [String] {
        guard url.isFileURL else { return [] }
        if url.lastPathComponent == dotEntriesComponent {
            let parent = url.deletingLastPathComponent().path
            return spellings([canonicalPath(parent), lexical(parent)]).map {
                "(regex \(quote("^" + regexEscape($0 == "/" ? "" : $0) + "/\\.")))"
            }
        }
        let paths = spellings([canonicalPath(url.path), lexical(url.path)])
        guard carveOuts, url.lastPathComponent.lowercased() == "library" else {
            return paths.map { "(subpath \(quote($0)))" }
        }
        return paths.map { path in
            let carved = paths.map {
                "(require-not (regex \(quote("^" + regexEscape($0) + "/" + libraryCarveOutSource))))"
            }
            return "(require-all (subpath \(quote(path))) " + carved.joined(separator: " ") + ")"
        }
    }

    /// Ruling 77b: every spelling of a path, with its `/System/Volumes/Data`
    /// firmlink form too, so a deny can't be dodged by the other spelling.
    static let dataVolume = "/System/Volumes/Data"

    private static func spellings(_ paths: [String?]) -> [String] {
        var out = Set<String>()
        for case let path? in paths {
            out.insert(path)
            if path.hasPrefix("/"), !path.lowercased().hasPrefix(dataVolume.lowercased() + "/") {
                out.insert(dataVolume + (path == "/" ? "" : path))
            }
        }
        return out.sorted()
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// A grant covers a subtree for an existing folder AND for a path that doesn't
    /// exist yet (a folder the command creates: an extract / clone target);
    /// only an existing non-folder is granted exactly. Protected entries beneath
    /// stay denied either way (Ruling 77, step 5b).
    static func isGrantFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return !exists || isDir.boolValue
    }

    /// Ruling 77: `url` itself is a protected path: a denied home path or inside
    /// one, a top-level home dot entry, or a repo/dir auto-run file (C2). Case-
    /// insensitive (APFS); a false positive only re-allows exactly the approved path.
    static func isProtected(_ url: URL, deniedWrites: [URL]) -> Bool {
        guard let real = canonicalPath(url.path) else { return false }
        let path = real.lowercased()
        for denied in deniedWrites {
            if denied.lastPathComponent == dotEntriesComponent {
                for parent in Set([canonicalPath(denied.deletingLastPathComponent().path),
                                   lexical(denied.deletingLastPathComponent().path)].compactMap { $0 }) {
                    if path.hasPrefix((parent == "/" ? "" : parent.lowercased()) + "/.") { return true }
                }
                continue
            }
            for root in Set([canonicalPath(denied.path), lexical(denied.path)].compactMap { $0 }) {
                let r = root.lowercased()
                if isInsideLibraryCarveOut(path, deniedRoot: r) { continue }     // Ruling 84c
                if isInsideToolCache(path, deniedRoot: r) { continue }
                if path == r || path.hasPrefix(r + "/") { return true }
            }
        }
        return isAutorunProtected(URL(fileURLWithPath: real))
    }

    /// The non-`.git`-content auto-run patterns, compiled (as `otherAutorunRegexSources`).
    private static let otherAutorunPatterns: [NSRegularExpression] = otherAutorunRegexSources.compactMap {
        try? NSRegularExpression(pattern: $0)
    }

    // MARK: Paths and escaping

    /// An SBPL string literal: backslashes and double quotes escaped.
    static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s.unicodeScalars {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            default: out.unicodeScalars.append(ch)
            }
        }
        return out + "\""
    }

    /// Escapes every regex metacharacter so the path matches literally.
    static func regexEscape(_ s: String) -> String {
        let meta = Set("\\^$.|?*+()[]{}")
        var out = ""
        for ch in s {
            if meta.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    private static func lexical(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let standardized = (path as NSString).standardizingPath
        return standardized.isEmpty ? nil : standardized
    }

    /// The real path: the longest existing prefix resolved with `realpath(3)`,
    /// plus the components that don't exist yet. nil for a relative path, a
    /// path with a NUL, or a not-yet-existing tail containing `.`/`..`.
    static func canonicalPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        var components = (path as NSString).pathComponents.filter { $0 != "/" }
        var tail: [String] = []
        while true {
            let candidate = "/" + components.joined(separator: "/")
            if let resolved = realpathString(candidate) {
                if tail.contains(where: { $0 == "." || $0 == ".." }) { return nil }
                let joined = ([resolved == "/" ? "" : resolved] + tail.reversed()).joined(separator: "/")
                return joined.isEmpty ? "/" : joined
            }
            guard let last = components.popLast() else { return nil }
            tail.append(last)
        }
    }

    private static func realpathString(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
#endif
