import AppKit
import AgySwapCore
import SwiftUI

struct PopoverContentView: View {
    @ObservedObject var viewModel: MenuBarViewModel

    var body: some View {
        VStack(spacing: 0) {
            headerSection
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            if let message = viewModel.bannerMessage {
                bannerView(message: message, isError: viewModel.bannerIsError)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }

            Divider()

            if let active = viewModel.activeAccount {
                activeQuotaCard(for: active)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                Divider()
            }

            accountsSection

            if viewModel.sessionsData.count > 0 {
                Divider()
                sessionsSection
            }

            Divider()
            footerSection
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
        }
        .frame(width: 344)
        .onAppear {
            Task { await viewModel.loadCachedState() }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor(for: viewModel.activeAccount))
                        .frame(width: 8, height: 8)

                    Text(headerTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let tier = AgySwapFormatter.shortTierBadge(viewModel.activeAccount?.tier) {
                        tierPill(tier)
                    }
                }

                Text(headerSubtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            // Auto-swap quick pill
            Button {
                Task { await viewModel.toggleAutoSwap() }
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill((viewModel.autoSwapStatus?.enabled ?? false) ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text("Auto")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity((viewModel.autoSwapStatus?.enabled ?? false) ? 0.10 : 0.05))
                )
            }
            .buttonStyle(.plain)
            .help("Toggle supervised auto-swap")

            // Manual live quota refresh
            Button {
                Task { await viewModel.refreshQuotasLive(force: false) }
            } label: {
                Group {
                    if viewModel.isRefreshingQuotas {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isRefreshingQuotas)
            .help("Refresh quotas now")
        }
    }

    private var headerTitle: String {
        if let active = viewModel.activeAccount {
            return AgySwapFormatter.shortDisplayName(for: active)
        }
        return viewModel.accounts.isEmpty ? "agy-swap" : "Not signed in"
    }

    private var headerSubtitle: String {
        if let active = viewModel.activeAccount {
            if let obs = AgySwapFormatter.relativeObservedText(isoString: active.observedAt) {
                return "\(active.email) · \(obs)"
            }
            return active.email
        }
        return viewModel.accounts.isEmpty
            ? "Add a Google account to start"
            : "\(viewModel.accounts.count) accounts saved"
    }

    // MARK: - Banner

    private func bannerView(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(isError ? .red : .accentColor)

            Text(message)
                .font(.system(size: 11))
                .foregroundColor(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 2)

            Button {
                viewModel.clearBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((isError ? Color.red : Color.accentColor).opacity(0.11))
        )
    }

    // MARK: - Active Account Quota Card

    private func activeQuotaCard(for account: AccountSummary) -> some View {
        let pools = account.displayPools
        return VStack(alignment: .leading, spacing: 8) {
            if pools.isEmpty {
                HStack {
                    Text("No cached quota snapshot yet")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Refresh") {
                        Task { await viewModel.refreshQuotasLive(force: true) }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                }
            } else {
                ForEach(pools) { pool in
                    QuotaGaugeRow(pool: pool)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    // MARK: - Accounts List

    private var accountsSection: some View {
        VStack(spacing: 0) {
            if viewModel.accounts.count >= 5 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    TextField("Filter accounts…", text: $viewModel.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !viewModel.searchQuery.isEmpty {
                        Button {
                            viewModel.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }

            if viewModel.accounts.isEmpty {
                emptyAccountsView
            } else if viewModel.filteredAccounts.isEmpty {
                Text("No matching accounts")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(viewModel.filteredAccounts) { account in
                            AccountRowView(
                                account: account,
                                isSwitching: viewModel.switchingTarget == account.email,
                                isAnySwitching: viewModel.switchingTarget != nil,
                                onSelect: {
                                    Task { await viewModel.switchToAccount(account) }
                                },
                                onVerify: {
                                    Task { await viewModel.openVerification(for: account) }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 240)
            }
        }
    }

    private var emptyAccountsView: some View {
        VStack(spacing: 8) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 24, weight: .light))
                .foregroundColor(.secondary)
            Text("No accounts registered")
                .font(.system(size: 12, weight: .medium))
            Text("Sign in via Terminal to manage quotas and switch seamlessly.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Button {
                viewModel.openInTerminal(subcommand: "add")
            } label: {
                Text("Add Account…")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    // MARK: - Active Sessions & Stale Detection

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    viewModel.showSessionsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.showSessionsExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 10)

                    Text("Active agy Sessions")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)

                    Text("\(viewModel.sessionsData.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))

                    Spacer()

                    if viewModel.staleSessionCount > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                            Text("\(viewModel.staleSessionCount) stale")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if viewModel.showSessionsExpanded {
                VStack(spacing: 4) {
                    ForEach(viewModel.sessionsData.sessions.prefix(6)) { session in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(session.stale ? Color.orange : (session.autoSwap ? Color.green : Color.secondary.opacity(0.5)))
                                .frame(width: 6, height: 6)

                            Text(session.project ?? "PID \(session.pid)")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)

                            if let email = session.email, !email.isEmpty {
                                Text(email.split(separator: "@").first.map(String.init) ?? email)
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            if session.stale {
                                Text("STALE")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.orange)
                            } else if session.autoSwap {
                                Text("AUTO")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.green)
                            }

                            Text("pid \(session.pid)")
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(session.stale ? Color.orange.opacity(0.08) : Color.primary.opacity(0.035))
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 6) {
            FooterButton(
                title: "Next Ready",
                systemImage: "forward.end.fill",
                isLoading: viewModel.switchingTarget == "__next__",
                disabled: viewModel.accounts.count < 2 || viewModel.switchingTarget != nil
            ) {
                Task { await viewModel.switchNextReady() }
            }

            FooterButton(title: "Add", systemImage: "plus") {
                viewModel.openInTerminal(subcommand: "add")
            }

            FooterButton(title: "TUI", systemImage: "terminal") {
                viewModel.openInTerminal()
            }

            Spacer(minLength: 4)

            Menu {
                Toggle("Compact Menu Bar", isOn: $viewModel.compactMenuBar)
                Toggle("Reload IDE on Switch", isOn: $viewModel.reloadIDEOnSwitch)
                Divider()
                Button("Force Refresh All Quotas") {
                    Task { await viewModel.refreshQuotasLive(force: true) }
                }
                Button("Open agy-swap Doctor") {
                    viewModel.openInTerminal(subcommand: "doctor")
                }
                Divider()
                Button("Quit agy-swap Menu Bar") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Preferences & Quit")
        }
    }

    // MARK: - Helpers

    private func tierPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
    }

    private func statusDotColor(for account: AccountSummary?) -> Color {
        guard let account else { return .secondary }
        return colorForHealth(AgySwapFormatter.health(for: account))
    }
}

// MARK: - Subviews

private struct QuotaGaugeRow: View {
    let pool: QuotaPool

    var body: some View {
        let fraction = max(0, min(1, pool.remainingPct / 100.0))
        let color = gaugeColor(for: pool.remainingPct)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(AgySwapFormatter.poolTitle(pool))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.primary)

                Spacer()

                if let reset = AgySwapFormatter.relativeResetText(isoString: pool.resetAt) {
                    Text("resets \(reset)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }

                Text(AgySwapFormatter.percentageText(pool.remainingPct))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(color)
                    .frame(width: 34, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(color)
                        .frame(width: max(fraction > 0 ? 4 : 0, geo.size.width * fraction))
                }
            }
            .frame(height: 4.5)
        }
    }

    private func gaugeColor(for pct: Double) -> Color {
        if pct <= 10 { return .red }
        if pct <= 30 { return .orange }
        return .green
    }
}

private final class HoverState: ObservableObject {
    @Published var isHovered = false
}

private struct AccountRowView: View {
    let account: AccountSummary
    let isSwitching: Bool
    let isAnySwitching: Bool
    let onSelect: () -> Void
    let onVerify: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        let health = AgySwapFormatter.health(for: account)
        let color = colorForHealth(health)

        HStack(spacing: 8) {
            // Active indicator
            Group {
                if isSwitching {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.65)
                } else if account.active {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.accentColor)
                } else {
                    Circle()
                        .fill(color.opacity(0.85))
                        .frame(width: 7, height: 7)
                }
            }
            .frame(width: 16, alignment: .center)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 4) {
                    Text(AgySwapFormatter.shortDisplayName(for: account))
                        .font(.system(size: 12, weight: account.active ? .semibold : .regular))
                        .lineLimit(1)

                    if account.protected {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }

                    if let tier = AgySwapFormatter.shortTierBadge(account.tier) {
                        Text(tier)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 0.5)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                }

                if account.alias != nil {
                    Text(account.email)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else if let reset = AgySwapFormatter.relativeResetText(isoString: account.earliestResetAt),
                          health == .limited || health == .low {
                    Text("resets in \(reset)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
            }

            Spacer(minLength: 4)

            if health == .verify {
                Button("Verify") {
                    onVerify()
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.orange)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.orange.opacity(0.14)))
                .buttonStyle(.plain)
            } else if health == .reauth || health == .suspended {
                Text(health.badgeLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.13)))
            } else {
                compactPoolSummary(color: color)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(backgroundColor)
        )
        .contentShape(Rectangle())
        .onHover { hover.isHovered = $0 }
        .onTapGesture {
            guard !account.active, !isAnySwitching, !account.suspended else { return }
            onSelect()
        }
    }

    private var backgroundColor: Color {
        if hover.isHovered && !account.active && !account.suspended {
            return Color.primary.opacity(0.08)
        }
        if account.active {
            return Color.accentColor.opacity(0.10)
        }
        return Color.clear
    }

    @ViewBuilder
    private func compactPoolSummary(color: Color) -> some View {
        let gem = account.tightestPool(groupID: "gemini")
        let claude = account.tightestPool(groupID: "third_party")

        if gem != nil || claude != nil {
            HStack(spacing: 6) {
                if let g = gem {
                    miniPoolChip(prefix: "G", pct: g.remainingPct)
                }
                if let c = claude {
                    miniPoolChip(prefix: "C", pct: c.remainingPct)
                }
            }
        } else {
            Text(AgySwapFormatter.percentageText(account.remainingPct))
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(color)
        }
    }

    private func miniPoolChip(prefix: String, pct: Double) -> some View {
        let chipColor: Color = pct <= 0.01 ? .red : (pct <= 30 ? .orange : .green)
        return HStack(spacing: 2) {
            Text(prefix)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(.secondary)
            Text(AgySwapFormatter.percentageText(pct))
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(chipColor)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}

private struct FooterButton: View {
    let title: String
    let systemImage: String
    var isLoading: Bool = false
    var disabled: Bool = false
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundColor(disabled ? .secondary.opacity(0.5) : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hover.isHovered && !disabled ? Color.primary.opacity(0.09) : Color.primary.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hover.isHovered = $0 }
    }
}

private func colorForHealth(_ health: AccountHealth) -> Color {
    switch health {
    case .ready: return .green
    case .low, .verify: return .orange
    case .limited, .reauth, .suspended: return .red
    case .unknown: return .secondary
    }
}
