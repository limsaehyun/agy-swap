//go:build !windows

package app

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"
)

const unixVaultEncPrefix = "enc-v1:"

var (
	unixVaultKeyMu    sync.Mutex
	unixVaultKeyCache = map[string][]byte{}
)

func vaultContext(parent context.Context, timeout time.Duration) (context.Context, context.CancelFunc) {
	return context.WithTimeout(parent, timeout)
}

func platformVaultGet(parent context.Context, ref string) string {
	ctx, cancel := vaultContext(parent, 5*time.Second)
	defer cancel()
	if runtime.GOOS == "darwin" {
		return keychainGet(ctx, "agy-swap", ref)
	}
	var command *exec.Cmd
	if runtime.GOOS == "linux" {
		command = exec.CommandContext(ctx, "secret-tool", "lookup", "service", "agy-swap", "username", ref)
	} else {
		return ""
	}
	output, err := command.Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(output))
}

func platformVaultSet(parent context.Context, ref, token string) bool {
	ctx, cancel := vaultContext(parent, 10*time.Second)
	defer cancel()
	var command *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		return keychainSet(ctx, "agy-swap", ref, token)
	case "linux":
		command = exec.CommandContext(ctx, "secret-tool", "store", "--label=agy-swap account token", "service", "agy-swap", "username", ref)
		command.Stdin = bytes.NewBufferString(token)
	default:
		return false
	}
	return command.Run() == nil
}

func platformVaultDelete(parent context.Context, ref string) bool {
	ctx, cancel := vaultContext(parent, 5*time.Second)
	defer cancel()
	if runtime.GOOS == "darwin" {
		return keychainDelete(ctx, "agy-swap", ref)
	}
	var command *exec.Cmd
	if runtime.GOOS == "linux" {
		command = exec.CommandContext(ctx, "secret-tool", "clear", "service", "agy-swap", "username", ref)
	} else {
		return false
	}
	if command.Run() == nil {
		return true
	}
	return platformVaultGet(parent, ref) == ""
}

func unixVaultKeyPath(vaultPath string) string {
	if custom := strings.TrimSpace(os.Getenv("AGY_SWAP_VAULT_KEY_FILE")); custom != "" {
		return filepath.Clean(custom)
	}
	return filepath.Join(filepath.Dir(vaultPath), ".vault.key")
}

func loadOrCreateUnixVaultKey(vaultPath string, create bool) ([]byte, error) {
	keyPath := unixVaultKeyPath(vaultPath)
	unixVaultKeyMu.Lock()
	defer unixVaultKeyMu.Unlock()

	if cached, ok := unixVaultKeyCache[keyPath]; ok && len(cached) == 32 {
		if _, err := os.Stat(keyPath); err == nil {
			return cached, nil
		}
		delete(unixVaultKeyCache, keyPath)
	}

	if raw, err := os.ReadFile(keyPath); err == nil {
		decoded, decErr := hex.DecodeString(strings.TrimSpace(string(raw)))
		if decErr == nil && len(decoded) == 32 {
			unixVaultKeyCache[keyPath] = decoded
			return decoded, nil
		}
		return nil, errors.New("corrupt vault key file")
	} else if !errors.Is(err, os.ErrNotExist) || !create {
		return nil, err
	}

	dir := filepath.Dir(keyPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	_ = os.Chmod(dir, 0o700)

	key := make([]byte, 32)
	if _, err := io.ReadFull(rand.Reader, key); err != nil {
		return nil, err
	}
	encoded := []byte(hex.EncodeToString(key) + "\n")
	f, err := os.OpenFile(keyPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
	if err != nil {
		if errors.Is(err, os.ErrExist) {
			raw, readErr := os.ReadFile(keyPath)
			if readErr != nil {
				return nil, readErr
			}
			decoded, decErr := hex.DecodeString(strings.TrimSpace(string(raw)))
			if decErr != nil || len(decoded) != 32 {
				return nil, errors.New("corrupt vault key file")
			}
			unixVaultKeyCache[keyPath] = decoded
			return decoded, nil
		}
		return nil, err
	}
	_, writeErr := f.Write(encoded)
	syncErr := f.Sync()
	closeErr := f.Close()
	if writeErr != nil || syncErr != nil || closeErr != nil {
		_ = os.Remove(keyPath)
		if writeErr != nil {
			return nil, writeErr
		}
		if syncErr != nil {
			return nil, syncErr
		}
		return nil, closeErr
	}
	unixVaultKeyCache[keyPath] = key
	return key, nil
}

func vaultEntryAAD(ref string) []byte {
	return []byte("agy-swap:vault:v1:" + strings.TrimSpace(ref))
}

func protectVaultValueForPath(vaultPath, ref, plain string) string {
	if plain == "" || strings.HasPrefix(plain, unixVaultEncPrefix) {
		return plain
	}
	if strings.TrimSpace(vaultPath) == "" {
		return plain
	}
	key, err := loadOrCreateUnixVaultKey(vaultPath, true)
	if err != nil {
		return plain
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return plain
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return plain
	}
	nonce := make([]byte, gcm.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return plain
	}
	sealed := gcm.Seal(nonce, nonce, []byte(plain), vaultEntryAAD(ref))
	return unixVaultEncPrefix + base64.StdEncoding.EncodeToString(sealed)
}

func unprotectVaultValueForPath(vaultPath, ref, stored string) (string, bool) {
	if stored == "" {
		return "", false
	}
	if !strings.HasPrefix(stored, unixVaultEncPrefix) {
		return stored, true
	}
	key, err := loadOrCreateUnixVaultKey(vaultPath, false)
	if err != nil {
		return "", false
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(stored, unixVaultEncPrefix))
	if err != nil {
		return "", false
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return "", false
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil || len(raw) <= gcm.NonceSize() {
		return "", false
	}
	nonce := raw[:gcm.NonceSize()]
	ciphertext := raw[gcm.NonceSize():]
	plain, err := gcm.Open(nil, nonce, ciphertext, vaultEntryAAD(ref))
	if err != nil || len(plain) == 0 {
		return "", false
	}
	return string(plain), true
}

func protectVaultValue(plain string) string { return plain }

func unprotectVaultValue(stored string) (string, bool) { return stored, stored != "" }
