import Foundation

/// The hidden Mac's one-time setup (agent environment H2). The app shares this kit with the
/// guest; the owner, signed in to the guest once, runs `install.sh` with sudo. It installs
/// `agentd-mac` as a root LaunchDaemon that runs each command as the hidden standard user
/// `aiagent`, with the guest's copy of the secret readable by root alone.
public enum MacSetupKit {
    public static let guestUser = "aiagent"
    public static let daemonLabel = "com.aiagent.agentd-mac"
    public static let installedBinary = "/usr/local/libexec/aiagent/agentd-mac"
    public static let installedSecret = "/var/db/aiagent/agentd-mac.secret"
    public static let daemonPlistPath = "/Library/LaunchDaemons/com.aiagent.agentd-mac.plist"
    public static let logPath = "/var/log/aiagent-agentd-mac.log"
    /// The kit's share name (it appears as /Volumes/My Shared Files/aiagent-setup).
    public static let shareName = "aiagent-setup"

    /// What the owner types in the guest's Terminal.
    public static var guestInstallCommand: String {
        "sudo sh '\(MacMachine.guestSharesRoot)/\(shareName)/install.sh'"
    }

    public enum KitError: Error, CustomStringConvertible {
        case missingAgent(String)

        public var description: String {
            switch self {
            case .missingAgent(let path): return "the guest agent binary isn't at \(path)"
            }
        }
    }

    /// Writes the kit into `folder` (replacing an older one): the agent, its LaunchDaemon,
    /// the secret, the installer and a README.
    /// `developerDir`: where the host's shared Xcode appears in the guest, if it is shared.
    public static func write(to folder: URL, agentBinary: URL, secret: Data, developerDir: String? = nil) throws {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: agentBinary.path) else { throw KitError.missingAgent(agentBinary.path) }
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let agent = folder.appendingPathComponent("agentd-mac")
        try fm.copyItem(at: agentBinary, to: agent)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agent.path)
        try write(Data((AgentdProtocol.hex(secret) + "\n").utf8), to: folder.appendingPathComponent("secret"), mode: 0o600)
        let plist = try PropertyListSerialization.data(fromPropertyList: launchDaemon, format: .xml, options: 0)
        try write(plist, to: folder.appendingPathComponent("\(daemonLabel).plist"), mode: 0o644)
        try write(Data(installScript(developerDir: developerDir).utf8),
                  to: folder.appendingPathComponent("install.sh"), mode: 0o755)
        try write(Data(readme.utf8), to: folder.appendingPathComponent("README.txt"), mode: 0o644)
    }

    private static func write(_ data: Data, to url: URL, mode: Int) throws {
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// The guest's LaunchDaemon: root (it drops each command to `aiagent`), always running.
    public static var launchDaemon: [String: Any] {
        [
            "Label": daemonLabel,
            "ProgramArguments": [installedBinary, "--secret-file", installedSecret, "--user", guestUser,
                                 "--lanes", String(MacMachine.lanes)],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardErrorPath": logPath,
            "ProcessType": "Interactive",
        ]
    }

    public static var installScript: String { installScript(developerDir: nil) }

    /// The installer; with `developerDir`, it also accepts the shared Xcode's licence and runs
    /// its first-launch setup once (both need root in the guest).
    public static func installScript(developerDir: String?) -> String {
        let xcode = developerDir.map { dir in
            """

            # The host's Xcode, shared read-only: its licence and first-launch setup, once.
            if [ -d '\(dir)' ]; then
            export DEVELOPER_DIR='\(dir)'
            xcodebuild -license accept
            xcodebuild -runFirstLaunch
            unset DEVELOPER_DIR
            fi
            """
        } ?? ""
        return """
        #!/bin/sh
        # The hidden Mac's one-time setup (AI Agent). Run it in this Mac's Terminal:
        #   \(guestInstallCommand)
        set -eu
        if [ "$(id -u)" != 0 ]; then
          echo "Run it with sudo: \(guestInstallCommand)" >&2
          exit 1
        fi
        KIT=$(cd "$(dirname "$0")" && pwd)

        # The agent's commands run as a hidden standard user with a password nobody knows.
        if ! id \(guestUser) >/dev/null 2>&1; then
          PASSWORD=$(head -c 32 /dev/urandom | base64 | tr -d '\\n/+=')
          sysadminctl -addUser \(guestUser) -fullName "AI Agent" -password "$PASSWORD" >/dev/null 2>&1
          unset PASSWORD
          dscl . create /Users/\(guestUser) IsHidden 1
          createhomedir -c -u \(guestUser) >/dev/null 2>&1 || true
        fi
        id \(guestUser) >/dev/null
        # Nothing a run schedules outlives it: no cron or at jobs for the guest user.
        grep -qx \(guestUser) /usr/lib/cron/cron.deny 2>/dev/null || echo \(guestUser) >> /usr/lib/cron/cron.deny
        grep -qx \(guestUser) /usr/lib/cron/at.deny 2>/dev/null || echo \(guestUser) >> /usr/lib/cron/at.deny
        crontab -u \(guestUser) -r 2>/dev/null || true

        install -d -o root -g wheel -m 755 /usr/local/libexec/aiagent
        install -o root -g wheel -m 755 "$KIT/agentd-mac" \(installedBinary)
        xattr -c \(installedBinary) 2>/dev/null || true
        install -d -o root -g wheel -m 700 /var/db/aiagent
        install -o root -g wheel -m 600 "$KIT/secret" \(installedSecret)
        install -o root -g wheel -m 644 "$KIT/\(daemonLabel).plist" \(daemonPlistPath)

        launchctl bootout system/\(daemonLabel) 2>/dev/null || true
        launchctl bootstrap system \(daemonPlistPath)
        launchctl enable system/\(daemonLabel)\(xcode)
        echo "The hidden Mac is set up. Go back to AI Agent and click Done."

        """
    }

    static var readme: String {
        """
        AI Agent: the hidden Mac's one-time setup

        1. Finish this Mac's Setup Assistant. It has no internet: continue without it. Any account
           works; it stays inside this hidden Mac.
        2. Open Terminal and run:
             \(guestInstallCommand)
        3. Go back to AI Agent and click Done.

        It installs the agent's guest service (\(installedBinary)), which runs the agent's
        commands as the hidden standard user "\(guestUser)", never as an administrator.

        """
    }
}
