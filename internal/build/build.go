// Package build says which version is running. Both values are set when
// building, with -ldflags "-X github.com/ubermuda/boardie/internal/build.Version=1.2.3".
package build

import (
	"regexp"

	"golang.org/x/mod/semver"
)

var (
	Version = "dev" // 1.2.3 for a release, 1.2.3+4 for 4 changes after it, see scripts/version
	Commit  = ""    // the full hash, when it is known
)

var release = regexp.MustCompile(`^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$`)

// IsRelease tells a published version from one that somebody built.
func IsRelease(version string) bool { return release.MatchString(version) }

// Comparable tells whether it is known which release a version is, or comes after.
func Comparable(version string) bool { return semver.IsValid("v" + version) }

// File is the address of a file of the repository, as it was in this version. The web
// app does the same for the skill, in harnesses.ts.
func File(version, commit, path string) string {
	ref := "main"
	if IsRelease(version) {
		ref = "v" + version
	} else if commit != "" {
		ref = commit
	}
	return "https://raw.githubusercontent.com/ubermuda/boardie/" + ref + "/" + path
}

// String is what the version command prints: 1.2.3 (abc1234).
func String() string {
	if Commit == "" {
		return Version
	}
	return Version + " (" + Commit[:min(7, len(Commit))] + ")"
}
