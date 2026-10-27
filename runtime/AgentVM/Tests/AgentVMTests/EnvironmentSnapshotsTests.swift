import Foundation
import Testing
@testable import AgentVM

private func tempDisk() throws -> EnvironmentSnapshots {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("envsnap-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let snapshots = EnvironmentSnapshots(disk: dir.appendingPathComponent("env.img"), keep: 10)
    try snapshots.ensureDisk(logicalBytes: 1 << 20)
    return snapshots
}

private func write(_ text: String, to url: URL) throws {
    let handle = try FileHandle(forWritingTo: url)
    try handle.seek(toOffset: 0)
    handle.write(Data(text.utf8))
    try handle.close()
}

private func head(_ url: URL, _ count: Int) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    return String(decoding: try handle.read(upToCount: count) ?? Data(), as: UTF8.self)
}

@Test
func diskIsSparseAndPrivate() throws {
    let snapshots = try tempDisk()
    let info = try FileManager.default.attributesOfItem(atPath: snapshots.disk.path)
    #expect((info[.size] as? NSNumber)?.intValue == 1 << 20)
    #expect((info[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    try snapshots.ensureDisk(logicalBytes: 1 << 20)  // idempotent
}

@Test
func snapshotRotationKeepsLast10() throws {
    let snapshots = try tempDisk()
    for minute in 0..<14 { try snapshots.snapshot(now: Date(timeIntervalSince1970: Double(minute) * 60)) }
    let list = snapshots.list()
    #expect(list.count == 10)
    #expect(list.first?.lastPathComponent.contains("00-13-00") == true)  // newest first
}

@Test
func rollbackRestoresPreviousDisk() throws {
    let snapshots = try tempDisk()
    try write("before", to: snapshots.disk)
    let snap = try snapshots.snapshot()
    try write("after!", to: snapshots.disk)
    try snapshots.rollback(to: snap)
    #expect(try head(snapshots.disk, 6) == "before")
}

@Test
func anInterruptedInstallRollsBackAtStart() throws {
    let snapshots = try tempDisk()
    try write("clean ", to: snapshots.disk)
    let snap = try snapshots.snapshot()
    try snapshots.beginInstall(snapshot: snap)
    try write("broken", to: snapshots.disk)  // the VM died mid-install
    #expect(try snapshots.recoverIfInterrupted() == snap)
    #expect(try head(snapshots.disk, 6) == "clean ")
    #expect(try snapshots.recoverIfInterrupted() == nil)  // marker gone
}

@Test
func aFinishedInstallKeepsItsChanges() throws {
    let snapshots = try tempDisk()
    let snap = try snapshots.snapshot()
    try snapshots.beginInstall(snapshot: snap)
    try write("newpkg", to: snapshots.disk)
    snapshots.finishInstall()
    #expect(try snapshots.recoverIfInterrupted() == nil)
    #expect(try head(snapshots.disk, 6) == "newpkg")
}

@Test
func aMarkerPointingOutsideTheSnapshotsIsIgnored() throws {
    let snapshots = try tempDisk()
    try FileManager.default.createDirectory(at: snapshots.folder, withIntermediateDirectories: true)
    try Data("../../etc/passwd".utf8).write(to: snapshots.folder.appendingPathComponent("install-in-progress"))
    try write("keepme", to: snapshots.disk)
    #expect(try snapshots.recoverIfInterrupted() == nil)
    #expect(try head(snapshots.disk, 6) == "keepme")
}
