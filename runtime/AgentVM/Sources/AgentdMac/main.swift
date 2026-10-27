// agentd-mac: the hidden Mac's guest agent (agent environment H2). The one-time setup
// installs it as the LaunchDaemon com.aiagent.agentd-mac, running as root so it can drop each
// command to the guest user; the secret file is root's alone.
//
//   agentd-mac --secret-file PATH --user NAME [--lanes N] [--unix-dir DIR]
//
// Lanes listen on vsock 10100 + lane, or on DIR/laneN.sock with --unix-dir (development).
import AgentdMacCore
import AgentVM
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("agentd-mac: \(message)\n".utf8))
    exit(1)
}

var options: [String: String] = [:]
var arguments = CommandLine.arguments.dropFirst()
while let flag = arguments.popFirst() {
    guard ["--secret-file", "--user", "--lanes", "--unix-dir"].contains(flag), let value = arguments.popFirst() else {
        fail("usage: agentd-mac --secret-file PATH --user NAME [--lanes N] [--unix-dir DIR]")
    }
    options[flag] = value
}
guard let secretPath = options["--secret-file"], let userName = options["--user"] else {
    fail("--secret-file and --user are required")
}
let lanes = Int(options["--lanes"] ?? "2") ?? 0

signal(SIGPIPE, SIG_IGN)
let server: MacAgentServer
do {
    let secret = try MacAgentSecret.load(path: secretPath, owner: geteuid())
    let account = try MacAgentAccount.named(userName)
    server = try MacAgentServer(config: MacAgentConfig(secret: secret, account: account, lanes: lanes))
} catch {
    fail("\(error)")
}

for lane in 0..<lanes {
    let listener: Int32
    do {
        if let folder = options["--unix-dir"] {
            listener = try MacAgentListener.unix(path: "\(folder)/lane\(lane).sock")
        } else {
            listener = try MacAgentListener.vsock(port: MacMachine.agentPort + UInt32(lane))
        }
    } catch {
        fail("\(error)")
    }
    server.serve(lane: lane, listener: listener)
}
FileHandle.standardError.write(Data("agentd-mac: ready on \(lanes) lanes\n".utf8))
dispatchMain()
