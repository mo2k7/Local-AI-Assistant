import XCTest
@testable import AIAgentCore

final class HostContextTests: XCTestCase {

    func test_allCases_exactlyTwo() {
        XCTAssertEqual(HostContext.allCases.count, 2)
        XCTAssertTrue(HostContext.allCases.contains(.extensionProcess))
        XCTAssertTrue(HostContext.allCases.contains(.mainApp))
    }

    func test_displayName_extension() {
        XCTAssertEqual(HostContext.extensionProcess.displayName, "AIAgentIntents.appex")
    }

    func test_displayName_mainApp() {
        XCTAssertEqual(HostContext.mainApp.displayName, "AIAgentUI")
    }

    func test_rawValues_stable() {
        XCTAssertEqual(HostContext.extensionProcess.rawValue, "extensionProcess")
        XCTAssertEqual(HostContext.mainApp.rawValue, "mainApp")
    }

    func test_codableRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for host in HostContext.allCases {
            let data = try encoder.encode(host)
            let decoded = try decoder.decode(HostContext.self, from: data)
            XCTAssertEqual(decoded, host)
        }
    }
}
