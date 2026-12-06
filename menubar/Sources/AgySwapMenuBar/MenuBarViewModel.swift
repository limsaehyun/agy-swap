import AppKit
import AgySwapCore
import Foundation
import SwiftUI

@MainActor
final class MenuBarViewModel: ObservableObject {
    @Published var accounts: [AccountSummary] = []
    @Published var activeEmail: String = ""
    @Published var autoSwapStatus: AutoSwapStatusData?
    @Published var sessionsData: AutoSwapSessionsData = AutoSwapSessionsData()
    @Published var searchQuery: String = ""
    @Published var isRefreshingQuotas: Bool = false
    @Published var isLoadingCache: Bool = false
    @Published var switchingTarget: String?
    @Published var bannerMessage: String?
    @Published var bannerIsError: Bool = false
    @Published var lastUpdatedAt: Date?
    @Published var showSessionsExpanded: Bool = false
    @Published var compactMenuBar: Bool {
        didSet { UserDefaults.standard.set(compactMenuBar, forKey: "agySwap.compactMenuBar") }
    }
    @Published var reloadIDEOnSwitch: Bool {
        didSet { UserDefaults.standard.set(reloadIDEOnSwitch, forKey: "agySwap.reloadIDEOnSwitch") }
    }

    private let client: AgySwapClient
    private var pollTimer: Timer?
    private var watchers: [DirectoryWatcher] = []
    private var debounceTask: Task<Void, Never>?
    private var bannerClearTask: Task<Void, Never>?

    init(client: AgySwapClient = AgySwapClient()) {
        self.client = client
        self.compactMenuBar = UserDefaults.standard.bool(forKey: "agySwap.compactMenuBar")
        self.reloadIDEOnSwitch = UserDefaults.standard.bool(forKey: "agySwap.reloadIDEOnSwitch")
        startMonitoring()
        Task { await loadCachedState() }
    }

    var activeAccount: AccountSummary? {
        if let active = accounts.first(where: { $0.active }) {
            return active
        }
        if !activeEmail.isEmpty {
            return accounts.first(where: { $0.email.caseInsensitiveCompare(activeEmail) == .orderedSame })
        }
        return nil
    }

    var filteredAccounts: [AccountSummary] {
        AgySwapFormatter.filterAccounts(accounts, query: searchQuery)
    }

    var staleSessionCount: Int {
        sessionsData.staleCount
    }

    var menuBarTitle: String {
        AgySwapFormatter.menuBarTitle(
            activeAccount: activeAccount,
            staleCount: staleSessionCount,
            compact: compactMenuBar
        )
    }

    var menuBarSymbolName: String {
        if staleSessionCount > 0 {
            return "exclamationmark.triangle.fill"
        }
        if let active = activeAccount {
            switch AgySwapFormatter.health(for: active) {
            case .verify, .reauth, .suspended:
                return "exclamationmark.circle.fill"
            case .limited:
                return "gauge.with.dots.needle.0percent"
            case .low:
                return "gauge.with.dots.needle.33percent"
            case .ready, .unknown:
                return "arrow.triangle.2.circlepath.circle.fill"
            }
        }
        return "arrow.triangle.2.circlepath.circle"
    }

    // MARK: - Monitoring

    private func startMonitoring() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let paths = [
            "\(home)/.gemini/agy-swap",
            "\(home)/.gemini"
        ]
        for path in paths {
            if let watcher = DirectoryWatcher(path: path, onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleDebouncedReload()
                }
            }) {
                watchers.append(watcher)
            }
        }

        // Low-frequency fallback poll (cache-only, zero Google HTTP calls).
        pollTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.loadCachedState()
            }
        }
    }

    private func scheduleDebouncedReload() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            await self?.loadCachedState()
        }
    }

    // MARK: - Data Loading

    /// Cache-only load: never triggers upstream Google quota requests or Keychain prompts.
    func loadCachedState() async {
        guard !isLoadingCache else { return }
        isLoadingCache = true
        defer { isLoadingCache = false }

        do {
            async let listTask = client.fetchAccountsCached()
            async let autoTask = client.fetchAutoSwapStatus()
            async let sessionsTask = client.fetchSessions()

            let list = try await listTask
            accounts = list.accounts
            activeEmail = list.active

            if let auto = try? await autoTask {
                autoSwapStatus = auto
            }
            if let sessions = try? await sessionsTask {
                sessionsData = sessions
                if sessions.staleCount > 0 && !showSessionsExpanded {
                    showSessionsExpanded = true
                }
            }
            lastUpdatedAt = Date()
            if bannerIsError {
                clearBanner()
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    /// Explicit user-triggered live quota refresh.
    func refreshQuotasLive(force: Bool = false) async {
        guard !isRefreshingQuotas else { return }
        isRefreshingQuotas = true
        defer { isRefreshingQuotas = false }

        do {
            let result = try await client.refreshQuotas(force: force)
            accounts = result.data.accounts
            activeEmail = result.data.active
            if let sessions = try? await client.fetchSessions() {
                sessionsData = sessions
            }
            if let auto = try? await client.fetchAutoSwapStatus() {
                autoSwapStatus = auto
            }
            lastUpdatedAt = Date()
            if let firstWarning = result.warnings.first, !firstWarning.isEmpty {
                showBanner(firstWarning, isError: false, autoDismiss: 6)
            } else {
                showBanner("Quotas refreshed", isError: false, autoDismiss: 3)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Actions

    func switchToAccount(_ account: AccountSummary) async {
        guard switchingTarget == nil else { return }
        switchingTarget = account.email
        defer { switchingTarget = nil }

        do {
            let result = try await client.switchAccount(
                target: account.email,
                reloadIDE: reloadIDEOnSwitch
            )
            await loadCachedState()
            if let warning = result.warnings.first, !warning.isEmpty {
                showBanner(warning, isError: false, autoDismiss: 6)
            } else {
                let targetLabel = AgySwapFormatter.shortDisplayName(for: account)
                showBanner("Switched to \(targetLabel)", isError: false, autoDismiss: 3)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func switchNextReady() async {
        guard switchingTarget == nil else { return }
        switchingTarget = "__next__"
        defer { switchingTarget = nil }

        do {
            let result = try await client.switchNext(reloadIDE: reloadIDEOnSwitch)
            await loadCachedState()
            if let to = result.data?.to, !to.isEmpty {
                let name = to.split(separator: "@").first.map(String.init) ?? to
                showBanner("Switched to \(name)", isError: false, autoDismiss: 3)
            } else {
                showBanner("Rotated to next account", isError: false, autoDismiss: 3)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func toggleAutoSwap() async {
        let nextEnabled = !(autoSwapStatus?.enabled ?? false)
        do {
            let applied = try await client.setAutoSwap(enabled: nextEnabled)
            if let status = try? await client.fetchAutoSwapStatus() {
                autoSwapStatus = status
            }
            showBanner("Auto-swap \(applied ? "enabled" : "disabled")", isError: false, autoDismiss: 3)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func openVerification(for account: AccountSummary) async {
        do {
            let output = try await client.openVerification(email: account.email)
            await loadCachedState()
            if output.lowercased().contains("no verification needed") {
                showBanner("\(AgySwapFormatter.shortDisplayName(for: account)) is already verified", isError: false, autoDismiss: 4)
            } else {
                showBanner("Opened verification page in browser", isError: false, autoDismiss: 4)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func openInTerminal(subcommand: String = "") {
        let binary = client.binaryPath() ?? "agy-swap"
        let escapedBin = binary.replacingOccurrences(of: "'", with: "'\\''")
        let shellCmd = subcommand.isEmpty ? "'\(escapedBin)'" : "'\(escapedBin)' \(subcommand)"
        let scriptSrc = """
        tell application "Terminal"
            activate
            do script "\(shellCmd.replacingOccurrences(of: "\"", with: "\\\""))"
        end tell
        """
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", scriptSrc]
            try? proc.run()
        }
    }

    func clearBanner() {
        bannerClearTask?.cancel()
        bannerMessage = nil
        bannerIsError = false
    }

    private func showBanner(_ message: String, isError: Bool, autoDismiss seconds: Double? = nil) {
        bannerClearTask?.cancel()
        bannerMessage = message
        bannerIsError = isError
        if let seconds {
            bannerClearTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.bannerMessage = nil
                self?.bannerIsError = false
            }
        }
    }
}

// MARK: - Lightweight Directory Watcher

final class DirectoryWatcher {
    private let fd: CInt
    private let source: DispatchSourceFileSystemObject

    init?(path: String, onChange: @escaping () -> Void) {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.fd = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler(handler: onChange)
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.source = source
    }

    deinit {
        source.cancel()
    }
}
