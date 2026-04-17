//
//  IOSGeminiService+LLMProvider.swift
//  AIAgentUI — Services (iOS)
//
//  Wave 5 — conforms the existing `IOSGeminiService` to
//  `AIAgentCore.LLMProvider`.  The conformance is additive: no edits
//  to `IOSGeminiService.swift`.  We translate incoming
//  `PromptConfigurationContract` into the legacy `PromptConfiguration`
//  via `PromptConfigurationBridge`, then re-publish each streamed
//  `StreamEvent` as an `LLMStreamEvent`.
//
//  Spec refs: `docs/superpowers/specs/2026-04-16-siri-intents-design.md`
//  §1.3 (file migration plan — option 3b adapter shim),
//  §1.4 (engine drives LLM through this protocol).
//

#if os(iOS)

import Foundation
import AIAgentCore

// `IOSGeminiService` is declared `@MainActor final class`, which is
// implicitly `Sendable` (every access is isolated to the main actor).
// `LLMProvider` is `Sendable` + non-isolated, so the conformance hops
// to the main actor inside `sendPrompt` before touching any stored
// state.

@available(iOS 17.0, *)
extension IOSGeminiService: LLMProvider {

    /// Contract-typed streaming entry point.  The engine calls this;
    /// we translate to legacy types, delegate to the existing
    /// implementation, and re-emit each event via the contract.
    public nonisolated func sendPrompt(
        _ config: PromptConfigurationContract
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream<LLMStreamEvent, Error> { continuation in
            let task = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }

                // Hop to the main actor to translate + kick off the
                // legacy stream.  `sendPrompt(_:)` on IOSGeminiService
                // is @MainActor, so we must be on MainActor before we
                // read from it.
                let legacyStream: AsyncThrowingStream<StreamEvent, Error> = await MainActor.run {
                    let legacyConfig = PromptConfigurationBridge.toLegacy(config)
                    return self.sendPrompt(legacyConfig)
                }

                do {
                    for try await legacyEvent in legacyStream {
                        let mapped = PromptConfigurationBridge.toLLMStreamEvent(legacyEvent)
                        continuation.yield(mapped)
                        // Break on any terminal state so we don't keep
                        // the task alive after the legacy stream finishes
                        // (it already called `continuation.finish()` on
                        // its own side, but we still need to exit the
                        // `for try await` loop here).
                        switch mapped {
                        case .complete, .error, .cancelled:
                            continuation.finish()
                            return
                        default:
                            continue
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    // The existing `cancelCurrentRequest()` on `IOSGeminiService` is
    // already `@MainActor func cancelCurrentRequest() async`.  Swift
    // allows a main-actor-isolated `async` method to satisfy a
    // non-isolated `async` protocol requirement: the hop is inserted
    // at the call site.  No adapter needed here.
}

#endif
