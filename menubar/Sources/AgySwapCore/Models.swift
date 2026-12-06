import Foundation

// MARK: - Universal CLI Envelope

public struct CLIEnvelope<T: Decodable & Sendable>: Decodable, Sendable {
    public let schemaVersion: Int
    public let command: String
    public let ok: Bool
    public let data: T?
    public let warnings: [String]?
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case command
        case ok
        case data
        case warnings
        case error
    }
}

// MARK: - Accounts & Quota

public struct AccountListData: Decodable, Sendable {
    public let active: String
    public let count: Int
    public let accounts: [AccountSummary]

    public init(active: String = "", count: Int = 0, accounts: [AccountSummary] = []) {
        self.active = active
        self.count = count
        self.accounts = accounts
    }
}

public struct QuotaPool: Decodable, Sendable, Identifiable, Equatable {
    public let groupID: String
    public let groupName: String
    public let id: String
    public let name: String
    public let window: String
    public let remainingFraction: Double
    public let remainingPct: Double
    public let resetAt: String?

    enum CodingKeys: String, CodingKey {
        case groupID = "group_id"
        case groupName = "group_name"
        case id
        case name
        case window
        case remainingFraction = "remaining_fraction"
        case remainingPct = "remaining_pct"
        case resetAt = "reset_at"
    }

    public init(
        groupID: String,
        groupName: String,
        id: String,
        name: String,
        window: String,
        remainingFraction: Double,
        remainingPct: Double,
        resetAt: String?
    ) {
        self.groupID = groupID
        self.groupName = groupName
        self.id = id
        self.name = name
        self.window = window
        self.remainingFraction = remainingFraction
        self.remainingPct = remainingPct
        self.resetAt = resetAt
    }
}

public struct AccountSummary: Decodable, Sendable, Identifiable, Equatable {
    public var id: String { email }

    public let slot: Int
    public let email: String
    public let name: String
    public let alias: String?
    public let tier: String?
    public let active: Bool
    public let protected: Bool
    public let suspended: Bool
    public let verifyRequired: Bool
    public let reauthRequired: Bool
    public let status: String
    public let remainingPct: Double?
    public let limitingPool: String?
    public let earliestResetAt: String?
    public let observedAt: String?
    public let pools: [QuotaPool]

    enum CodingKeys: String, CodingKey {
        case slot
        case email
        case name
        case alias
        case tier
        case active
        case protected
        case suspended
        case verifyRequired = "verify_required"
        case reauthRequired = "reauth_required"
        case status
        case remainingPct = "remaining_pct"
        case limitingPool = "limiting_pool"
        case earliestResetAt = "earliest_reset_at"
        case observedAt = "observed_at"
        case pools
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = try c.decodeIfPresent(Int.self, forKey: .slot) ?? 0
        email = try c.decode(String.self, forKey: .email)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        alias = try c.decodeIfPresent(String.self, forKey: .alias)
        tier = try c.decodeIfPresent(String.self, forKey: .tier)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        protected = try c.decodeIfPresent(Bool.self, forKey: .protected) ?? false
        suspended = try c.decodeIfPresent(Bool.self, forKey: .suspended) ?? false
        verifyRequired = try c.decodeIfPresent(Bool.self, forKey: .verifyRequired) ?? false
        reauthRequired = try c.decodeIfPresent(Bool.self, forKey: .reauthRequired) ?? false
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        remainingPct = try c.decodeIfPresent(Double.self, forKey: .remainingPct)
        limitingPool = try c.decodeIfPresent(String.self, forKey: .limitingPool)
        earliestResetAt = try c.decodeIfPresent(String.self, forKey: .earliestResetAt)
        observedAt = try c.decodeIfPresent(String.self, forKey: .observedAt)
        pools = try c.decodeIfPresent([QuotaPool].self, forKey: .pools) ?? []
    }

    public init(
        slot: Int,
        email: String,
        name: String = "",
        alias: String? = nil,
        tier: String? = nil,
        active: Bool = false,
        protected: Bool = false,
        suspended: Bool = false,
        verifyRequired: Bool = false,
        reauthRequired: Bool = false,
        status: String = "",
        remainingPct: Double? = nil,
        limitingPool: String? = nil,
        earliestResetAt: String? = nil,
        observedAt: String? = nil,
        pools: [QuotaPool] = []
    ) {
        self.slot = slot
        self.email = email
        self.name = name
        self.alias = alias
        self.tier = tier
        self.active = active
        self.protected = protected
        self.suspended = suspended
        self.verifyRequired = verifyRequired
        self.reauthRequired = reauthRequired
        self.status = status
        self.remainingPct = remainingPct
        self.limitingPool = limitingPool
        self.earliestResetAt = earliestResetAt
        self.observedAt = observedAt
        self.pools = pools
    }

    /// Tightest quota pool for a given group ("gemini" or "third_party").
    public func tightestPool(groupID: String) -> QuotaPool? {
        pools
            .filter { $0.groupID == groupID }
            .min(by: { $0.remainingPct < $1.remainingPct })
    }

    /// Pools grouped in a stable display order (Gemini first, then Claude/GPT, then others).
    public var displayPools: [QuotaPool] {
        let rank: (String) -> Int = { group in
            switch group {
            case "gemini": return 0
            case "third_party": return 1
            default: return 2
            }
        }
        return pools
            .filter { $0.groupID != "argon" }
            .sorted { lhs, rhs in
                let rl = rank(lhs.groupID)
                let rr = rank(rhs.groupID)
                if rl != rr { return rl < rr }
                if lhs.window != rhs.window { return lhs.window == "5h" }
                return lhs.id < rhs.id
            }
    }
}

// MARK: - Status (handles all 3 CLI shapes)

public struct StatusData: Decodable, Sendable {
    public let loggedIn: Bool
    public let managed: Bool
    public let active: AccountSummary?
    public let activeEmail: String?
    public let totalAccounts: Int

    enum CodingKeys: String, CodingKey {
        case loggedIn = "logged_in"
        case managed
        case active
        case activeEmail = "active_email"
        case totalAccounts = "total_accounts"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        loggedIn = try c.decodeIfPresent(Bool.self, forKey: .loggedIn) ?? false
        managed = try c.decodeIfPresent(Bool.self, forKey: .managed) ?? false
        active = try c.decodeIfPresent(AccountSummary.self, forKey: .active)
        activeEmail = try c.decodeIfPresent(String.self, forKey: .activeEmail)
        totalAccounts = try c.decodeIfPresent(Int.self, forKey: .totalAccounts) ?? 0
    }
}

// MARK: - Switch / Next

public struct SwitchData: Decodable, Sendable {
    public let switched: Bool
    public let from: String
    public let to: String
    public let name: String?
    public let reloadMode: String?

    enum CodingKeys: String, CodingKey {
        case switched
        case from
        case to
        case name
        case reloadMode = "reload_mode"
    }
}

public struct NextData: Decodable, Sendable {
    public let switched: Bool
    public let from: String
    public let to: String
    public let family: String?
    public let remainingPct: Double?
    public let reasons: [String]
    public let reloadMode: String?

    enum CodingKeys: String, CodingKey {
        case switched
        case from
        case to
        case family
        case remainingPct = "remaining_pct"
        case reasons
        case reloadMode = "reload_mode"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switched = try c.decodeIfPresent(Bool.self, forKey: .switched) ?? false
        from = try c.decodeIfPresent(String.self, forKey: .from) ?? ""
        to = try c.decodeIfPresent(String.self, forKey: .to) ?? ""
        family = try c.decodeIfPresent(String.self, forKey: .family)
        remainingPct = try c.decodeIfPresent(Double.self, forKey: .remainingPct)
        reasons = try c.decodeIfPresent([String].self, forKey: .reasons) ?? []
        reloadMode = try c.decodeIfPresent(String.self, forKey: .reloadMode)
    }
}

// MARK: - Auto-Swap Status & Sessions

public struct AutoSwapStatusData: Decodable, Sendable {
    public let enabled: Bool
    public let mode: String
    public let handoffMode: String
    public let circuitOpen: Bool
    public let circuitReason: String
    public let swaps1h: Int
    public let maxSwapsPerHour: Int
    public let swaps24h: Int
    public let maxSwapsPerDay: Int
    public let activeSessions: Int
    public let supervisedSessions: Int
    public let protectedAccounts: [String]
    public let suspendedAccounts: [String]

    enum CodingKeys: String, CodingKey {
        case enabled
        case mode
        case handoffMode = "handoff_mode"
        case circuitOpen = "circuit_open"
        case circuitReason = "circuit_reason"
        case swaps1h = "swaps_1h"
        case maxSwapsPerHour = "max_swaps_per_hour"
        case swaps24h = "swaps_24h"
        case maxSwapsPerDay = "max_swaps_per_day"
        case activeSessions = "active_sessions"
        case supervisedSessions = "supervised_sessions"
        case protectedAccounts = "protected_accounts"
        case suspendedAccounts = "suspended_accounts"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "turn-boundary"
        handoffMode = try c.decodeIfPresent(String.self, forKey: .handoffMode) ?? "clean-summary"
        circuitOpen = try c.decodeIfPresent(Bool.self, forKey: .circuitOpen) ?? false
        circuitReason = try c.decodeIfPresent(String.self, forKey: .circuitReason) ?? ""
        swaps1h = try c.decodeIfPresent(Int.self, forKey: .swaps1h) ?? 0
        maxSwapsPerHour = try c.decodeIfPresent(Int.self, forKey: .maxSwapsPerHour) ?? 0
        swaps24h = try c.decodeIfPresent(Int.self, forKey: .swaps24h) ?? 0
        maxSwapsPerDay = try c.decodeIfPresent(Int.self, forKey: .maxSwapsPerDay) ?? 0
        activeSessions = try c.decodeIfPresent(Int.self, forKey: .activeSessions) ?? 0
        supervisedSessions = try c.decodeIfPresent(Int.self, forKey: .supervisedSessions) ?? 0
        protectedAccounts = try c.decodeIfPresent([String].self, forKey: .protectedAccounts) ?? []
        suspendedAccounts = try c.decodeIfPresent([String].self, forKey: .suspendedAccounts) ?? []
    }
}

public struct AutoSwapToggleData: Decodable, Sendable {
    public let enabled: Bool
    public let handoffMode: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case handoffMode = "handoff_mode"
    }
}

public struct SupervisedSession: Decodable, Sendable, Identifiable, Equatable {
    public var id: Int { pid }

    public let pid: Int
    public let supervisorPID: Int?
    public let tty: String?
    public let cwd: String?
    public let project: String?
    public let email: String?
    public let stale: Bool
    public let autoSwap: Bool
    public let swapCount: Int
    public let startedAt: String?
    public let isHub: Bool

    enum CodingKeys: String, CodingKey {
        case pid
        case supervisorPID = "supervisor_pid"
        case tty
        case cwd
        case project
        case email
        case stale
        case autoSwap = "auto_swap"
        case swapCount = "swap_count"
        case startedAt = "started_at"
        case isHub = "is_hub"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pid = try c.decode(Int.self, forKey: .pid)
        supervisorPID = try c.decodeIfPresent(Int.self, forKey: .supervisorPID)
        tty = try c.decodeIfPresent(String.self, forKey: .tty)
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false
        autoSwap = try c.decodeIfPresent(Bool.self, forKey: .autoSwap) ?? false
        swapCount = try c.decodeIfPresent(Int.self, forKey: .swapCount) ?? 0
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        isHub = try c.decodeIfPresent(Bool.self, forKey: .isHub) ?? false
    }
}

public struct AutoSwapSessionsData: Decodable, Sendable {
    public let sessions: [SupervisedSession]
    public let count: Int
    public let autoCount: Int
    public let staleCount: Int

    enum CodingKeys: String, CodingKey {
        case sessions
        case count
        case autoCount = "auto_count"
        case staleCount = "stale_count"
    }

    public init(
        sessions: [SupervisedSession] = [],
        count: Int = 0,
        autoCount: Int = 0,
        staleCount: Int = 0
    ) {
        self.sessions = sessions
        self.count = count
        self.autoCount = autoCount
        self.staleCount = staleCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try c.decodeIfPresent([SupervisedSession].self, forKey: .sessions) ?? []
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? sessions.count
        autoCount = try c.decodeIfPresent(Int.self, forKey: .autoCount) ?? 0
        staleCount = try c.decodeIfPresent(Int.self, forKey: .staleCount) ?? 0
    }
}

// MARK: - Doctor

public struct DoctorCheck: Decodable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let status: String
    public let message: String
}

public struct DoctorData: Decodable, Sendable {
    public let healthy: Bool
    public let checks: [DoctorCheck]
}

// MARK: - Decoding Helpers

public enum AgySwapDecodeError: Error, LocalizedError, Equatable {
    case emptyOutput
    case invalidJSON(String)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyOutput:
            return "agy-swap returned empty output"
        case .invalidJSON(let detail):
            return "Failed to parse agy-swap output: \(detail)"
        case .commandFailed(let message):
            return message
        }
    }
}

public enum AgySwapParser {
    public static func decodeEnvelope<T: Decodable & Sendable>(
        _ type: T.Type,
        from data: Data,
        allowDataOnFailure: Bool = false
    ) throws -> CLIEnvelope<T> {
        let trimmed = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty, let cleanData = trimmed.data(using: .utf8) else {
            throw AgySwapDecodeError.emptyOutput
        }
        let envelope: CLIEnvelope<T>
        do {
            envelope = try JSONDecoder().decode(CLIEnvelope<T>.self, from: cleanData)
        } catch {
            throw AgySwapDecodeError.invalidJSON(error.localizedDescription)
        }
        if !envelope.ok && !allowDataOnFailure {
            throw AgySwapDecodeError.commandFailed(envelope.error ?? "Command failed")
        }
        return envelope
    }
}
