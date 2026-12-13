// Standalone verifier for `PulseOAuthStore`'s rotation write order
// (docs/adr/0001-refresh-token-rotation-write-order.md).
//
// WHY THIS EXISTS: Anthropic's refresh token is strictly rotating — reusing
// one after it has been exchanged returns 400 invalid_grant, proven live
// 2026-09-08. That makes a wrong write order a SILENT, PERMANENT failure: the
// grant is gone and the only symptom is a forced re-sign-in, sometime later,
// that looks like nothing more than "the token expired." A bug here would not
// show up as a crash or a red test — it would show up as an account quietly
// losing its Pulse-owned grant days after the code shipped.
//
// This exercises the REAL `PulseOAuthStore`, `KeychainWriter` and
// `KeychainReader` against a real (scratch, clearly-named) Keychain item pair
// — only the network calls inside `rotate()` are swapped for controllable
// closures, via the same override seam production code has for exactly this
// purpose. Everything else, including every Keychain read/write, is the real
// shipped code path.
//
// `swift test` cannot run on a machine without Xcode (`error: no such module
// 'Testing'`). CI runs the real suite; this compiles the real sources with
// swiftc and asserts against them, same shape as
// scripts/verify-rate-limit-backoff.sh.

import Foundation

nonisolated(unsafe) var failures: [String] = []

func check(_ condition: Bool, _ label: String) {
    if !condition { failures.append(label) }
}

func checkEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ label: String) {
    if lhs != rhs { failures.append("\(label): got \(lhs), expected \(rhs)") }
}

// A distinct account per test case, never a real Anthropic uuid, so a defect
// in this harness can never touch a real grant. Printed as
// `SCRATCH_ACCOUNT <name>` and FLUSHED the instant it is minted — not
// batched to the end of the run — and the .sh wrapper deletes both Keychain
// items for each one it sees on stdout. Printing early, not late, is what
// lets cleanup happen even if the process dies abnormally (a hang the
// wrapper's own timeout kills, a crash) partway through the scenarios,
// rather than only on a clean exit.
func scratchAccount(_ label: String) -> String {
    let name = "harness-scratch-\(label)-\(UUID().uuidString.prefix(8))"
    print("SCRATCH_ACCOUNT \(name)")
    fflush(stdout)
    return name
}

func pair(access: String, refresh: String, expiresIn: TimeInterval, now: Date = .now) -> ClaudeOAuthClient.TokenPair {
    ClaudeOAuthClient.TokenPair(
        accessToken: access, refreshToken: refresh,
        expiresAt: now.addingTimeInterval(expiresIn), grantedScope: "user:profile"
    )
}

func seed(account: String, tokens: ClaudeOAuthClient.TokenPair) async throws {
    let writer = KeychainWriter()
    let credentials = PulseOAuthStore.Credentials(
        accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
        expiresAt: tokens.expiresAt, grantedScope: tokens.grantedScope
    )
    let secret = try PulseOAuthStore.encode(credentials)
    // Seeds BOTH items, matching what a real prior sign-in leaves behind
    // (PulseOAuthStore.signIn writes both directly — see its own comment).
    try await writer.write(service: "de.byte.pulse.oauth", account: account, secret: secret)
    try await writer.write(service: "de.byte.pulse.oauth-pending", account: account, secret: secret)
}

/// Seeds exactly ONE service, unlike `seed(account:tokens:)` which seeds
/// both identically — needed to construct an "unpromoted pending" state
/// directly (primary and pending genuinely different) without going through
/// a real rotation.
func seedItem(service: String, account: String, tokens: ClaudeOAuthClient.TokenPair) async throws {
    let writer = KeychainWriter()
    let credentials = PulseOAuthStore.Credentials(
        accessToken: tokens.accessToken, refreshToken: tokens.refreshToken,
        expiresAt: tokens.expiresAt, grantedScope: tokens.grantedScope
    )
    try await writer.write(service: service, account: account, secret: try PulseOAuthStore.encode(credentials))
}

func readItem(service: String, account: String) async -> PulseOAuthStore.Credentials? {
    let reader = KeychainReader()
    guard let stored = try? await reader.readGenericPassword(service: service, account: account) else { return nil }
    // Round 5: `KeychainWriter.decode` FIRST, un-base64ing the wire format
    // `KeychainWriter.write` applies, THEN `PulseOAuthStore.decode` to parse
    // the JSON underneath — this helper is a second, independent reader of
    // the same items `PulseOAuthStore.load` reads, and it needs the same two
    // steps in the same order. Missing this on the first pass of the round-5
    // fix made every single scenario fail with a false "got nil", including
    // ones that had nothing to do with the length bug — caught by actually
    // running the harness after the fix, not by inspection.
    guard let secret = KeychainWriter.decode(stored) else { return nil }
    return try? PulseOAuthStore.decode(secret)
}

// ------------------------------------------------------------ Scenario 1
// Verification fails: the rotated pair must land in `-pending`, the primary
// item must stay untouched, and a FRESH store instance (simulating a relaunch
// after a crash right after the pending write) must still hand out the
// rotated pair, never the stale one with the burned refresh token.

func runVerificationFailureScenario() async {
    let account = scratchAccount("verify-fails")
    let old = pair(access: "OLD-AT", refresh: "OLD-RT", expiresIn: 60) // inside the 300s refresh window
    do { try await seed(account: account, tokens: old) } catch {
        failures.append("scenario 1: seeding failed: \(error)")
        return
    }

    let rotatedTokens = pair(access: "NEW-AT-1", refresh: "NEW-RT-1", expiresIn: 28800)
    let store = PulseOAuthStore(
        refreshOverride: { _ in rotatedTokens },
        verifyOverride: { _ in false } // the rotated pair does not check out
    )

    // B2: this is the assertion the original harness discarded entirely
    // (`_ = await store.credentials(...)`), which is exactly why a rotate()
    // that returned the unverified pair could pass all four planted defects
    // - none of them touch the return value, only the Keychain items. A pair
    // that failed verification must never reach the caller: `credentials()`
    // must keep handing out the OLD, still-valid pair.
    let returned = await store.credentials(forAccountUUID: account)
    checkEqual(returned?.accessToken, "OLD-AT", "scenario 1: a failed-verification rotation must return the OLD pair, never the unverified NEW one")

    let pendingAfter = await readItem(service: "de.byte.pulse.oauth-pending", account: account)
    let primaryAfter = await readItem(service: "de.byte.pulse.oauth", account: account)

    check(pendingAfter?.accessToken == "NEW-AT-1", "scenario 1: rotated pair must be durable in -pending even when verification fails")
    check(primaryAfter?.accessToken == "OLD-AT", "scenario 1: primary item must NOT be promoted when verification fails")

    // Simulate a relaunch: a brand new store instance, no in-memory state,
    // reading the same account. It must prefer the pending pair, not the
    // stale primary whose refresh token is already burned server-side.
    let freshStore = PulseOAuthStore(verifyOverride: { _ in true })
    let afterRelaunch = await freshStore.credentials(forAccountUUID: account)
    checkEqual(afterRelaunch?.accessToken, "NEW-AT-1", "scenario 1: a fresh store after 'relaunch' must prefer -pending over the stale primary")
}

// ------------------------------------------------------------ Scenario 2
// Verification succeeds: the rotated pair must be promoted into the primary
// item, and both items converge to the same content.

func runVerificationSuccessScenario() async {
    let account = scratchAccount("verify-ok")
    let old = pair(access: "OLD-AT-2", refresh: "OLD-RT-2", expiresIn: 60)
    do { try await seed(account: account, tokens: old) } catch {
        failures.append("scenario 2: seeding failed: \(error)")
        return
    }

    let rotatedTokens = pair(access: "NEW-AT-2", refresh: "NEW-RT-2", expiresIn: 28800)
    let store = PulseOAuthStore(
        refreshOverride: { _ in rotatedTokens },
        verifyOverride: { _ in true }
    )

    let result = await store.credentials(forAccountUUID: account)
    checkEqual(result?.accessToken, "NEW-AT-2", "scenario 2: credentials() must return the rotated pair")

    let primaryAfter = await readItem(service: "de.byte.pulse.oauth", account: account)
    let pendingAfter = await readItem(service: "de.byte.pulse.oauth-pending", account: account)
    checkEqual(primaryAfter?.accessToken, "NEW-AT-2", "scenario 2: primary item must be promoted on successful verification")
    checkEqual(pendingAfter?.accessToken, "NEW-AT-2", "scenario 2: pending item converges to the same pair")
}

// ------------------------------------------------------------ Scenario 3
// A refresh call that throws must leave the OLD pair fully intact and usable
// — a transient network failure must never strand the account.

func runRefreshFailureScenario() async {
    let account = scratchAccount("refresh-fails")
    let old = pair(access: "OLD-AT-3", refresh: "OLD-RT-3", expiresIn: 60)
    do { try await seed(account: account, tokens: old) } catch {
        failures.append("scenario 3: seeding failed: \(error)")
        return
    }

    struct Boom: Error {}
    let store = PulseOAuthStore(refreshOverride: { _ in throw Boom() })
    let result = await store.credentials(forAccountUUID: account)
    checkEqual(result?.accessToken, "OLD-AT-3", "scenario 3: a failed refresh attempt must still hand out the still-valid old pair")

    let primaryAfter = await readItem(service: "de.byte.pulse.oauth", account: account)
    checkEqual(primaryAfter?.accessToken, "OLD-AT-3", "scenario 3: primary item must be untouched by a failed refresh")
}

// ------------------------------------------------------------ Scenario 4
// A pair with plenty of time left must never be rotated at all — this is the
// "never send a token already known to be expired, and never rotate one that
// doesn't need it" half of the same rule.

func runNoRotationWhenFreshScenario() async {
    let account = scratchAccount("no-rotate")
    let fresh = pair(access: "FRESH-AT", refresh: "FRESH-RT", expiresIn: 3600) // outside the 300s window
    do { try await seed(account: account, tokens: fresh) } catch {
        failures.append("scenario 4: seeding failed: \(error)")
        return
    }

    let refreshCalledFlag = FlagBox()
    let store = PulseOAuthStore(refreshOverride: { _ in
        refreshCalledFlag.set()
        return pair(access: "SHOULD-NOT-HAPPEN", refresh: "SHOULD-NOT-HAPPEN", expiresIn: 28800)
    })
    let result = await store.credentials(forAccountUUID: account)
    checkEqual(result?.accessToken, "FRESH-AT", "scenario 4: a fresh pair must be returned unchanged")
    check(!refreshCalledFlag.value, "scenario 4: a pair outside the refresh window must never trigger a rotation")
}

// ------------------------------------------------------------ Scenario 5
// B1: a refresh call that fails with `invalid_grant` SPECIFICALLY is
// PERMANENT, never retried, and its Keychain items are actually deleted, not
// just refused in memory - so the account reads as "not connected" even
// after a relaunch.

func runDeadGrantScenario() async {
    let account = scratchAccount("dead-grant")
    let old = pair(access: "OLD-AT-5", refresh: "OLD-RT-5", expiresIn: 60)
    do { try await seed(account: account, tokens: old) } catch {
        failures.append("scenario 5: seeding failed: \(error)")
        return
    }

    let refreshCallCount = CountBox()
    let store = PulseOAuthStore(refreshOverride: { _ in
        refreshCallCount.increment()
        throw ClaudeOAuthClient.TokenEndpointError.invalidGrant
    })

    // The FIRST call still returns the still-valid (not yet expired) old
    // access token, even though the rotation attempt inside it just proved
    // the account dead - an access token outlives its refresh token, and
    // this one call's caller is not left with nothing (round 2 nit 4).
    let firstCallResult = await store.credentials(forAccountUUID: account)
    checkEqual(firstCallResult?.accessToken, "OLD-AT-5", "scenario 5: the FIRST call, mid-rotation, must still return the still-valid old access token")
    let deadAfterFirstCall = await !store.hasGrant(forAccountUUID: account)
    check(deadAfterFirstCall, "scenario 5: hasGrant must report false once invalid_grant has been seen for this account")

    // Second call on the SAME store: must not call the refresh override
    // again (the account is already known dead), and must not resurrect a
    // pair from the Keychain either.
    let secondResult = await store.credentials(forAccountUUID: account)
    check(secondResult == nil, "scenario 5: a dead account must never hand out a pair again in the same run")
    checkEqual(refreshCallCount.value, 1, "scenario 5: a dead grant must not be retried - the refresh call must happen exactly once")

    // Durable half: both Keychain items must actually be gone, so a relaunch
    // (a brand new store instance) also reads "no grant", not "expired grant"
    // - the two read differently to a user (silent forever-retry vs a visible
    // Sign in prompt).
    let primaryAfter = await readItem(service: "de.byte.pulse.oauth", account: account)
    let pendingAfter = await readItem(service: "de.byte.pulse.oauth-pending", account: account)
    check(primaryAfter == nil, "scenario 5: the primary Keychain item must be deleted for a dead grant")
    check(pendingAfter == nil, "scenario 5: the pending Keychain item must be deleted for a dead grant")

    let freshStore = PulseOAuthStore()
    let afterRelaunch = await freshStore.hasGrant(forAccountUUID: account)
    check(!afterRelaunch, "scenario 5: a fresh store after 'relaunch' must also read no grant for a dead account")
}

// ------------------------------------------------------------ Scenario 6
// Review round 2 (2026-09-08): a 400 that is NOT invalid_grant (a malformed
// body, a changed required parameter, a provider-side validation hiccup -
// anything unrelated to the refresh token itself being dead) must NOT delete
// the grant. This is the exact regression the first version of B1 had: it
// keyed "permanently dead" on ANY 400, which would have destroyed a working
// grant here.

func runNonInvalidGrant400Scenario() async {
    let account = scratchAccount("other-400")
    let old = pair(access: "OLD-AT-6", refresh: "OLD-RT-6", expiresIn: 60)
    do { try await seed(account: account, tokens: old) } catch {
        failures.append("scenario 6: seeding failed: \(error)")
        return
    }

    let store = PulseOAuthStore(refreshOverride: { _ in
        throw ClaudeOAuthClient.TokenEndpointError.other(status: 400)
    })

    let result = await store.credentials(forAccountUUID: account)
    checkEqual(result?.accessToken, "OLD-AT-6", "scenario 6: a non-invalid_grant 400 must still hand out the still-valid old pair")

    let stillHasGrant = await store.hasGrant(forAccountUUID: account)
    check(stillHasGrant, "scenario 6: a non-invalid_grant 400 must NOT mark the grant dead - hasGrant must stay true")

    let primaryAfter = await readItem(service: "de.byte.pulse.oauth", account: account)
    let pendingAfter = await readItem(service: "de.byte.pulse.oauth-pending", account: account)
    check(primaryAfter?.accessToken == "OLD-AT-6", "scenario 6: a non-invalid_grant 400 must NOT delete the primary Keychain item")
    check(pendingAfter?.accessToken == "OLD-AT-6", "scenario 6: a non-invalid_grant 400 must NOT delete the pending Keychain item")
}

// ------------------------------------------------------------ Scenario 7 (R2-B2)
// `ClaudeOAuthClient.tokenEndpointError(status:body:)` is the ONE function
// deciding whether a 400 deletes both of an account's Keychain items. Review
// round 2 (2026-09-08) found NOTHING exercised it directly: scenarios 5 and 6
// throw already-classified `TokenEndpointError` values from `refreshOverride`,
// so a defect planted directly in the classifier - drop the `status == 400`
// guard, or loosen the string compare - passed all 7 prior scenarios. This
// calls the real static function with the five cases the review specified.

func runTokenEndpointErrorScenario() {
    checkEqual(
        ClaudeOAuthClient.tokenEndpointError(
            status: 400,
            body: Data(#"{"error":"invalid_grant","error_description":"Refresh token not found or invalid"}"#.utf8)
        ),
        .invalidGrant,
        "scenario 7: a 400 with error=invalid_grant must classify as invalidGrant"
    )
    checkEqual(
        ClaudeOAuthClient.tokenEndpointError(status: 400, body: Data(#"{"error":"invalid_request"}"#.utf8)),
        .other(status: 400),
        "scenario 7: a 400 with a DIFFERENT error field must classify as other(400), never invalidGrant"
    )
    checkEqual(
        ClaudeOAuthClient.tokenEndpointError(status: 400, body: Data("<html>cloudflare</html>".utf8)),
        .other(status: 400),
        "scenario 7: a 400 with a non-JSON body must classify as other(400)"
    )
    checkEqual(
        ClaudeOAuthClient.tokenEndpointError(status: 400, body: Data()),
        .other(status: 400),
        "scenario 7: a 400 with an empty body must classify as other(400)"
    )
    checkEqual(
        ClaudeOAuthClient.tokenEndpointError(status: 500, body: Data(#"{"error":"invalid_grant"}"#.utf8)),
        .other(status: 500),
        "scenario 7: error=invalid_grant at a NON-400 status must classify as other(status), never invalidGrant"
    )
}

// ------------------------------------------------------------ Scenario 8 (R2-B1)
// An unpromoted `-pending` pair (fresher than primary, different content -
// exactly what a previously-failed-verification rotation leaves behind) must
// be verified ONCE before being served, and promoted into primary only on
// success. Round 2 found the first B2 fix only protected the ONE tick that
// ran the failed rotation: the very next call found pending fresher by
// `expiresAt`, never called `needsRefresh()`/`rotate` again (no reason to,
// pending isn't expiring soon), and served the unverified pair for its
// entire ~8h life.

func runUnpromotedPendingScenario() async {
    let oldPrimary = pair(access: "OLD-AT-8", refresh: "OLD-RT-8", expiresIn: 60)
    let unpromotedPending = pair(access: "UNVERIFIED-AT-8", refresh: "UNVERIFIED-RT-8", expiresIn: 28800)

    // Half 1: verification succeeds - must promote and serve the pair.
    let successAccount = scratchAccount("unpromoted-pending-ok")
    do {
        try await seedItem(service: "de.byte.pulse.oauth", account: successAccount, tokens: oldPrimary)
        try await seedItem(service: "de.byte.pulse.oauth-pending", account: successAccount, tokens: unpromotedPending)
    } catch {
        failures.append("scenario 8: seeding (success half) failed: \(error)")
        return
    }
    let successStore = PulseOAuthStore(verifyOverride: { _ in true })
    let successResult = await successStore.credentials(forAccountUUID: successAccount)
    checkEqual(successResult?.accessToken, "UNVERIFIED-AT-8", "scenario 8: a verified unpromoted pending pair must be served")
    let primaryAfterSuccess = await readItem(service: "de.byte.pulse.oauth", account: successAccount)
    checkEqual(primaryAfterSuccess?.accessToken, "UNVERIFIED-AT-8", "scenario 8: a verified unpromoted pending pair must be promoted into primary")

    // Half 2: verification fails - must be refused outright, and must NOT
    // promote the bad pair into primary. A separate account, so the two
    // halves' Keychain state can never interfere with each other.
    let failAccount = scratchAccount("unpromoted-pending-fails")
    do {
        try await seedItem(service: "de.byte.pulse.oauth", account: failAccount, tokens: oldPrimary)
        try await seedItem(service: "de.byte.pulse.oauth-pending", account: failAccount, tokens: unpromotedPending)
    } catch {
        failures.append("scenario 8: seeding (failure half) failed: \(error)")
        return
    }
    let failStore = PulseOAuthStore(verifyOverride: { _ in false })
    let failResult = await failStore.credentials(forAccountUUID: failAccount)
    check(failResult == nil, "scenario 8: an unpromoted pending pair that fails verification must be refused, not served")
    let primaryAfterFail = await readItem(service: "de.byte.pulse.oauth", account: failAccount)
    checkEqual(primaryAfterFail?.accessToken, "OLD-AT-8", "scenario 8: a failed verification must NOT promote the bad pair into primary")
}

// ------------------------------------------------------------ Scenario 9 (round 4)
// The human's FIRST real sign-in 400'd: `exchange`'s request body was
// missing `state`, which RFC 6749 doesn't require here (it's nominally
// authorize-time-only) but this endpoint does. Every prior round's 8
// scenarios exercised `refresh` only - none ever built an
// `authorization_code` exchange body, so the missing field shipped straight
// through nine planted-defect runs and a green build into a real human's
// first click. This calls the real, pure body-building function directly.

func runExchangeRequestBodyScenario() {
    let body = ClaudeOAuthClient.exchangeRequestBody(code: "the-code", state: "the-callback-state", verifier: "the-verifier")
    checkEqual(body.count, 6, "scenario 9: the exchange body must carry exactly 6 fields")
    checkEqual(body["state"], "the-callback-state", "scenario 9: the exchange body's state must equal the value the callback returned")
    checkEqual(body["grant_type"], "authorization_code", "scenario 9: grant_type must be authorization_code")
    checkEqual(body["code"], "the-code", "scenario 9: code must be carried through unchanged")
    checkEqual(body["client_id"], ClaudeOAuthClient.clientID, "scenario 9: client_id must be present")
    checkEqual(body["redirect_uri"], ClaudeOAuthClient.redirectURI, "scenario 9: redirect_uri must be present")
    checkEqual(body["code_verifier"], "the-verifier", "scenario 9: code_verifier must be present")
}

// ------------------------------------------------------------ Scenario 10 (R2-S1)
// A refresh call failing for a reason OTHER than invalid_grant (a retired
// client_id, a persistent 5xx - anything not proven permanent) must stop
// being retried after a bounded number of attempts, not loop every tick
// forever with the failure swallowed and no backoff.

func runBoundedRefreshFailuresScenario() async {
    let account = scratchAccount("bounded-failures")
    // Kept inside the 300s refresh window for every call: a refresh that
    // never succeeds never produces a fresher pair to stop the cycle on its
    // own, so the cap has to be what stops it.
    let stuck = pair(access: "AT-10", refresh: "RT-10", expiresIn: 60)
    do { try await seed(account: account, tokens: stuck) } catch {
        failures.append("scenario 10: seeding failed: \(error)")
        return
    }

    struct PermanentButUnclassified: Error {}
    let callCount = CountBox()
    let store = PulseOAuthStore(refreshOverride: { _ in
        callCount.increment()
        throw PermanentButUnclassified()
    })

    for _ in 0..<10 {
        _ = await store.credentials(forAccountUUID: account)
    }
    // maxConsecutiveRefreshFailures is 3, hardcoded here rather than read from
    // the type (it's a private implementation constant) - a change to the cap
    // is expected to update this assertion too.
    checkEqual(callCount.value, 3, "scenario 10: a non-invalid_grant refresh failure must stop being retried after 3 consecutive attempts")

    // Not deleted, not marked dead - just stopped asking this run.
    let stillHasGrant = await store.hasGrant(forAccountUUID: account)
    check(stillHasGrant, "scenario 10: a bounded-out refresh failure must NOT mark the grant dead")
}

// ------------------------------------------------------------ Scenario 13
// The cap from scenario 10 must be a COOLDOWN, not a stop for the life of the
// process. A Mac that sleeps or drops Wi-Fi fails 3 refreshes in a row in
// seconds; with a lifetime stop the grant then expires and the account's
// usage freezes until Pulse is relaunched (seen live: two accounts frozen for
// days). After the cooldown passes, the next call must try again and recover.

func runRefreshRetriesAfterCooldownScenario() async {
    let account = scratchAccount("cooldown-retry")
    let stuck = pair(access: "AT-13", refresh: "RT-13", expiresIn: 60)
    do { try await seed(account: account, tokens: stuck) } catch {
        failures.append("scenario 13: seeding failed: \(error)")
        return
    }

    struct Offline: Error {}
    let callCount = CountBox()
    let online = FlagBox()
    let clock = ClockBox()
    let store = PulseOAuthStore(
        refreshOverride: { _ in
            callCount.increment()
            guard online.value else { throw Offline() }
            return pair(access: "RECOVERED-AT-13", refresh: "RECOVERED-RT-13", expiresIn: 8 * 3600)
        },
        verifyOverride: { _ in true },
        now: { clock.now }
    )

    for _ in 0..<10 { _ = await store.credentials(forAccountUUID: account) }
    checkEqual(callCount.value, 3, "scenario 13: three failures in a row must pause refreshing")

    online.set()
    clock.advance(by: 60)
    _ = await store.credentials(forAccountUUID: account)
    checkEqual(callCount.value, 3, "scenario 13: refreshing must stay paused inside the cooldown")

    clock.advance(by: 30 * 60)
    let recovered = await store.credentials(forAccountUUID: account)
    checkEqual(callCount.value, 4, "scenario 13: once the cooldown passes, the next call must try the refresh again")
    checkEqual(recovered?.accessToken, "RECOVERED-AT-13", "scenario 13: the retry after the cooldown must hand out the refreshed pair")
}

// ------------------------------------------------------------ Scenario 11 (R2-S3)
// N concurrent callers racing to rotate the SAME account must trigger
// exactly ONE refresh call and end on exactly ONE consistent pair - whether
// that invariant holds because coalescing caught every caller in time, or
// because a straggler that slipped past coalescing was then refused by the
// single-spend fingerprint guard, is not asserted directly (timing-dependent
// and not worth pinning down); what matters, and IS asserted, is that the
// account never ends up split, burned, or deleted by the race.

func runConcurrentRotationScenario() async {
    let account = scratchAccount("concurrent-rotation")
    let old = pair(access: "OLD-AT-11", refresh: "OLD-RT-11", expiresIn: 60)
    do { try await seed(account: account, tokens: old) } catch {
        failures.append("scenario 11: seeding failed: \(error)")
        return
    }

    let rotateCallCount = CountBox()
    let store = PulseOAuthStore(
        refreshOverride: { _ in
            rotateCallCount.increment()
            // Widens the window a coalescing gap would need to land in, so a
            // real regression is far more likely to surface than with an
            // instant return.
            try? await Task.sleep(for: .milliseconds(50))
            return pair(access: "ROTATED-AT-11", refresh: "ROTATED-RT-11", expiresIn: 28800)
        },
        verifyOverride: { _ in true }
    )

    async let r1 = store.credentials(forAccountUUID: account)
    async let r2 = store.credentials(forAccountUUID: account)
    async let r3 = store.credentials(forAccountUUID: account)
    async let r4 = store.credentials(forAccountUUID: account)
    async let r5 = store.credentials(forAccountUUID: account)
    let results = await [r1, r2, r3, r4, r5]

    checkEqual(rotateCallCount.value, 1, "scenario 11: 5 concurrent callers for the same account must trigger exactly ONE refresh call")
    check(results.allSatisfy { $0 != nil }, "scenario 11: no concurrent caller should be starved of a usable pair")

    let primaryAfter = await readItem(service: "de.byte.pulse.oauth", account: account)
    checkEqual(primaryAfter?.accessToken, "ROTATED-AT-11", "scenario 11: the account must end up on the single rotated pair, never split, burned or deleted")
}

// ------------------------------------------------------------ Scenario 12 (round 5)
// A realistic-length payload must round-trip exactly. The write path this
// harness has used since scenario 1 was `security add-generic-password -w`
// with no trailing value (two-copy stdin prompt) - measured (round 5) to
// silently cap the stored value at exactly 128 bytes, exit 0 at every
// length. Every scenario above this one used short fake tokens
// ("NEW-AT-1", 6 characters) that never came near the cap, so all 11 passed
// while a real sign-in's Keychain write (a ~350-byte JSON blob, or a
// 1,698-byte Codex access token) silently truncated and then failed to
// parse back. Fixed by moving the write itself to `security -i`
// (interactive mode, no length cap) with the payload base64-encoded (that
// mode's own command parser word-splits on whitespace otherwise, and a real
// scope string like the one below always contains at least one space).
// This scenario uses the actual production scope string, spaces and all,
// and an access token as long as Codex's real one.

func runRealisticLengthPayloadScenario() async {
    let account = scratchAccount("realistic-length")
    let longAccessToken = String(repeating: "T", count: 1698) // Codex's real length
    let longRefreshToken = String(repeating: "R", count: 400)
    let realisticScope = "user:file_upload user:inference user:mcp_servers user:profile user:sessions:claude_code"
    let realistic = ClaudeOAuthClient.TokenPair(
        accessToken: longAccessToken, refreshToken: longRefreshToken,
        expiresAt: Date.now.addingTimeInterval(28800), grantedScope: realisticScope
    )

    do {
        try await seed(account: account, tokens: realistic)
    } catch {
        failures.append("scenario 12: seeding a realistic-length payload failed: \(error)")
        return
    }

    let readBack = await readItem(service: "de.byte.pulse.oauth", account: account)
    checkEqual(readBack?.accessToken, longAccessToken, "scenario 12: a realistic-length (1,698-byte) access token must round-trip exactly, not truncate")
    checkEqual(readBack?.refreshToken, longRefreshToken, "scenario 12: the refresh token must round-trip exactly too")
    checkEqual(readBack?.grantedScope, realisticScope, "scenario 12: a scope value containing spaces must round-trip exactly")

    // A real store read must also decode it correctly end to end, not just
    // the raw Keychain item.
    let store = PulseOAuthStore(verifyOverride: { _ in true })
    let credentials = await store.credentials(forAccountUUID: account)
    checkEqual(credentials?.accessToken, longAccessToken, "scenario 12: PulseOAuthStore.credentials must return the full-length token, not a truncated or undecodable one")
}

/// A locked counter, since the refresh override runs off-actor and Swift 6
/// won't let a plain closure mutate a captured `var` across that boundary.
final class CountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// A settable clock for the cooldown scenario.
final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date()
    func advance(by seconds: TimeInterval) { lock.lock(); current = current.addingTimeInterval(seconds); lock.unlock() }
    var now: Date { lock.lock(); defer { lock.unlock() }; return current }
}

/// A locked bool, since the refresh override runs off-actor and Swift 6
/// won't let a plain closure mutate a captured `var` across that boundary.
final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

let semaphore = DispatchSemaphore(value: 0)
Task {
    await runVerificationFailureScenario()
    await runVerificationSuccessScenario()
    await runRefreshFailureScenario()
    await runNoRotationWhenFreshScenario()
    await runDeadGrantScenario()
    await runNonInvalidGrant400Scenario()
    runTokenEndpointErrorScenario()
    await runUnpromotedPendingScenario()
    runExchangeRequestBodyScenario()
    await runBoundedRefreshFailuresScenario()
    await runRefreshRetriesAfterCooldownScenario()
    await runConcurrentRotationScenario()
    await runRealisticLengthPayloadScenario()
    semaphore.signal()
}
while semaphore.wait(timeout: .now()) == .timedOut {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}

if failures.isEmpty {
    print("ALL PASS")
} else {
    for failure in failures { print("FAIL \(failure)") }
    exit(1)
}
