# Security Review & Hardening Report (`agy-swap` v3.0.2 Fork)

- **Audit Date:** 2026-12-06
- **Upstream Baseline:** `aklkbqx/agy-swap` `v3.0.2` (`ef87833`)
- **Scope:** Full codebase (`cmd/`, `internal/`, `scripts/`, `install.sh`, `install.ps1`, `Makefile`, `go.mod`, `go.sum`, `keychain_darwin.m`)

## 1. Executive Verdict

- **External Data Exfiltration / Backdoors:** **None found (CLEAN).**
  - All OAuth tokens, refresh tokens, emails, and quota requests go strictly to official Google endpoints (`oauth2.googleapis.com`, `www.googleapis.com`, `daily-cloudcode-pa.googleapis.com`, `cloudcode-pa.googleapis.com`).
  - `agy-swap.aklkbqx.com` receives only opt-outable daily version checks (`GET /version.json` with `User-Agent: agy-swap/<ver> (<os>; <arch>; <channel>)`) and no credentials, emails, quotas, or conversation data.
  - Supply chain is minimal: 4 direct Go dependencies (`github.com/coder/websocket`, `github.com/creack/pty`, `golang.org/x/sys`, `golang.org/x/term`), 0 indirect dependencies, no `//go:embed`, no `init()`.
- **Root Cause of Repeated macOS Keychain Password Prompts:**
  1. `credentials.go` enabled `shouldMirrorOSKeyring()` by default on macOS, causing `add`, `switch`, and even read-only commands via `reconcileActiveSession` to invoke `/usr/bin/security` against the shared `gemini/antigravity` Keychain item (colliding with Google `agy`'s ACL/partition and exposing OAuth tokens in process `argv` via `-w <token>`).
  2. `keychain_darwin.m` relied solely on `LAContext.interactionNotAllowed = YES`, which does **not** suppress legacy `login.keychain-db` ACL/partition prompts when a locally rebuilt / self-signed binary changes `cdhash`.
  3. `vault_unix.go` stored `vault.json` in plaintext on Unix (`0600`), while `AGY_SWAP_VAULT=keychain` triggered per-rebuild partition friction.

## 2. Remediated Findings

| ID | Severity | Issue | Remediation Applied |
|----|----------|-------|---------------------|
| F-06 / Keychain UX | **High** | macOS `shouldMirrorOSKeyring()` defaulted to `true` and passed OAuth tokens via `/usr/bin/security -w <token>` in `argv` with `-A` (allow all apps), causing both token exposure and repeated password prompts | Made `shouldMirrorOSKeyring()` opt-in (`AGY_SWAP_MIRROR_OS_KEYRING=1`) on macOS (`internal/app/credentials.go`), switched `/usr/bin/security` writes to interactive stdin (`-i` + hex `-X`, removing `-A` in favor of explicit `-T`, `internal/app/credential_unix.go`), and added `SecKeychainSetUserInteractionAllowed(false)` in `internal/app/keychain_darwin.m`. |
| F-03 | **High** | Plaintext `vault.json` on Unix | Added transparent AES-256-GCM encryption with per-entry AAD (`enc-v1:`) backed by a `0600` `.vault.key` file (`internal/app/vault_unix.go`, `internal/app/vault.go`). Backwards-compatible with legacy plaintext entries; zero Keychain prompt friction across local rebuilds. |
| F-01 | **High** | `.user_uploaded` path traversal allowed arbitrary local file staging into handoff media | Blocked `..` segments pre-clean and enforced `.user_uploaded` ancestor + `home`/`cwd` root containment with `EvalSymlinks` (`internal/app/handoff_transcript.go`, `internal/app/handoff_assets.go`). |
| F-02 | **High** | Interactive PTY shell command injection via control chars and non-POSIX shell quoting in daemon in-place handoff | Rejected ASCII control bytes (`<0x20`, `0x7f`) in `formatShellCommandChecked` and blocked non-POSIX shells (`fish`, `csh`, `tcsh`, `pwsh`) in `executeInPlaceHandoff` (`internal/daemon/supervisor.go`). |
| F-04 | **High** | Binary/NUL/non-UTF-8 staged handoff files bypassed secret redaction | Restricted unredacted passthrough strictly to validated raster images (`.png`/`.jpg`/`.gif`/`.webp` matching magic bytes), skipped non-image binaries (PDF/ZIP/ELF), and sanitized+redacted NUL/non-UTF-8 text (`internal/app/handoff_assets.go`). |
| F-05 | **High** | Redaction gaps (`Cookie`, `x-api-key`, `GOCSPX-`, JSON/env tokens, encrypted PEM headers) and daemon truncate-before-redact bug | Added missing secret patterns (`internal/app/handoff.go`, `internal/daemon/handoff.go`) and moved `RedactHandoffText` before 4096-byte tail slicing in `WriteBrief`. |
| F-07 | **High** | Backup import accepted arbitrary `settings.Targets` executable paths | Preserved local `settings.Targets` during `importBackup` (`internal/app/backup_service.go`). |
| HIGH-1 / HIGH-2 / MED-1 / MED-2 | **High / Med** | Shared `AGY_SWAP_INSECURE_TLS` applied to binary downloads, unrestricted HTTP redirects (`https->http` / POST replay), unvalidated HTTP endpoint overrides, unverified macOS `agy` signature before quarantine strip, automatic TLS-triggered `go install` fallback | Added `checkSafeRedirect` across HTTP clients (`internal/app/oauth.go`, `internal/app/quota_transport.go`), added `doStrictTLS` + HTTPS enforcement for `updater.go` and `agy_installer.go`, added `codesign --verify --strict` on macOS before `xattr -d com.apple.quarantine`, and restricted `go install` fallback to explicit `AGY_SWAP_GO_FALLBACK=1`. |
| F-13 / F-14 / F-15 / F-17 / LOW-3 | **Med / Low** | `readBoundedRegularFile` FIFO/TOCTOU, `openInBrowser` scheme/`--` validation & `.google` edge case, Codex `..` slug, plist XML injection, predictable `/tmp` `GOCACHE` | Hardened `internal/app/swarm_activity.go`, `internal/app/browser.go`, `internal/app/eligibility.go`, `internal/daemon/providers/codex.go`, `internal/daemon/server.go`, and `Makefile`. |

## 3. Remaining Upstream / Architectural Notes

- **Detached release signing:** Upstream `agy-swap update` still relies on co-hosted GitHub `checksums.txt` without Cosign/Minisign signatures; prefer building from this audited local fork or verifying tags explicitly.
- **Vault key storage model:** On macOS without an Apple Developer ID (TeamID) certificate, storing `.vault.key` (`0600`) alongside encrypted `vault.json` eliminates plaintext exposure in `vault.json` and guarantees zero Keychain password prompts across local rebuilds. Users with an Apple Developer ID who prefer OS Keychain storage can still opt into `AGY_SWAP_VAULT=keychain`.
