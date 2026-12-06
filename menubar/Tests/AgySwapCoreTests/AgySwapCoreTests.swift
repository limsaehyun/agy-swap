import AgySwapCore
import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(description: message)
    }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "") throws {
    if actual != expected {
        throw TestFailure(description: "\(message) expected=\(expected) actual=\(actual)")
    }
}

@main
struct AgySwapCoreSelfTest {
    static func main() async {
        let tests: [(String, () async throws -> Void)] = [
            ("DecodesAccountListWithNullableRemainingPctAndPools", testDecodesAccountList),
            ("DecodesAutoSwapStatusWithNullSlices", testDecodesAutoSwapStatusWithNullSlices),
            ("DecodesSessionsWithStaleFlag", testDecodesSessionsWithStaleFlag),
            ("DecodesAllThreeStatusShapes", testDecodesAllThreeStatusShapes),
            ("DecodesDoctorUnhealthyEnvelope", testDecodesDoctorUnhealthyEnvelope),
            ("ErrorEnvelopesAndEmptyOutput", testErrorEnvelopesAndEmptyOutput),
            ("MenuBarTitleAndFormatters", testMenuBarTitleAndFormatters),
            ("ClientUsesReadOnlyEnvForCachedListAndMutableForSwitch", testClientReadOnlyVsMutable)
        ]

        var failures = 0
        for (name, fn) in tests {
            do {
                try await fn()
                print("PASS  \(name)")
            } catch {
                failures += 1
                fputs("FAIL  \(name): \(error)\n", stderr)
            }
        }
        print("\nRan \(tests.count) tests, \(failures) failed.")
        exit(failures == 0 ? 0 : 1)
    }

    static func testDecodesAccountList() async throws {
        let json = """
        {
          "schema_version": 1,
          "command": "list",
          "ok": true,
          "data": {
            "active": "pro@gmail.com",
            "count": 2,
            "accounts": [
              {
                "slot": 1,
                "email": "pro@gmail.com",
                "name": "Pro User",
                "alias": "main",
                "tier": "Google AI Pro",
                "active": true,
                "protected": true,
                "status": "[Pro] Ready",
                "remaining_pct": 72.5,
                "limiting_pool": "Gemini",
                "earliest_reset_at": "2026-12-06T12:00:00Z",
                "observed_at": "2026-12-06T08:00:00Z",
                "pools": [
                  {
                    "group_id": "third_party",
                    "group_name": "Claude and GPT models",
                    "id": "claude-5h",
                    "name": "5-Hour",
                    "window": "5h",
                    "remaining_fraction": 0.9,
                    "remaining_pct": 90.0,
                    "reset_at": "2026-12-06T13:00:00Z"
                  },
                  {
                    "group_id": "gemini",
                    "group_name": "Gemini models",
                    "id": "gemini-5h",
                    "name": "5-Hour",
                    "window": "5h",
                    "remaining_fraction": 0.725,
                    "remaining_pct": 72.5,
                    "reset_at": "2026-12-06T12:00:00Z"
                  }
                ]
              },
              {
                "slot": 2,
                "email": "fresh@gmail.com",
                "name": "Fresh User",
                "active": false,
                "verify_required": true,
                "status": "Verify required",
                "remaining_pct": null
              }
            ]
          }
        }
        """
        let env = try AgySwapParser.decodeEnvelope(AccountListData.self, from: Data(json.utf8))
        try expect(env.ok, "env.ok")
        guard let data = env.data else { throw TestFailure(description: "missing data") }
        try expectEqual(data.count, 2, "count")
        try expectEqual(data.accounts[0].alias, "main", "alias")
        try expect(data.accounts[0].protected, "protected")
        try expectEqual(data.accounts[0].displayPools.first?.groupID, "gemini", "gemini first")
        try expect(data.accounts[1].remainingPct == nil, "nullable remaining_pct")
        try expectEqual(AgySwapFormatter.health(for: data.accounts[0]), .ready, "health ready")
        try expectEqual(AgySwapFormatter.health(for: data.accounts[1]), .verify, "health verify")
        try expectEqual(AgySwapFormatter.shortTierBadge(data.accounts[0].tier), "Pro", "tier badge")
    }

    static func testDecodesAutoSwapStatusWithNullSlices() async throws {
        let json = """
        {
          "schema_version": 1,
          "command": "auto-swap status",
          "ok": true,
          "data": {
            "enabled": true,
            "mode": "turn-boundary",
            "handoff_mode": "clean-summary",
            "circuit_open": false,
            "circuit_reason": "",
            "swaps_1h": 1,
            "max_swaps_per_hour": 2,
            "swaps_24h": 3,
            "max_swaps_per_day": 6,
            "active_sessions": 4,
            "supervised_sessions": 2,
            "protected_accounts": null,
            "suspended_accounts": null
          }
        }
        """
        let env = try AgySwapParser.decodeEnvelope(AutoSwapStatusData.self, from: Data(json.utf8))
        guard let data = env.data else { throw TestFailure(description: "missing auto-swap data") }
        try expect(data.enabled, "enabled")
        try expect(data.protectedAccounts.isEmpty, "protectedAccounts empty")
        try expect(data.suspendedAccounts.isEmpty, "suspendedAccounts empty")
    }

    static func testDecodesSessionsWithStaleFlag() async throws {
        let json = """
        {
          "schema_version": 1,
          "command": "auto-swap sessions",
          "ok": true,
          "data": {
            "sessions": [
              {"pid": 100, "tty": "??", "project": "kairos", "email": "old@gmail.com", "stale": true, "auto_swap": false, "swap_count": 0},
              {"pid": 200, "tty": "ttys001", "project": "knou", "auto_swap": true, "swap_count": 1}
            ],
            "count": 2,
            "auto_count": 1,
            "stale_count": 1
          }
        }
        """
        let env = try AgySwapParser.decodeEnvelope(AutoSwapSessionsData.self, from: Data(json.utf8))
        guard let data = env.data else { throw TestFailure(description: "missing sessions data") }
        try expectEqual(data.staleCount, 1, "staleCount")
        try expect(data.sessions[0].stale, "session 0 stale")
        try expect(!data.sessions[1].stale, "session 1 fresh")
    }

    static func testDecodesAllThreeStatusShapes() async throws {
        let loggedOut = #"{"schema_version":1,"command":"status","ok":true,"data":{"logged_in":false,"active":null}}"#
        let managed = #"{"schema_version":1,"command":"status","ok":true,"data":{"logged_in":true,"managed":true,"active":{"slot":1,"email":"a@b.com","name":"A","active":true,"status":"Ready","remaining_pct":50},"total_accounts":1}}"#
        let unmanaged = #"{"schema_version":1,"command":"status","ok":true,"data":{"logged_in":true,"managed":false,"active_email":"u@b.com","total_accounts":1}}"#

        guard let d1 = try AgySwapParser.decodeEnvelope(StatusData.self, from: Data(loggedOut.utf8)).data,
              let d2 = try AgySwapParser.decodeEnvelope(StatusData.self, from: Data(managed.utf8)).data,
              let d3 = try AgySwapParser.decodeEnvelope(StatusData.self, from: Data(unmanaged.utf8)).data else {
            throw TestFailure(description: "status shapes missing data")
        }
        try expect(!d1.loggedIn && d1.active == nil, "logged out shape")
        try expect(d2.loggedIn && d2.managed && d2.active?.email == "a@b.com", "managed shape")
        try expect(d3.loggedIn && !d3.managed && d3.activeEmail == "u@b.com", "unmanaged shape")
    }

    static func testDecodesDoctorUnhealthyEnvelope() async throws {
        let json = #"{"schema_version":1,"command":"doctor","ok":false,"data":{"healthy":false,"checks":[{"name":"vault","status":"error","message":"corrupt"}]}}"#
        let env = try AgySwapParser.decodeEnvelope(DoctorData.self, from: Data(json.utf8), allowDataOnFailure: true)
        try expect(!env.ok, "ok false")
        try expectEqual(env.data?.healthy, false, "healthy false")
        try expectEqual(env.data?.checks.first?.status, "error", "error status")
    }

    static func testErrorEnvelopesAndEmptyOutput() async throws {
        do {
            _ = try AgySwapParser.decodeEnvelope(AccountListData.self, from: Data())
            throw TestFailure(description: "empty output should throw")
        } catch let err as AgySwapDecodeError {
            try expectEqual(err, .emptyOutput, "emptyOutput error")
        }
        let failJSON = #"{"schema_version":1,"command":"next","ok":false,"error":"no eligible account"}"#
        do {
            _ = try AgySwapParser.decodeEnvelope(NextData.self, from: Data(failJSON.utf8))
            throw TestFailure(description: "ok:false should throw")
        } catch let err as AgySwapDecodeError {
            try expectEqual(err, .commandFailed("no eligible account"), "commandFailed error")
        }
    }

    static func testMenuBarTitleAndFormatters() async throws {
        let acc = AccountSummary(slot: 1, email: "sh0071001@gmail.com", active: true, remainingPct: 83.6)
        try expectEqual(AgySwapFormatter.menuBarTitle(activeAccount: acc, staleCount: 0, compact: false), "sh0071001 84%", "standard title")
        try expectEqual(AgySwapFormatter.menuBarTitle(activeAccount: acc, staleCount: 2, compact: false), "sh0071001 84%", "no warning bang in bar title")
        try expectEqual(AgySwapFormatter.menuBarTitle(activeAccount: acc, staleCount: 0, compact: true), "84%", "compact title")
        try expectEqual(AgySwapFormatter.menuBarTitle(activeAccount: nil, staleCount: 2, compact: false), "agy", "empty account title")

        guard let now = AgySwapFormatter.parseISO8601("2026-12-06T08:00:00Z") else {
            throw TestFailure(description: "parseISO8601 failed")
        }
        try expectEqual(AgySwapFormatter.relativeResetText(isoString: "2026-12-06T10:15:00Z", now: now), "2h 15m", "hours+mins")
        try expectEqual(AgySwapFormatter.relativeResetText(isoString: "2026-12-08T11:00:00Z", now: now), "2d 3h", "days+hours")
    }

    static func testClientReadOnlyVsMutable() async throws {
        final class MockExecutor: AgySwapExecuting, @unchecked Sendable {
            var recorded: [(args: [String], readOnly: Bool)] = []
            func resolveBinaryPath() -> String? { "/usr/local/bin/agy-swap" }
            func run(arguments: [String], readOnly: Bool, timeout: TimeInterval) async throws -> CLIExecutionResult {
                recorded.append((arguments, readOnly))
                if arguments.first == "list" {
                    let payload = #"{"schema_version":1,"command":"list","ok":true,"data":{"active":"","count":0,"accounts":[]}}"#
                    return CLIExecutionResult(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
                }
                let payload = #"{"schema_version":1,"command":"switch","ok":true,"data":{"switched":true,"from":"a@b.com","to":"c@b.com","reload_mode":"manual"}}"#
                return CLIExecutionResult(exitCode: 0, stdout: Data(payload.utf8), stderr: Data())
            }
        }
        let mock = MockExecutor()
        let client = AgySwapClient(executor: mock)
        _ = try await client.fetchAccountsCached()
        _ = try await client.switchAccount(target: "c@b.com", reloadIDE: false)

        try expectEqual(mock.recorded.count, 2, "call count")
        try expectEqual(mock.recorded[0].args, ["list", "--json"], "list args")
        try expect(mock.recorded[0].readOnly, "list must be readOnly")
        try expectEqual(mock.recorded[1].args, ["switch", "c@b.com", "--json", "--no-restart-ide"], "switch args")
        try expect(!mock.recorded[1].readOnly, "switch must not be readOnly")
    }
}
