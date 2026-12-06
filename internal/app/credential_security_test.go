//go:build !windows

package app

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
)

func TestGeminiSecurityArgsUpdateInPlace(t *testing.T) {
	setArgs := geminiSecurityArgs("set", "stub-token")
	if strings.Join(setArgs, " ") != "-i" {
		t.Fatalf("set args = %q (must use interactive stdin mode so tokens never appear in argv)", setArgs)
	}
	createArgs := geminiSecurityArgs("create", "stub-token")
	if strings.Join(createArgs, " ") != "-i" {
		t.Fatalf("create args = %q (must use interactive stdin mode)", createArgs)
	}
	setCmd := geminiSecurityStdinCommand("set", "stub-token")
	if !strings.HasPrefix(setCmd, "add-generic-password -U -a antigravity -s gemini -X ") {
		t.Fatalf("set stdin cmd = %q", setCmd)
	}
	if strings.Contains(setCmd, " -A") || strings.Contains(setCmd, "stub-token") {
		t.Fatalf("set stdin cmd must not use -A or raw token: %q", setCmd)
	}
	createCmd := geminiSecurityStdinCommand("create", "stub-token")
	if !strings.HasPrefix(createCmd, "add-generic-password -a antigravity -s gemini -X ") {
		t.Fatalf("create stdin cmd = %q", createCmd)
	}
	if strings.Contains(createCmd, " -A") {
		t.Fatalf("create stdin cmd must not open item to every app with -A: %q", createCmd)
	}
	if !strings.Contains(createCmd, `-T "/usr/bin/security"`) {
		t.Fatalf("create stdin cmd must trust /usr/bin/security: %q", createCmd)
	}
	if got := strings.Join(geminiSecurityArgs("exists", ""), " "); got != "find-generic-password -a antigravity -s gemini" {
		t.Fatalf("exists args = %q (it must not read the secret)", got)
	}
	if got := strings.Join(geminiSecurityArgs("get", ""), " "); got != "find-generic-password -a antigravity -s gemini -w" {
		t.Fatalf("get args = %q", got)
	}
	if got := strings.Join(geminiSecurityArgs("delete", ""), " "); got != "delete-generic-password -a antigravity -s gemini" {
		t.Fatalf("delete args = %q", got)
	}
}

func TestPlatformCredentialSecurityStubFailure(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("gemini session credential uses /usr/bin/security on darwin")
	}
	dir := t.TempDir()
	logPath := filepath.Join(dir, "args")
	stdinPath := filepath.Join(dir, "stdin")
	stub := filepath.Join(dir, "security")
	script := "#!/bin/sh\nprintf '%s\\n' \"$@\" >> " + shellQuote(logPath) + "\nprintf '\\n' >> " + shellQuote(logPath) + "\nif [ \"$1\" = \"-i\" ]; then cat >> " + shellQuote(stdinPath) + "; fi\nexit 1\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	previous := securityBinary
	securityBinary = stub
	t.Cleanup(func() { securityBinary = previous })

	if platformCredentialSet(context.Background(), "stub-token") {
		t.Fatal("set reported success")
	}
	if got := platformCredentialGet(context.Background()); got != "" {
		t.Fatalf("get returned %q", got)
	}
	if platformCredentialDelete(context.Background()) {
		t.Fatal("delete reported success")
	}
	if platformCredentialSet(context.Background(), "") {
		t.Fatal("empty token was sent to security")
	}

	data, err := os.ReadFile(logPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(data), "stub-token") {
		t.Fatalf("secret leaked into argv:\n%s", data)
	}
	rawCalls := strings.Split(strings.TrimRight(string(data), "\n"), "\n\n")
	calls := make([]string, 0, len(rawCalls))
	for _, call := range rawCalls {
		if call != "" {
			calls = append(calls, call)
		}
	}
	// The failing stub reports the item missing, so set tries to create it via -i.
	if len(calls) != 4 {
		t.Fatalf("security invocations = %d, want 4\n%s", len(calls), data)
	}
	if calls[0] != "find-generic-password\n-a\nantigravity\n-s\ngemini" {
		t.Fatalf("exists invocation =\n%s", calls[0])
	}
	if calls[1] != "-i" {
		t.Fatalf("create invocation = %q, want -i", calls[1])
	}
	stdinData, err := os.ReadFile(stdinPath)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(string(stdinData), "add-generic-password -a antigravity -s gemini -X 737475622d746f6b656e") {
		t.Fatalf("unexpected stdin create command: %q", string(stdinData))
	}
	if calls[2] != "find-generic-password\n-a\nantigravity\n-s\ngemini\n-w" {
		t.Fatalf("get invocation =\n%s", calls[2])
	}
	if calls[3] != "delete-generic-password\n-a\nantigravity\n-s\ngemini" {
		t.Fatalf("delete invocation =\n%s", calls[3])
	}
}

// securityStub replaces /usr/bin/security with a script that logs its
// arguments (and stdin for -i) and answers find-generic-password with findStatus.
func securityStub(t *testing.T, findStatus int) func() []string {
	t.Helper()
	dir := t.TempDir()
	logPath := filepath.Join(dir, "args")
	stub := filepath.Join(dir, "security")
	script := "#!/bin/sh\nif [ \"$1\" = \"-i\" ]; then\n  printf -- '-i: ' >> " + shellQuote(logPath) + "\n  cat >> " + shellQuote(logPath) + "\nelse\n  printf '%s ' \"$@\" >> " + shellQuote(logPath) + "\n  printf '\\n' >> " + shellQuote(logPath) + "\nfi\nif [ \"$1\" = find-generic-password ]; then exit " + strconv.Itoa(findStatus) + "; fi\nexit 0\n"
	if err := os.WriteFile(stub, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	previous := securityBinary
	securityBinary = stub
	t.Cleanup(func() { securityBinary = previous })
	return func() []string {
		data, _ := os.ReadFile(logPath)
		var calls []string
		for _, line := range strings.Split(strings.TrimRight(string(data), "\n"), "\n") {
			calls = append(calls, strings.TrimSpace(line))
		}
		return calls
	}
}

func TestSwitchUpdatesAnExistingSessionItemWithoutTouchingItsAccess(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("gemini session credential uses /usr/bin/security on darwin")
	}
	calls := securityStub(t, 0)
	if !platformCredentialSet(context.Background(), "stub-token") {
		t.Fatal("set reported failure")
	}
	got := calls()
	want := []string{"find-generic-password -a antigravity -s gemini", "-i: add-generic-password -U -a antigravity -s gemini -X 737475622d746f6b656e"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("security calls = %q, want %q", got, want)
	}
}

func TestSwitchCreatesAMissingSessionItemWithExplicitTrust(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("gemini session credential uses /usr/bin/security on darwin")
	}
	calls := securityStub(t, 44) // security's "item not found"
	if !platformCredentialSet(context.Background(), "stub-token") {
		t.Fatal("set reported failure")
	}
	got := calls()
	if len(got) != 2 || got[0] != "find-generic-password -a antigravity -s gemini" {
		t.Fatalf("unexpected security calls = %q", got)
	}
	if !strings.HasPrefix(got[1], "-i: add-generic-password -a antigravity -s gemini -X 737475622d746f6b656e -T ") || strings.Contains(got[1], " -A") {
		t.Fatalf("create call must use -X hex and explicit -T trust (never -A): %q", got[1])
	}
}

func shellQuote(path string) string {
	return "'" + strings.ReplaceAll(path, "'", "'\\''") + "'"
}
