package sshcore

import (
	"slices"
	"testing"
)

func TestLiteralPatch(t *testing.T) {
	result, err := patchText("one.two", ".", "$0")
	if err != nil || result != "one$0two" {
		t.Fatal(result, err)
	}
	for _, old := range []string{"aa", "", "none"} {
		if _, err := patchText("aaa", old, "x"); err == nil {
			t.Fatal(old)
		}
	}
}
func TestSyncPaths(t *testing.T) {
	dirs, err := syncPaths("/project", []SyncFile{{Path: "sub/a"}, {Path: "sub/b"}, {Path: "d/e/f"}})
	if err != nil || !slices.Equal(dirs, []string{"/project", "/project/sub", "/project/d", "/project/d/e"}) {
		t.Fatal(dirs, err)
	}
	for _, bad := range []string{"", ".", "../a", "..", "sub/a", "sub", "sub/a/b", "a//c", "a/../c", "sub\\dir", "/abc", "a\x00b"} {
		if _, err := syncPaths("/project", []SyncFile{{Path: "sub/a"}, {Path: bad}}); err == nil {
			t.Fatal(bad)
		}
	}
}
