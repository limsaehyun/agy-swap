//go:build darwin

package app

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"sync/atomic"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

const (
	defaultPinnedAgyKeepCount   = 2
	defaultPinnedAgyMinAge      = 24 * time.Hour
	defaultPinnedAgyTmpMaxAge   = time.Hour
	pinnedAgyProbeCmdTimeout    = 2 * time.Second
	pinnedAgyVersionsDirPostfix = "-versions"
)

var pinnedAgyTmpSeq atomic.Uint64

func pinnedAgyVersionsDir(realPath string) string {
	clean := filepath.Clean(strings.TrimSpace(realPath))
	if clean == "" || clean == "." {
		return ""
	}
	return clean + pinnedAgyVersionsDirPostfix
}

func pinnedAgyVersionKey(info os.FileInfo) (string, bool) {
	if info == nil || !info.Mode().IsRegular() {
		return "", false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok || st == nil {
		return "", false
	}
	return fmt.Sprintf("%d-%d-%d", st.Ino, info.Size(), info.ModTime().Unix()), true
}

// pinImmutableAgyBinary creates (or reuses) a zero-copy APFS clone of a native
// Mach-O agy executable at <realPath>-versions/<ino>-<size>-<mtime>/agy so an
// in-place update unlinking realPath cannot break proc_pidpath() / macOS TCC
// for already-running sessions. Falls back to realPath on any error.
func pinImmutableAgyBinary(realPath string) string {
	realPath = strings.TrimSpace(realPath)
	if realPath == "" {
		return realPath
	}
	info, err := os.Stat(realPath)
	if err != nil || !info.Mode().IsRegular() {
		return realPath
	}
	header, err := readHeaderBytes(realPath, 4)
	if err != nil || !isNativeExecutable(header) {
		return realPath
	}
	key, ok := pinnedAgyVersionKey(info)
	if !ok {
		return realPath
	}
	versionsDir := pinnedAgyVersionsDir(realPath)
	if versionsDir == "" {
		return realPath
	}
	pinDir := filepath.Join(versionsDir, key)
	pinnedPath := filepath.Join(pinDir, "agy")
	if pInfo, statErr := os.Stat(pinnedPath); statErr == nil && pInfo.Mode().IsRegular() && pInfo.Mode()&0o111 != 0 && pInfo.Size() == info.Size() {
		return pinnedPath
	}
	if err := os.MkdirAll(pinDir, 0o755); err != nil {
		return realPath
	}
	// Publish via atomic hard-link so concurrent launches never overwrite or
	// unlink an already-published pinned inode.
	tmpPath := filepath.Join(pinDir, fmt.Sprintf(".agy.tmp.%d.%d.%d", os.Getpid(), time.Now().UnixNano(), pinnedAgyTmpSeq.Add(1)))
	if err := unix.Clonefile(realPath, tmpPath, 0); err != nil {
		if !errors.Is(err, unix.EEXIST) {
			_ = os.Remove(tmpPath)
		}
		if pInfo, statErr := os.Stat(pinnedPath); statErr == nil && pInfo.Mode().IsRegular() && pInfo.Mode()&0o111 != 0 && pInfo.Size() == info.Size() {
			return pinnedPath
		}
		return realPath
	}
	_ = os.Chmod(tmpPath, 0o755)
	_ = os.Link(tmpPath, pinnedPath)
	_ = os.Remove(tmpPath)
	if pInfo, statErr := os.Stat(pinnedPath); statErr == nil && pInfo.Mode().IsRegular() && pInfo.Mode()&0o111 != 0 {
		return pinnedPath
	}
	return realPath
}

// pruneUnusedPinnedAgyVersions removes old versioned clones that are strictly
// confirmed unused by both ps and lsof. Fails closed on any probe error so an
// active process's executable is never unlinked.
func pruneUnusedPinnedAgyVersions(realPath string, keepCount int, minAge time.Duration) {
	realPath = strings.TrimSpace(realPath)
	if realPath == "" {
		return
	}
	versionsDir := pinnedAgyVersionsDir(realPath)
	if versionsDir == "" {
		return
	}
	entries, err := os.ReadDir(versionsDir)
	if err != nil || len(entries) == 0 {
		return
	}
	now := time.Now()
	currentKey := ""
	if info, statErr := os.Stat(realPath); statErr == nil {
		currentKey, _ = pinnedAgyVersionKey(info)
	}

	type versionDir struct {
		name    string
		dirPath string
		binPath string
		modTime time.Time
	}
	dirs := make([]versionDir, 0, len(entries))
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		dirPath := filepath.Join(versionsDir, entry.Name())
		cleanupStalePinnedTemps(dirPath, now, defaultPinnedAgyTmpMaxAge)
		info, infoErr := entry.Info()
		if infoErr != nil {
			continue
		}
		dirs = append(dirs, versionDir{
			name:    entry.Name(),
			dirPath: dirPath,
			binPath: filepath.Join(dirPath, "agy"),
			modTime: info.ModTime(),
		})
	}
	if keepCount < 1 {
		keepCount = 1
	}
	if len(dirs) <= keepCount {
		return
	}
	sort.Slice(dirs, func(i, j int) bool {
		return dirs[i].modTime.After(dirs[j].modTime)
	})

	candidates := make([]versionDir, 0, len(dirs))
	for idx, d := range dirs {
		if d.name == currentKey || idx < keepCount {
			continue
		}
		if minAge > 0 && now.Sub(d.modTime) < minAge {
			continue
		}
		candidates = append(candidates, d)
	}
	if len(candidates) == 0 {
		return
	}

	psOut, ok := listLiveProcessCommands()
	if !ok {
		return
	}
	for _, cand := range candidates {
		if strings.Contains(psOut, cand.dirPath) || strings.Contains(psOut, cand.binPath) {
			continue
		}
		inUse, known := isPinnedFileInUse(cand.binPath)
		if !known || inUse {
			continue
		}
		_ = os.RemoveAll(cand.dirPath)
	}
}

func cleanupStalePinnedTemps(dirPath string, now time.Time, maxAge time.Duration) {
	items, err := os.ReadDir(dirPath)
	if err != nil {
		return
	}
	for _, item := range items {
		if item.IsDir() || !strings.HasPrefix(item.Name(), ".agy.tmp.") {
			continue
		}
		info, infoErr := item.Info()
		if infoErr != nil {
			continue
		}
		if now.Sub(info.ModTime()) >= maxAge {
			_ = os.Remove(filepath.Join(dirPath, item.Name()))
		}
	}
}

func listLiveProcessCommands() (string, bool) {
	ctx, cancel := context.WithTimeout(context.Background(), pinnedAgyProbeCmdTimeout)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/bin/ps", "-axo", "command=").Output()
	if err != nil {
		return "", false
	}
	return string(out), true
}

func isPinnedFileInUse(path string) (inUse bool, known bool) {
	if _, err := os.Stat(path); err != nil {
		if os.IsNotExist(err) {
			return false, true
		}
		return true, false
	}
	lsofBin, err := exec.LookPath("lsof")
	if err != nil || lsofBin == "" {
		return true, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), pinnedAgyProbeCmdTimeout)
	defer cancel()
	var stdout, stderr bytes.Buffer
	cmd := exec.CommandContext(ctx, lsofBin, "-t", "--", path)
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	runErr := cmd.Run()
	if runErr == nil {
		return true, true
	}
	var exitErr *exec.ExitError
	if errors.As(runErr, &exitErr) && exitErr.ExitCode() == 1 &&
		strings.TrimSpace(stdout.String()) == "" && strings.TrimSpace(stderr.String()) == "" {
		return false, true
	}
	return true, false
}
