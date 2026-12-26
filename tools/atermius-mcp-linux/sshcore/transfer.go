package sshcore

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode"

	"github.com/pkg/sftp"
)

type CopyDirection int

const (
	CopyRemote CopyDirection = iota
	Upload
	Download
)

type FileCopy struct {
	SCP            bool
	Direction      CopyDirection
	Source         string
	Destination    string
	Overwrite      bool
	TimeoutSeconds int
}

type CopyResult struct {
	Bytes  int64  `json:"bytes_copied"`
	SHA256 string `json:"sha256"`
}

func (t Target) openSFTP(ctx context.Context) (*sftp.Client, func(), error) {
	args, err := t.channelArgs("-s")
	if err != nil {
		return nil, nil, err
	}
	cmd := sshCommand(ctx, append(args, "sftp"))
	in, err := cmd.StdinPipe()
	if err != nil {
		return nil, nil, err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return nil, nil, err
	}
	var diagnostic = cappedBuffer{max: 2048}
	cmd.Stderr = &diagnostic
	if err = cmd.Start(); err != nil {
		return nil, nil, err
	}
	client, err := sftp.NewClientPipe(out, in)
	stop := func() {
		_ = cmd.Cancel()
		_ = cmd.Wait()
	}
	if err != nil {
		stop()
		if ctx.Err() != nil {
			return nil, nil, ctx.Err()
		}
		if stderr := strings.TrimSpace(diagnostic.buf.String()); stderr != "" {
			return nil, nil, fmt.Errorf("open SFTP subsystem: %s", stderr)
		}
		return nil, nil, fmt.Errorf("open SFTP subsystem: %w", err)
	}
	return client, func() { stop(); _ = client.Close() }, nil
}

func validRemoteFile(name string) bool {
	return path.IsAbs(name) && !strings.HasSuffix(name, "/") && !slices.Contains(strings.Split(name, "/"), "..")
}

func localFile(root, name string) (string, error) {
	var err error
	if filepath.IsAbs(name) {
		name, err = filepath.Rel(root, name)
	}
	if err != nil || !filepath.IsLocal(name) || filepath.Clean(name) == "." {
		return "", errors.New("local path must point to a file inside the configured transfer directory")
	}
	return filepath.Clean(name), nil
}

type fileReader interface {
	io.ReadCloser
	Stat() (os.FileInfo, error)
}

func openCopySource(client *sftp.Client, local *os.Root, name string, localSource bool) (fileReader, error) {
	if localSource {
		return local.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	}
	// Check before opening so a stable FIFO or device cannot block the server's open.
	info, err := client.Stat(name)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("source must be a regular file")
	}
	return client.Open(name)
}

func checkCopyDestination(info os.FileInfo, err error, overwrite bool) error {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return nil
	case err != nil:
		return err
	case !overwrite:
		return errors.New("destination already exists; specify overwrite to replace a regular file")
	case !info.Mode().IsRegular():
		return errors.New("destination must be a regular file")
	default:
		return nil
	}
}

func copyFileData(ctx context.Context, destination io.WriteCloser, source io.Reader, upload bool) (CopyResult, error) {
	digest := sha256.New()
	var count int64
	var err error
	if upload {
		count, err = destination.(*sftp.File).ReadFromWithConcurrency(io.TeeReader(source, digest), 16)
	} else {
		count, err = io.Copy(io.MultiWriter(destination, digest), source)
	}
	closeErr := destination.Close()
	if err = errors.Join(err, closeErr, ctx.Err()); err != nil {
		return CopyResult{}, err
	}
	return CopyResult{Bytes: count, SHA256: hex.EncodeToString(digest.Sum(nil))}, nil
}

func copyToLocal(ctx context.Context, root *os.Root, source io.Reader, destination, temp string, overwrite bool) (CopyResult, error) {
	info, err := root.Lstat(destination)
	if err = checkCopyDestination(info, err, overwrite); err != nil {
		return CopyResult{}, err
	}
	stage := filepath.Join(filepath.Dir(destination), temp)
	output, err := root.OpenFile(stage, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return CopyResult{}, err
	}
	removeStage := true
	defer func() {
		if removeStage {
			_ = root.Remove(stage)
		}
	}()
	result, err := copyFileData(ctx, output, source, false)
	if err != nil {
		return CopyResult{}, err
	}
	if overwrite {
		err = root.Rename(stage, destination)
		removeStage = err != nil
	} else {
		err = root.Link(stage, destination)
	}
	if err != nil {
		return CopyResult{}, fmt.Errorf("publish local file: %w", err)
	}
	return result, nil
}

func (t Target) writeRemoteFile(ctx context.Context, client *sftp.Client, source io.Reader, destination string, upload, overwrite bool, beforePublish func() error) (CopyResult, error) {
	info, err := client.Lstat(destination)
	if err = checkCopyDestination(info, err, overwrite); err != nil {
		return CopyResult{}, err
	}
	if overwrite {
		if _, ok := client.HasExtension("posix-rename@openssh.com"); !ok {
			return CopyResult{}, errors.New("remote SFTP server does not support atomic overwrite")
		}
	}
	stage := path.Join(path.Dir(destination), ".atermius-transfer-"+rand.Text())
	output, err := client.OpenFile(stage, os.O_WRONLY|os.O_CREATE|os.O_EXCL)
	if err != nil {
		return CopyResult{}, err
	}
	removeStage := true
	defer func() {
		if !removeStage {
			return
		}
		if err := client.Remove(stage); err != nil && ctx.Err() != nil {
			// Cancellation closes the transfer channel. Reuse the master for
			// best-effort cleanup if the transport itself is still available.
			cleanup, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			if another, closeChannel, err := t.openSFTP(cleanup); err == nil {
				defer closeChannel()
				_ = another.Remove(stage)
			}
		}
	}()
	if err := output.Chmod(0600); err != nil {
		_ = output.Close()
		return CopyResult{}, err
	}
	result, err := copyFileData(ctx, output, source, upload)
	if err != nil {
		return CopyResult{}, err
	}
	if beforePublish != nil {
		if err = beforePublish(); err != nil {
			return CopyResult{}, err
		}
	}
	if overwrite {
		err = client.PosixRename(stage, destination)
		removeStage = err != nil
	} else if _, ok := client.HasExtension("hardlink@openssh.com"); ok {
		err = client.Link(stage, destination)
	} else {
		err = client.Rename(stage, destination)
		removeStage = err != nil
	}
	if err != nil {
		return CopyResult{}, fmt.Errorf("publish remote file: %w", err)
	}
	return result, nil
}

func (t Target) CopyFile(ctx context.Context, root string, in FileCopy) (CopyResult, error) {
	if in.TimeoutSeconds == 0 {
		in.TimeoutSeconds = 120
	}
	if in.TimeoutSeconds < 1 || in.TimeoutSeconds > 300 {
		return CopyResult{}, errors.New("timeout_seconds must be 1..300")
	}
	for _, name := range []string{in.Source, in.Destination} {
		if name == "" || len(name) > 4096 || strings.ContainsFunc(name, unicode.IsControl) {
			return CopyResult{}, errors.New("file paths must be nonempty and contain no control characters")
		}
	}
	if (in.Direction != Upload && !validRemoteFile(in.Source)) ||
		(in.Direction != Download && !validRemoteFile(in.Destination)) {
		return CopyResult{}, errors.New("remote file paths must be absolute and cannot contain parent segments")
	}
	if in.Direction == CopyRemote && path.Clean(in.Source) == path.Clean(in.Destination) {
		return CopyResult{}, errors.New("source and destination must differ")
	}
	var local *os.Root
	if in.Direction != CopyRemote {
		if root == "" {
			return CopyResult{}, errors.New("local transfers require a configured transfer directory")
		}
		localName := &in.Source
		if in.Direction == Download {
			localName = &in.Destination
		}
		var err error
		if *localName, err = localFile(root, *localName); err != nil {
			return CopyResult{}, err
		}
		local, err = os.OpenRoot(root)
		if err != nil {
			return CopyResult{}, fmt.Errorf("open local transfer directory: %w", err)
		}
		defer local.Close()
	}

	ctx, cancel := context.WithTimeout(ctx, time.Duration(in.TimeoutSeconds)*time.Second)
	defer cancel()
	if in.SCP {
		if local == nil || (in.Direction != Upload && in.Direction != Download) {
			return CopyResult{}, errors.New("SCP requires an upload or download")
		}
		return t.scp(ctx, local, in)
	}
	client, closeChannel, err := t.openSFTP(ctx)
	if err != nil {
		return CopyResult{}, err
	}
	defer closeChannel()
	source, err := openCopySource(client, local, in.Source, in.Direction == Upload)
	if err != nil {
		return CopyResult{}, fmt.Errorf("open source: %w", err)
	}
	defer source.Close()
	info, err := source.Stat()
	if err != nil {
		return CopyResult{}, err
	}
	if !info.Mode().IsRegular() {
		return CopyResult{}, errors.New("source must be a regular file")
	}

	if in.Direction == Download {
		return copyToLocal(ctx, local, source, in.Destination, ".atermius-transfer-"+rand.Text(), in.Overwrite)
	}
	return t.writeRemoteFile(ctx, client, source, in.Destination, in.Direction == Upload, in.Overwrite, nil)
}
