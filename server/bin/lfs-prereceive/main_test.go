package main

import (
	"errors"
	"fmt"
	"os/exec"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const (
	hashOld       = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	hashRewritten = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
	hashFFOld     = "cccccccccccccccccccccccccccccccccccccccc"
	hashFFNew     = "dddddddddddddddddddddddddddddddddddddddd"
	hashCreated   = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
)

// TestParseDiffTreeBlobs_FiltersAndDedupes ensures diff-tree parsing keeps only unique non-zero new blob hashes.
func TestParseDiffTreeBlobs_FiltersAndDedupes(t *testing.T) {
	output := []byte(
		":100644 100644 1111111111111111111111111111111111111111 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa M\x00path/a\x00" +
			":100644 000000 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 0000000000000000000000000000000000000000 D\x00path/b\x00" +
			":100644 100644 cccccccccccccccccccccccccccccccccccccccc aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa M\x00path/c\x00",
	)

	blobs, err := parseDiffTreeBlobs(output)
	require.NoError(t, err)
	require.Len(t, blobs, 1)
	assert.Equal(t, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", blobs[0])
}

// TestCollectLFSObjects_DedupesByOID ensures multiple pointers to the same OID are validated once.
func TestCollectLFSObjects_DedupesByOID(t *testing.T) {
	originalRunner := gitRunner
	t.Cleanup(func() {
		gitRunner = originalRunner
	})

	pointer1 := "version https://git-lfs.github.com/spec/v1\n" +
		"oid sha256:1111111111111111111111111111111111111111111111111111111111111111\n" +
		"size 10\n"
	pointer2 := "version https://git-lfs.github.com/spec/v1\n" +
		"oid sha256:1111111111111111111111111111111111111111111111111111111111111111\n" +
		"size 10\n"

	gitRunner = func(args ...string) ([]byte, error) {
		switch {
		case len(args) == 6 && args[0] == "diff-tree" && args[5] == "commit-a":
			return []byte(
				":100644 100644 1111111111111111111111111111111111111111 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa M\x00binary/one\x00" +
					":100644 100644 3333333333333333333333333333333333333333 cccccccccccccccccccccccccccccccccccccccc M\x00notes.txt\x00",
			), nil
		case len(args) == 6 && args[0] == "diff-tree" && args[5] == "commit-b":
			return []byte(
				":100644 100644 2222222222222222222222222222222222222222 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb M\x00binary/two\x00",
			), nil
		case len(args) == 3 && args[0] == "cat-file" && args[1] == "-s" && args[2] == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa":
			return []byte("120\n"), nil
		case len(args) == 3 && args[0] == "cat-file" && args[1] == "-s" && args[2] == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb":
			return []byte("120\n"), nil
		case len(args) == 3 && args[0] == "cat-file" && args[1] == "-s" && args[2] == "cccccccccccccccccccccccccccccccccccccccc":
			return []byte("120\n"), nil
		case len(args) == 3 && args[0] == "cat-file" && args[2] == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa":
			return []byte(pointer1), nil
		case len(args) == 3 && args[0] == "cat-file" && args[2] == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb":
			return []byte(pointer2), nil
		case len(args) == 3 && args[0] == "cat-file" && args[2] == "cccccccccccccccccccccccccccccccccccccccc":
			return []byte("not an lfs pointer"), nil
		default:
			return nil, fmt.Errorf("unexpected args: %v", args)
		}
	}

	objects, err := collectLFSObjects([]string{"commit-a", "commit-b"})
	require.NoError(t, err)
	require.Len(t, objects, 1)
	assert.Equal(t, "1111111111111111111111111111111111111111111111111111111111111111", objects[0].OID)
	assert.EqualValues(t, 10, objects[0].Size)
}

// TestValidatePush_RejectsNonFastForward ensures a client cannot publish a
// rewritten branch, including when the same push fast-forwards another ref.
// One accepted ref must not carry a history rewrite onto the server.
func TestValidatePush_RejectsNonFastForward(t *testing.T) {
	t.Setenv("REPLYCANT_LFS_DIR", t.TempDir())
	stubAncestor(t, func(old, new string) (bool, error) {
		if old == hashFFOld && new == hashFFNew {
			return true, nil
		}
		if old == hashOld && new == hashRewritten {
			return false, nil
		}
		t.Errorf("unexpected ancestry check %s %s", old, new)
		return false, nil
	})

	err := validatePush(strings.NewReader(updateLine(hashOld, hashRewritten, "refs/heads/main")))
	require.EqualError(t, err, "push rejected: non-fast-forward update of refs/heads/main")

	err = validatePush(strings.NewReader(
		updateLine(hashFFOld, hashFFNew, "refs/heads/main") +
			updateLine(hashOld, hashRewritten, "refs/heads/topic"),
	))
	require.EqualError(t, err, "push rejected: non-fast-forward update of refs/heads/topic")
}

// TestValidatePush_AllowsFastForwardCreateAndDelete keeps ordinary pushes
// working. Extending a branch, creating one, deleting one, and pushing the
// same tip again are not history rewrites.
func TestValidatePush_AllowsFastForwardCreateAndDelete(t *testing.T) {
	t.Setenv("REPLYCANT_LFS_DIR", "")
	stubAncestor(t, func(old, new string) (bool, error) {
		if old == hashFFOld && new == hashFFNew {
			return true, nil
		}
		t.Errorf("ancestry check only applies to a moved ref, got %s %s", old, new)
		return false, nil
	})

	require.NoError(t, validatePush(strings.NewReader(updateLine(hashFFOld, hashFFNew, "refs/heads/main"))))
	require.NoError(t, validatePush(strings.NewReader(updateLine(zeroHash, hashCreated, "refs/heads/feature"))))
	require.NoError(t, validatePush(strings.NewReader(updateLine(hashOld, zeroHash, "refs/heads/feature"))))
	require.NoError(t, validatePush(strings.NewReader(updateLine(hashOld, hashOld, "refs/heads/main"))))
}

// TestValidatePush_RejectsRewriteWhenLFSDirUnset ensures the ancestry check
// still runs when LFS validation is skipped. An unset store must not make a
// force push look like a push with nothing to verify.
func TestValidatePush_RejectsRewriteWhenLFSDirUnset(t *testing.T) {
	t.Setenv("REPLYCANT_LFS_DIR", "")
	stubAncestor(t, func(old, new string) (bool, error) {
		return false, nil
	})

	err := validatePush(strings.NewReader(updateLine(hashOld, hashRewritten, "refs/heads/main")))
	require.EqualError(t, err, "push rejected: non-fast-forward update of refs/heads/main")
}

// TestValidatePush_RejectsWhenAncestryCheckFails closes the push when git
// cannot decide ancestry. A broken check must not be treated as a
// fast-forward.
func TestValidatePush_RejectsWhenAncestryCheckFails(t *testing.T) {
	t.Setenv("REPLYCANT_LFS_DIR", "")
	stubAncestor(t, func(old, new string) (bool, error) {
		return false, errors.New("git unavailable")
	})

	err := validatePush(strings.NewReader(updateLine(hashOld, hashRewritten, "refs/heads/main")))
	require.ErrorContains(t, err, "refs/heads/main")
	require.ErrorContains(t, err, "git unavailable")
}

// TestGitMergeBaseIsAncestor uses real commits so the hook's fast-forward
// check matches git: a child contains its parent, and a sibling commit does
// not contain the other sibling.
func TestGitMergeBaseIsAncestor(t *testing.T) {
	repo := t.TempDir()
	run := func(args ...string) string {
		t.Helper()
		cmd := exec.Command("git", args...)
		cmd.Dir = repo
		out, err := cmd.CombinedOutput()
		require.NoError(t, err, "git %v: %s", args, out)
		return strings.TrimSpace(string(out))
	}

	run("init", "--initial-branch=main")
	run("-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "base")
	base := run("rev-parse", "HEAD")
	run("-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "child")
	child := run("rev-parse", "HEAD")
	run("checkout", "-b", "side", base)
	run("-c", "user.name=test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "sibling")
	sibling := run("rev-parse", "HEAD")

	t.Chdir(repo)
	ancestor, err := gitMergeBaseIsAncestor(base, child)
	require.NoError(t, err)
	assert.True(t, ancestor, "a child commit contains its parent")

	ancestor, err = gitMergeBaseIsAncestor(child, sibling)
	require.NoError(t, err)
	assert.False(t, ancestor, "a sibling commit does not contain the other sibling")
}

func stubAncestor(t *testing.T, fn func(old, new string) (bool, error)) {
	t.Helper()
	original := ancestorCheck
	ancestorCheck = fn
	t.Cleanup(func() {
		ancestorCheck = original
	})
}

func updateLine(oldHash, newHash, refName string) string {
	return oldHash + " " + newHash + " " + refName + "\n"
}
