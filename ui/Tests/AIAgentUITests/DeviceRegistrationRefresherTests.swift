import Testing
@testable import AIAgentApp

/// Final review D1: Touch ID for sudo, once set up, takes effect without a reconnect.
@MainActor
@Suite struct DeviceRegistrationRefresherTests {
    final class Box {
        var sudoLocal: String? = nil
        var sent: [[String]] = []
        var failNext = false
    }

    private func makeRefresher(_ box: Box) -> DeviceRegistrationRefresher {
        DeviceRegistrationRefresher(
            capabilities: {
                let manifest = DeviceBridgeManifest(
                    deviceId: "d", platform: "macOS", deviceName: "Mac", appVersion: "1",
                    capabilities: [.localWorkspace], supportedTools: [])
                return manifest.capabilityNames(
                    shell: ShellCapabilities.current(readFile: { _ in box.sudoLocal }))
            },
            register: { names in
                if box.failNext { box.failNext = false; throw CancellationError() }
                box.sent.append(names)
            })
    }

    @Test func setUpTouchIDThenReturnReRegistersWithTheCapability() async {
        let box = Box()
        let refresher = makeRefresher(box)
        refresher.didRegister(["local_workspace", "shell", "shell.install_protection.v1", "shell.write_roots.v1"])
        #expect(await refresher.refreshIfChanged() == false)   // nothing changed
        #expect(box.sent.isEmpty)
        box.sudoLocal = "auth       sufficient     pam_tid.so\n"  // the owner ran the command
        #expect(await refresher.refreshIfChanged() == true)
        #expect(box.sent == [["local_workspace", "shell", "shell.install_protection.v1", "shell.sudo_touch_id", "shell.write_roots.v1"]])
        #expect(await refresher.refreshIfChanged() == false)    // registered once only
        #expect(box.sent.count == 1)
    }

    @Test func nothingIsSentWhileNotRegistered() async {
        let box = Box()
        box.sudoLocal = "auth sufficient pam_tid.so\n"
        let refresher = makeRefresher(box)
        #expect(await refresher.refreshIfChanged() == false)
        refresher.didRegister(["local_workspace", "shell", "shell.install_protection.v1", "shell.write_roots.v1"])
        refresher.reset()                                        // disconnected
        #expect(await refresher.refreshIfChanged() == false)
        #expect(box.sent.isEmpty)
    }

    @Test func aFailedRegistrationIsRetriedOnTheNextTrigger() async {
        let box = Box()
        let refresher = makeRefresher(box)
        refresher.didRegister(["local_workspace", "shell", "shell.install_protection.v1", "shell.write_roots.v1"])
        box.sudoLocal = "auth sufficient pam_tid.so\n"
        box.failNext = true
        #expect(await refresher.refreshIfChanged() == false)
        #expect(refresher.lastRegistered == ["local_workspace", "shell", "shell.install_protection.v1", "shell.write_roots.v1"])
        #expect(await refresher.refreshIfChanged() == true)
        #expect(box.sent.last?.contains("shell.sudo_touch_id") == true)
    }
}
