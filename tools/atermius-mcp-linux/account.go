package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"golang.org/x/crypto/nacl/box"
)

const accountUsage = `atermius-mcp-linux account login --server URL [--name NAME] [--json]
atermius-mcp-linux account status [--json]
atermius-mcp-linux account hosts [--json]
atermius-mcp-linux account ssh [--expect user@host:port] HOST
atermius-mcp-linux account logout

Sign in with a device code using a browser or signed-in Atermius app.
For ssh, use a name from account hosts or a vault/record ID. The SSH host key must already be trusted.
ATERMIUS_SERVER_URL can supply the URL for account login.`

const accountAPI = "/api/v1/auth/cli-device"

var (
	shownDeviceCode = regexp.MustCompile(`^[2-9A-HJ-NP-Z]{4}-[2-9A-HJ-NP-Z]{4}$`)
	pollSecret      = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)
	sessionSecret   = regexp.MustCompile(`^atcli_[A-Za-z0-9_-]{43}$`)
)

type deviceGrant struct {
	DeviceCode      string `json:"device_code"`
	UserCode        string `json:"user_code"`
	VerificationURI string `json:"verification_uri"`
	ExpiresIn       int    `json:"expires_in"`
	Interval        int    `json:"interval"`
}

type accountSession struct {
	Server      string       `json:"server,omitempty"`
	AccessToken string       `json:"access_token,omitempty"`
	AccountID   string       `json:"account_id"`
	Username    string       `json:"username"`
	ExpiresAt   int64        `json:"expires_at"`
	Bundle      string       `json:"cli_bundle,omitempty"`
	Access      *cloudAccess `json:"access,omitempty"`
}

type accountResponse struct {
	status     int
	retryAfter time.Duration
	errorCode  string
}

func (r accountResponse) policyError() error {
	switch r.errorCode {
	case "BASIC_REQUIRED":
		return errors.New("this hosted account needs Basic or higher for Headless access; local SSH and MCP remain available")
	case "CLI_DEVICE_LOGIN_DISABLED":
		return errors.New("device-code sign-in is disabled on this Atermius server")
	case "NETWORK_BLOCKED":
		if r.retryAfter > 0 {
			return fmt.Errorf("this network is temporarily blocked. Try again in %s", r.retryAfter)
		}
		return errors.New("this network is temporarily blocked by the Atermius server")
	}
	return nil
}

var accountHTTP = &http.Client{
	Timeout: 15 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

func accountCommand(args []string, stdout io.Writer) error {
	if len(args) == 0 || args[0] == "help" || args[0] == "-h" || args[0] == "--help" {
		fmt.Fprintln(stdout, accountUsage)
		return nil
	}
	action := args[0]
	fs := flag.NewFlagSet("account "+action, flag.ContinueOnError)
	var server, deviceName string
	var describeHosts, asJSON bool
	if action == "login" || action == "status" {
		fs.BoolVar(&asJSON, "json", false, "emit device approval and signed-in status as newline-delimited JSON")
	}
	switch action {
	case "ssh":
		// Like ssh_login, this reads the account without holding the
		// exclusive account management lock for the life of the shell.
		var expect string
		fs.Func("expect", "require the saved SSH destination to match user@host:port", func(s string) error {
			if s == "" || expect != "" {
				return errors.New("supply one nonempty SSH destination")
			}
			expect = s
			return nil
		})
		if err := fs.Parse(args[1:]); err != nil {
			return err
		}
		if fs.NArg() != 1 || strings.TrimSpace(fs.Arg(0)) == "" {
			return errors.New("account ssh requires one saved host name or vault/record ID")
		}
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		records, err := accountDestinations(ctx)
		if err != nil {
			return fmt.Errorf("load account hosts: %w", err)
		}
		saved, password, err := records.targetFor(ctx, fs.Arg(0), hostKeyPolicy{}, expect)
		if err != nil {
			return err
		}
		session, err := sshcore.OpenSession(ctx, saved.target, password)
		if err != nil {
			return err
		}
		defer session.Close()
		return session.Login(ctx)
	case "login":
		hostname, _ := os.Hostname()
		if hostname == "" || len(hostname) > 100 {
			hostname = "Linux CLI"
		}
		fs.StringVar(&server, "server", os.Getenv("ATERMIUS_SERVER_URL"), "Atermius server URL")
		fs.StringVar(&deviceName, "name", hostname, "device name displayed for approval")
	case "hosts":
		fs.BoolVar(&describeHosts, "json", false, "show host addresses and saved trust metadata")
	case "status", "logout":
	default:
		return fmt.Errorf("unknown account command %q\n%s", action, accountUsage)
	}
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	if fs.NArg() != 0 {
		return errors.New("unexpected account command argument")
	}
	var base *url.URL
	if action == "login" {
		var err error
		base, err = accountServerURL(server)
		if err != nil {
			return err
		}
	}

	configDir, err := os.UserConfigDir()
	if err != nil {
		return err
	}
	dir := filepath.Join(configDir, name, "account")
	if err = os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode().Perm()&0o077 != 0 {
		return errors.New("the account directory must be private (mode 0700)")
	}
	lock, err := os.OpenFile(filepath.Join(dir, "lock"), os.O_CREATE|os.O_RDONLY|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return fmt.Errorf("could not lock account credentials: %w", err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	path := filepath.Join(dir, "session.json")
	existing, err := loadAccountSession(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if existing.AccessToken != "" {
		if action == "logout" {
			if err := revokeAccountSession(ctx, existing); err != nil {
				return err
			}
			if err := os.Remove(path); err != nil {
				return err
			}
			if err := wipeAccountState(dir); err != nil {
				return fmt.Errorf("signed out, but could not remove the device's local state: %w", err)
			}
			fmt.Fprintln(stdout, "Signed out of Atermius.")
			return nil
		}
		var current accountSession
		response, err := callAccountAPI(ctx, existing.Server, http.MethodGet, "/session", existing.AccessToken, nil, &current)
		if err != nil {
			return err
		}
		switch response.status {
		case http.StatusOK:
			if action == "hosts" {
				records, err := readCloudRecords(ctx, existing)
				if err != nil {
					return err
				}
				if describeHosts {
					return json.NewEncoder(stdout).Encode(records.hostDescriptions())
				}
				for _, host := range records.hosts() {
					fmt.Fprintln(stdout, host)
				}
				return nil
			}
			if action == "login" && existing.Access != nil {
				return errors.New("already signed in to Atermius; run account logout to switch accounts or servers")
			}
			if action != "login" {
				if asJSON {
					existing.Username = current.Username
					return json.NewEncoder(stdout).Encode(publicStatus(existing))
				}
				fmt.Fprintf(stdout, "Signed in to %s as %s.\n", existing.Server, strconv.QuoteToGraphic(current.Username))
				return nil
			}
		case http.StatusUnauthorized:
			if err := os.Remove(path); err != nil {
				return err
			}
			// The device identity is gone with the session.
			if err := wipeAccountState(dir); err != nil {
				return err
			}
		default:
			if err := response.policyError(); err != nil {
				return err
			}
			return fmt.Errorf("could not check account session (HTTP %d)", response.status)
		}
	}
	if action == "logout" {
		// Leftovers of an earlier session are removed all the same.
		if err := wipeAccountState(dir); err != nil {
			return err
		}
	}
	if action == "status" && asJSON {
		return json.NewEncoder(stdout).Encode(publicStatus(accountSession{}))
	}
	if action != "login" {
		return errors.New("no active Atermius account session")
	}

	session, err := loginAccount(ctx, base, deviceName, stdout, asJSON)
	if err != nil {
		return err
	}
	if err := saveAccountSession(path, session); err != nil {
		cleanup, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		return errors.Join(err, revokeAccountSession(cleanup, session))
	}
	if existing.AccessToken != "" && existing.Access == nil {
		_ = revokeAccountSession(ctx, existing)
	}
	if asJSON {
		return json.NewEncoder(stdout).Encode(publicStatus(session))
	}
	fmt.Fprintf(stdout, "Signed in to %s as %s.\n", session.Server, strconv.QuoteToGraphic(session.Username))
	return nil
}

func accountServerURL(raw string) (*url.URL, error) {
	parsed, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || !trustedAccountURL(parsed) || parsed.RawQuery != "" || parsed.ForceQuery ||
		parsed.Fragment != "" || (parsed.Path != "" && parsed.Path != "/") {
		return nil, errors.New("supply the Atermius server origin with --server or ATERMIUS_SERVER_URL (HTTPS or loopback HTTP)")
	}
	parsed.Path = ""
	parsed.RawPath = ""
	return parsed, nil
}

func trustedAccountURL(parsed *url.URL) bool {
	if parsed == nil || parsed.Hostname() == "" || parsed.User != nil || parsed.Opaque != "" {
		return false
	}
	host := parsed.Hostname()
	return parsed.Scheme == "https" ||
		(parsed.Scheme == "http" && (strings.EqualFold(host, "localhost") || net.ParseIP(host).IsLoopback()))
}

func callAccountAPI(ctx context.Context, server, method, path, token string, body, result any) (accountResponse, error) {
	var response accountResponse
	var input io.Reader
	if body != nil {
		encoded, err := json.Marshal(body)
		if err != nil {
			return response, err
		}
		input = bytes.NewReader(encoded)
	}
	request, err := http.NewRequestWithContext(ctx, method, server+accountAPI+path, input)
	if err != nil {
		return response, err
	}
	request.Header.Set("Accept", "application/json")
	if body != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	reply, err := accountHTTP.Do(request)
	if err != nil {
		return response, err
	}
	defer reply.Body.Close()
	response.status = reply.StatusCode
	if seconds, err := strconv.Atoi(reply.Header.Get("Retry-After")); err == nil && seconds > 0 && seconds <= 86400 {
		response.retryAfter = time.Duration(seconds) * time.Second
	}
	decoder := json.NewDecoder(io.LimitReader(reply.Body, 2*1024*1024))
	if reply.StatusCode == http.StatusOK && result != nil {
		if err := decoder.Decode(result); err != nil {
			return response, errors.New("invalid account response from Atermius server")
		}
	} else if reply.StatusCode >= http.StatusBadRequest {
		var envelope struct {
			Error struct {
				Code string `json:"code"`
			} `json:"error"`
		}
		if decoder.Decode(&envelope) == nil {
			response.errorCode = envelope.Error.Code
		}
	}
	return response, nil
}

func loginAccount(ctx context.Context, base *url.URL, deviceName string, stdout io.Writer, asJSON bool) (accountSession, error) {
	var grant deviceGrant
	var session accountSession
	publicKey, privateKey, err := box.GenerateKey(rand.Reader)
	if err != nil {
		return session, err
	}
	defer clear(privateKey[:])
	response, err := callAccountAPI(ctx, base.String(), http.MethodPost, "/start", "", map[string]string{
		"device_name":           deviceName,
		"encryption_public_key": base64.RawURLEncoding.EncodeToString(publicKey[:]),
	}, &grant)
	if err != nil {
		return session, err
	}
	if response.status != http.StatusOK {
		if err := response.policyError(); err != nil {
			return session, err
		}
		return session, fmt.Errorf("could not request a device code (HTTP %d)", response.status)
	}
	if !pollSecret.MatchString(grant.DeviceCode) || !shownDeviceCode.MatchString(grant.UserCode) ||
		grant.Interval < 1 || grant.Interval > 60 || grant.ExpiresIn < grant.Interval || grant.ExpiresIn > 3600 {
		return session, errors.New("invalid device code response from Atermius server")
	}
	verificationURL, err := base.Parse(grant.VerificationURI)
	if err != nil || !trustedAccountURL(verificationURL) || verificationURL.Fragment != "" || verificationURL.Scheme != base.Scheme || !strings.EqualFold(verificationURL.Host, base.Host) {
		return session, errors.New("invalid verification URL from Atermius server")
	}
	if asJSON {
		if err = json.NewEncoder(stdout).Encode(map[string]any{"event": "approval_required", "user_code": grant.UserCode, "verification_uri": verificationURL.String(), "expires_in": grant.ExpiresIn, "device_name": deviceName}); err != nil {
			return session, err
		}
	} else if _, err = fmt.Fprintf(stdout,
		"Open %s on a device with a browser, or go to Settings → Device code sign-in in a signed-in Atermius app.\nEnter this code and approve the request for %s.\n\n  %s\n\nWaiting for approval. Code expires in %s. Press Ctrl+C to cancel.\n",
		verificationURL, strconv.QuoteToGraphic(deviceName), grant.UserCode, time.Duration(grant.ExpiresIn)*time.Second,
	); err != nil {
		return session, err
	}

	pollCtx, cancel := context.WithTimeout(ctx, time.Duration(grant.ExpiresIn)*time.Second)
	defer cancel()
	interval := time.Duration(grant.Interval) * time.Second
	delay := interval
	for {
		timer := time.NewTimer(delay)
		select {
		case <-pollCtx.Done():
			timer.Stop()
			if ctx.Err() != nil {
				return session, errors.New("device sign-in cancelled")
			}
			return session, errors.New("device code expired; run account login again")
		case <-timer.C:
		}
		response, err := callAccountAPI(pollCtx, base.String(), http.MethodPost, "/poll", "", map[string]string{
			"device_code": grant.DeviceCode,
		}, &session)
		if policyErr := response.policyError(); policyErr != nil {
			return session, policyErr
		}
		switch {
		case response.status == http.StatusOK:
			if err != nil {
				return session, err
			}
			if !sessionSecret.MatchString(session.AccessToken) || session.AccountID == "" ||
				session.Username == "" || session.ExpiresAt <= time.Now().Unix() {
				return session, errors.New("invalid session response from Atermius server")
			}
			session.Server = base.String()
			if session.Bundle != "" {
				ciphertext, decodeErr := base64.RawURLEncoding.DecodeString(session.Bundle)
				if decodeErr != nil {
					return session, errors.New("invalid encrypted access bundle")
				}
				cleartext, valid := box.OpenAnonymous(nil, ciphertext, publicKey, privateKey)
				if !valid {
					return session, errors.New("could not decrypt approved account access")
				}
				var access cloudAccess
				decodeErr = json.Unmarshal(cleartext, &access)
				clear(cleartext)
				if decodeErr != nil || access.Format != "atermius-cli-access-v1" ||
					access.AccountID != session.AccountID {
					return session, errors.New("approved account access does not match this login")
				}
				session.Access = &access
				session.Bundle = ""
			}
			return session, nil
		case response.status == http.StatusAccepted:
			delay = interval
		case response.status == http.StatusTooManyRequests:
			delay = max(interval, response.retryAfter)
		case response.status == http.StatusNotFound:
			return session, errors.New("device code is no longer available; run account login again")
		case err != nil || response.status >= 500:
			delay = max(interval, min(30*time.Second, 2*delay))
		default:
			return session, fmt.Errorf("could not complete device sign-in (HTTP %d)", response.status)
		}
	}
}

func revokeAccountSession(ctx context.Context, session accountSession) error {
	response, err := callAccountAPI(ctx, session.Server, http.MethodDelete, "/session", session.AccessToken, nil, nil)
	if err != nil {
		return err
	}
	if response.status != http.StatusNoContent && response.status != http.StatusUnauthorized {
		if err := response.policyError(); err != nil {
			return err
		}
		return fmt.Errorf("could not sign out of Atermius (HTTP %d)", response.status)
	}
	return nil
}

func loadAccountSession(path string) (accountSession, error) {
	var session accountSession
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return session, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0o077 != 0 {
		return session, errors.New("the account credentials file must be a private regular file (mode 0600)")
	}
	if err = json.NewDecoder(io.LimitReader(file, 2*1024*1024)).Decode(&session); err != nil {
		return accountSession{}, errors.New("invalid saved Atermius account credentials")
	}
	server, err := accountServerURL(session.Server)
	if err != nil || !sessionSecret.MatchString(session.AccessToken) {
		return accountSession{}, errors.New("invalid saved Atermius account credentials")
	}
	session.Server = server.String()
	return session, nil
}

func saveAccountSession(path string, session accountSession) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".session-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	writeErr := json.NewEncoder(file).Encode(session)
	closeErr := file.Close()
	if err := errors.Join(writeErr, closeErr); err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

// wipeAccountState removes what this CLI device kept besides the session:
// the remote access state of both roles (keys learnt from other devices,
// allow and deny lists, the PIN record and key, resumable grants, session
// files) and the SSH material copied from the Vault. A running
// `remote-access run` notices and stops.
func wipeAccountState(dir string) error {
	var errs []error
	for _, name := range []string{"remote-access", "ssh", "pending-vaults.json"} {
		if err := os.RemoveAll(filepath.Join(dir, name)); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}
