package daemon

import (
	"os"
	"strings"
	"testing"

	"github.com/aklkbqx/agy-swap/v3/internal/daemon/providers"
)

func TestFormatShellCommandCheckedRejectsControlChars(t *testing.T) {
	if _, err := formatShellCommandChecked([]string{"agy", "ok"}); err != nil {
		t.Fatalf("unexpected error on safe argv: %v", err)
	}
	for _, bad := range []string{"foo\nwhoami", "foo\rbar", "foo\x03rm -rf /", "foo\x15bar", "foo\x7fbar"} {
		if _, err := formatShellCommandChecked([]string{"agy", bad}); err == nil {
			t.Fatalf("expected control-char argument %q to be rejected", bad)
		}
	}
	if !isUnsupportedInPlaceShell("fish") || !isUnsupportedInPlaceShell("/opt/homebrew/bin/fish") {
		t.Fatal("expected fish shell to be rejected for POSIX in-place quoting")
	}
	if isUnsupportedInPlaceShell("/bin/zsh") || isUnsupportedInPlaceShell("bash") {
		t.Fatal("expected zsh/bash to be allowed")
	}
}

func TestWriteBriefRedactsBeforeTruncating(t *testing.T) {
	home := t.TempDir()
	eng := NewHandoffEngine(home, "")
	// Place a secret right across the 4096-byte boundary from the end.
	prefix := strings.Repeat("a", 100)
	secret := "ya29.BoundarySecretToken1234567890ABCDEF"
	suffix := strings.Repeat("b", 4088) // puts "ya29." before the last 4096 bytes
	path, err := eng.WriteBrief(home, "agy", "claude", "goal", prefix+secret+suffix)
	if err != nil {
		t.Fatalf("WriteBrief failed: %v", err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "BoundarySecretToken1234567890ABCDEF") {
		t.Fatalf("truncated secret tail leaked into brief:\n%s", string(raw))
	}
}

func TestCodexSlugBlocksParentTraversal(t *testing.T) {
	adapter := providers.NewCodexAdapter(t.TempDir(), nil)
	_, env, err := adapter.BuildIsolatedLaunch("..", nil)
	if err != nil {
		return
	}
	if strings.HasSuffix(env["CODEX_HOME"], "/..") || !strings.Contains(env["CODEX_HOME"], ".codex-homes") {
		t.Fatalf("CODEX_HOME escaped .codex-homes: %q", env["CODEX_HOME"])
	}
}

func TestGenerateLaunchAgentPlistEscapesXML(t *testing.T) {
	xml := GenerateLaunchAgentPlist(`/tmp/a&b<c>/agy-swap`, `/Users/test&user`, 7777)
	if strings.Contains(xml, `a&b<c>`) || !strings.Contains(xml, `a&amp;b&lt;c&gt;`) {
		t.Fatalf("plist did not escape XML metacharacters:\n%s", xml)
	}
}
