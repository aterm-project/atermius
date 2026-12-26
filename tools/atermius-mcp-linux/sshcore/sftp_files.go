package sshcore

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/pkg/sftp"
)

const SFTPTextLimit = 64 << 10

type SFTPFileRequest struct {
	OldText        string     `json:"old_text,omitempty"`
	NewText        string     `json:"new_text,omitempty"`
	Files          []SyncFile `json:"files,omitempty"`
	DryRun         *bool      `json:"dry_run,omitempty"`
	Path           string     `json:"path,omitempty"`
	From           string     `json:"from,omitempty"`
	To             string     `json:"to,omitempty"`
	Text           string     `json:"text,omitempty"`
	Mode           string     `json:"mode,omitempty"`
	ExpectedSHA256 string     `json:"expected_sha256,omitempty"`
	Type           string     `json:"type,omitempty"`
	Offset         int        `json:"offset,omitempty"`
	Limit          int        `json:"limit,omitempty"`
}

type SFTPFileError struct {
	Code, Message string
}

func (e *SFTPFileError) Error() string { return e.Message }

func sftpFileError(code, message string) error { return &SFTPFileError{code, message} }

func checkedSFTPPath(name string) error {
	if !path.IsAbs(name) || len(name) > 4096 || strings.ContainsFunc(name, unicode.IsControl) {
		return sftpFileError("invalid_arguments", "Remote paths must be absolute and contain no control characters.")
	}
	return nil
}

func (t Target) SFTPFile(ctx context.Context, operation string, in SFTPFileRequest) (map[string]any, error) {
	if operation == "sftp_rename" {
		if err := checkedSFTPPath(in.To); err != nil {
			return nil, err
		}
		in.Path = in.From
	}
	if err := checkedSFTPPath(in.Path); err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	client, closeChannel, err := t.openSFTP(ctx)
	if err != nil {
		return nil, err
	}
	defer closeChannel()

	result, err := t.sftpFile(ctx, client, operation, in)
	switch {
	case err == nil:
		return result, nil
	case ctx.Err() != nil:
		return nil, ctx.Err()
	case errors.Is(err, os.ErrNotExist):
		return nil, sftpFileError("not_found", "The remote file or directory was not found.")
	case errors.Is(err, os.ErrPermission):
		return nil, sftpFileError("permission_denied", "The remote server denied permission.")
	default:
		return nil, err
	}
}

func (t Target) sftpFile(ctx context.Context, c *sftp.Client, operation string, in SFTPFileRequest) (map[string]any, error) {
	switch operation {
	case "sftp_list":
		return sftpList(ctx, c, in)
	case "sftp_stat":
		return sftpStat(c, in.Path)
	case "sftp_read_text":
		data, _, err := readSFTPText(c, in.Path)
		if err != nil {
			return nil, err
		}
		return map[string]any{"path": in.Path, "text": strings.TrimPrefix(string(data), "\ufeff"), "sha256": fmt.Sprintf("%x", sha256.Sum256(data)), "bytes": len(data)}, nil
	case "sftp_patch_text":
		data, _, err := readSFTPText(c, in.Path)
		if err != nil {
			return nil, err
		}
		if !strings.EqualFold(in.ExpectedSHA256, fmt.Sprintf("%x", sha256.Sum256(data))) {
			return nil, sftpFileError("file_changed", "Read the current file before patching.")
		}
		in.Text, err = patchText(string(data), in.OldText, in.NewText)
		if err != nil {
			return nil, err
		}
		in.Mode = "replace"
		return t.sftpWriteText(ctx, c, in)
	case "sftp_sync_directory":
		return t.syncDirectory(ctx, c, in)
	case "sftp_write_text":
		return t.sftpWriteText(ctx, c, in)
	case "sftp_mkdir":
		if err := checkAbsent(c, in.Path); err != nil {
			return nil, err
		}
		return map[string]any{"created": true, "path": in.Path}, c.Mkdir(in.Path)
	case "sftp_rename":
		if err := checkAbsent(c, in.To); err != nil {
			return nil, err
		}
		return map[string]any{"renamed": true, "from": in.From, "to": in.To}, c.Rename(in.From, in.To)
	case "sftp_remove":
		info, err := c.Lstat(in.Path)
		if err != nil {
			return nil, err
		}
		if info.IsDir() != (in.Type == "directory") {
			return nil, sftpFileError("type_mismatch", "The remote path type differs from the requested type.")
		}
		if info.IsDir() {
			err = c.RemoveDirectory(in.Path)
			var status *sftp.StatusError
			if errors.As(err, &status) && status.FxCode() == sftp.ErrSSHFxFailure {
				return nil, sftpFileError("directory_not_empty", "The server refused to remove the directory. Directories must be empty.")
			}
		} else {
			err = c.Remove(in.Path)
		}
		return map[string]any{"removed": true, "path": in.Path, "type": in.Type}, err
	default:
		return nil, sftpFileError("invalid_arguments", "Unknown SFTP file operation.")
	}
}

func sftpList(ctx context.Context, c *sftp.Client, in SFTPFileRequest) (map[string]any, error) {
	if in.Limit == 0 {
		in.Limit = 100
	}
	if in.Limit < 1 || in.Limit > 200 || in.Offset < 0 || in.Offset > 1000000 {
		return nil, sftpFileError("invalid_arguments", "Invalid directory pagination.")
	}
	entries, err := c.ReadDirContext(ctx, in.Path)
	if err != nil {
		return nil, err
	}
	items := make([]map[string]any, 0, in.Limit)
	result := map[string]any{}
	for i, entry := range entries {
		if i < in.Offset {
			continue
		}
		if len(items) == in.Limit {
			result["next_offset"] = in.Offset + len(items)
			break
		}
		items = append(items, map[string]any{
			"name": entry.Name(), "size": entry.Size(), "modified_at": entry.ModTime().Unix(),
			"is_directory": entry.IsDir(), "is_file": entry.Mode().IsRegular(),
		})
	}
	result["items"] = items
	return result, nil
}

func sftpStat(c *sftp.Client, name string) (map[string]any, error) {
	info, err := c.Lstat(name)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]any{"path": name, "exists": false}, nil
	}
	if err != nil {
		return nil, err
	}
	kind := "other"
	switch {
	case info.IsDir():
		kind = "directory"
	case info.Mode().IsRegular():
		kind = "file"
	case info.Mode()&os.ModeSymlink != 0:
		kind = "symlink"
	}
	result := map[string]any{"path": name, "exists": true, "type": kind, "size": info.Size(), "modified_at": info.ModTime().Unix()}
	if attrs, ok := info.Sys().(*sftp.FileStat); ok {
		result["permissions"] = fmt.Sprintf("%04o", attrs.Mode&07777)
		result["uid"], result["gid"] = attrs.UID, attrs.GID
	}
	return result, nil
}

func checkAbsent(c *sftp.Client, name string) error {
	_, err := c.Lstat(name)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return sftpFileError("already_exists", "The remote destination already exists.")
}

func readSFTPText(c *sftp.Client, name string) ([]byte, os.FileMode, error) {
	info, err := c.Lstat(name)
	if err != nil {
		return nil, 0, err
	}
	if !info.Mode().IsRegular() {
		return nil, 0, sftpFileError("not_regular", "Only regular remote files can be opened as text.")
	}
	if info.Size() > SFTPTextLimit {
		return nil, 0, sftpFileError("file_too_large", "Remote text exceeds the 64 KiB MCP limit.")
	}
	file, err := c.Open(name)
	if err != nil {
		return nil, 0, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, SFTPTextLimit+1))
	if err != nil {
		return nil, 0, err
	}
	if len(data) > SFTPTextLimit {
		return nil, 0, sftpFileError("file_too_large", "Remote text exceeds the 64 KiB MCP limit.")
	}
	if !utf8.Valid(data) || bytes.IndexByte(data, 0) >= 0 {
		return nil, 0, sftpFileError("invalid_text", "Remote file is not UTF-8 text.")
	}
	return data, info.Mode().Perm(), nil
}

func (t Target) sftpWriteText(ctx context.Context, c *sftp.Client, in SFTPFileRequest) (map[string]any, error) {
	if !validRemoteFile(in.Path) || !utf8.ValidString(in.Text) || strings.ContainsRune(in.Text, 0) {
		return nil, sftpFileError("invalid_arguments", "Use an absolute file path and valid UTF-8 text.")
	}
	if len(in.Text) > SFTPTextLimit {
		return nil, sftpFileError("file_too_large", "Text exceeds the 64 KiB MCP limit.")
	}
	replace := in.Mode == "replace"
	mode := os.FileMode(0600)
	var verify func() error
	if replace {
		expected, err := hex.DecodeString(in.ExpectedSHA256)
		if err != nil || len(expected) != sha256.Size {
			return nil, sftpFileError("baseline_required", "Replace requires expected_sha256 from sftp_read_text.")
		}
		verify = func() error {
			data, permissions, err := readSFTPText(c, in.Path)
			if err != nil {
				return err
			}
			sum := sha256.Sum256(data)
			if !bytes.Equal(sum[:], expected) {
				return sftpFileError("file_changed", "The remote file changed. Read it again before saving.")
			}
			mode = permissions
			return nil
		}
		if err := verify(); err != nil {
			return nil, err
		}
	} else {
		if in.ExpectedSHA256 != "" {
			return nil, sftpFileError("invalid_arguments", "Create mode does not accept expected_sha256.")
		}
		if err := checkAbsent(c, in.Path); err != nil {
			return nil, err
		}
	}
	if _, err := t.writeRemoteFile(ctx, c, strings.NewReader(in.Text), in.Path, false, replace, verify); err != nil {
		return nil, err
	}
	restoreFailed := mode != 0600 && c.Chmod(in.Path, mode) != nil
	return map[string]any{"saved": true, "path": in.Path, "permission_restore_failed": restoreFailed}, nil
}
