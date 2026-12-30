package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/remoteaccess"
	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

var version = "20261226.2"

const name = "atermius-mcp-linux"
const usage = `atermius-mcp-linux                                  Start the authenticated HTTP MCP service
atermius-mcp-linux start [--config path]             Start with an optional YAML file
atermius-mcp-linux http-config [--output path]       Generate agent HTTP config with the Bearer token
atermius-mcp-linux account [login|status|logout]    Manage the Atermius account on this terminal
atermius-mcp-linux account ssh [options] HOST       Open a shell using a saved account host
atermius-mcp-linux remote-access [run|status|pin|allow|...]
                                                   Let the account's other devices connect through this one
atermius-mcp-linux login [options] [user@]host       Open an interactive SSH login
atermius-mcp-linux mcp-config [options] [user@]host  Generate the agent's MCP configuration
atermius-mcp-linux serve --account                  Serve account tools over stdin/stdout
atermius-mcp-linux mcp-config --account             Generate account-mode stdio configuration
atermius-mcp-linux call [--config path] TOOL        Invoke the HTTP MCP daemon with JSON on stdin
atermius-mcp-linux serve [options] [user@]host       Serve MCP on stdin/stdout
atermius-mcp-linux bridge [--url URL] [--token-file path]
                                                   Serve the GUI MCP over stdin/stdout
atermius-mcp-linux logout [options] [user@]host      Close the shared SSH connection
atermius-mcp-linux help [subcommand|tool|index|group|guide|tools|skydive]
                                                   Explain a subcommand, or the MCP tools and their parameters

atermius-mcp-linux help skydive                    Check local pairing and learn desktop tasks, vision and handoff
Agents get the same tool reference from the MCP tool "help".`

type entry struct {
	Command string   `json:"command"`
	Args    []string `json:"args"`
}

type settings struct {
	accountOnly          bool
	target               sshcore.Target
	logSources           []string
	transferRoot         string
	name, format, output string
	// vaultID and hostID name the account Host record (Session Sync).
	vaultID, hostID string
	// hostKeyNotice names the host keys a login trusted on first use.
	// It is read after the login, since OpenSSH may accept the key itself.
	hostKeyNotice func() string
}

func parse(action string, args []string) (settings, error) {
	var s settings
	fs := flag.NewFlagSet(action, flag.ContinueOnError)
	if action == "serve" || action == "mcp-config" {
		fs.BoolVar(&s.accountOnly, "account", false, "use the signed-in account over stdio, with no direct SSH fallback")
	}
	t := &s.target
	fs.StringVar(&t.Host, "host", "", "hostname, OpenSSH alias or user@host")
	fs.StringVar(&t.User, "user", "", "SSH login user")
	fs.StringVar(&t.User, "l", "", "alias of --user")
	fs.IntVar(&t.Port, "port", 0, "SSH port (default from OpenSSH)")
	fs.IntVar(&t.Port, "p", 0, "alias of --port")
	fs.StringVar(&t.Identity, "identity", "", "identity file")
	fs.StringVar(&t.Identity, "i", "", "alias of --identity")
	fs.StringVar(&t.Config, "ssh-config", "", "OpenSSH configuration file")
	fs.StringVar(&t.Config, "F", "", "alias of --ssh-config")
	fs.StringVar(&t.Jump, "jump", "", "OpenSSH jump host or comma-separated chain")
	fs.StringVar(&t.Jump, "J", "", "alias of --jump")
	fs.StringVar(&t.KnownHosts, "known-hosts", "", "known_hosts file (default from OpenSSH)")
	fs.IntVar(&t.ConnectTimeout, "connect-timeout", 10, "SSH connection timeout in seconds (1..120)")
	if action != "logout" {
		fs.StringVar(&s.transferRoot, "local-transfer-root", "", "directory exposed to MCP uploads and downloads")
		fs.Func("log-source", "systemd unit or absolute remote log path to expose (repeatable)", func(v string) error {
			if !sshcore.ValidLogSource(v) {
				return errors.New("invalid log source")
			}
			if !slices.Contains(s.logSources, v) {
				s.logSources = append(s.logSources, v)
			}
			return nil
		})
	}
	if action == "login" || action == "mcp-config" {
		fs.StringVar(&s.name, "name", name, "MCP server entry name")
		fs.StringVar(&s.format, "format", "json", "agent configuration format: json or toml")
		if action == "login" {
			fs.StringVar(&s.output, "write-mcp", "", "write a new MCP config after successful logout from the shell")
		} else {
			fs.StringVar(&s.output, "output", "", "new config file (default stdout)")
		}
	}
	if err := fs.Parse(args); err != nil {
		return s, err
	}
	if fs.NArg() == 1 && t.Host == "" {
		t.Host = fs.Arg(0)
	} else if fs.NArg() != 0 {
		return s, errors.New("supply exactly one destination after the options")
	}
	if action == "login" || action == "mcp-config" {
		if !regexp.MustCompile(`^[A-Za-z0-9_-]{1,80}$`).MatchString(s.name) {
			return s, errors.New("invalid MCP entry name")
		}
		if s.format != "json" && s.format != "toml" {
			return s, errors.New("format must be json or toml")
		}
	}
	var err error
	fs.Visit(func(f *flag.Flag) {
		if f.Name == "connect-timeout" && t.ConnectTimeout == 0 {
			err = errors.New("connect-timeout must be 1..120 seconds")
		}
		if (f.Name == "port" || f.Name == "p") && t.Port == 0 {
			err = errors.New("explicit SSH port must be 1..65535")
		}
	})
	if err != nil {
		return s, err
	}
	if s.accountOnly {
		if t.Host != "" {
			return s, errors.New("--account does not take a fixed host")
		}
		fs.Visit(func(f *flag.Flag) {
			switch f.Name {
			case "account", "format", "name", "output", "local-transfer-root":
			default:
				err = fmt.Errorf("--%s cannot be used with --account", f.Name)
			}
		})
	} else {
		s.target, err = t.Normalize()
	}
	if err == nil {
		s.transferRoot, err = normalizeTransferRoot(s.transferRoot)
	}
	return s, err
}

func config(s settings, binary string) ([]byte, error) {
	t := s.target
	args := []string{"serve", "--host", t.Host, "--connect-timeout", strconv.Itoa(t.ConnectTimeout)}
	if t.Port != 0 {
		args = append(args, "--port", strconv.Itoa(t.Port))
	}
	for _, pair := range [][2]string{{"--user", t.User}, {"--identity", t.Identity}, {"--known-hosts", t.KnownHosts}, {"--ssh-config", t.Config}, {"--jump", t.Jump}} {
		if pair[1] != "" {
			args = append(args, pair[0], pair[1])
		}
	}
	for _, v := range s.logSources {
		args = append(args, "--log-source", v)
	}
	if s.accountOnly {
		args = []string{"serve", "--account"}
	}
	if s.transferRoot != "" {
		args = append(args, "--local-transfer-root", s.transferRoot)
	}
	if s.format == "toml" {
		cmd, err := json.Marshal(binary)
		if err != nil {
			return nil, err
		}
		list, err := json.Marshal(args)
		if err != nil {
			return nil, err
		}
		return []byte(fmt.Sprintf("[mcp_servers.%s]\ncommand = %s\nargs = %s\n", s.name, cmd, list)), nil
	}
	data, err := json.MarshalIndent(map[string]any{"mcpServers": map[string]entry{s.name: {binary, args}}}, "", "  ")
	return append(data, '\n'), err
}

// Publish only complete configurations. Existing, unrelated agent settings are preserved.
func writeConfig(s settings, stdout io.Writer) error {
	binary, err := os.Executable()
	if err != nil {
		return err
	}
	data, err := config(s, binary)
	if err != nil {
		return err
	}
	return publishConfig(s.output, data, stdout)
}

func publishConfig(output string, data []byte, stdout io.Writer) error {
	var err error
	if output == "" {
		_, err = stdout.Write(data)
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(output), ".atermius-mcp-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(data)
	closeErr := tmp.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Link(tmp.Name(), output); errors.Is(err, os.ErrExist) {
		info, statErr := os.Lstat(output)
		if statErr == nil && info.Mode().IsRegular() && info.Size() == int64(len(data)) {
			prior, readErr := os.ReadFile(output)
			if readErr == nil && bytes.Equal(prior, data) {
				return nil
			}
		}
		return errors.New("output already exists with different contents; select a new file or merge the generated entry")
	}
	return err
}

func run(args []string) error {
	if len(args) == 0 {
		return daemonCommand("start", nil)
	}
	if strings.HasPrefix(args[0], "--config=") || strings.HasPrefix(args[0], "-config=") {
		return daemonCommand("start", args)
	}
	switch args[0] {
	case "-h", "--help":
		fmt.Println(usage)
		return nil
	case "help":
		return helpCommand(args[1:], os.Stdout)
	case "--version", "version":
		fmt.Println(version)
		return nil
	case "call":
		return callCommand(args[1:], os.Stdin, os.Stdout)
	case "account":
		return accountCommand(args[1:], os.Stdout)
	case "remote-access":
		return remoteAccessCommand(args[1:], os.Stdin, os.Stdout)
	case "bridge":
		return bridgeCommand(args[1:])
	case "start", "http-config":
		return daemonCommand(args[0], args[1:])
	case "--config", "-config":
		return daemonCommand("start", args)
	case "serve", "login", "logout", "mcp-config":
	default:
		return fmt.Errorf("unknown subcommand %q\n%s", args[0], usage)
	}
	s, err := parse(args[0], args[1:])
	if err != nil {
		return err
	}
	switch args[0] {
	case "login":
		if err = s.target.Login(); err != nil || s.output == "" {
			return err
		}
		return writeConfig(s, os.Stdout)
	case "logout":
		return s.target.Logout()
	case "mcp-config":
		return writeConfig(s, os.Stdout)
	default:
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		pool := newSessionPool()
		defer pool.close()
		if s.accountOnly {
			return makeServer(nil, nil, pool, s.transferRoot, true).Run(ctx, &mcp.StdioTransport{})
		}
		return newServer(&s, nil, pool, s.transferRoot).Run(ctx, &mcp.StdioTransport{})
	}
}

func main() {
	// OpenSSH runs this binary with one argument as SSH_ASKPASS; the
	// ProxyCommand of a connection through another device inherits that
	// environment but runs remote-access proxy.
	if sshcore.IsPasswordHelper() && !(len(os.Args) > 2 && os.Args[1] == "remote-access" && os.Args[2] == "proxy") {
		if len(os.Args) != 2 || sshcore.AnswerPasswordPrompt(os.Args[1]) != nil {
			os.Exit(1)
		}
		return
	}
	if err := run(os.Args[1:]); err != nil && !errors.Is(err, flag.ErrHelp) {
		fmt.Fprintln(os.Stderr, err)
		var stopped *remoteaccess.StopError
		if errors.As(err, &stopped) {
			os.Exit(3)
		}
		var status *exec.ExitError
		if errors.As(err, &status) && status.ExitCode() > 0 {
			os.Exit(status.ExitCode())
		}
		os.Exit(1)
	}
}
