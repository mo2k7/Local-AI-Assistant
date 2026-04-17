//
//  IntentRegistryTests.swift
//  AIAgentCoreTests — Services (Phase 2 P2.3 — Wave 5 integration)
//
//  Round-trip coverage for ``IntentRegistry``: the 8 default
//  factories install correctly, `register(_:factory:)` overwrites an
//  existing entry, unknown names return `nil`, and `resetToDefaults`
//  clears user overrides back to a known baseline.
//

import XCTest
@testable import AIAgentCore

final class IntentRegistryTests: XCTestCase {

    // MARK: - Defaults

    func test_defaults_registers8KnownIntents() {
        let registry = IntentRegistry()
        let names = registry.registeredNames()

        XCTAssertEqual(
            names.count,
            8,
            "Default registry must seed exactly the 8 Siri App Intents shipped by AIAgentIntents.appex."
        )

        // Must match the canonical constant — no drift between
        // `knownIntentNames` and what `registerDefaults` actually
        // installs.
        XCTAssertEqual(Set(names), Set(IntentRegistry.knownIntentNames))
    }

    func test_defaults_each_intentReturnsPlaceholderPayload() {
        let registry = IntentRegistry()
        for name in IntentRegistry.knownIntentNames {
            guard let factory = registry.factory(for: name) else {
                XCTFail("No factory for \(name)")
                continue
            }
            let produced = factory("find my resume")
            guard let dict = produced as? [String: String] else {
                XCTFail("Default factory for \(name) should return [String: String]")
                continue
            }
            XCTAssertEqual(dict["intent"], name)
            XCTAssertEqual(dict["query"], "find my resume")
        }
    }

    // MARK: - register(_:factory:)

    func test_register_overwritesDefault() {
        let registry = IntentRegistry()

        // Override with a factory that returns a marker string.
        registry.register("AskAgentIntent") { query in
            return "OVERRIDE:\(query)"
        }

        let factory = registry.factory(for: "AskAgentIntent")
        XCTAssertNotNil(factory)
        XCTAssertEqual(factory?("hi") as? String, "OVERRIDE:hi")

        // Other defaults untouched.
        let other = registry.factory(for: "QuickFileSearchIntent")?("x") as? [String: String]
        XCTAssertEqual(other?["intent"], "QuickFileSearchIntent")
    }

    func test_register_novelName_addsNewFactory() {
        let registry = IntentRegistry()
        let before = registry.registeredNames().count

        registry.register("CustomEnterpriseIntent") { _ in "custom" }

        XCTAssertEqual(registry.registeredNames().count, before + 1)
        XCTAssertEqual(registry.factory(for: "CustomEnterpriseIntent")?("q") as? String, "custom")
    }

    // MARK: - factory(for:) lookup

    func test_factory_unknownName_returnsNil() {
        let registry = IntentRegistry()
        XCTAssertNil(registry.factory(for: "NonExistentIntent"))
        XCTAssertNil(registry.factory(for: ""))
    }

    // MARK: - resetToDefaults

    func test_resetToDefaults_restores() {
        let registry = IntentRegistry()

        // Blow the defaults away by overriding + adding a custom one.
        registry.register("AskAgentIntent") { _ in "override" }
        registry.register("EphemeralIntent") { _ in "temp" }
        XCTAssertEqual(registry.factory(for: "AskAgentIntent")?("") as? String, "override")
        XCTAssertNotNil(registry.factory(for: "EphemeralIntent"))

        registry.resetToDefaults()

        // Custom entry removed.
        XCTAssertNil(registry.factory(for: "EphemeralIntent"))
        // Default factory back in place.
        let ask = registry.factory(for: "AskAgentIntent")?("q") as? [String: String]
        XCTAssertEqual(ask?["intent"], "AskAgentIntent")
        XCTAssertEqual(ask?["query"], "q")
        // Still exactly 8 known names after reset.
        XCTAssertEqual(Set(registry.registeredNames()), Set(IntentRegistry.knownIntentNames))
    }

    // MARK: - registeredNames ordering

    func test_registeredNames_returnsSorted() {
        let registry = IntentRegistry()
        // Add a custom entry that should also appear in sorted order.
        registry.register("ZetaIntent") { _ in "" }
        registry.register("AlphaIntent") { _ in "" }

        let names = registry.registeredNames()
        XCTAssertEqual(
            names,
            names.sorted(),
            "registeredNames() must return a sorted list so diagnostic output is stable."
        )
        XCTAssertEqual(names.first, "AlphaIntent")
        XCTAssertEqual(names.last, "ZetaIntent")
    }
}
