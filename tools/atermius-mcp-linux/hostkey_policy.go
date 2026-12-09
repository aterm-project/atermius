package main

import (
	"context"
	"crypto/ed25519"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/knownhosts"
)

// hostKeyPolicy is the host_key argument of ssh_login: what a login does
// about a host key nobody has decided on yet (a first connection). As in the
// Atermius apps, "accept_new" is the default, like OpenSSH's
// StrictHostKeyChecking=accept-new: the key is trusted on first use and the
// result says which one. A key the user revoked, or one that differs from a
// key already known for the host, is never accepted this way.
type hostKeyPolicy struct {
	acceptNew    bool
	fingerprints []string
}

const hostKeyParamDescription = `What to do when the host's SSH key is not trusted yet (first connection). ` +
	`"accept_new" (default): trust it and connect, like ssh -o StrictHostKeyChecking=accept-new; host_key_notice in the result names the key. ` +
	`"ask": do not connect; the error gives the fingerprints the host offers. ` +
	`Fingerprints ("SHA256:…", several separated by spaces): trust the key only when its fingerprint is one of them. ` +
	`A key the user revoked, or one that differs from the key already known for the host, is never trusted this way.`

var fingerprintDigest = regexp.MustCompile(`^[A-Za-z0-9+/]{43}$`)

func parseHostKeyPolicy(value string) (hostKeyPolicy, error) {
	tokens := strings.FieldsFunc(value, func(r rune) bool {
		return r == ' ' || r == '\t' || r == '\n' || r == ',' || r == ';'
	})
	switch {
	case len(tokens) == 0 || (len(tokens) == 1 && tokens[0] == "accept_new"):
		return hostKeyPolicy{acceptNew: true}, nil
	case len(tokens) == 1 && tokens[0] == "ask":
		return hostKeyPolicy{}, nil
	}
	var policy hostKeyPolicy
	for _, token := range tokens {
		digest := token
		if len(digest) > 7 && strings.EqualFold(digest[:7], "SHA256:") {
			digest = digest[7:]
		}
		digest = strings.TrimRight(digest, "=")
		if !fingerprintDigest.MatchString(digest) {
			return hostKeyPolicy{}, errors.New(`host_key must be "accept_new", "ask", or the SHA256 fingerprints you expect ("SHA256:" followed by 43 characters), separated by spaces; nothing was opened`)
		}
		policy.fingerprints = append(policy.fingerprints, "SHA256:"+digest)
	}
	return policy, nil
}

func (p hostKeyPolicy) accepts(public ssh.PublicKey) bool {
	return p.acceptNew || slices.Contains(p.fingerprints, ssh.FingerprintSHA256(public))
}

// hostKeyRetry tells the client how to decide about a key itself.
func (p hostKeyPolicy) hostKeyRetry(offered []ssh.PublicKey) string {
	if len(p.fingerprints) > 0 {
		return "no offered key is one of the fingerprints passed in host_key, so none was trusted; compare them with the expected ones"
	}
	if len(offered) == 0 {
		return `call ssh_login again with host_key "accept_new" to trust it on first use`
	}
	return fmt.Sprintf(`after checking it, call ssh_login again with host_key %q (or "accept_new") to trust it`,
		ssh.FingerprintSHA256(offered[0]))
}

// hostKeyNotice tells the client, in the login result, which keys were
// trusted for it on first use without asking anybody.
func hostKeyNotice(address string, keys []ssh.PublicKey, kept string) string {
	if len(keys) == 0 {
		return ""
	}
	var named []string
	for _, key := range keys {
		named = append(named, key.Type()+" "+ssh.FingerprintSHA256(key))
	}
	count := "a new SSH host key"
	if len(keys) > 1 {
		count = strconv.Itoa(len(keys)) + " new SSH host keys"
	}
	return fmt.Sprintf("Trusted %s on first connection without asking anybody: %s %s. %s "+
		`If the user wants host keys checked, tell them the fingerprint; pass host_key "ask" or the expected fingerprint to decide yourself next time.`,
		count, address, strings.Join(named, ", "), kept)
}

// knownHostLine is one key of a known_hosts text (ssh-keyscan output or a
// cached file).
type knownHostLine struct {
	line string
	key  ssh.PublicKey
}

func parseKnownHostLines(data []byte) []knownHostLine {
	var lines []knownHostLine
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		fields := strings.Fields(line)
		if len(fields) < 3 || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "@") {
			continue
		}
		public, _, _, _, err := ssh.ParseAuthorizedKey([]byte(strings.Join(fields[1:], " ")))
		if err == nil {
			lines = append(lines, knownHostLine{line, public})
		}
	}
	return lines
}

// probeKey is a key no host has: checking it against known_hosts lists the
// keys known for a host without connecting to it.
var probeKey = func() ssh.PublicKey {
	public, _, _ := ed25519.GenerateKey(nil)
	key, _ := ssh.NewPublicKey(public)
	return key
}()

// localHostKeyConflict reports whether ~/.ssh/known_hosts has keys for the
// host other than public, or revokes public: then public is not a first use.
func localHostKeyConflict(localTrust ssh.HostKeyCallback, host string, port int, public ssh.PublicKey) bool {
	if localTrust == nil {
		return false
	}
	remote := &net.TCPAddr{IP: net.ParseIP(host), Port: port}
	err := localTrust(net.JoinHostPort(host, strconv.Itoa(port)), remote, public)
	var keyErr *knownhosts.KeyError
	var revoked *knownhosts.RevokedError
	return errors.As(err, &revoked) || (errors.As(err, &keyErr) && len(keyErr.Want) > 0)
}

// localHostKeys lists the keys ~/.ssh/known_hosts holds for the host, as
// known_hosts lines, without connecting to it.
func localHostKeys(localTrust ssh.HostKeyCallback, host string, port int) []knownHostLine {
	if localTrust == nil {
		return nil
	}
	address := net.JoinHostPort(host, strconv.Itoa(port))
	var keyErr *knownhosts.KeyError
	if !errors.As(localTrust(address, &net.TCPAddr{IP: net.ParseIP(host), Port: port}, probeKey), &keyErr) {
		return nil
	}
	var lines []knownHostLine
	for _, known := range keyErr.Want {
		lines = append(lines, knownHostLine{knownhosts.Line([]string{knownhosts.Normalize(address)}, known.Key), known.Key})
	}
	return lines
}

// addedHostKeys returns the notice for the keys OpenSSH's accept-new added to
// file during a login, given its contents before.
func addedHostKeys(file string, before []byte, address, kept string) func() string {
	return func() string {
		after, _ := os.ReadFile(file)
		var added []ssh.PublicKey
		old := map[string]bool{}
		for _, line := range parseKnownHostLines(before) {
			old[line.line] = true
		}
		for _, line := range parseKnownHostLines(after) {
			if !old[line.line] {
				added = append(added, line.key)
			}
		}
		return hostKeyNotice(address, added, kept)
	}
}

// prepareDirectHostKey applies policy to a host OpenSSH verifies itself
// (direct, profile and fixed destinations). Keys accepted on first use go to
// a known_hosts file of this tool, never to ~/.ssh/known_hosts, and the
// returned function names the keys a login added, for its result.
func prepareDirectHostKey(ctx context.Context, t sshcore.Target, policy hostKeyPolicy) (sshcore.Target, func() string, error) {
	none := func() string { return "" }
	dir, err := os.UserConfigDir()
	if err != nil {
		return t, none, err
	}
	file := filepath.Join(dir, name, "first_use_known_hosts")
	if err = os.MkdirAll(filepath.Dir(file), 0700); err != nil {
		return t, none, err
	}
	created, err := os.OpenFile(file, os.O_CREATE|os.O_WRONLY, 0600)
	if err != nil {
		return t, none, err
	}
	created.Close()
	t.FirstUseKnownHosts = file
	before, _ := os.ReadFile(file)
	address := t.Host
	if t.Port != 0 {
		address = net.JoinHostPort(t.Host, strconv.Itoa(t.Port))
	}
	kept := "It is kept in " + file + " on this machine."
	port := t.Port
	if port == 0 {
		port = 22
	}
	switch {
	case policy.acceptNew:
		t.AcceptNewHostKeys = true
		return t, addedHostKeys(file, before, address, kept), nil
	case len(policy.fingerprints) > 0:
		if directHostKnown(t, port) {
			return t, none, nil
		}
		// Only OpenSSH resolves its aliases: the address given is scanned.
		scanned, err := scanHostKeys(ctx, t.Host, port, nil)
		if err != nil {
			return t, none, fmt.Errorf("could not obtain the host public key of %s: %w", address, err)
		}
		var accepted, offered []ssh.PublicKey
		var lines []string
		for _, line := range parseKnownHostLines(scanned) {
			offered = append(offered, line.key)
			if policy.accepts(line.key) {
				accepted = append(accepted, line.key)
				lines = append(lines, line.line)
			}
		}
		if len(accepted) == 0 {
			return t, none, fmt.Errorf("the host key of %s was not trusted: the host offers %s; %s",
				address, describeKeys(offered), policy.hostKeyRetry(offered))
		}
		out, err := os.OpenFile(file, os.O_APPEND|os.O_WRONLY, 0600)
		if err != nil {
			return t, none, err
		}
		_, err = out.WriteString(strings.Join(lines, "\n") + "\n")
		if closeErr := out.Close(); err == nil {
			err = closeErr
		}
		if err != nil {
			return t, none, err
		}
		notice := hostKeyNotice(address, accepted, kept)
		return t, func() string { return notice }, nil
	}
	// "ask": an unknown host is not connected to; the error names its keys so
	// the client can decide. An OpenSSH alias cannot be scanned: OpenSSH then
	// refuses the unknown key itself.
	if !directHostKnown(t, port) {
		if scanned, err := scanHostKeys(ctx, t.Host, port, nil); err == nil {
			var offered []ssh.PublicKey
			for _, line := range parseKnownHostLines(scanned) {
				offered = append(offered, line.key)
			}
			if len(offered) > 0 {
				return t, none, fmt.Errorf("no trusted host key for %s; the host offers %s; %s",
					address, describeKeys(offered), policy.hostKeyRetry(offered))
			}
		}
	}
	return t, none, nil
}

// directHostKnown reports whether the known_hosts files of t already hold a
// key for the host, so a fingerprint argument has nothing to add.
func directHostKnown(t sshcore.Target, port int) bool {
	files := []string{t.FirstUseKnownHosts}
	if t.KnownHosts != "" {
		files = append(files, t.KnownHosts)
	} else if home, err := os.UserHomeDir(); err == nil {
		files = append(files, filepath.Join(home, ".ssh", "known_hosts"))
	}
	var existing []string
	for _, file := range files {
		if _, err := os.Stat(file); err == nil {
			existing = append(existing, file)
		}
	}
	callback, err := knownhosts.New(existing...)
	if err != nil {
		return false
	}
	return localHostKeyConflict(callback, t.Host, port, probeKey)
}

func describeKeys(keys []ssh.PublicKey) string {
	var named []string
	for _, key := range keys {
		named = append(named, key.Type()+" "+ssh.FingerprintSHA256(key))
	}
	if len(named) == 0 {
		return "no key"
	}
	return strings.Join(named, ", ")
}
