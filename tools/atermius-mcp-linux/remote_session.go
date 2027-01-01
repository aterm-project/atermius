package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
)

// One saved endpoint per host_connect call. Keep the same ID for an SSH
// terminal and its SFTP, SCP and diagnostic channels.
type remoteSession struct {
	id, hostID, protocol string
	owner                [32]byte
	lastUse              time.Time
	terminal             *headless.Terminal
	desktop              headless.Desktop
	frameMu              sync.Mutex
	taskMu               sync.Mutex
	stopTask             context.CancelFunc
	view                 desktopView // guarded by frameMu
}

func (s *remoteSession) close() {
	s.stopDesktopTask()
	if s.desktop != nil {
		s.desktop.Close()
	}
	if s.terminal != nil {
		s.terminal.Close()
	}
}

func (s *remoteSession) describe() map[string]any {
	return map[string]any{"session_id": s.id, "host_id": s.hostID, "protocol": s.protocol}
}

func (p *sessionPool) closeRemote(id string) error {
	p.mu.Lock()
	s := p.remote[id]
	delete(p.remote, id)
	p.mu.Unlock()
	if s == nil {
		return errors.New("unknown host_connect session")
	}
	s.close()
	if s.protocol == "ssh" {
		_ = p.logout(id)
	}
	return nil
}

func (p *sessionPool) remoteSession(ctx context.Context, id string) (*remoteSession, error) {
	session, err := storedCloudAccount()
	if err != nil {
		return nil, errors.New("no account session")
	}
	p.mu.Lock()
	s := p.remote[id]
	if s == nil || s.owner != sha256.Sum256([]byte(session.AccessToken)) {
		p.mu.Unlock()
		return nil, errors.New("session unavailable; use host_connect")
	}
	s.lastUse = time.Now()
	if ssh := p.items[id]; ssh != nil {
		ssh.lastUse = s.lastUse
	}
	p.mu.Unlock()
	vault, _, _ := strings.Cut(s.hostID, "/")
	// Recheck membership as well as the original credential on every action.
	path := "/api/v1/vaults/" + vault + "/members"
	if s.hostID == localADBID && s.protocol == "adb" && p.localADBSerial != "" {
		path = "/api/v1/me"
	}
	if err := cloudJSON(ctx, session, "GET", path, nil, nil); err != nil {
		var rejected *cloudError
		if errors.As(err, &rejected) && rejected.Status >= 400 && rejected.Status < 500 && rejected.Status != 429 {
			_ = p.closeRemote(id)
		}
		return nil, err
	}
	return s, nil
}

func (saved cloudRecords) endpoint(id, protocol string) (string, map[string]any, error) {
	var key string
	for ref, r := range saved {
		if r["type"] != kindHost || ref != id && r["id"] != id && r["name"] != id {
			continue
		}
		if key != "" {
			return "", nil, errors.New("ambiguous host; use Vault ID/record ID")
		}
		key = ref
	}
	if key == "" {
		return "", nil, errors.New("unknown host; use vault_records or hosts_list")
	}
	record := saved[key]
	if protocol == "" {
		protocol = hostProtocol(record)
	}
	if _, err := hostEndpoints(record); err != nil {
		return "", nil, err
	}
	view, ok := hostForProtocol(record, protocol)
	if !ok {
		return "", nil, fmt.Errorf("protocol_unavailable: host offers %s", strings.Join(hostProtocols(record), ", "))
	}
	return key, view, nil
}

type connectArgs struct {
	HostID   string `json:"host_id"`
	Protocol string `json:"protocol,omitempty"`
	HostKey  string `json:"host_key,omitempty"`
	Wait     int    `json:"wait_seconds,omitempty"`
}

func (p *sessionPool) connectSaved(ctx context.Context, in connectArgs) (map[string]any, error) {
	p.mu.Lock()
	if p.closed || len(p.remote)+p.opening >= 8 {
		p.mu.Unlock()
		return nil, errors.New("interactive session capacity unavailable")
	}
	p.opening++
	p.wg.Add(1)
	p.mu.Unlock()
	defer func() { p.mu.Lock(); p.opening--; p.mu.Unlock(); p.wg.Done() }()
	if in.Wait == 0 {
		in.Wait = 30
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(in.Wait)*time.Second)
	defer cancel()
	stop := context.AfterFunc(p.ctx, cancel)
	defer stop()
	account, err := storedCloudAccount()
	if err != nil || account.Access == nil {
		return nil, errors.New("account login is required")
	}
	records, key, view, err := p.interactiveEndpoint(ctx, account, in)
	if err != nil {
		return nil, err
	}
	protocol := hostProtocol(view)
	s := &remoteSession{hostID: key, protocol: protocol, owner: sha256.Sum256([]byte(account.AccessToken))}
	var notice string
	switch protocol {
	case "ssh":
		policy, err := parseHostKeyPolicy(in.HostKey)
		if err != nil {
			return nil, err
		}
		settings, password, err := records.target(ctx, key, policy)
		if err != nil {
			return nil, err
		}
		s.id, err = p.login(ctx, settings, password)
		if err != nil {
			return nil, err
		}
		if settings.hostKeyNotice != nil {
			notice = settings.hostKeyNotice()
		}
		active, err := p.get(s.id)
		if err != nil {
			return nil, err
		}
		shell, err := active.target.Shell(p.ctx)
		if err != nil {
			_ = p.logout(s.id)
			return nil, err
		}
		s.terminal = headless.OpenTerminal(shell, false)
	case "adb":
		if in.HostKey != "" {
			return nil, errors.New("host_key applies only to SSH")
		}
		s.id = rand.Text()
		if key == localADBID {
			s.desktop, err = headless.OpenLocalADB(ctx, p.localADBSerial)
		} else {
			s.desktop, err = openSavedADB(ctx, account, key, view)
		}
		if err != nil {
			return nil, err
		}
	case "telnet", "vnc", "rdp":
		if in.HostKey != "" {
			return nil, errors.New("host_key applies only to SSH")
		}
		if source, _ := hostConnectionSource(view, account.Access.Device["device_id"]); source != sourceLocal || stringField(view, "jump_host_id") != "" {
			return nil, errors.New("this protocol needs a direct Local route; the saved route cannot be bypassed")
		}
		s.id = rand.Text()
		address := stringField(view, "address")
		port := recordInt(view, "port", defaultPort(protocol))
		login, _ := view["login"].(map[string]any)
		password := stringField(login, "password")
		if protocol == "rdp" {
			pin := stringField(view, "rdp_cert_sha256")
			if pin != "" && !rdpCertificatePattern.MatchString(pin) {
				return nil, errors.New("invalid saved RDP certificate pin")
			}
			s.desktop, err = headless.OpenRDP(ctx, address, port, stringField(view, "username"), password, pin)
		} else {
			conn, dialErr := new(net.Dialer).DialContext(ctx, "tcp", net.JoinHostPort(address, strconv.Itoa(port)))
			if dialErr != nil {
				return nil, dialErr
			}
			if protocol == "vnc" {
				s.desktop, err = headless.OpenVNC(ctx, conn, password)
			} else {
				s.terminal = headless.OpenTerminal(conn, true)
			}
		}
		if err != nil {
			return nil, err
		}
	default:
		return nil, errors.New("unsupported protocol")
	}
	p.mu.Lock()
	if p.closed || ctx.Err() != nil {
		p.mu.Unlock()
		s.close()
		if protocol == "ssh" {
			_ = p.logout(s.id)
		}
		return nil, errors.New("connection cancelled")
	}
	s.lastUse = time.Now()
	p.remote[s.id] = s
	p.mu.Unlock()
	result := s.describe()
	if notice != "" {
		result["host_key_notice"] = notice
	}
	if protocol == "adb" {
		result["transport_notice"] = "ADB TCP is not encrypted on the Android segment. Use a trusted network. Run desktop_task with goal=controls and observe_only=true first."
	}
	if protocol == "telnet" || protocol == "vnc" {
		result["transport_notice"] = "This direct protocol is unencrypted. Use only over a trusted network."
	}
	return result, nil
}
