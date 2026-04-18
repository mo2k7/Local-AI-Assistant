# Plan: Full `@AppIntent(schema:)` refactor + snippet UX fixes

**Goal:** As much natural-language routing to the AI Agent as the iOS 26 App
Intents SDK actually allows, plus a polished snippet UX. Driven by user
feedback: "Hey Siri, find my resume" should reach the agent; the snippet's
document cards + follow-ups must be tappable; layout "funky" issues fixed.

**Platform reality:** iOS does not let a third-party app claim "any Siri phrase
without the app name." What IS achievable with the current SDK:
- Natural phrases that structurally match an `AssistantSchema` (e.g. "search the
  web for X", "open file Y") can route without explicit app name — IF the intent
  fully conforms to the schema's required protocol.
- Everything else must contain "AI Agent" in the phrase.

The refactor's practical win: `.browser.search` should let "search the web for
iOS 26 release notes" route to `WebSearchIntent` without saying "AI Agent".
`.files.openFile` should let "open my resume" route to `ViewDocumentIntent`
when a matching `FileEntity` is available.

---

## Week 1 (this week)

### Day 1 — done today
- [x] `OpenDocumentInAppIntent` — new intent with `openAppWhenRun = true`
      that stashes path in App Group + posts notification; replaces
      `Link(aiagent://open?path=...)` taps which iOS was silently ignoring
      in Siri snippet context.
- [x] `Button(intent: GrantFolderAccessIntent())` replaces grant-folder Link.
- [x] `Button(intent: SendQueryIntent(query:))` replaces follow-up Link.
- [x] iOS target still builds clean.

### Day 2 — snippet UX polish (this session or next)
- [ ] Wire main-app foreground handler to read `pendingOpenDocumentPath` from
      App Group + dispatch to document viewer.
- [ ] Verify follow-up suggestions are actually POPULATED by the legacy engine
      for search results — the field plumbs through but `suggestedFollowUps` may
      be empty in the common case. Add default suggestions (`"Summarize this"`,
      `"Open it"`, `"Find more like this"`) for file-search success cases in
      `SiriAgentEngine.suggestedFollowUps(for:response:)`.
- [ ] Convert the 4th outstanding `Link(aiagent://search)` in `actionsArea` to
      `Button(intent: <new OpenAgentAppIntent with openAppWhenRun=true>)`.
- [ ] Fix layout: audit `Color(.systemBackground)` background which conflicts
      with Siri's outer frame; swap to `.clear` or let Siri provide the frame.
      Padding 16 + cornerRadius 22 likely double-framed with Siri's own shell.
- [ ] Dedupe: `SiriDocumentPreview.swift` (91 lines) and the inline `documentRow`
      in `SiriAgentView.swift` are two separate components rendering the same
      data. Pick one, delete the other.

### Day 3-4 — schema refactor: `WebSearchIntent` → `.browser.search`
- [ ] Read iOS 26 SDK's `.swiftinterface` for `AssistantSchemas.Browser.Search`
      to get the EXACT required conformance shape.
- [ ] Create or conform to `ShowInAppSearchResultsIntent` with:
      - `@Parameter var criteria: StringSearchCriteria`
      - `static var searchScopes: [StringSearchScope]`
      - `static var perform() async throws -> some IntentResult & ReturnsValue<[WebResultEntity]>`
- [ ] `WebResultEntity` (already exists in `AIAgentCore/Entities/`) conforms to
      `IndexedEntity` for the search scope to work.
- [ ] Register `WebResultEntity` with Core Spotlight via `CSIndexableEntity` so
      Apple Intelligence can index + route.
- [ ] Test: say "Hey Siri, search the web for iOS 26 release notes" — should
      route to `WebSearchIntent` without "AI Agent" in phrase.

### Day 5 — schema refactor: `ViewDocumentIntent` → `.files.openFile`
- [ ] `.files.openFile` schema requires `@AppIntent(schema: .files.openFile)` +
      `@Parameter var target: FileEntity` (not a bare String path).
- [ ] `FileEntity` conforms to `AppEntity` + `URLRepresentableEntity` +
      `IndexedEntity`.
- [ ] Agent must emit `FileEntity` instances into an `EntityQuery`-backed store
      after each `search_files` / `read_document` call. `AgentResultStore`
      (Phase 2 P2.2) is the right substrate — it already materializes entities;
      just register the queries with `AppEntity.defaultQuery`.
- [ ] Test: say "Hey Siri, open resume.pdf" after a prior search session → should
      route to `ViewDocumentIntent` with the correct `FileEntity` pre-loaded.

---

## Week 2

### Day 6-7 — schema refactor: remaining intents
- [ ] `QuickFileSearchIntent` — there is NO `.files.search` schema; the closest
      is `FindFilesIntent` (iOS 18+) which requires `AssistantSchemas.Files.Find`
      + `FileEntity`. Conform if it exists; else document as "not achievable
      via schema" and rely on phrase-matching.
- [ ] `CreateNoteIntent` — no `.notes.create` schema in iOS 26. Check if
      `OpenAppIntent` / `CreateEntityIntent<NoteEntity>` exists as a general
      pattern. If not, phrase-matching only.
- [ ] `AskAgentIntent` — this is inherently "talk to the agent," no schema fits.
      Leave as-is; the `"Search/Query/Use AI Agent"` phrases are the routing.

### Day 8 — donation + learning loop (Phase 2 P2.3 activation)
- [ ] Wire `IntentRegistry.shared` with real AppIntent-producing factories at
      app launch (currently placeholders).
- [ ] Fill `SystemIntentDonationSink.donate` body to call
      `IntentDonationManager.shared.donate(intent:)` once Apple Intelligence
      has accepted the factory output.
- [ ] Monitor: after 3+ invocations of the same schema-routed intent, donations
      begin. User's phrasings become Siri suggestions on lock screen.

### Day 9 — E2E validation + snippet polish round 2
- [ ] On-device (physical iPhone 15+ / iOS 26 / Apple Intelligence on):
      run the §11.6 voice QA checklist (`scripts/run_voice_qa_checklist.sh`).
- [ ] Verify E2 exit criterion: "Hey Siri, search the web for X" routes
      without "AI Agent".
- [ ] If Button(intent:) fails to dispatch taps in snippet, fall back to
      `.continueInApp(intent:)` result from each intent so taps relaunch
      with a follow-up intent.
- [ ] Capture Xcode Instruments trace: extension cold-start < 1s (spec E10).

### Day 10 — commit, document, retire the feature flag
- [ ] Flip `useAIAgentCoreEngine` default to TRUE (currently legacy-by-default).
- [ ] Update Wave 5 README with actual schema-refactor outcomes.
- [ ] Update `docs/superpowers/specs/2026-04-16-siri-intents-design.md` with a
      §2.9 "SDK-Reality Addendum" section noting which schemas exist vs. what
      the spec assumed.

---

## Contingencies

1. **If `Button(intent:)` also fails** to dispatch in snippet context: switch
   to `.continueInApp(intent: ...)` result. Every interactive action becomes
   a separate full intent invocation that Siri routes through the system.
2. **If `.browser.search` doesn't route without app-name** even with full
   conformance: accept the limitation; document it; lean on AppShortcut phrase
   donation + `IntentDonation` for personalized learning.
3. **If `FileEntity` indexing via CoreSpotlight doesn't surface entities to
   Apple Intelligence**: fall back to `EntityQuery.suggestedEntities()` only;
   Siri still sees results within the session but can't reference them
   cross-session.

---

## Out of scope this refactor

- macOS Siri integration (OOS.1 from the original spec).
- Intent consolidation (OOS.2).
- Cross-device sync (OOS.5).
- CI workflow-file authoring (owner-stamped separately).

---

## Success criteria

At the end of week 2, the following should hold:

1. **"Hey Siri, search the web for iOS 26 release notes"** routes to
   `WebSearchIntent` WITHOUT "AI Agent" in the phrase.
2. **"Hey Siri, open resume.pdf"** (post-search session) routes to
   `ViewDocumentIntent` with the correct `FileEntity`.
3. **Snippet document card is tappable** → opens the main app's document viewer.
4. **Follow-up suggestions appear** after every successful search result, each
   tappable, each firing `SendQueryIntent` with the suggested query.
5. **Layout is clean**: no double frames, no clipping, readable text, good
   spacing.
6. **Voice QA pre-release checklist** passes at least 10 of 12 tests (V1-V12).
7. **No regressions** in the 572-test AIAgentCore unit suite.

Anything short of #1-#2 means Apple's SDK didn't cooperate even with full schema
conformance; those criteria are the ones the refactor is gambling on.
