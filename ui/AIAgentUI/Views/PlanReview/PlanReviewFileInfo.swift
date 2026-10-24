//
//  PlanReviewFileInfo.swift
//  AIAgentUI
//
//  Plan review 1b (redesign T04): what the window may learn from disk. Read-only by
//  construction: file attributes, "does this folder exist", and a QuickLook thumbnail of a
//  plan's own source file. Nothing here writes, moves or opens a file (CONFLICTS C9, C12).
//  Only absolute paths the plan names are looked at.
//

import CoreGraphics
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import QuickLookThumbnailing
#endif

/// Size, date and kind of an item on disk.
struct PlanReviewFileInfo: Equatable, Sendable {
    let exists: Bool
    let isFolder: Bool
    /// Bytes (nil for folders and missing items).
    let size: Int64?
    let modified: Date?

    static let missing = PlanReviewFileInfo(exists: false, isFolder: false, size: nil, modified: nil)
}

/// A QuickLook thumbnail (CGImage isn't `Sendable`; it is immutable).
struct PlanReviewThumbnail: @unchecked Sendable {
    let image: CGImage
}

/// Read-only disk lookups for the window (a fixture in Previews and tests).
protocol PlanReviewFileInspecting: Sendable {
    func info(atPath path: String) async -> PlanReviewFileInfo
    func folderExists(atPath path: String) async -> Bool
    func thumbnail(atPath path: String, side: CGFloat, scale: CGFloat) async -> PlanReviewThumbnail?
}

/// The live lookups: `FileManager` attributes and QuickLook, never a write.
struct LivePlanReviewFileInspector: PlanReviewFileInspecting {
    init() {}

    func info(atPath path: String) async -> PlanReviewFileInfo {
        guard path.hasPrefix("/") else { return .missing }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return .missing
        }
        let isFolder = (attributes[.type] as? FileAttributeType) == .typeDirectory
        let size = isFolder ? nil : (attributes[.size] as? NSNumber)?.int64Value
        return PlanReviewFileInfo(exists: true, isFolder: isFolder, size: size,
                                  modified: attributes[.modificationDate] as? Date)
    }

    func folderExists(atPath path: String) async -> Bool {
        guard path.hasPrefix("/") else { return false }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    func thumbnail(atPath path: String, side: CGFloat, scale: CGFloat) async -> PlanReviewThumbnail? {
        #if os(macOS)
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: URL(fileURLWithPath: path), size: CGSize(width: side, height: side),
            scale: scale, representationTypes: .thumbnail)
        guard let representation = try? await QLThumbnailGenerator.shared
            .generateBestRepresentation(for: request) else { return nil }
        return PlanReviewThumbnail(image: representation.cgImage)
        #else
        return nil
        #endif
    }
}

// MARK: - Display helpers

enum PlanReviewFormat {
    /// The prototype's `fmt(kb)`: "Zero KB", "830 KB", "12.4 MB".
    static func size(bytes: Int64) -> String {
        let kb = Double(bytes) / 1024
        if kb < 1 { return "Zero KB" }
        if kb < 1024 { return "\(Int(kb.rounded())) KB" }
        return String(format: "%.1f MB", kb / 1024)
    }

    /// The kind of a file from its name ("PDF document"); folders read "Folder".
    static func kind(name: String, isFolder: Bool) -> String {
        if isFolder { return "Folder" }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext),
              let description = type.localizedDescription, !description.isEmpty else { return "Document" }
        return description.prefix(1).uppercased() + description.dropFirst()
    }

    /// The preview tile's label (`insp.thumb`): "PDF preview", "M4A · audio", "Empty file".
    static func thumbLabel(name: String, info: PlanReviewFileInfo?) -> String {
        guard let info else { return "Preview" }
        guard info.exists else { return "Not on disk" }
        if info.isFolder { return "Folder" }
        if info.size == 0 { return "Empty file" }
        let ext = (name as NSString).pathExtension
        let upper = ext.uppercased()
        if let type = UTType(filenameExtension: ext), type.conforms(to: .audio) {
            return "\(upper) · audio"
        }
        return upper.isEmpty ? "Preview" : "\(upper) preview"
    }

    /// "Oct 21, 2026" (the prototype's "Modified" fact).
    static func modified(_ date: Date, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("MMM d, yyyy")
        return formatter.string(from: date)
    }

    /// "proposed 2 min ago".
    static func proposedAgo(_ date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "proposed just now" }
        if seconds < 3600 { return "proposed \(seconds / 60) min ago" }
        if seconds < 86_400 { return "proposed \(seconds / 3600) hr ago" }
        return "proposed \(seconds / 86_400) d ago"
    }
}
