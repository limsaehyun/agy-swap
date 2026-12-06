import Foundation

public enum AccountHealth: String, Sendable, Equatable {
    case ready
    case low
    case limited
    case verify
    case reauth
    case suspended
    case unknown

    public var badgeLabel: String {
        switch self {
        case .ready: return "Ready"
        case .low: return "Low"
        case .limited: return "Limited"
        case .verify: return "Verify"
        case .reauth: return "Re-login"
        case .suspended: return "Suspended"
        case .unknown: return "—"
        }
    }
}

public enum AgySwapFormatter {
    public static func health(for account: AccountSummary) -> AccountHealth {
        if account.suspended { return .suspended }
        if account.verifyRequired { return .verify }
        if account.reauthRequired { return .reauth }
        guard let pct = account.remainingPct else { return .unknown }
        if pct <= 0.01 { return .limited }
        if pct <= 30.0 { return .low }
        return .ready
    }

    public static func shortDisplayName(for account: AccountSummary) -> String {
        if let alias = account.alias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return alias
        }
        if let at = account.email.firstIndex(of: "@") {
            return String(account.email[..<at])
        }
        return account.email
    }

    public static func shortTierBadge(_ rawTier: String?) -> String? {
        guard let raw = rawTier?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let low = raw.lowercased()
        if low.contains("ultra") { return "Ultra" }
        if low.contains("pro") { return "Pro" }
        if low.contains("free") { return "Free" }
        if low.contains("enterprise") { return "Ent" }
        return raw
    }

    public static func percentageText(_ pct: Double?) -> String {
        guard let pct else { return "—" }
        let clamped = max(0, min(100, pct))
        return "\(Int(clamped.rounded()))%"
    }

    public static func menuBarTitle(
        activeAccount: AccountSummary?,
        staleCount: Int,
        compact: Bool
    ) -> String {
        guard let account = activeAccount else {
            return staleCount > 0 ? "agy !" : "agy"
        }
        let pctPart = percentageText(account.remainingPct)
        if compact {
            return staleCount > 0 ? "\(pctPart)!" : pctPart
        }
        let label = shortDisplayName(for: account)
        let clipped = label.count > 12 ? String(label.prefix(11)) + "…" : label
        let suffix = staleCount > 0 ? " !" : ""
        return "\(clipped) \(pctPart)\(suffix)"
    }

    public static func relativeResetText(isoString: String?, now: Date = Date()) -> String? {
        guard let isoString, !isoString.isEmpty else { return nil }
        guard let target = parseISO8601(isoString) else { return nil }
        let delta = Int(target.timeIntervalSince(now))
        if delta <= 0 { return "now" }
        let days = delta / 86400
        let hours = (delta % 86400) / 3600
        let minutes = (delta % 3600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    public static func relativeObservedText(isoString: String?, now: Date = Date()) -> String? {
        guard let isoString, !isoString.isEmpty else { return nil }
        guard let date = parseISO8601(isoString) else { return nil }
        let delta = max(0, Int(now.timeIntervalSince(date)))
        if delta < 60 { return "just now" }
        if delta < 3600 { return "\(delta / 60)m ago" }
        if delta < 86400 { return "\(delta / 3600)h ago" }
        return "\(delta / 86400)d ago"
    }

    public static func parseISO8601(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    public static func poolTitle(_ pool: QuotaPool) -> String {
        let group: String
        switch pool.groupID {
        case "gemini": group = "Gemini"
        case "third_party": group = "Claude / GPT"
        default: group = pool.groupName.isEmpty ? pool.groupID : pool.groupName
        }
        let win: String
        switch pool.window {
        case "5h": win = "5h"
        case "weekly": win = "7d"
        default: win = pool.name.isEmpty ? pool.window : pool.name
        }
        return "\(group) · \(win)"
    }

    public static func filterAccounts(_ accounts: [AccountSummary], query: String) -> [AccountSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return accounts }
        return accounts.filter { acc in
            acc.email.lowercased().contains(q)
                || acc.name.lowercased().contains(q)
                || (acc.alias?.lowercased().contains(q) ?? false)
                || (acc.tier?.lowercased().contains(q) ?? false)
        }
    }
}
