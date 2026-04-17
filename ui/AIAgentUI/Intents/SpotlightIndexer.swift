//
//  SpotlightIndexer.swift
//  AIAgentUI
//
//  Indexes agent interactions in CoreSpotlight so past queries
//  appear when the user searches in Spotlight.
//

#if os(iOS)

import CoreSpotlight
import Foundation
import os.log

/// Indexes completed agent interactions in CoreSpotlight so they surface
/// when the user swipes down and types a past query into Spotlight search.
final class SpotlightIndexer: Sendable {

    static let shared = SpotlightIndexer()

    private let domainIdentifier = "com.aiagent.interactions"
    private let logger = Logger(subsystem: "com.aiagent", category: "SpotlightIndexer")

    private init() {}

    // MARK: - Indexing

    /// Index a completed agent interaction so it appears in Spotlight.
    ///
    /// - Parameters:
    ///   - query: The user's original query text.
    ///   - response: The agent's full response text.
    ///   - sessionId: A unique identifier for this interaction (used as the Spotlight item ID).
    func indexInteraction(query: String, response: String, sessionId: String) {
        let attributeSet = CSSearchableItemAttributeSet(contentType: .text)
        attributeSet.title = query
        attributeSet.contentDescription = String(response.prefix(200))
        attributeSet.keywords = extractKeywords(from: query)
        attributeSet.lastUsedDate = Date()

        let item = CSSearchableItem(
            uniqueIdentifier: sessionId,
            domainIdentifier: domainIdentifier,
            attributeSet: attributeSet
        )

        // Keep items for 30 days before automatic expiry.
        item.expirationDate = Calendar.current.date(byAdding: .day, value: 30, to: Date())

        CSSearchableIndex.default().indexSearchableItems([item]) { [weak self] error in
            if let error {
                self?.logger.error("Failed to index interaction \(sessionId): \(error.localizedDescription)")
            } else {
                self?.logger.debug("Indexed interaction: \(query)")
            }
        }
    }

    // MARK: - Removal

    /// Remove all indexed agent interactions from Spotlight.
    func removeAllIndexedItems() {
        CSSearchableIndex.default().deleteAllSearchableItems { [weak self] error in
            if let error {
                self?.logger.error("Failed to remove all indexed items: \(error.localizedDescription)")
            } else {
                self?.logger.info("All indexed agent interactions removed from Spotlight.")
            }
        }
    }

    /// Remove a single indexed interaction by session ID.
    ///
    /// - Parameter sessionId: The unique identifier of the interaction to remove.
    func removeItem(sessionId: String) {
        CSSearchableIndex.default().deleteSearchableItems(
            withIdentifiers: [sessionId]
        ) { [weak self] error in
            if let error {
                self?.logger.error("Failed to remove item \(sessionId): \(error.localizedDescription)")
            }
        }
    }

    /// Remove all indexed interactions that belong to the agent domain.
    func removeAllDomainItems() {
        CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [domainIdentifier]
        ) { [weak self] error in
            if let error {
                self?.logger.error("Failed to remove domain items: \(error.localizedDescription)")
            } else {
                self?.logger.info("All domain-scoped agent interactions removed from Spotlight.")
            }
        }
    }

    // MARK: - Helpers

    /// Extract meaningful keywords from the query by splitting on whitespace
    /// and filtering out very short tokens.
    private func extractKeywords(from query: String) -> [String] {
        query
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.count >= 3 }
    }
}

#endif
