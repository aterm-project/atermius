package sshcore

import (
	"bufio"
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
	"strconv"
	"strings"
	"syscall"
)

// Legacy SCP for systems without an SFTP subsystem. The remote command
// receives a single quoted path. Only one regular file can be transferred,
// and neither end chooses the other end's destination name.
func scpCommand(remote string, upload, overwrite bool) string {
	quoted := "'" + strings.ReplaceAll(remote, "'", "'\\''") + "'"
	if !upload {
		return "test -f " + quoted + " && exec scp -f " + quoted
	}
	publish := "ln -T -- \"$tmp/data\" \"$file\""
	if overwrite {
		publish = "test ! -L \"$file\" && { test ! -e \"$file\" || test -f \"$file\"; } && mv -fT -- \"$tmp/data\" \"$file\""
	}
	return "umask 077; file=" + quoted + `; tmp=$(mktemp -d "${file%/*}/.atermius-scp.XXXXXXXX") || exit 1
trap 'rm -f -- "$tmp/data"; rmdir -- "$tmp"' EXIT
scp -t "$tmp/data" && ` + publish
}
func scpACK(reader *bufio.Reader) error {
	code, err := reader.ReadByte()
	if err != nil {
		return err
	}
	if code != 0 {
		return errors.New("the remote SCP command rejected the transfer")
	}
	return nil
}
func scpSize(reader *bufio.Reader, want string) (int64, error) {
	line, err := reader.ReadSlice('\n')
	if err != nil {
		return 0, errors.New("invalid SCP file header")
	}
	fields := strings.SplitN(string(line[:len(line)-1]), " ", 3)
	if len(fields) != 3 || len(fields[0]) != 5 || fields[0][0] != 'C' || fields[2] != want {
		return 0, errors.New("SCP did not supply the requested regular file")
	}
	if _, err := strconv.ParseUint(fields[0][1:], 8, 16); err != nil {
		return 0, errors.New("invalid SCP permissions")
	}
	size, err := strconv.ParseUint(fields[1], 10, 63)
	if err != nil {
		return 0, errors.New("invalid SCP size")
	}
	return int64(size), nil
}
func (t Target) scp(ctx context.Context, root *os.Root, in FileCopy) (CopyResult, error) {
	upload := in.Direction == Upload
	remote, local := in.Source, in.Destination
	if upload {
		remote, local = in.Destination, in.Source
	}
	args, err := t.channelArgs()
	if err != nil {
		return CopyResult{}, err
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := sshCommand(ctx, append(args, scpCommand(remote, upload, in.Overwrite)))
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return CopyResult{}, err
	}
	defer stdin.Close()
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return CopyResult{}, err
	}
	defer stdout.Close()
	reader := bufio.NewReaderSize(stdout, 8192)
	digest := sha256.New()
	var file *os.File
	var size int64
	var stage string
	if upload {
		file, err = openLocalRegular(root, local)
		if err != nil {
			return CopyResult{}, err
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil {
			return CopyResult{}, err
		}
		size = info.Size()
	} else {
		info, err := root.Lstat(local)
		if err := checkCopyDestination(info, err, in.Overwrite); err != nil {
			return CopyResult{}, err
		}
		stage = filepath.Join(filepath.Dir(local), ".atermius-scp-"+rand.Text())
		file, err = root.OpenFile(stage, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return CopyResult{}, err
		}
		defer root.Remove(stage)
		defer file.Close()
	}
	if err := cmd.Start(); err != nil {
		return CopyResult{}, err
	}
	defer func() {
		if cmd.ProcessState == nil {
			cancel()
			_ = cmd.Wait()
		}
	}()
	if upload {
		if err := scpACK(reader); err != nil {
			return CopyResult{}, err
		}
		if _, err := fmt.Fprintf(stdin, "C0600 %d data\n", size); err != nil {
			return CopyResult{}, err
		}
		if err := scpACK(reader); err != nil {
			return CopyResult{}, err
		}
		if _, err := io.CopyN(io.MultiWriter(stdin, digest), file, size); err != nil {
			return CopyResult{}, err
		}
	} else {
		if _, err := stdin.Write([]byte{0}); err != nil {
			return CopyResult{}, err
		}
		size, err = scpSize(reader, path.Base(remote))
		if err != nil {
			return CopyResult{}, err
		}
		if _, err := stdin.Write([]byte{0}); err != nil {
			return CopyResult{}, err
		}
		if _, err := io.CopyN(io.MultiWriter(file, digest), reader, size); err != nil {
			return CopyResult{}, err
		}
		if err := file.Close(); err != nil {
			return CopyResult{}, err
		}
		if err := scpACK(reader); err != nil {
			return CopyResult{}, err
		}
	}
	if _, err := stdin.Write([]byte{0}); err != nil {
		return CopyResult{}, err
	}
	if upload {
		if err := scpACK(reader); err != nil {
			return CopyResult{}, err
		}
	}
	stdin.Close()
	if _, err := reader.ReadByte(); err != io.EOF {
		return CopyResult{}, errors.New("unexpected trailing SCP data")
	}
	if err := cmd.Wait(); err != nil {
		return CopyResult{}, fmt.Errorf("remote SCP transfer or destination publish failed: %w", err)
	}
	if !upload {
		if in.Overwrite {
			err = root.Rename(stage, local)
		} else {
			err = root.Link(stage, local)
		}
		if err != nil {
			return CopyResult{}, err
		}
	}
	return CopyResult{Bytes: size, SHA256: hex.EncodeToString(digest.Sum(nil))}, nil
}

func openLocalRegular(root *os.Root, name string) (*os.File, error) {
	f, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		f.Close()
		return nil, errors.New("SCP source must be a regular file")
	}
	return f, nil
}
