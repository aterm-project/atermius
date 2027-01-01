package main

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"go.yaml.in/yaml/v3"
)

const defaultListen = "127.0.0.1:8766"

type sshProfile struct {
	Host       string   `yaml:"host"`
	User       string   `yaml:"user,omitempty"`
	Port       int      `yaml:"port,omitempty"`
	Identity   string   `yaml:"identity,omitempty"`
	KnownHosts string   `yaml:"known_hosts,omitempty"`
	Config     string   `yaml:"ssh_config,omitempty"`
	Jump       string   `yaml:"jump,omitempty"`
	Timeout    int      `yaml:"connect_timeout,omitempty"`
	LogSources []string `yaml:"log_sources,omitempty"`
}
type daemonConfig struct {
	LocalADBSerial    string                `yaml:"local_adb_serial,omitempty"`
	Token             string                `yaml:"bearer_token"`
	Listen            string                `yaml:"listen"`
	Cert              string                `yaml:"tls_cert,omitempty"`
	Key               string                `yaml:"tls_key,omitempty"`
	Hosts             map[string]sshProfile `yaml:"hosts"`
	LocalTransferRoot string                `yaml:"local_transfer_root,omitempty"`
	DesktopMCP        *desktopConfig        `yaml:"desktop_mcp,omitempty"`
}

func (p sshProfile) target() sshcore.Target {
	return sshcore.Target{Host: p.Host, User: p.User, Port: p.Port, Identity: p.Identity, KnownHosts: p.KnownHosts, Config: p.Config, Jump: p.Jump, ConnectTimeout: p.Timeout}
}

func defaultConfigPath() (string, error) {
	bin, err := os.Executable()
	if err != nil {
		return "", err
	}
	return filepath.Join(filepath.Dir(bin), name+".yaml"), nil
}

func validateDaemonConfig(c *daemonConfig, dir string) error {
	if c.LocalADBSerial != "" && (!headless.ValidLocalADBSerial(c.LocalADBSerial) || len(c.Hosts) != 0) {
		return errors.New("local_adb_serial requires an exact IP:port and account mode")
	}
	if c.Listen == "" {
		c.Listen = defaultListen
	}
	host, port, err := net.SplitHostPort(c.Listen)
	n, portErr := strconv.ParseUint(port, 10, 16)
	if err != nil || portErr != nil || n == 0 {
		return errors.New("listen must contain an address and a port in 1..65535")
	}
	if (c.Cert == "") != (c.Key == "") {
		return errors.New("configure tls_cert and tls_key together")
	}
	if c.Cert == "" && !net.ParseIP(host).IsLoopback() && host != "localhost" {
		return errors.New("a non-loopback listener requires tls_cert and tls_key")
	}
	if c.Token != "" && (len(c.Token) > 4096 || strings.ContainsFunc(c.Token, func(r rune) bool { return r <= 32 || r >= 127 })) {
		return errors.New("bearer_token must contain printable non-space ASCII")
	}
	relative := func(path string) string {
		if path == "" || filepath.IsAbs(path) || strings.HasPrefix(path, "~/") {
			return path
		}
		return filepath.Join(dir, path)
	}
	c.Cert, c.Key = relative(c.Cert), relative(c.Key)
	c.LocalTransferRoot, err = normalizeTransferRoot(relative(c.LocalTransferRoot))
	if err != nil {
		return err
	}
	if c.DesktopMCP != nil {
		endpoint, err := desktopEndpoint(c.DesktopMCP.URL)
		if err != nil {
			return err
		}
		c.DesktopMCP.URL = endpoint.String()
		file := c.DesktopMCP.TokenFile
		if file == "" {
			return errors.New("desktop_mcp requires token_file")
		}
		if rest, ok := strings.CutPrefix(file, "~/"); ok {
			home, err := os.UserHomeDir()
			if err != nil {
				return err
			}
			file = filepath.Join(home, rest)
		}
		c.DesktopMCP.TokenFile = relative(file)
	}
	for alias, p := range c.Hosts {
		if len(alias) == 0 || len(alias) > 253 || strings.TrimSpace(alias) != alias {
			return errors.New("invalid SSH profile name")
		}
		p.Identity, p.KnownHosts, p.Config = relative(p.Identity), relative(p.KnownHosts), relative(p.Config)
		if _, err := p.target().Normalize(); err != nil {
			return fmt.Errorf("invalid SSH profile %q: %w", alias, err)
		}
		for _, s := range p.LogSources {
			if !sshcore.ValidLogSource(s) {
				return fmt.Errorf("invalid log source in profile %q", alias)
			}
		}
		c.Hosts[alias] = p
	}
	return nil
}

// Serialize first-start creation and token backfill across processes. A reader
// can see only the old complete document or the new owner-only one.
func loadDaemonConfig(path string) (daemonConfig, error) {
	var c daemonConfig
	abs, err := filepath.Abs(path)
	if err != nil {
		return c, err
	}
	dir := filepath.Dir(abs)
	lock, err := os.Open(dir)
	if err != nil {
		return c, err
	}
	defer lock.Close()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		return c, err
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	var doc yaml.Node
	file, err := os.OpenFile(abs, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	missing := errors.Is(err, os.ErrNotExist)
	if !missing {
		if err != nil {
			return c, err
		}
		defer file.Close()
		st, err := file.Stat()
		if err != nil {
			return c, err
		}
		if !st.Mode().IsRegular() {
			return c, errors.New("YAML configuration must be a regular file")
		}
		const maxBytes = 1 << 20
		data, err := io.ReadAll(io.LimitReader(file, maxBytes+1))
		if err != nil {
			return c, err
		}
		if len(data) > maxBytes {
			return c, errors.New("YAML configuration exceeds 1 MiB")
		}
		dec := yaml.NewDecoder(bytes.NewReader(data))
		if err = dec.Decode(&doc); err != nil && err != io.EOF {
			return c, errors.New("invalid YAML configuration")
		}
		if dec.Decode(new(yaml.Node)) != io.EOF {
			return c, errors.New("expected a single YAML configuration document")
		}
		if len(doc.Content) > 0 && doc.Content[0].Kind == yaml.MappingNode {
			root := doc.Content[0]
			for i := 0; i < len(root.Content); i += 2 {
				if key := root.Content[i]; key.Value == "bearertoken" || key.Value == "bearerToken" {
					key.Value = "bearer_token"
					data, err = yaml.Marshal(&doc)
					if err != nil {
						return c, errors.New("invalid YAML configuration")
					}
				}
			}
		}
		strict := yaml.NewDecoder(bytes.NewReader(data))
		strict.KnownFields(true)
		if err = strict.Decode(&c); err != nil && err != io.EOF {
			return c, errors.New("invalid YAML configuration; check keys and value types")
		}
	}
	if err = validateDaemonConfig(&c, dir); err != nil {
		return c, err
	}
	if c.Token != "" {
		return c, nil
	}
	secret := make([]byte, 32)
	if _, err = rand.Read(secret); err != nil {
		return c, err
	}
	c.Token = base64.RawURLEncoding.EncodeToString(secret)
	var data []byte
	if len(doc.Content) == 0 {
		data, err = yaml.Marshal(c)
	} else {
		root := doc.Content[0]
		if root.Kind != yaml.MappingNode {
			return c, errors.New("expected a YAML mapping")
		}
		var token *yaml.Node
		for i := 0; i < len(root.Content); i += 2 {
			if root.Content[i].Value == "bearer_token" {
				token = root.Content[i+1]
				break
			}
		}
		if token == nil {
			token = &yaml.Node{}
			root.Content = append(root.Content, &yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: "bearer_token"}, token)
		}
		*token = yaml.Node{Kind: yaml.ScalarNode, Tag: "!!str", Value: c.Token}
		data, err = yaml.Marshal(&doc)
	}
	if err != nil {
		return c, errors.New("could not encode YAML configuration")
	}
	if st, e := os.Lstat(abs); e == nil && !st.Mode().IsRegular() {
		return c, errors.New("cannot generate a token in a non-regular configuration file")
	}
	tmp, err := os.CreateTemp(dir, ".atermius-config-*")
	if err != nil {
		return c, err
	}
	defer os.Remove(tmp.Name())
	if _, err = tmp.Write(data); err == nil {
		err = tmp.Sync()
	}
	closeErr := tmp.Close()
	if err != nil {
		return c, err
	}
	if closeErr != nil {
		return c, closeErr
	}
	if err = os.Rename(tmp.Name(), abs); err != nil {
		return c, err
	}
	return c, lock.Sync()
}
