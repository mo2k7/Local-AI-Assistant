//
//  ProgressStoreObserver.swift
//  AIAgentCore — Progress module (Wave 1 Agent A)
//
//  Snippet-side subscriber.  Reads ``SessionSnapshot`` from the App
//  Group on Darwin notifications + a 500 ms polling fallback.
//
//  See `docs/superpowers/specs/2026-04-16-siri-intents-design.md` §3.6.
//

import Foundation
#if canImport(Observation)
import Observation
#endif

/// Polling interval used as the Darwin-notification fallback.
public let progressStoreDefaultPollingInterval: TimeInterval = 0.5

/// Observable snippet-side reader for a specific ``SiriSession``.
///
/// On `init` registers a Darwin observer through ``AppGroupBridge``
/// and kicks off a 500 ms polling loop.  ``invalidate()`` (called from
/// `deinit`) tears both down.
///
/// - Important: Bound to ``MainActor`` because SwiftUI observers read
///   `snapshot` from the main thread.
@available(iOS 17.0, macOS 14.0, *)
@MainActor
@Observable
public final class ProgressStoreObserver {

    // MARK: Observable state

    /// Latest snapshot for the observed session.  Updated whenever the
    /// App Group record changes (via Darwin or the polling fallback).
    public private(set) var snapshot: SessionSnapshot

    // MARK: Dependencies

    private let sessionID: UUID
    private let bridge: AppGroupBridge
    private let pollInterval: TimeInterval

    // MARK: Subscription lifecycle

    /// Backing storage for the Darwin subscription token.  Declared
    /// `nonisolated(unsafe)` so `deinit` can tear it down without a
    /// main-actor hop; writes happen exclusively from main-actor
    /// isolated methods, so there is no data race in practice.
    @ObservationIgnored
    nonisolated(unsafe) private var darwinToken: DarwinObserverToken?
    @ObservationIgnored
    nonisolated(unsafe) private var pollingTask: Task<Void, Never>?

    // MARK: Init

    /// Convenience: observe a session on the shared bridge with the
    /// default 500 ms polling cadence.
    public convenience init(sessionID: UUID) {
        self.init(sessionID: sessionID,
                  bridge: AppGroupBridge.shared,
                  pollInterval: progressStoreDefaultPollingInterval)
    }

    /// Designated init.  Injectable collaborators keep tests simple.
    public init(
        sessionID: UUID,
        bridge: AppGroupBridge,
        pollInterval: TimeInterval = progressStoreDefaultPollingInterval
    ) {
        self.sessionID = sessionID
        self.bridge = bridge
        self.pollInterval = pollInterval
        if let session = bridge.load(id: sessionID) {
            self.snapshot = SessionSnapshot(from: session)
        } else {
            self.snapshot = .empty(id: sessionID)
        }
        registerDarwinObserver()
        startPollingFallback()
    }

    // MARK: Teardown

    /// Cancel the Darwin observer + polling task.  Called from
    /// `deinit`; safe to call more than once.
    public func invalidate() {
        darwinToken?.invalidate()
        darwinToken = nil
        pollingTask?.cancel()
        pollingTask = nil
    }

    deinit {
        // `nonisolated(unsafe)` properties are readable from any
        // isolation.  At `deinit` there are no other references to
        // `self`, so tearing down the subscription here races with
        // nothing.
        darwinToken?.invalidate()
        pollingTask?.cancel()
    }

    // MARK: Reload

    /// Force-reload the snapshot from the App Group now.  Called by
    /// Darwin callbacks, polling, and tests.
    public func reload() {
        if let session = bridge.load(id: sessionID) {
            let next = SessionSnapshot(from: session)
            if next != snapshot {
                snapshot = next
            }
        }
    }

    // MARK: Subscriptions

    private func registerDarwinObserver() {
        darwinToken = bridge.addDarwinObserver { [weak self] in
            // Callback may arrive on any CFRunLoop thread (or from
            // in-process fan-out).  Hop back to the main actor.
            Task { @MainActor [weak self] in
                self?.reload()
            }
        }
    }

    private func startPollingFallback() {
        let interval = pollInterval
        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let nanos = UInt64(max(interval, 0.05) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                self?.reload()
            }
        }
    }
}
