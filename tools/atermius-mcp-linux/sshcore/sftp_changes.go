package sshcore

import (
	"context"
	"crypto/sha256"
	"fmt"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/pkg/sftp"
)

type SyncFile struct {
	Path     string `json:"path"`
	Text     string `json:"text"`
	Expected string `json:"expected_sha256,omitempty"`
}

func patchText(text, old, replacement string) (string, error) {
	if old == "" || !strings.Contains(text, old) || strings.Index(text, old) != strings.LastIndex(text, old) {
		return "", sftpFileError("patch_conflict", "old_text must occur exactly once.")
	}
	return strings.Replace(text, old, replacement, 1), nil
}

// Validate the entire manifest and order parents before children. Include
// the supplied root's ancestors, so a symlink there cannot redirect a sync.
func syncPaths(root string, files []SyncFile) ([]string, error) {
	invalid := sftpFileError("invalid_path", "Use distinct relative paths under an absolute directory, without dot, parent or empty components.")
	if checkedSFTPPath(root) != nil || path.Clean(root) != root || strings.Contains(root, "\\") || len(files) < 1 || len(files) > 32 {
		return nil, invalid
	}
	dirs := []string{}
	seen := map[string]bool{}
	targets := map[string]bool{}
	for _, file := range files {
		full := path.Join(root, file.Path)
		if file.Path == "" || file.Path == "." || file.Path == ".." || strings.HasPrefix(file.Path, "../") || path.IsAbs(file.Path) || path.Clean(file.Path) != file.Path || strings.Contains(file.Path, "\\") || checkedSFTPPath(full) != nil || targets[full] || seen[full] {
			return nil, invalid
		}
		if len(file.Text) > SFTPTextLimit || !utf8.ValidString(file.Text) || strings.ContainsRune(file.Text, 0) {
			return nil, sftpFileError("invalid_text", "Use UTF-8 text up to 64 KiB without NUL.")
		}
		targets[full] = true
		for i := 1; i < len(full); i++ {
			if full[i] != '/' {
				continue
			}
			dir := full[:i]
			if targets[dir] {
				return nil, invalid
			}
			if !seen[dir] {
				seen[dir] = true
				dirs = append(dirs, dir)
			}
			if len(dirs) > 128 {
				return nil, invalid
			}
		}
	}
	return dirs, nil
}

func (t Target) syncDirectory(ctx context.Context, c *sftp.Client, in SFTPFileRequest) (map[string]any, error) {
	dirs, err := syncPaths(in.Path, in.Files)
	if err != nil {
		return nil, err
	}
	preview := in.DryRun == nil || *in.DryRun
	create := []string{}
	for _, dir := range dirs {
		stat, err := sftpStat(c, dir)
		if err != nil {
			return nil, err
		}
		if stat["exists"] == false && strings.HasPrefix(dir, strings.TrimSuffix(in.Path, "/")+"/") {
			create = append(create, dir)
		} else if stat["type"] != "directory" {
			return nil, sftpFileError("invalid_path", "Missing root, symbolic link or non-directory in path.")
		}
	}
	rows := make([]map[string]any, len(in.Files))
	for i, file := range in.Files {
		full := path.Join(in.Path, file.Path)
		stat, err := sftpStat(c, full)
		if err != nil {
			return nil, err
		}
		row := map[string]any{"path": file.Path, "action": "create"}
		digest := ""
		if stat["exists"] == true {
			data, _, err := readSFTPText(c, full)
			if err != nil {
				return nil, err
			}
			digest = fmt.Sprintf("%x", sha256.Sum256(data))
			row["sha256"] = digest
			row["action"] = "replace"
			if strings.TrimPrefix(string(data), "\ufeff") == file.Text {
				row["action"] = "unchanged"
			}
		}
		if file.Expected != "" && !strings.EqualFold(digest, file.Expected) {
			return nil, sftpFileError("file_changed", "Preview again. A file has changed.")
		}
		if !preview && row["action"] == "replace" && file.Expected == "" {
			return nil, sftpFileError("baseline_required", "Supply expected_sha256 for every replacement.")
		}
		rows[i] = row
	}
	if !preview {
		for _, dir := range create {
			if err := c.Mkdir(dir); err != nil {
				return nil, err
			}
		}
		for i, file := range in.Files {
			if rows[i]["action"] == "unchanged" {
				continue
			}
			saved, err := t.sftpWriteText(ctx, c, SFTPFileRequest{Path: path.Join(in.Path, file.Path), Mode: rows[i]["action"].(string), ExpectedSHA256: file.Expected, Text: file.Text})
			if err != nil {
				return nil, err
			}
			rows[i]["saved"] = saved["saved"]
			rows[i]["permission_restore_failed"] = saved["permission_restore_failed"]
		}
	}
	return map[string]any{"dry_run": preview, "files": rows, "directories": create}, nil
}
