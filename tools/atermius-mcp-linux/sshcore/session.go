package sshcore

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

// Session owns one foreground OpenSSH control master. Each session has its own
// private socket, independent of interactive CLI connections to the same host.
type Session struct {
	Target Target
	cmd    *exec.Cmd
	done   chan struct{}
}

func (s *Session) Done() <-chan struct{} { return s.done }

func (s *Session) loginArgs(tty bool) ([]string, error) {
	if s.Target.socket == "" {
		return nil, errors.New("SSH login requires an authenticated session")
	}
	if tty {
		return s.Target.channelArgs("-t")
	}
	return s.Target.channelArgs()
}

// Login attaches the caller to the authenticated master. Only request a
// remote PTY for a local terminal, preserving piped input and output.
func (s *Session) Login(ctx context.Context) error {
	_, ttyErr := unix.IoctlGetTermios(int(os.Stdin.Fd()), unix.TCGETS)
	args, err := s.loginArgs(ttyErr == nil)
	if err != nil {
		return err
	}
	cmd := exec.CommandContext(ctx, "ssh", args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

func (s *Session) Close() {
	select {
	case <-s.done:
		return
	default:
	}
	// Give OpenSSH a chance to close any jump subprocess and remote channels.
	_ = s.cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-s.done:
		return
	case <-time.After(2 * time.Second):
	}
	_ = s.cmd.Process.Kill()
	<-s.done
}

const askpassEnv = "ATERMIUS_INTERNAL_ASKPASS_SOCKET"

// answersPrompt reports whether the stored secret is the answer to prompt.
// OpenSSH asks "user@host's password:" for the password method, while a
// keyboard-interactive server words its own prompt, for example Arista EOS's
// "(user@host) Password:". Any other prompt, such as a one-time code, gets no
// answer.
func answersPrompt(prompt string) bool {
	prompt = strings.TrimSpace(prompt)
	return strings.HasSuffix(strings.ToLower(prompt), "password:") ||
		strings.HasPrefix(prompt, "Enter passphrase for key ")
}

// AnswerPasswordPrompt is the SSH_ASKPASS entry point of this same binary.
func AnswerPasswordPrompt(prompt string) error {
	if !answersPrompt(prompt) {
		return errors.New("unexpected SSH prompt")
	}
	conn, err := net.DialTimeout("unix", os.Getenv(askpassEnv), 2*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(2 * time.Second))
	_, err = io.Copy(os.Stdout, io.LimitReader(conn, 4097))
	return err
}

func IsPasswordHelper() bool { return os.Getenv(askpassEnv) != "" }

// secretAuthentications lists the OpenSSH methods a login with a secret may
// use. The secret is a key passphrase for a saved key, otherwise a password,
// which network OSes such as Arista EOS accept only through
// keyboard-interactive; the helper answers its single password prompt.
func (t Target) secretAuthentications() string {
	if t.KeyAuthentication && t.Identity != "" {
		return "publickey"
	}
	return "password,keyboard-interactive"
}

// The private, one-shot socket is removed as soon as authentication finishes.
// The child receives a socket path in its environment, never the password.
func servePassword(dir, password string) (string, func(), error) {
	path := filepath.Join(dir, "ask")
	ln, err := net.Listen("unix", path)
	if err != nil {
		return "", nil, err
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
		_, _ = io.WriteString(conn, password+"\n")
	}()
	return path, func() { ln.Close(); <-done }, nil
}

func OpenSession(ctx context.Context, target Target, password string) (*Session, error) {
	t, err := target.Normalize()
	if err != nil {
		return nil, err
	}
	if len(password) > 4096 || strings.ContainsAny(password, "\x00\r\n") {
		return nil, errors.New("unsupported SSH password format")
	}
	if password != "" && (t.Jump != "" || (t.Config != "" && t.Config != "/dev/null")) {
		return nil, errors.New("password login requires a direct host; use an SSH key or agent for a jump or custom SSH config")
	}
	dir, err := os.MkdirTemp("/tmp", "atermius-ssh-")
	if err != nil {
		return nil, err
	}
	started := false
	defer func() {
		if !started {
			os.RemoveAll(dir)
		}
	}()
	t.socket = filepath.Join(dir, "master")
	opts := []string{"-M", "-N", "-T", "-a", "-x", "-o", "ControlPersist=no", "-o", "ForkAfterAuthentication=no", "-o", "StrictHostKeyChecking=" + t.strictHostKeyChecking(), "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no", "-o", "RemoteCommand=none", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=3"}
	var env []string
	if password != "" {
		// Keep password delivery on the requested destination. In particular,
		// an implicit ProxyJump must not consume the destination's password.
		t.Config = "/dev/null"
		binary, err := os.Executable()
		if err != nil {
			return nil, err
		}
		sock, stop, err := servePassword(dir, password)
		if err != nil {
			return nil, err
		}
		defer stop()
		env = append(os.Environ(), "LC_ALL=C", "SSH_ASKPASS_REQUIRE=force", "SSH_ASKPASS="+binary, askpassEnv+"="+sock)
		opts = append(opts, "-o", "BatchMode=no", "-o", "PreferredAuthentications="+t.secretAuthentications(), "-o", "NumberOfPasswordPrompts=1")
	} else {
		opts = append(opts, "-o", "BatchMode=yes")
	}
	args, err := t.sshArgs(opts...)
	if err != nil {
		return nil, err
	}
	cmd := exec.Command("ssh", args...)
	cmd.Env = env
	// The master reads the terminal fd passed by a multiplexed login.
	// In a background group of the caller's session, that read gets
	// SIGTTIN and stops the master. Give it its own session instead.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Pdeathsig: syscall.SIGTERM}
	diagnostic := &cappedBuffer{max: 2048}
	cmd.Stderr = diagnostic
	cmd.WaitDelay = time.Second
	if err = cmd.Start(); err != nil {
		return nil, err
	}
	started = true
	s := &Session{Target: t, cmd: cmd, done: make(chan struct{})}
	go func() { _ = cmd.Wait(); os.RemoveAll(dir); close(s.done) }()
	ctx, cancel := context.WithTimeout(ctx, time.Duration(t.ConnectTimeout+5)*time.Second)
	defer cancel()
	tick := time.NewTicker(50 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			s.Close()
			return nil, ctx.Err()
		case <-s.done:
			if password != "" {
				msg := "SSH password login failed; check host key, username and credentials"
				if detail := strings.TrimSpace(diagnostic.buf.String()); detail != "" {
					msg += ": " + detail
				}
				return nil, errors.New(msg)
			}
			return nil, fmt.Errorf("SSH login failed: %s", strings.TrimSpace(diagnostic.buf.String()))
		case <-tick.C:
			if _, err := os.Stat(t.socket); err != nil {
				continue
			}
			ctl := exec.CommandContext(ctx, "ssh", "-F", "/dev/null", "-S", t.socket, "-O", "check", "--", t.Host)
			if ctl.Run() == nil {
				return s, nil
			}
		}
	}
}
