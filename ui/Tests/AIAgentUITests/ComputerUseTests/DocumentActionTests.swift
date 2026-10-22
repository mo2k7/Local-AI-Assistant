#if os(macOS)
import AppKit
import ApplicationServices
import Testing
@testable import AIAgentApp

@Test @MainActor func documentReadBeyondScreenPreview() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    let text = String(repeating: "x", count: 1000) + "😀the ending"
    scene.ax.copies[kAXValueAttribute] = text as NSString
    let result = await scene.executor().perform(act([
        "type": "read_text", "element_id": scene.id("Name"), "offset": 1000, "length": 100
    ]), registry: scene.registry)
    #expect(ok(result))
    let read = try #require(result["document"] as? [String: Any])
    #expect(read["text"] as? String == "😀the ending")
    #expect(read["total_utf16"] as? Int == text.utf16.count)
    #expect(read["complete"] as? Bool == true)
    #expect(scene.poster.events.isEmpty)
    #expect(scene.ax.calls.allSatisfy { $0.hasPrefix("copy:") })
}

@Test @MainActor func documentSecureReadNeverReadsValue() async {
    let scene = FakeScene()
    let result = await scene.executor().perform(act([
        "type": "read_text", "element_id": scene.id("Password")
    ]), registry: scene.registry)
    #expect(!ok(result))
    #expect(scene.ax.calls.isEmpty)
}

@Test @MainActor func documentRevisionAndAmbiguityRefuseBeforeWrite() async {
    for original in ["old content", "same same"] {
        let scene = FakeScene(fieldRole: "AXTextArea")
        scene.ax.copies[kAXValueAttribute] = original as NSString
        let result = await scene.executor().perform(act([
            "type": "edit_text", "element_id": scene.id("Name"),
            "revision": original == "same same" ? LiveActionExecutor.documentRevision(original) : String(repeating: "0", count: 64),
            "match": original == "same same" ? "same" : "old", "text": "new"
        ]), registry: scene.registry)
        #expect(!ok(result))
        #expect(scene.ax.calls.allSatisfy { $0.hasPrefix("copy:") })
        #expect(scene.poster.events.isEmpty)
    }
}

@Test @MainActor func documentEditVerifiesExactReadbackAndPreservesOutsideText() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    let original = "before 😀 old after", expected = "before 😀 new after"
    scene.ax.copies[kAXValueAttribute] = original as NSString
    scene.ax.onSet = { attribute in
        if attribute == kAXSelectedTextRangeAttribute {
            var range = CFRange(location: 10, length: 3)
            scene.ax.copies[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange, &range)
        }
        if attribute == kAXSelectedTextAttribute {
            scene.ax.copies[kAXValueAttribute] = expected as NSString
        }
    }
    let result = await scene.executor().perform(act([
        "type": "edit_text", "element_id": scene.id("Name"),
        "revision": LiveActionExecutor.documentRevision(original), "match": "old", "text": "new"
    ]), registry: scene.registry)
    #expect(ok(result), "\(result)")
    let read = try #require(result["document"] as? [String: Any])
    #expect(read["revision"] as? String == LiveActionExecutor.documentRevision(expected))
    #expect(!scene.ax.calls.contains("set:\(kAXValueAttribute)"))
    #expect(scene.poster.events.isEmpty)
}

@Test @MainActor func documentEditUnknownReadbackIsNeverSuccessful() async {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.copies[kAXValueAttribute] = "old" as NSString
    scene.ax.onSet = { attribute in
        if attribute == kAXSelectedTextRangeAttribute {
            var range = CFRange(location: 0, length: 3)
            scene.ax.copies[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange, &range)
        }
    }
    let result = await scene.executor().perform(act([
        "type": "edit_text", "element_id": scene.id("Name"),
        "revision": LiveActionExecutor.documentRevision("old"), "match": "old", "text": "new"
    ]), registry: scene.registry)
    #expect(!ok(result))
    #expect(errorText(result).contains("outcome_unknown:"))
    #expect(scene.poster.events.isEmpty)
}

@Test @MainActor func documentReadRejectsOffsetInsideSurrogatePair() async {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.copies[kAXValueAttribute] = "😀tail" as NSString
    let result = await scene.executor().perform(act([
        "type": "read_text", "element_id": scene.id("Name"), "offset": 1, "length": 5
    ]), registry: scene.registry)
    #expect(!ok(result))
    #expect(scene.nothingExecuted)
}

@Test @MainActor func documentReadChunkEndsBeforeCombinedCharacter() async throws {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.copies[kAXValueAttribute] = "x😀a\u{301}tail" as NSString
    let result = await scene.executor().perform(act([
        "type": "read_text", "element_id": scene.id("Name"), "offset": 0, "length": 4
    ]), registry: scene.registry)
    let document = try #require(result["document"] as? [String: Any])
    #expect(ok(result))
    #expect(document["text"] as? String == "x😀")
    #expect(document["next_offset"] as? Int == 3)
    #expect(document["complete"] as? Bool == false)
    #expect(scene.nothingExecuted)
}

@Test @MainActor func documentUnsupportedSelectionNeverFallsBackToWholeValue() async {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.copies[kAXValueAttribute] = "old" as NSString
    scene.ax.settable.remove(kAXSelectedTextAttribute)
    let result = await scene.executor().perform(act([
        "type": "edit_text", "element_id": scene.id("Name"),
        "revision": LiveActionExecutor.documentRevision("old"), "match": "old", "text": "new"
    ]), registry: scene.registry)
    #expect(!ok(result))
    #expect(scene.nothingExecuted)
}

@Test @MainActor func documentChangedDuringSelectionNeverWritesReplacement() async {
    let scene = FakeScene(fieldRole: "AXTextArea")
    scene.ax.copies[kAXValueAttribute] = "old" as NSString
    scene.ax.onSet = { attribute in
        if attribute == kAXSelectedTextRangeAttribute {
            var range = CFRange(location: 0, length: 3)
            scene.ax.copies[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange, &range)
            scene.ax.copies[kAXValueAttribute] = "owner edit" as NSString
        }
    }
    let result = await scene.executor().perform(act([
        "type": "edit_text", "element_id": scene.id("Name"),
        "revision": LiveActionExecutor.documentRevision("old"), "match": "old", "text": "new"
    ]), registry: scene.registry)
    #expect(!ok(result))
    #expect(!scene.ax.calls.contains("set:\(kAXSelectedTextAttribute)"))
    #expect(!scene.ax.calls.contains("set:\(kAXValueAttribute)"))
    #expect(scene.poster.events.isEmpty)
}
#endif
