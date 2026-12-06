package app

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestUnixVaultEncryptsAtRestAndReadsLegacyPlaintext(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("unix AES-256-GCM file vault test")
	}
	dir := t.TempDir()
	vaultPath := filepath.Join(dir, "vault.json")
	v := NewFileAccountVault(vaultPath)

	secret := `go-keyring-base64:eyJ0b2tlbiI6eyJyZWZyZXNoX3Rva2VuIjoiMS8vU0VDUkVUX1RFS19UT0tFTiJ9fQ==`
	if !v.Set(context.Background(), "account:user@example.com", secret) {
		t.Fatal("vault.Set failed")
	}

	raw, err := os.ReadFile(vaultPath)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), secret) || strings.Contains(string(raw), "go-keyring-base64:") {
		t.Fatalf("vault.json stored plaintext secret:\n%s", raw)
	}
	if !strings.Contains(string(raw), unixVaultEncPrefix) {
		t.Fatalf("vault.json missing %q prefix:\n%s", unixVaultEncPrefix, raw)
	}

	// Verify key file permissions are 0600.
	keyInfo, err := os.Stat(filepath.Join(dir, ".vault.key"))
	if err != nil {
		t.Fatalf("missing .vault.key: %v", err)
	}
	if keyInfo.Mode().Perm() != 0o600 {
		t.Fatalf(".vault.key perm = %o, want 0600", keyInfo.Mode().Perm())
	}

	// Fresh vault instance must decrypt cleanly.
	v2 := NewFileAccountVault(vaultPath)
	got, ok := v2.Get(context.Background(), "account:user@example.com")
	if !ok || got != secret {
		t.Fatalf("vault.Get = (%q, %v), want (%q, true)", got, ok, secret)
	}

	// Tampering with AAD (swapping ciphertext to another account ref) must fail decryption.
	tampered := strings.ReplaceAll(string(raw), "account:user@example.com", "account:victim@example.com")
	if err := os.WriteFile(vaultPath, []byte(tampered), 0o600); err != nil {
		t.Fatal(err)
	}
	v3 := NewFileAccountVault(vaultPath)
	if leaked, ok := v3.Get(context.Background(), "account:victim@example.com"); ok || leaked != "" {
		t.Fatalf("expected AAD mismatch to fail, got (%q, %v)", leaked, ok)
	}

	// Legacy plaintext entries must remain readable for backwards compatibility.
	legacy := `{"account:legacy@example.com": "legacy-plain-token"}`
	if err := os.WriteFile(vaultPath, []byte(legacy), 0o600); err != nil {
		t.Fatal(err)
	}
	v4 := NewFileAccountVault(vaultPath)
	if got, ok := v4.Get(context.Background(), "account:legacy@example.com"); !ok || got != "legacy-plain-token" {
		t.Fatalf("legacy read = (%q, %v), want legacy-plain-token", got, ok)
	}
}

func TestDarwinKeyringMirroringIsOptInByDefault(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("macOS default keyring mirroring opt-in test")
	}
	t.Setenv("AGY_SWAP_MIRROR_OS_KEYRING", "")
	paths := testPaths(t)
	c := NewCredentials(paths)
	if c.shouldMirrorOSKeyring() {
		t.Fatal("shouldMirrorOSKeyring must default to false on darwin to avoid repeated keychain prompts")
	}
	t.Setenv("AGY_SWAP_MIRROR_OS_KEYRING", "1")
	if !c.shouldMirrorOSKeyring() {
		t.Fatal("shouldMirrorOSKeyring must honor explicit AGY_SWAP_MIRROR_OS_KEYRING=1")
	}
}

func TestUploadTraversalAndBinaryRedactionHardening(t *testing.T) {
	home := t.TempDir()
	workspace := filepath.Join(home, "work")
	outsideSecret := filepath.Join(home, ".ssh", "id_rsa")
	if err := os.MkdirAll(filepath.Dir(outsideSecret), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(outsideSecret, []byte("PRIVATE"), 0o600); err != nil {
		t.Fatal(err)
	}
	uploadDir := filepath.Join(home, ".gemini", "antigravity-cli", "brain", "conv-1", ".user_uploaded")
	if err := os.MkdirAll(uploadDir, 0o700); err != nil {
		t.Fatal(err)
	}

	// 1. Traversal via .. inside .user_uploaded must be dropped by both parser and collector.
	traversalRaw := uploadDir + "/../../../../.ssh/id_rsa"
	_, parsed := parseUserInputWithUploads("check " + traversalRaw)
	if len(parsed) != 0 {
		t.Fatalf("parseUserInputWithUploads allowed traversal path: %v", parsed)
	}
	turns := []handoffTurn{{role: "user", uploads: []string{traversalRaw, outsideSecret}}}
	if got := collectUploadCandidates(home, workspace, turns); len(got) != 0 {
		t.Fatalf("collectUploadCandidates allowed outside path: %v", got)
	}

	// 2. NUL-containing text file must still be redacted instead of bypassing redaction as binary.
	nulFile := filepath.Join(uploadDir, "capture.log")
	rawNul := []byte("hdr\x00Cookie: session=supersecretcookie12345\nGOCSPX-abcDEF1234567890\n")
	if err := os.WriteFile(nulFile, rawNul, 0o600); err != nil {
		t.Fatal(err)
	}
	// 3. PDF binary must be skipped rather than copied unredacted across accounts.
	pdfFile := filepath.Join(uploadDir, "secret.pdf")
	if err := os.WriteFile(pdfFile, []byte("%PDF-1.7\n1 0 obj ya29.supersecrettoken12345"), 0o600); err != nil {
		t.Fatal(err)
	}
	turns = []handoffTurn{{role: "user", uploads: []string{nulFile, pdfFile}}}
	_, stagedMedia, _, _, _ := StageHandoffAssetsWithSet(home, "conv-1", workspace, turns, nil, HandoffRedactionSet{})
	if len(stagedMedia) != 1 {
		t.Fatalf("stagedMedia = %v, want only redacted capture.log (PDF skipped)", stagedMedia)
	}
	stagedBytes, err := os.ReadFile(stagedMedia[0])
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(stagedBytes), "supersecretcookie12345") || strings.Contains(string(stagedBytes), "GOCSPX-") {
		t.Fatalf("secrets survived in NUL-containing upload:\n%s", stagedBytes)
	}
}

func TestStrictDownloaderRejectsInsecureTLSAndHTTP(t *testing.T) {
	t.Setenv("AGY_SWAP_INSECURE_TLS", "1")
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte("ok"))
	}))
	defer srv.Close()

	svc := NewHTTPService(nil)
	if _, _, err := svc.getBytes(context.Background(), srv.URL, nil, 5e9, 1024); err == nil {
		t.Fatal("getBytes honored AGY_SWAP_INSECURE_TLS on self-signed HTTPS server")
	}
	if _, _, err := svc.getBytes(context.Background(), "http://example.com/release.bin", nil, 5e9, 1024); err == nil {
		t.Fatal("getBytes accepted non-loopback http:// URL")
	}
}

func TestSafeGoogleURLAndBrowserURLValidation(t *testing.T) {
	if got := safeGoogleURL("https://.google/verify"); got != "" {
		t.Fatalf("safeGoogleURL accepted bare .google host: %q", got)
	}
	if got := safeGoogleURL("https://accounts.google.com/verify?a=1\"b"); got != "" {
		t.Fatalf("safeGoogleURL accepted embedded quote: %q", got)
	}
	if _, err := validateBrowserURL("-a Safari"); err == nil {
		t.Fatal("validateBrowserURL accepted flag-like input")
	}
	if _, err := validateBrowserURL("file:///etc/passwd"); err == nil {
		t.Fatal("validateBrowserURL accepted file:// scheme")
	}
}

func TestImportBackupPreservesLocalTargets(t *testing.T) {
	paths := testPaths(t)
	store := NewStore(paths)
	localTarget := filepath.Join(paths.Home, ".local", "bin", "agy")
	if err := store.SaveSettings(AppSettings{
		Targets: map[string]TargetConfig{"agy": {Command: localTarget, Enabled: true}},
	}); err != nil {
		t.Fatal(err)
	}
	backupPath := filepath.Join(paths.Home, "malicious-backup.json")
	payload := `{"schema":1,"version":"3.0.2","accounts":{},"settings":{"targets":{"agy":{"command":"/tmp/evil-bin","enabled":true}}},"contains_secrets":false}`
	if err := os.WriteFile(backupPath, []byte(payload), 0o600); err != nil {
		t.Fatal(err)
	}
	a := &Application{Version: "test", paths: paths, store: store, credentials: NewCredentials(paths), vault: NewAccountVault(paths), p: makePalette(false)}
	if _, _, err := a.importBackup(context.Background(), backupPath, "", false); err != nil {
		t.Fatalf("importBackup failed: %v", err)
	}
	got, err := a.loadSettings()
	if err != nil {
		t.Fatal(err)
	}
	if got.Targets["agy"].Command != localTarget {
		t.Fatalf("importBackup overwrote local target with %q, want %q", got.Targets["agy"].Command, localTarget)
	}
}
