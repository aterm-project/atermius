package sshcore

import (
	"context"
	"io"
	"os/exec"
	"sync"
)

type shell struct {
	io.Reader
	io.WriteCloser
	cmd  *exec.Cmd
	once sync.Once
}

func (s *shell) Close() error {
	s.once.Do(func() { s.WriteCloser.Close(); _ = s.cmd.Cancel(); _ = s.cmd.Wait() })
	return nil
}

// Shell opens a PTY on this authenticated ControlMaster. Closing the PTY
// leaves other channels (for example SFTP) untouched.
func (t Target) Shell(ctx context.Context) (io.ReadWriteCloser, error) {
	args, err := t.channelArgs("-tt")
	if err != nil {
		return nil, err
	}
	cmd := sshCommand(ctx, args)
	in, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		in.Close()
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		out.Close()
		in.Close()
		return nil, err
	}
	return &shell{Reader: out, WriteCloser: in, cmd: cmd}, nil
}
