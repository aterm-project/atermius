// Package sshcore runs interactive logins and bounded diagnostics using Linux OpenSSH.
package sshcore

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode"
)

type Target struct {
	KeyAuthentication                              bool   // A saved key uses the one-shot secret as its passphrase.
	socket                                         string // private to authenticated MCP sessions
	Host, User, Identity, KnownHosts, Config, Jump string
	Port, ConnectTimeout                           int
	// Via names another device of the signed-in account: OpenSSH reaches
	// the host through that device's egress (its Connection Source).
	Via string
	// FirstUseKnownHosts is a known_hosts file of keys accepted on first use,
	// consulted before KnownHosts (or OpenSSH's default files). With
	// AcceptNewHostKeys, OpenSSH adds a host's key to it when the host has
	// no key in any of them (StrictHostKeyChecking=accept-new); a key that
	// differs from a known one still fails.
	FirstUseKnownHosts string
	AcceptNewHostKeys  bool
	// LegacyRSA allows the ssh-rsa (SHA-1) signature that OpenSSH 8.8 and
	// later refuse by default, for hosts whose only trusted keys are RSA
	// (older network operating systems offer nothing else). The host key
	// itself is still checked against the trusted one.
	LegacyRSA bool
}

var hostPattern = regexp.MustCompile(`^[A-Za-z0-9_:][A-Za-z0-9_.:%-]*$`)
var userPattern = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9._@\\$-]*$`)
var jumpPattern = regexp.MustCompile(`^[A-Za-z0-9_\[][A-Za-z0-9_.@:%\[\]-]*$`)
var devicePattern = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

// Normalize resolves paths before they enter a configuration launched from a different directory.
// Zero port and an empty user defer to the user's OpenSSH configuration.
func (t Target) Normalize() (Target, error) {
	if user, host, ok := strings.Cut(t.Host, "@"); ok {
		if t.User != "" || user == "" {
			return t, errors.New("specify the SSH user once")
		}
		t.User, t.Host = user, host
	}
	if strings.HasPrefix(t.Host, "[") && strings.HasSuffix(t.Host, "]") {
		t.Host = t.Host[1 : len(t.Host)-1]
	}
	if !hostPattern.MatchString(t.Host) || (t.User != "" && !userPattern.MatchString(t.User)) {
		return t, errors.New("invalid SSH hostname, alias or username")
	}
	if t.ConnectTimeout == 0 {
		t.ConnectTimeout = 10
	}
	if t.Port < 0 || t.Port > 65535 || t.ConnectTimeout < 1 || t.ConnectTimeout > 120 {
		return t, errors.New("port must be 1..65535 when set and connect-timeout must be 1..120 seconds")
	}
	if t.Via != "" && (!devicePattern.MatchString(t.Via) || t.Jump != "") {
		return t, errors.New("a connection through another device needs its device id and no jump host")
	}
	if t.Jump != "" {
		for _, hop := range strings.Split(t.Jump, ",") {
			if !jumpPattern.MatchString(hop) {
				return t, errors.New("invalid jump host")
			}
		}
	}
	for _, path := range []*string{&t.Identity, &t.Config, &t.KnownHosts, &t.FirstUseKnownHosts} {
		if *path == "" {
			continue
		}
		if strings.ContainsFunc(*path, unicode.IsControl) {
			return t, errors.New("invalid SSH file path")
		}
		if strings.HasPrefix(*path, "~/") {
			home, err := os.UserHomeDir()
			if err != nil {
				return t, err
			}
			*path = filepath.Join(home, (*path)[2:])
		}
		absolute, err := filepath.Abs(*path)
		if err != nil {
			return t, err
		}
		*path = absolute
	}
	return t, nil
}

// knownHostsFiles lists the UserKnownHostsFile entries, the file keys
// accepted on first use are written to first; empty leaves OpenSSH's default.
func (t Target) knownHostsFiles() []string {
	if t.FirstUseKnownHosts == "" {
		if t.KnownHosts == "" {
			return nil
		}
		return []string{t.KnownHosts}
	}
	if t.KnownHosts != "" {
		return []string{t.FirstUseKnownHosts, t.KnownHosts}
	}
	return []string{t.FirstUseKnownHosts, "~/.ssh/known_hosts", "~/.ssh/known_hosts2"}
}

// strictHostKeyChecking is the StrictHostKeyChecking value of a new
// connection.
func (t Target) strictHostKeyChecking() string {
	if t.AcceptNewHostKeys && t.FirstUseKnownHosts != "" {
		return "accept-new"
	}
	return "yes"
}

func (t Target) sshArgs(options ...string) ([]string, error) {
	t, err := t.Normalize()
	if err != nil {
		return nil, err
	}
	// %C also binds the socket to the effective user, host, port and jump as
	// resolved by OpenSSH. Keep paths short enough for Unix-domain sockets.
	socket := t.socket
	if socket == "" {
		dir := filepath.Join("/tmp", "atermius-mcp-"+strconv.Itoa(os.Getuid()))
		if err := os.Mkdir(dir, 0700); err != nil && !errors.Is(err, os.ErrExist) {
			return nil, err
		}
		st, err := os.Lstat(dir)
		if err != nil {
			return nil, err
		}
		if !st.IsDir() || st.Mode().Perm() != 0700 || st.Sys().(*syscall.Stat_t).Uid != uint32(os.Getuid()) {
			return nil, errors.New("SSH control socket directory must be private and owned by this user")
		}
		identity, err := json.Marshal(t)
		if err != nil {
			return nil, err
		}
		key := sha256.Sum256(identity)
		socket = filepath.Join(dir, fmt.Sprintf("%x-%%C", key[:8]))
	}
	args := []string{"-o", "ControlPath=" + socket, "-o", "ConnectTimeout=" + strconv.Itoa(t.ConnectTimeout)}
	if t.Port != 0 {
		args = append(args, "-p", strconv.Itoa(t.Port))
	}
	if t.User != "" {
		args = append(args, "-l", t.User)
	}
	if t.Config != "" {
		args = append(args, "-F", t.Config)
	}
	if t.Identity != "" {
		args = append(args, "-i", t.Identity, "-o", "IdentitiesOnly=yes")
	}
	if t.Jump != "" {
		args = append(args, "-J", t.Jump)
	}
	if t.Via != "" {
		proxy, err := viaProxyCommand(t.Via)
		if err != nil {
			return nil, err
		}
		args = append(args, "-o", "ProxyCommand="+proxy)
	}
	if t.LegacyRSA {
		args = append(args, "-o", "HostKeyAlgorithms=+ssh-rsa", "-o", "PubkeyAcceptedKeyTypes=+ssh-rsa")
	}
	if files := t.knownHostsFiles(); len(files) > 0 {
		quote := strings.NewReplacer(`\`, `\\`, `"`, `\"`, "%", "%%")
		var list []string
		for _, file := range files {
			list = append(list, `"`+quote.Replace(file)+`"`)
		}
		args = append(args, "-o", "UserKnownHostsFile="+strings.Join(list, " "))
	}
	args = append(args, options...)
	return append(args, "--", t.Host), nil
}

// Login hands the terminal to OpenSSH. A successful login can authenticate
// subsequent batch calls for ten minutes of inactivity, including password/MFA logins.
func (t Target) Login() error {
	args, err := t.sshArgs("-o", "ControlMaster=auto", "-o", "ControlPersist=10m")
	if err != nil {
		return err
	}
	cmd := exec.Command("ssh", args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

func (t Target) Logout() error {
	args, err := t.sshArgs("-O", "exit")
	if err != nil {
		return err
	}
	cmd := exec.Command("ssh", args...)
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

type cappedBuffer struct {
	buf       bytes.Buffer
	max       int
	truncated bool
}

func (b *cappedBuffer) Write(data []byte) (int, error) {
	n := len(data)
	remaining := b.max - b.buf.Len()
	if n > remaining {
		b.truncated = true
		data = data[:remaining]
	}
	b.buf.Write(data)
	return n, nil
}

func (t Target) channelArgs(options ...string) ([]string, error) {
	args := []string{"-T", "-a", "-x", "-o", "ControlMaster=no", "-o", "BatchMode=yes",
		"-o", "StrictHostKeyChecking=yes", "-o", "ClearAllForwardings=yes", "-o", "RemoteCommand=none"}
	if t.socket != "" {
		// If the authenticated master has gone away, fail this call without
		// falling back to another identity or establishing a new connection.
		args = append(args, "-F", "/dev/null", "-S", t.socket, "-o", "ProxyCommand=/bin/false")
		args = append(args, options...)
		return append(args, "--", t.Host), nil
	}
	return t.sshArgs(append(args, options...)...)
}

func sshCommand(ctx context.Context, args []string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, "ssh", args...)
	// A jump host may start a second ssh process. Cancel the whole batch
	// process group while leaving a previously authenticated master running.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error {
		err := syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		if errors.Is(err, syscall.ESRCH) {
			return os.ErrProcessDone
		}
		return err
	}
	cmd.WaitDelay = time.Second
	return cmd
}

func (t Target) run(ctx context.Context, timeout int, command string) (string, bool, error) {
	if timeout < 1 || timeout > 30 {
		return "", false, errors.New("timeout_seconds must be 1..30")
	}
	args, err := t.channelArgs()
	if err != nil {
		return "", false, err
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(timeout)*time.Second)
	defer cancel()
	cmd := sshCommand(ctx, append(args, command))
	var out = cappedBuffer{max: 64 << 10}
	var diagnostic = cappedBuffer{max: 2048}
	cmd.Stdout, cmd.Stderr = &out, &diagnostic
	if err := cmd.Run(); err != nil {
		if ctx.Err() != nil {
			return "", false, ctx.Err()
		}
		return "", false, fmt.Errorf("SSH call failed (%v): %s", err, strings.TrimSpace(diagnostic.buf.String()))
	}
	return out.buf.String(), out.truncated, nil
}

// Execute uses the already authenticated control socket for a remote command.
func (t Target) Execute(ctx context.Context, timeout int, command string) (string, bool, error) {
	if len(command) == 0 || len(command) > 65536 || strings.ContainsRune(command, 0) {
		return "", false, errors.New("command must contain 1..65536 bytes and no NUL")
	}
	return t.run(ctx, timeout, command)
}

// viaProxyCommand runs this executable as OpenSSH's ProxyCommand, in batch
// mode: it never asks at a terminal, so PINs stay with a person.
func viaProxyCommand(device string) (string, error) {
	binary, err := os.Executable()
	if err != nil {
		return "", err
	}
	if strings.ContainsFunc(binary, unicode.IsControl) {
		return "", errors.New("invalid executable path")
	}
	quoted := "'" + strings.ReplaceAll(strings.ReplaceAll(binary, "%", "%%"), "'", `'\''`) + "'"
	return quoted + " remote-access proxy --batch --protocol ssh " + device + " %h %p", nil
}
