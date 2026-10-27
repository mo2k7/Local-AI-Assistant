import Foundation
import Testing
@testable import AgentVM

private func folder() -> MacMachine.Folder {
    MacMachine.Folder(FileManager.default.temporaryDirectory.appendingPathComponent("macvm-\(UUID().uuidString)"))
}

@Test
func aMachineThatNeverFinishedInstallingDoesNotStart() async throws {
    let machine = MacMachine(folder: folder())
    await #expect(throws: MacMachine.MacVMError.self) { try await machine.start() }
}

@Test
func damagedIdentityFilesAreReportedNotGuessed() throws {
    let f = folder()
    try FileManager.default.createDirectory(at: f.url, withIntermediateDirectories: true)
    try Data("not a model".utf8).write(to: f.hardwareModel)
    #expect(throws: MacMachine.MacVMError.self) { _ = try MacMachine(folder: f).makeConfiguration() }
    try? FileManager.default.removeItem(at: f.url)
}

@Test
func theDiskIsSparse() throws {
    let f = folder()
    try FileManager.default.createDirectory(at: f.url, withIntermediateDirectories: true)
    try MacMachine.createSparseDisk(at: f.disk, bytes: 8 << 30)
    var info = stat()
    #expect(stat(f.disk.path, &info) == 0 && info.st_size == 8 << 30)
    #expect(UInt64(info.st_blocks) * 512 < 1 << 20)  // nothing allocated yet
    try? FileManager.default.removeItem(at: f.url)
}
