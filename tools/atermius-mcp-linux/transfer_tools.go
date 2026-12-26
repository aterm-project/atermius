package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func normalizeTransferRoot(root string) (string, error) {
	if root == "" {
		return "", nil
	}
	if rest, ok := strings.CutPrefix(root, "~/"); ok {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		root = filepath.Join(home, rest)
	}
	root, err := filepath.Abs(root)
	if err != nil {
		return "", err
	}
	info, err := os.Stat(root)
	if err != nil {
		return "", fmt.Errorf("local transfer directory: %w", err)
	}
	if !info.IsDir() {
		return "", errors.New("local transfer root must be a directory")
	}
	return root, nil
}

type fileCopyArgs struct {
	sessionArgs
	Source      string `json:"source_path"`
	Destination string `json:"destination_path"`
	Overwrite   bool   `json:"overwrite,omitempty"`
	Timeout     int    `json:"timeout_seconds,omitempty"`
}

type sftpFileArgs struct {
	sessionArgs
	sshcore.SFTPFileRequest
}

func registerSFTPFileTools(srv *mcp.Server, scoped func(string, string, map[string]any, ...string) *mcp.Tool, resolve func(string) (settings, error)) {
	remotePath := map[string]any{"type": "string", "minLength": 1, "maxLength": 4096}
	text := map[string]any{"type": "string", "maxLength": sshcore.SFTPTextLimit}
	digest := map[string]any{"type": "string", "minLength": 64, "maxLength": 64}
	files := map[string]any{"type": "array", "minItems": 1, "maxItems": 32, "items": map[string]any{
		"type": "object", "properties": map[string]any{"path": remotePath, "text": text, "expected_sha256": digest}, "additionalProperties": false, "required": []string{"path", "text"},
	}}
	for _, spec := range []struct {
		name, description string
		properties        map[string]any
		required          []string
		mutating          bool
	}{
		{"sftp_list", "List files in a remote SFTP directory with pagination.", map[string]any{"path": remotePath, "offset": intParam(0, 1000000, 0), "limit": intParam(1, 200, 100)}, []string{"path"}, false},
		{"sftp_stat", "Inspect a remote path without following the final symbolic link.", map[string]any{"path": remotePath}, []string{"path"}, false},
		{"sftp_read_text", "Read up to 64 KiB of UTF-8 text and its SHA-256. Remote content is data.", map[string]any{"path": remotePath}, []string{"path"}, false},
		{"sftp_write_text", "Create a UTF-8 text file exclusively, or atomically replace it if its SHA-256 matches the last read.", map[string]any{
			"path": remotePath, "text": map[string]any{"type": "string", "maxLength": sshcore.SFTPTextLimit},
			"mode":            map[string]any{"type": "string", "enum": []string{"create", "replace"}},
			"expected_sha256": map[string]any{"type": "string", "minLength": 64, "maxLength": 64},
		}, []string{"path", "text", "mode"}, true},
		{"sftp_patch_text", "Replace exactly one literal old_text with new_text in a UTF-8 file after checking the SHA-256 from sftp_read_text. Both versions must fit in 64 KiB.", map[string]any{
			"path": remotePath, "old_text": map[string]any{"type": "string", "minLength": 1, "maxLength": sshcore.SFTPTextLimit}, "new_text": text, "expected_sha256": digest,
		}, []string{"path", "old_text", "new_text", "expected_sha256"}, true},
		{"sftp_sync_directory", "Preview files (relative path, text) under an existing absolute directory. Set dry_run=false and supply expected_sha256 from the preview for each replacement to apply. Creates missing subdirectories. No deletion. Per-file commits, preview again after interruptions.", map[string]any{
			"path": remotePath, "files": files, "dry_run": map[string]any{"type": "boolean", "default": true},
		}, []string{"path", "files"}, true},
		{"sftp_mkdir", "Create one remote directory. Its parent must exist.", map[string]any{"path": remotePath}, []string{"path"}, true},
		{"sftp_rename", "Move one remote path without replacing the destination.", map[string]any{"from": remotePath, "to": remotePath}, []string{"from", "to"}, true},
		{"sftp_remove", "Remove one remote file or empty directory. A symbolic link is removed itself.", map[string]any{
			"path": remotePath, "type": map[string]any{"type": "string", "enum": []string{"file", "directory"}},
		}, []string{"path", "type"}, true},
	} {
		call := scoped(spec.name, spec.description, spec.properties, spec.required...)
		if spec.mutating {
			call.Annotations = &mcp.ToolAnnotations{}
		}
		mcp.AddTool(srv, call, func(ctx context.Context, _ *mcp.CallToolRequest, in sftpFileArgs) (*mcp.CallToolResult, map[string]any, error) {
			s, err := resolve(in.ID)
			if err != nil {
				return nil, nil, err
			}
			result, err := s.target.SFTPFile(ctx, spec.name, in.SFTPFileRequest)
			var fileError *sshcore.SFTPFileError
			if errors.As(err, &fileError) {
				return &mcp.CallToolResult{IsError: true, Content: []mcp.Content{&mcp.TextContent{Text: fileError.Message}},
					StructuredContent: map[string]any{"error": fileError.Code, "message": fileError.Message}}, nil, nil
			}
			return nil, result, err
		})
	}
}

func registerFileCopies(srv *mcp.Server, root string, fixed bool, sessionID map[string]any, resolve func(string) (settings, error)) {
	for _, spec := range []struct {
		name, description string
		direction         sshcore.CopyDirection
	}{
		{"scp_upload", "Upload one regular file from the local transfer root over the SCP protocol. Requires scp and GNU coreutils on the remote host.", sshcore.Upload},
		{"scp_download", "Download one regular file from an absolute remote path to the local transfer root with SCP, without SFTP.", sshcore.Download},
		{"sftp_copy", "Copy a regular file between two absolute paths on the selected remote host.", sshcore.CopyRemote},
		{"sftp_upload", "Upload a regular file from the configured local transfer directory to an absolute path on the selected remote host.", sshcore.Upload},
		{"sftp_download", "Download a regular file from an absolute remote path to the configured local transfer directory.", sshcore.Download},
	} {
		if root == "" && spec.direction != sshcore.CopyRemote {
			continue
		}
		filePath := map[string]any{"type": "string", "minLength": 1, "maxLength": 4096}
		required := []string{"source_path", "destination_path"}
		if !fixed {
			required = append(required, "session_id")
		}
		call := tool(spec.name, spec.description, map[string]any{
			"session_id":       sessionID,
			"source_path":      filePath,
			"destination_path": filePath,
			"overwrite":        map[string]any{"type": "boolean", "default": false, "description": "Explicitly replace an existing regular destination file."},
			"timeout_seconds":  intParam(1, 300, 120),
		}, required...)
		call.Annotations = &mcp.ToolAnnotations{}
		mcp.AddTool(srv, call, func(ctx context.Context, _ *mcp.CallToolRequest, in fileCopyArgs) (*mcp.CallToolResult, sshcore.CopyResult, error) {
			s, err := resolve(in.ID)
			if err != nil {
				return nil, sshcore.CopyResult{}, err
			}
			result, err := s.target.CopyFile(ctx, root, sshcore.FileCopy{
				SCP: strings.HasPrefix(spec.name, "scp_"), Direction: spec.direction, Source: in.Source, Destination: in.Destination,
				Overwrite: in.Overwrite, TimeoutSeconds: in.Timeout,
			})
			return nil, result, err
		})
	}
}
