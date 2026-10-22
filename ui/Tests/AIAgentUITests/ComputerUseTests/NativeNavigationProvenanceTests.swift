#if os(macOS)
import ApplicationServices
import Foundation
import Testing
@testable import AIAgentApp

@Test func nativeTabAncestryComesFromActualTree() throws {
    let tree = FakeAXTree()
    let nativeTab = tree.add(role: "AXRadioButton", title: "Best Buy Canada", frame: (120, 115, 180, 24), actions: ["AXPress"])
    let nativeGroup = tree.add(role: "AXTabGroup", frame: (100, 100, 600, 60), children: [nativeTab])
    let pageTab = tree.add(role: "AXRadioButton", title: "Best Buy Canada", frame: (120, 210, 180, 24), actions: ["AXPress"])
    let pageGroup = tree.add(role: "AXTabGroup", frame: (110, 200, 500, 40), children: [pageTab])
    let web = tree.add(role: "AXWebArea", title: "Shop", frame: (100, 180, 600, 400), children: [pageGroup])
    let window = tree.add(role: "AXWindow", title: "Safari", frame: (100, 100, 600, 500), children: [nativeGroup, web])
    let map = AXElementMapBuilder.build(window: window, menuBar: nil, registry: ElementRegistry(), reader: tree,
                                       screen: CGRect(x: 0, y: 0, width: 1440, height: 900))
    let tabs = map.elements.filter { $0.role == "AXRadioButton" }
    try #require(tabs.count == 2)
    #expect(tabs[0].ancestry == ["AXWindow", "AXTabGroup"])
    #expect(tabs[1].ancestry == ["AXWindow", "AXWebArea", "AXTabGroup"])
    let encoded = try JSONEncoder().encode(tabs[0])
    let decoded = try JSONDecoder().decode(LiveElement.self, from: encoded)
    #expect(decoded.ancestry == tabs[0].ancestry)
    #expect(tabs[0].wirePayload["ancestry"] as? [String] == tabs[0].ancestry)
}

@Test func oldElementPayloadHasNoTrustedAncestry() throws {
    let element = LiveElement(id: 1, role: "AXRadioButton", subrole: "", label: "Best Buy", value: "",
                              frame: [0, 0, 100, 30], enabled: true, focused: false, selected: false,
                              secure: false, textSelection: nil, actions: ["AXPress"])
    let data = try JSONEncoder().encode(element)
    let decoded = try JSONDecoder().decode(LiveElement.self, from: data)
    #expect(decoded.ancestry.isEmpty)
    #expect(element.wirePayload["ancestry"] == nil)
}
#endif
