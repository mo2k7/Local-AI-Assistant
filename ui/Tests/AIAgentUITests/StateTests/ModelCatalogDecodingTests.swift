import Foundation
import Testing
@testable import AIAgentApp

@Test
@MainActor
func decodesGeminiModelCatalogWithPartialCamelCaseFields() throws {
    let json = """
    {
      "models": [
        {
          "name": "models/gemini-2.5-flash",
          "displayName": "Gemini 2.5 Flash",
          "description": null,
          "supportedGenerationMethods": ["generateContent"],
          "inputTokenLimit": 1048576,
          "outputTokenLimit": 65536
        }
      ]
    }
    """.data(using: .utf8)!

    let models = try AppState.decodeGeminiModelCatalogResponse(json)

    #expect(models.count == 1)
    #expect(models[0].name == "gemini-2.5-flash")
    #expect(models[0].displayName == "Gemini 2.5 Flash")
    #expect(models[0].description.isEmpty)
    #expect(models[0].supportsDeepThink)
}

@Test
@MainActor
func decodesGeminiModelCatalogWithSnakeCaseAndStringLimits() throws {
    let json = """
    {
      "models": [
        {
          "name": "models/gemini-2.5-pro",
          "displayName": "Gemini 2.5 Pro",
          "supported_generation_methods": "generateContent",
          "input_token_limit": "1048576",
          "output_token_limit": "65536"
        }
      ]
    }
    """.data(using: .utf8)!

    let models = try AppState.decodeGeminiModelCatalogResponse(json)

    #expect(models.count == 1)
    #expect(models[0].name == "gemini-2.5-pro")
    #expect(models[0].inputTokenLimit == 1_048_576)
    #expect(models[0].outputTokenLimit == 65_536)
    #expect(models[0].supportedActions == ["generateContent"])
}

@Test
@MainActor
func rejectsCatalogWithoutSelectableModels() throws {
    let json = """
    {
      "models": [
        {
          "name": "models/text-embedding-004",
          "displayName": "Embedding",
          "supportedGenerationMethods": ["embedContent"]
        }
      ]
    }
    """.data(using: .utf8)!

    do {
        _ = try AppState.decodeGeminiModelCatalogResponse(json)
        Issue.record("Expected empty catalog decoding to throw")
    } catch {
        #expect(error.localizedDescription.localizedCaseInsensitiveContains("empty model catalog"))
    }
}
