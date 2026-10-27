//
//  SkillDraft.swift
//  AIAgentUI
//
//  Session 4 (Skills library: New Skill). The owner writes a skill's name, when to use it,
//  its modes and its instructions; the app turns that into a SKILL.md, zips it in memory and
//  sends it through Session 2's import (`skill.import_preview`, then `skill.import_confirm`),
//  so a new skill is checked, previewed file by file and approved by its exact bytes like any
//  import. Nothing is written to disk here. Rules follow schemas/skills/frontmatter.json.
//

import Foundation

struct SkillDraft: Equatable, Sendable {
    var name = ""
    var description = ""
    /// code | research | assistant; empty means every mode.
    var modes: [String] = []
    var instructions = ""

    static let maxNameLength = 64
    static let maxDescriptionLength = 1_024

    var problem: String? {
        if !Self.isValidName(name) { return "Use lowercase letters, digits and hyphens for the name." }
        let line = Self.oneLine(description)
        if line.isEmpty { return "Say when the agent should use it." }
        if line.contains("<") || line.contains(">") { return "The description can't contain < or >." }
        if line.count > Self.maxDescriptionLength { return "Keep the description under 1,024 characters." }
        return nil
    }

    /// `^[a-z0-9][a-z0-9-]{0,63}$`: also the skill's folder name.
    static func isValidName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard let first = scalars.first, scalars.count <= maxNameLength else { return false }
        let plain = { (s: Unicode.Scalar) in ("a"..."z").contains(s) || ("0"..."9").contains(s) }
        return plain(first) && scalars.allSatisfy { plain($0) || $0 == "-" }
    }

    /// The model sees the description as one line: breaks and control characters become spaces.
    static func oneLine(_ text: String) -> String {
        let spaced = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            scalar.properties.generalCategory == .control || scalar == "\u{2028}" || scalar == "\u{2029}" ? " " : scalar
        }))
        return spaced.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    var skillMarkdown: String {
        let quoted = Self.oneLine(description).replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        var lines = ["---", "name: \(name)", "description: \"\(quoted)\""]
        if !modes.isEmpty { lines.append("modes: [\(modes.joined(separator: ", "))]") }
        lines += ["---", "", instructions.trimmingCharacters(in: .whitespacesAndNewlines)]
        return lines.joined(separator: "\n") + "\n"
    }

    /// A zip holding exactly SKILL.md, for `skill.import_preview`.
    func zip() -> Data {
        SkillZip.make([(path: "SKILL.md", data: Data(skillMarkdown.utf8))])
    }
}

/// A stored (uncompressed) zip built in memory: regular files only, UTF-8 names, a fixed
/// date so the same skill always gives the same bytes.
enum SkillZip {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { crc, _ in crc & 1 == 1 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(UInt32.max) { crc, byte in table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
    }

    static func make(_ files: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        var directory = Data()
        let utf8Names: UInt16 = 0x0800
        let dosDate: UInt16 = 0x0021  // 1980-01-01
        let regularFile: UInt32 = 0o100644 << 16
        for file in files {
            let name = Data(file.path.utf8)
            let crc = crc32(file.data)
            let size = UInt32(file.data.count)
            let offset = UInt32(archive.count)
            archive.append(le32: 0x0403_4B50)
            archive.append(le16: 20); archive.append(le16: utf8Names); archive.append(le16: 0)
            archive.append(le16: 0); archive.append(le16: dosDate)
            archive.append(le32: crc); archive.append(le32: size); archive.append(le32: size)
            archive.append(le16: UInt16(name.count)); archive.append(le16: 0)
            archive.append(name); archive.append(file.data)

            directory.append(le32: 0x0201_4B50)
            directory.append(le16: 3 << 8 | 20); directory.append(le16: 20); directory.append(le16: utf8Names)
            directory.append(le16: 0); directory.append(le16: 0); directory.append(le16: dosDate)
            directory.append(le32: crc); directory.append(le32: size); directory.append(le32: size)
            directory.append(le16: UInt16(name.count)); directory.append(le16: 0); directory.append(le16: 0)
            directory.append(le16: 0); directory.append(le16: 0); directory.append(le32: regularFile)
            directory.append(le32: offset); directory.append(name)
        }
        let directoryOffset = UInt32(archive.count)
        archive.append(directory)
        archive.append(le32: 0x0605_4B50)
        archive.append(le16: 0); archive.append(le16: 0)
        archive.append(le16: UInt16(files.count)); archive.append(le16: UInt16(files.count))
        archive.append(le32: UInt32(directory.count)); archive.append(le32: directoryOffset)
        archive.append(le16: 0)
        return archive
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
