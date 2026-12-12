//go:build !darwin

package app

import "time"

const (
	defaultPinnedAgyKeepCount = 2
	defaultPinnedAgyMinAge    = 24 * time.Hour
)

func pinImmutableAgyBinary(realPath string) string {
	return realPath
}

func pruneUnusedPinnedAgyVersions(string, int, time.Duration) {}
