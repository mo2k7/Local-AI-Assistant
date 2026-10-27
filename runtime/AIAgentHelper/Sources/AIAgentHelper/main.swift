import Darwin
import Foundation
import HelperCore
import os

// The Full Access helper (agent environment Phase G). Started by launchd from the app's
// bundle (SMAppService.daemon); serves only the app signed by the same team.

let arguments = CommandLine.arguments
if arguments.count > 1, arguments[1] == ExecAs.flag {
    guard let parsed = ExecAs.parse(arguments) else {
        FileHandle.standardError.write(Data("mac: bad helper arguments\n".utf8))
        exit(126)
    }
    ExecAs.run(parsed)
}

let logger = Logger(subsystem: HelperIdentity.helperIdentifier, category: "helper")

guard getuid() == 0 else {
    logger.error("the helper must run as root (launchd); exiting")
    exit(1)
}
guard let requirement = HelperIdentity.requirement(identifier: HelperIdentity.appIdentifier,
                                                   teamID: HelperIdentity.ownTeamID()) else {
    // Ad-hoc or unsigned: there is no team to pin the app to, so serve no one.
    logger.error("the helper isn't signed with a team identity; refusing to serve")
    exit(1)
}

let helperPath = Bundle.main.executablePath ?? arguments[0]
let state = HelperState(keyFile: URL(fileURLWithPath: "/Library/Application Support/\(HelperIdentity.helperIdentifier)/owner-key.spki"))
let runner = ProcessRunner()

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let pid = connection.processIdentifier
        let uid = connection.effectiveUserIdentifier
        connection.exportedInterface = NSXPCInterface(with: AIAgentHelperXPC.self)
        connection.exportedObject = HelperService(state: state, runner: runner, peerPID: pid, peerUID: uid,
                                                  helperPath: helperPath,
                                                  log: { message in logger.info("\(message, privacy: .public)") })
        connection.invalidationHandler = { state.peerEnded(pid: pid) }  // the app quit: Full ends
        connection.resume()
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: HelperIdentity.machServiceName)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = delegate
listener.resume()
logger.info("helper ready")
RunLoop.main.run()
