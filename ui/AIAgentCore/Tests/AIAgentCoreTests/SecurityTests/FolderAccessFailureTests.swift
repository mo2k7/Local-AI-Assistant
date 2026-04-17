import XCTest
@testable import AIAgentCore

final class FolderAccessFailureTests: XCTestCase {

    // MARK: - Dialog copy coverage

    func test_userFacingDialog_nonEmptyForEveryVariant() {
        let cases: [FolderAccessFailure] = [
            .userDenied(path: "/tmp/foo"),
            .pickerAPIUnavailable(reason: "sim"),
            .pickedWrongFolder(pickedPath: "/tmp/a", expectedContentHint: "resume"),
            .bookmarkStale(originalPath: "/tmp/b/Documents"),
            .iCloudNotDownloaded(path: "/tmp/c/file.pdf", progress: 0.42, bytesRemaining: 1024),
            .iCloudLargeParent(path: "/tmp/d", totalItems: 1247, undownloadedItems: 800),
            .multipleFoldersNeeded(granted: ["/a"], missing: ["/b"]),
        ]
        for c in cases {
            XCTAssertFalse(c.userFacingDialog.isEmpty, "Empty dialog for \(c)")
        }
    }

    // MARK: - LLM hint coverage

    func test_llmContinuationHint_nonEmptyForEveryVariant() {
        let cases: [FolderAccessFailure] = [
            .userDenied(path: nil),
            .pickerAPIUnavailable(reason: "x"),
            .pickedWrongFolder(pickedPath: "/p", expectedContentHint: nil),
            .bookmarkStale(originalPath: "/p"),
            .iCloudNotDownloaded(path: "/p/f", progress: nil, bytesRemaining: nil),
            .iCloudLargeParent(path: "/p", totalItems: 10, undownloadedItems: 5),
            .multipleFoldersNeeded(granted: [], missing: ["/x", "/y"]),
        ]
        for c in cases {
            XCTAssertFalse(c.llmContinuationHint.isEmpty, "Empty hint for \(c)")
        }
    }

    // MARK: - Specific copy expectations

    func test_userDenied_dialog_exactString() {
        let f = FolderAccessFailure.userDenied(path: "/any")
        XCTAssertEqual(f.userFacingDialog, "Okay, skipping that. I'll try without folder access.")
    }

    func test_pickerAPIUnavailable_dialog_suggestsHandoff() {
        let f = FolderAccessFailure.pickerAPIUnavailable(reason: "foo")
        XCTAssertTrue(f.userFacingDialog.contains("open briefly"))
    }

    func test_pickedWrongFolder_withHint_includesHint() {
        let f = FolderAccessFailure.pickedWrongFolder(pickedPath: "/p", expectedContentHint: "resume.pdf")
        XCTAssertTrue(f.userFacingDialog.contains("resume.pdf"))
    }

    func test_pickedWrongFolder_withoutHint_genericPhrasing() {
        let f = FolderAccessFailure.pickedWrongFolder(pickedPath: "/p", expectedContentHint: nil)
        XCTAssertTrue(f.userFacingDialog.contains("couldn't find"))
    }

    func test_iCloudNotDownloaded_withProgress_includesPercent() {
        let f = FolderAccessFailure.iCloudNotDownloaded(path: "/p/file.pdf", progress: 0.42, bytesRemaining: nil)
        XCTAssertTrue(f.userFacingDialog.contains("42%"))
    }

    func test_iCloudNotDownloaded_withoutProgress_noPercent() {
        let f = FolderAccessFailure.iCloudNotDownloaded(path: "/p/file.pdf", progress: nil, bytesRemaining: nil)
        XCTAssertFalse(f.userFacingDialog.contains("%"))
    }

    func test_iCloudLargeParent_includesItemCounts() {
        let f = FolderAccessFailure.iCloudLargeParent(path: "/p", totalItems: 1247, undownloadedItems: 800)
        XCTAssertTrue(f.userFacingDialog.contains("1247"))
        XCTAssertTrue(f.userFacingDialog.contains("800"))
    }

    func test_multipleFoldersNeeded_singular_phrasing() {
        let f = FolderAccessFailure.multipleFoldersNeeded(granted: [], missing: ["/tmp/Documents"])
        XCTAssertTrue(f.userFacingDialog.contains("Documents"))
        XCTAssertFalse(f.userFacingDialog.contains("folders"))   // singular form
    }

    func test_multipleFoldersNeeded_plural_phrasing() {
        let f = FolderAccessFailure.multipleFoldersNeeded(granted: [], missing: ["/a", "/b"])
        XCTAssertTrue(f.userFacingDialog.contains("2 more folders"))
    }

    // MARK: - Disposition

    func test_shouldContinueExecuting_userDenied_true() {
        XCTAssertTrue(FolderAccessFailure.userDenied(path: nil).shouldContinueExecuting)
    }

    func test_shouldContinueExecuting_pickerUnavailable_false() {
        XCTAssertFalse(FolderAccessFailure.pickerAPIUnavailable(reason: "x").shouldContinueExecuting)
    }

    func test_shouldContinueExecuting_iCloudNotDownloaded_true() {
        XCTAssertTrue(FolderAccessFailure.iCloudNotDownloaded(path: "/p", progress: nil, bytesRemaining: nil).shouldContinueExecuting)
    }

    // MARK: - Codable

    func test_codableRoundTrip_allVariants() throws {
        let cases: [FolderAccessFailure] = [
            .userDenied(path: "/some/path"),
            .pickerAPIUnavailable(reason: "test reason"),
            .pickedWrongFolder(pickedPath: "/tmp/a", expectedContentHint: "hint"),
            .bookmarkStale(originalPath: "/tmp/b"),
            .iCloudNotDownloaded(path: "/p/f", progress: 0.5, bytesRemaining: 2048),
            .iCloudLargeParent(path: "/p", totalItems: 100, undownloadedItems: 50),
            .multipleFoldersNeeded(granted: ["/a"], missing: ["/b", "/c"]),
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for c in cases {
            let data = try encoder.encode(c)
            let roundtripped = try decoder.decode(FolderAccessFailure.self, from: data)
            XCTAssertEqual(roundtripped, c)
        }
    }
}
