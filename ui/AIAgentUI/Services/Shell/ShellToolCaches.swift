#if os(macOS)
import Darwin
import Foundation

/// One persistent, app-owned cache. No path supplied by a model or carried export is used.
enum ShellToolCaches {
    static let relativePath = "Library/Caches/com.aiagent.shell"
    static let directories = ["PIP_CACHE_DIR": "pip", "UV_CACHE_DIR": "uv",
                              "POETRY_CACHE_DIR": "poetry", "npm_config_cache": "npm",
                              "YARN_CACHE_FOLDER": "yarn", "PNPM_STORE_DIR": "pnpm",
                              "CARGO_HOME": "cargo", "GOMODCACHE": "go-mod", "GOCACHE": "go-build",
                              "HOMEBREW_CACHE": "homebrew", "XDG_CACHE_HOME": "xdg",
                              "SWIFTPM_MODULECACHE_OVERRIDE": "swift-modules",
                              "CLANG_MODULE_CACHE_PATH": "clang-modules"]

    enum CacheError: Error { case unsafeDirectory }

    static func root(home: URL) -> URL {
        // Resolve only home, never Library/Caches or the cache entry itself. Resolving a
        // planted symlink there would turn an allow for caches into an allow elsewhere.
        let base = SandboxProfile.canonicalPath(home.path) ?? home.path
        return URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(relativePath, isDirectory: true)
    }

    static func environment(home: URL) -> [String: String] {
        let base = root(home: home)
        return directories.mapValues { base.appendingPathComponent($0, isDirectory: true).path }
    }

    /// Checked on every run, before any process starts. Walk by directory descriptors:
    /// no symlink may redirect mkdir, no existing permissions are silently repaired.
    static func prepare(home: URL) throws {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var parent = open(home.path, flags)
        guard parent >= 0 else { throw CacheError.unsafeDirectory }
        defer { Darwin.close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, safe(info, privateRoot: false) else {
            throw CacheError.unsafeDirectory
        }
        for (index, component) in ["Library", "Caches", "com.aiagent.shell"].enumerated() {
            let child = try openChild(parent: parent, component: component, privateRoot: index == 2)
            Darwin.close(parent)
            parent = child
        }
        // Tools such as pip probe W_OK on their closest existing directory. The cache
        // root entry is immutable in SBPL, so provide writable leaves before they probe.
        for directory in Set(directories.values).sorted() {
            let child = try openChild(parent: parent, component: directory, privateRoot: false)
            Darwin.close(child)
        }
    }

    private static func openChild(parent: Int32, component: String, privateRoot: Bool) throws -> Int32 {
        guard mkdirat(parent, component, 0o700) == 0 || errno == EEXIST else {
            throw CacheError.unsafeDirectory
        }
        let child = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { throw CacheError.unsafeDirectory }
        var opened = stat(), named = stat()
        guard fstat(child, &opened) == 0, safe(opened, privateRoot: privateRoot),
              fstatat(parent, component, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == opened.st_dev, named.st_ino == opened.st_ino,
              (named.st_mode & S_IFMT) == S_IFDIR else {
            Darwin.close(child)
            throw CacheError.unsafeDirectory
        }
        return child
    }

    private static func safe(_ info: stat, privateRoot: Bool) -> Bool {
        guard (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid() else { return false }
        let permissions = info.st_mode & 0o7777
        return privateRoot ? permissions == 0o700 : (permissions & 0o022) == 0
    }
}
#endif
