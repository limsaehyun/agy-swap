import Foundation

public struct CLIExecutionResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CLIRunnerError: Error, LocalizedError, Equatable {
    case binaryNotFound
    case timedOut(command: String, seconds: TimeInterval)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "agy-swap binary not found in ~/.local/bin or Homebrew PATH"
        case .timedOut(let cmd, let sec):
            return "agy-swap \(cmd) timed out after \(Int(sec))s"
        case .launchFailed(let msg):
            return "Failed to launch agy-swap: \(msg)"
        }
    }
}

public protocol AgySwapExecuting: Sendable {
    func resolveBinaryPath() -> String?
    func run(arguments: [String], readOnly: Bool, timeout: TimeInterval) async throws -> CLIExecutionResult
}

public struct ProcessAgySwapExecutor: AgySwapExecuting {
    public let explicitBinaryPath: String?

    public init(explicitBinaryPath: String? = nil) {
        self.explicitBinaryPath = explicitBinaryPath
    }

    public func resolveBinaryPath() -> String? {
        let fm = FileManager.default
        if let explicit = explicitBinaryPath, !explicit.isEmpty, fm.isExecutableFile(atPath: explicit) {
            return explicit
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/agy-swap",
            "/opt/homebrew/bin/agy-swap",
            "/usr/local/bin/agy-swap",
            "\(home)/go/bin/agy-swap"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    public func run(arguments: [String], readOnly: Bool, timeout: TimeInterval) async throws -> CLIExecutionResult {
        guard let binary = resolveBinaryPath() else {
            throw CLIRunnerError.binaryNotFound
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var env = ProcessInfo.processInfo.environment
        let defaultPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(home)/.local/bin:\(existing)"
        } else {
            env["PATH"] = defaultPath
        }
        // Prevent any macOS Keychain mirroring prompts on Darwin; agy uses file token storage.
        env["AGY_SWAP_MIRROR_OS_KEYRING"] = "0"
        env["AGY_SWAP_NO_UPDATE_CHECK"] = "1"
        if readOnly {
            // Skip reconcileActiveSession on idle reads so zero file/keychain writes occur.
            env["AGY_SWAP_SKIP_SYNC"] = "1"
        } else {
            env.removeValue(forKey: "AGY_SWAP_SKIP_SYNC")
        }

        let cmdLabel = arguments.first ?? ""
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: binary)
                proc.arguments = arguments
                proc.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                proc.standardInput = FileHandle.nullDevice

                do {
                    try proc.run()
                } catch {
                    continuation.resume(throwing: CLIRunnerError.launchFailed(error.localizedDescription))
                    return
                }

                let readGroup = DispatchGroup()
                var stdoutData = Data()
                var stderrData = Data()

                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }
                readGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    readGroup.leave()
                }

                let finished = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in
                    finished.signal()
                }

                let waitResult = finished.wait(timeout: .now() + timeout)
                if waitResult == .timedOut {
                    proc.terminate()
                    _ = finished.wait(timeout: .now() + 1.0)
                    continuation.resume(throwing: CLIRunnerError.timedOut(command: cmdLabel, seconds: timeout))
                    return
                }

                _ = readGroup.wait(timeout: .now() + 2.0)
                continuation.resume(returning: CLIExecutionResult(
                    exitCode: proc.terminationStatus,
                    stdout: stdoutData,
                    stderr: stderrData
                ))
            }
        }
    }
}

public struct AgySwapClient: Sendable {
    public let executor: any AgySwapExecuting

    public init(executor: any AgySwapExecuting = ProcessAgySwapExecutor()) {
        self.executor = executor
    }

    public func binaryPath() -> String? {
        executor.resolveBinaryPath()
    }

    /// Cache-only account list (0 Google HTTP calls, 0 Keychain writes).
    public func fetchAccountsCached() async throws -> AccountListData {
        let res = try await executor.run(arguments: ["list", "--json"], readOnly: true, timeout: 8)
        let env = try AgySwapParser.decodeEnvelope(AccountListData.self, from: res.stdout)
        return env.data ?? AccountListData()
    }

    /// Live quota refresh (explicit user action only).
    public func refreshQuotas(force: Bool = false) async throws -> (data: AccountListData, warnings: [String]) {
        let args = force ? ["list", "--json", "--refresh"] : ["limits", "--json"]
        let res = try await executor.run(arguments: args, readOnly: true, timeout: 45)
        let env = try AgySwapParser.decodeEnvelope(AccountListData.self, from: res.stdout)
        return (env.data ?? AccountListData(), env.warnings ?? [])
    }

    public func fetchAutoSwapStatus() async throws -> AutoSwapStatusData? {
        let res = try await executor.run(arguments: ["auto-swap", "status", "--json"], readOnly: true, timeout: 8)
        let env = try AgySwapParser.decodeEnvelope(AutoSwapStatusData.self, from: res.stdout)
        return env.data
    }

    public func fetchSessions() async throws -> AutoSwapSessionsData {
        let res = try await executor.run(arguments: ["auto-swap", "sessions", "--json"], readOnly: true, timeout: 8)
        let env = try AgySwapParser.decodeEnvelope(AutoSwapSessionsData.self, from: res.stdout)
        return env.data ?? AutoSwapSessionsData(sessions: [], count: 0, autoCount: 0, staleCount: 0)
    }

    public func switchAccount(target: String, reloadIDE: Bool = false) async throws -> (data: SwitchData?, warnings: [String]) {
        var args = ["switch", target, "--json"]
        if !reloadIDE {
            args.append("--no-restart-ide")
        }
        let res = try await executor.run(arguments: args, readOnly: false, timeout: 40)
        let env = try AgySwapParser.decodeEnvelope(SwitchData.self, from: res.stdout)
        return (env.data, env.warnings ?? [])
    }

    public func switchNext(reloadIDE: Bool = false) async throws -> (data: NextData?, warnings: [String]) {
        var args = ["next", "--json"]
        if !reloadIDE {
            args.append("--no-restart-ide")
        }
        let res = try await executor.run(arguments: args, readOnly: false, timeout: 45)
        let env = try AgySwapParser.decodeEnvelope(NextData.self, from: res.stdout)
        return (env.data, env.warnings ?? [])
    }

    public func setAutoSwap(enabled: Bool) async throws -> Bool {
        let sub = enabled ? "enable" : "disable"
        let res = try await executor.run(arguments: ["auto-swap", sub, "--json"], readOnly: false, timeout: 10)
        let env = try AgySwapParser.decodeEnvelope(AutoSwapToggleData.self, from: res.stdout)
        return env.data?.enabled ?? enabled
    }

    /// Invokes `agy-swap verify <email>` (no JSON mode; refreshes & opens Google verification page).
    public func openVerification(email: String) async throws -> String {
        let res = try await executor.run(arguments: ["verify", email], readOnly: false, timeout: 25)
        let out = String(data: res.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let err = String(data: res.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if res.exitCode != 0 {
            throw AgySwapDecodeError.commandFailed(err.isEmpty ? (out.isEmpty ? "Verification failed" : out) : err)
        }
        return out
    }
}
