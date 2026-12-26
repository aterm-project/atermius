package sshcore

import (
	"context"
	"errors"
	"io"
	"os/exec"
	"strings"
)

// Command opens a single channel on the authenticated master. A remote
// nonzero status is a result. OpenSSH reserves 255 for transport errors,
// indistinguishable from a remote command explicitly returning 255.
func (t Target) Command(ctx context.Context, command, stdin string, stdout, stderr io.Writer) (int, error) {
	if len(command) == 0 || len(command) > 100000 || strings.ContainsRune(command, 0) {
		return -1, errors.New("command must contain 1..100000 bytes and no NUL")
	}
	args, err := t.channelArgs()
	if err != nil {
		return -1, err
	}
	cmd := sshCommand(ctx, append(args, command))
	cmd.Stdin = strings.NewReader(stdin)
	cmd.Stdout, cmd.Stderr = stdout, stderr
	err = cmd.Run()
	if ctx.Err() != nil {
		return -1, ctx.Err()
	}
	if err == nil {
		return 0, nil
	}
	var status *exec.ExitError
	if errors.As(err, &status) && status.ExitCode() >= 0 {
		return status.ExitCode(), nil
	}
	return -1, err
}
