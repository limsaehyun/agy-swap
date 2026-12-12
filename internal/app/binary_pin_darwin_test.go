//go:build darwin

package app

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

func copyFileForPinTest(t *testing.T, src, dst string) {
	t.Helper()
	data, err := os.ReadFile(src)
	if err != nil {
		t.Fatalf("read %s: %v", src, err)
	}
	if err := os.WriteFile(dst, data, 0o755); err != nil {
		t.Fatalf("write %s: %v", dst, err)
	}
	// Copying a macOS SSV platform binary (/bin/sleep) outside /bin fails AMFI
	// unless re-signed; ad-hoc signing simulates a normal signed Mach-O like agy.
	if out, err := exec.Command("codesign", "--force", "--sign", "-", dst).CombinedOutput(); err != nil {
		t.Fatalf("ad-hoc codesign %s: %v (%s)", dst, err, string(out))
	}
}

func kernelProcPidpath(t *testing.T, pid int) string {
	t.Helper()
	script := `
import ctypes, sys
lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
buf = ctypes.create_string_buffer(4096)
n = lib.proc_pidpath(int(sys.argv[1]), buf, len(buf))
if n <= 0:
    sys.exit(2)
sys.stdout.write(buf.value.decode("utf-8"))
`
	out, err := exec.Command("/usr/bin/python3", "-c", script, fmt.Sprintf("%d", pid)).CombinedOutput()
	if err != nil {
		t.Fatalf("proc_pidpath(%d) failed: %v (output=%q)", pid, err, string(out))
	}
	return strings.TrimSpace(string(out))
}

func inodeOf(t *testing.T, path string) uint64 {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatalf("stat %s: %v", path, err)
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		t.Fatalf("stat %s missing Stat_t", path)
	}
	return st.Ino
}

func TestPinImmutableAgyBinarySurvivesSourceUnlink(t *testing.T) {
	dir := t.TempDir()
	realBin := filepath.Join(dir, "agy")
	copyFileForPinTest(t, "/bin/sleep", realBin)

	pinned1 := pinImmutableAgyBinary(realBin)
	if pinned1 == realBin {
		t.Fatalf("expected pinned path distinct from %q", realBin)
	}
	if filepath.Base(pinned1) != "agy" {
		t.Fatalf("expected pinned basename 'agy', got %q", pinned1)
	}
	if !strings.HasPrefix(pinned1, pinnedAgyVersionsDir(realBin)+string(filepath.Separator)) {
		t.Fatalf("expected pinned path under %q, got %q", pinnedAgyVersionsDir(realBin), pinned1)
	}
	if inodeOf(t, pinned1) == inodeOf(t, realBin) {
		t.Fatalf("expected APFS clone to have distinct inode from source")
	}

	// Launch pinned Mach-O binary, then unlink and replace the original path
	// (exact sequence of agy's self-updater / manual `agy update`).
	cmd := exec.Command(pinned1, "30")
	if err := cmd.Start(); err != nil {
		t.Fatalf("start pinned binary: %v", err)
	}
	t.Cleanup(func() {
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
			_, _ = cmd.Process.Wait()
		}
	})

	if err := os.Remove(realBin); err != nil {
		t.Fatalf("remove original realBin: %v", err)
	}
	copyFileForPinTest(t, "/bin/sleep", realBin)

	gotProcPath := kernelProcPidpath(t, cmd.Process.Pid)
	wantProcPath, err := filepath.EvalSymlinks(pinned1)
	if err != nil {
		t.Fatalf("EvalSymlinks(%s): %v", pinned1, err)
	}
	if gotProcPath != wantProcPath {
		t.Fatalf("proc_pidpath = %q, want %q", gotProcPath, wantProcPath)
	}
	if _, err := os.Stat(gotProcPath); err != nil {
		t.Fatalf("proc_pidpath target %q is missing after source unlink (would break TCC): %v", gotProcPath, err)
	}

	// New launches pick up a separate version directory for the replaced binary
	// without disturbing the already-running first pinned clone.
	pinned2 := pinImmutableAgyBinary(realBin)
	if pinned2 == pinned1 || pinned2 == realBin {
		t.Fatalf("expected new pinned version after replacement, got pinned1=%q pinned2=%q", pinned1, pinned2)
	}
	if _, err := os.Stat(pinned1); err != nil {
		t.Fatalf("original pinned clone was disturbed: %v", err)
	}
}

func TestPinImmutableAgyBinaryConcurrentAndSkipsScripts(t *testing.T) {
	dir := t.TempDir()
	scriptBin := filepath.Join(dir, "agy")
	if err := os.WriteFile(scriptBin, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := pinImmutableAgyBinary(scriptBin); got != scriptBin {
		t.Fatalf("expected non-native shell script not to be pinned by Go helper, got %q", got)
	}

	nativeDir := t.TempDir()
	realBin := filepath.Join(nativeDir, "agy")
	copyFileForPinTest(t, "/bin/sleep", realBin)

	const workers = 12
	results := make([]string, workers)
	var wg sync.WaitGroup
	wg.Add(workers)
	for i := 0; i < workers; i++ {
		go func(idx int) {
			defer wg.Done()
			results[idx] = pinImmutableAgyBinary(realBin)
		}(i)
	}
	wg.Wait()

	first := results[0]
	if first == realBin {
		t.Fatalf("expected pinned path, got %q", first)
	}
	for i, got := range results {
		if got != first {
			t.Fatalf("worker %d got %q, want %q", i, got, first)
		}
	}
	entries, err := os.ReadDir(filepath.Dir(first))
	if err != nil {
		t.Fatal(err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".agy.tmp.") {
			t.Fatalf("leftover temporary clone file: %s", entry.Name())
		}
	}
}

func TestPruneUnusedPinnedAgyVersionsRespectsLiveProcesses(t *testing.T) {
	dir := t.TempDir()
	realBin := filepath.Join(dir, "agy")
	copyFileForPinTest(t, "/bin/sleep", realBin)

	currentPinned := pinImmutableAgyBinary(realBin)
	currentDir := filepath.Dir(currentPinned)
	versionsDir := pinnedAgyVersionsDir(realBin)

	// Plant a stale temp file inside currentDir and verify it is cleaned up.
	staleTmp := filepath.Join(currentDir, ".agy.tmp.999999.1")
	if err := os.WriteFile(staleTmp, []byte("tmp"), 0o600); err != nil {
		t.Fatal(err)
	}
	twoHoursAgo := time.Now().Add(-2 * time.Hour)
	_ = os.Chtimes(staleTmp, twoHoursAgo, twoHoursAgo)

	mkVer := func(name string, age time.Duration) (string, string) {
		vDir := filepath.Join(versionsDir, name)
		if err := os.MkdirAll(vDir, 0o755); err != nil {
			t.Fatal(err)
		}
		vBin := filepath.Join(vDir, "agy")
		copyFileForPinTest(t, "/bin/sleep", vBin)
		ts := time.Now().Add(-age)
		_ = os.Chtimes(vBin, ts, ts)
		_ = os.Chtimes(vDir, ts, ts)
		return vDir, vBin
	}

	recentDir, _ := mkVer("recent-ver", 2*time.Hour)
	oldLiveDir, oldLiveBin := mkVer("old-live-ver", 48*time.Hour)
	oldDeadDir, _ := mkVer("old-dead-ver", 72*time.Hour)

	liveCmd := exec.Command(oldLiveBin, "30")
	if err := liveCmd.Start(); err != nil {
		t.Fatalf("start old live version: %v", err)
	}
	t.Cleanup(func() {
		if liveCmd.Process != nil {
			_ = liveCmd.Process.Kill()
			_, _ = liveCmd.Process.Wait()
		}
	})

	pruneUnusedPinnedAgyVersions(realBin, 2, 24*time.Hour)

	if _, err := os.Stat(staleTmp); !os.IsNotExist(err) {
		t.Fatalf("expected stale temp file %s to be removed", staleTmp)
	}
	for _, mustKeep := range []string{currentDir, recentDir, oldLiveDir} {
		if _, err := os.Stat(mustKeep); err != nil {
			t.Fatalf("expected %s to be preserved, err=%v", mustKeep, err)
		}
	}
	if _, err := os.Stat(oldDeadDir); !os.IsNotExist(err) {
		t.Fatalf("expected unused old version %s to be pruned, err=%v", oldDeadDir, err)
	}
}

func TestAgyLauncherWrapperDarwinPinningAndAutoUpdateEnv(t *testing.T) {
	dir := t.TempDir()
	realLog := filepath.Join(dir, "real.log")
	realBin := filepath.Join(dir, "agy.real")
	realScript := fmt.Sprintf("#!/bin/sh\necho \"ARGV0=$0|DISABLE=${AGY_CLI_DISABLE_AUTO_UPDATE:-}|ARGS=$*\" >> %q\nexit 0\n", realLog)
	if err := os.WriteFile(realBin, []byte(realScript), 0o755); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(realBin)
	if err != nil {
		t.Fatal(err)
	}
	wantKey, ok := pinnedAgyVersionKey(info)
	if !ok {
		t.Fatal("failed to compute expected version key")
	}
	wantPinned := filepath.Join(pinnedAgyVersionsDir(realBin), wantKey, "agy")

	wrapperPath := filepath.Join(dir, "agy")
	script := buildAgyLauncherScriptForPathsWithAutoSwap(realBin, "/nonexistent/agy-swap", "", "", false)
	if err := os.WriteFile(wrapperPath, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	run := func(extraEnv []string, args ...string) string {
		_ = os.Remove(realLog)
		cmd := exec.Command(wrapperPath, args...)
		cmd.Env = append([]string{"HOME=" + dir, "PATH=/usr/bin:/bin", "AGY_SWAP_SKIP_SYNC=1"}, extraEnv...)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("wrapper(%v) failed: %v\n%s", args, err, out)
		}
		raw, err := os.ReadFile(realLog)
		if err != nil {
			t.Fatalf("read log after %v: %v", args, err)
		}
		return strings.TrimSpace(string(raw))
	}

	// Normal run: pinned APFS clone + AGY_CLI_DISABLE_AUTO_UPDATE=true.
	gotNormal := run(nil, "-c")
	wantNormal := fmt.Sprintf("ARGV0=%s|DISABLE=true|ARGS=-c", wantPinned)
	if gotNormal != wantNormal {
		t.Fatalf("normal run = %q, want %q", gotNormal, wantNormal)
	}

	// Explicit caller override of AGY_CLI_DISABLE_AUTO_UPDATE is respected.
	gotOverride := run([]string{"AGY_CLI_DISABLE_AUTO_UPDATE=false"}, "-c")
	wantOverride := fmt.Sprintf("ARGV0=%s|DISABLE=false|ARGS=-c", wantPinned)
	if gotOverride != wantOverride {
		t.Fatalf("override run = %q, want %q", gotOverride, wantOverride)
	}

	// Self-mutating subcommands (`update`, `install`) execute realBin directly
	// without pinning and without forcing AGY_CLI_DISABLE_AUTO_UPDATE=true.
	for _, sub := range [][]string{{"update"}, {"install"}} {
		gotSub := run(nil, sub...)
		wantSub := fmt.Sprintf("ARGV0=%s|DISABLE=|ARGS=%s", realBin, strings.Join(sub, " "))
		if gotSub != wantSub {
			t.Fatalf("subcommand %v = %q, want %q", sub, gotSub, wantSub)
		}
	}

	// Verify real Mach-O launched via wrapper survives deleting real_command.
	nativeDir := t.TempDir()
	nativeReal := filepath.Join(nativeDir, "agy")
	copyFileForPinTest(t, "/bin/sleep", nativeReal)
	nativeWrapper := filepath.Join(nativeDir, "wrapper-agy")
	nativeScript := buildAgyLauncherScriptForPathsWithAutoSwap(nativeReal, "/nonexistent/agy-swap", "", "", false)
	if err := os.WriteFile(nativeWrapper, []byte(nativeScript), 0o755); err != nil {
		t.Fatal(err)
	}
	nativeInfo, err := os.Stat(nativeReal)
	if err != nil {
		t.Fatal(err)
	}
	nativeKey, _ := pinnedAgyVersionKey(nativeInfo)
	wantNativePinned := filepath.Join(pinnedAgyVersionsDir(nativeReal), nativeKey, "agy")

	cmd := exec.Command(nativeWrapper, "30")
	cmd.Env = []string{"HOME=" + nativeDir, "PATH=/usr/bin:/bin", "AGY_SWAP_SKIP_SYNC=1"}
	if err := cmd.Start(); err != nil {
		t.Fatalf("start native wrapper: %v", err)
	}
	t.Cleanup(func() {
		if cmd.Process != nil {
			_ = exec.Command("pkill", "-P", fmt.Sprintf("%d", cmd.Process.Pid)).Run()
			_ = cmd.Process.Kill()
			_, _ = cmd.Process.Wait()
		}
	})

	deadline := time.Now().Add(3 * time.Second)
	var childPID int
	for time.Now().Before(deadline) {
		out, _ := exec.Command("pgrep", "-P", fmt.Sprintf("%d", cmd.Process.Pid)).Output()
		if fields := strings.Fields(string(out)); len(fields) > 0 {
			_, _ = fmt.Sscanf(fields[0], "%d", &childPID)
			if childPID > 0 {
				break
			}
		}
		time.Sleep(25 * time.Millisecond)
	}
	if childPID <= 0 {
		t.Fatalf("wrapper did not spawn child process in time")
	}

	// Simulate manual `agy update` unlinking nativeReal while child runs.
	if err := os.Remove(nativeReal); err != nil {
		t.Fatalf("unlink nativeReal: %v", err)
	}
	gotPath := kernelProcPidpath(t, childPID)
	wantResolved, err := filepath.EvalSymlinks(wantNativePinned)
	if err != nil {
		t.Fatal(err)
	}
	if gotPath != wantResolved {
		t.Fatalf("child proc_pidpath = %q, want %q", gotPath, wantResolved)
	}
	if _, err := os.Stat(gotPath); err != nil {
		t.Fatalf("child proc_pidpath %q vanished after source unlink: %v", gotPath, err)
	}
}
