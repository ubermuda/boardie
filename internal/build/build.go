// Package build says which version is running. Both values are set when
// building, with -ldflags "-X github.com/ubermuda/boardie/internal/build.Version=1.2.3".
package build

import "regexp"

var (
	Version = "dev" // such as 1.2.3 for a release, without a v
	Commit  = ""    // the full hash, when it is known
)

var release = regexp.MustCompile(`^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$`)

// IsRelease tells a published version from one that somebody built.
func IsRelease(version string) bool { return release.MatchString(version) }

// String is what the version command prints: 1.2.3 (abc1234).
func String() string {
	if Commit == "" {
		return Version
	}
	return Version + " (" + Commit[:min(7, len(Commit))] + ")"
}
