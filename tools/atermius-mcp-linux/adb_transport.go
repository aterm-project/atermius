package main

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/remoteaccess"
	"github.com/gorilla/websocket"
)

// An explicit local alias is outside the Vault. It must never match an
// ordinary Host, even one with the same name or address.
const localADBID = "local-adb"

func (p *sessionPool) localADBRecord() map[string]any {
	address, port, _ := net.SplitHostPort(p.localADBSerial)
	n, _ := strconv.Atoi(port)
	return map[string]any{"type": kindHost, "protocol": "adb", "address": address, "port": n, "name": "Android (local ADB)"}
}

func (p *sessionPool) interactiveEndpoint(ctx context.Context, account accountSession, in connectArgs) (cloudRecords, string, map[string]any, error) {
	if p.localADBSerial != "" && in.HostID == localADBID && (in.Protocol == "adb" || in.Protocol == "") {
		if err := cloudJSON(ctx, account, "GET", "/api/v1/me", nil, nil); err != nil {
			return nil, "", nil, err
		}
		return nil, localADBID, p.localADBRecord(), nil
	}
	records, err := readCloudRecords(ctx, account)
	if err != nil {
		return nil, "", nil, err
	}
	key, view, err := records.endpoint(in.HostID, in.Protocol)
	return records, key, view, err
}

func openSavedADB(ctx context.Context, account accountSession, key string, view map[string]any) (headless.Desktop, error) {
	if err := new(vaultState).validateHostEndpoint(view, ""); err != nil {
		return nil, err
	}
	if stringField(view, "jump_host_id") != "" {
		return nil, errors.New("ADB with a saved SSH jump requires the native app; the route cannot be bypassed")
	}
	dir, err := accountDir()
	if err != nil {
		return nil, err
	}
	address := strings.Trim(stringField(view, "address"), "[]")
	port := recordInt(view, "port", defaultPort("adb"))
	endpoint := net.JoinHostPort(address, strconv.Itoa(port))
	source, device := hostConnectionSource(view, account.Access.Device["device_id"])
	scope := strings.Join([]string{account.Access.ServerSpaceID, account.Access.AccountID, account.Access.Device["device_id"], key, source, device, endpoint}, "\x00")
	identity := filepath.Join(dir, "adb", fmt.Sprintf("%x.der", sha256.Sum256([]byte(scope))))
	var transport io.ReadWriteCloser
	switch source {
	case sourceLocal:
		transport, err = new(net.Dialer).DialContext(ctx, "tcp", endpoint)
	case sourceServer:
		transport, err = openADBRelay(ctx, account, address, port)
	case sourceDevice:
		dialer, e := remoteAccessDialer(nil)
		if e != nil {
			return nil, e
		}
		link, e := dialer.Connect(ctx, device)
		if e != nil {
			return nil, explainDialError(e, device)
		}
		// Generic TCP also works with devices predating ADB support.
		stream, e := link.OpenEgress(ctx, address, port, "tcp")
		if e != nil {
			link.Close()
			return nil, e
		}
		transport = &adbEgress{stream, link}
	default:
		return nil, errors.New("unsupported ADB connection source")
	}
	if err != nil {
		return nil, err
	}
	return headless.OpenADB(ctx, transport, identity)
}

type adbEgress struct {
	*remoteaccess.EgressStream
	link *remoteaccess.RequesterLink
}

func (s *adbEgress) Close() error {
	defer s.link.Close()
	return s.EgressStream.Close()
}

// The same single-use relay and target policy as the Web app. The account
// bearer never enters a WebSocket URL or goes to the Android device.
type adbRelay struct {
	*websocket.Conn
	reader io.Reader
}

func openADBRelay(ctx context.Context, account accountSession, address string, port int) (io.ReadWriteCloser, error) {
	u, err := url.Parse(account.Server)
	if err != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return nil, errors.New("invalid relay server")
	}
	switch {
	case u.Scheme == "https":
		u.Scheme = "wss"
	case u.Scheme == "http" && (u.Hostname() == "localhost" || net.ParseIP(u.Hostname()).IsLoopback()):
		u.Scheme = "ws"
	default:
		return nil, errors.New("ADB relay requires HTTPS")
	}
	var result struct {
		Ticket string `json:"ticket"`
	}
	if err := cloudJSON(ctx, account, "POST", "/api/v1/relay/tickets", map[string]any{"device_id": account.Access.Device["device_id"], "target_host": address, "target_port": port}, &result); err != nil {
		return nil, err
	}
	if data, err := base64.RawURLEncoding.Strict().DecodeString(result.Ticket); err != nil || len(data) != 32 || len(result.Ticket) != 43 {
		return nil, errors.New("invalid relay ticket")
	}
	ws, _, err := new(websocket.Dialer).DialContext(ctx, u.JoinPath("relay/v1/connect").String(), nil)
	if err != nil {
		return nil, errors.New("could not open ADB relay")
	}
	ws.SetReadLimit(1 << 20)
	if deadline, ok := ctx.Deadline(); ok {
		ws.SetWriteDeadline(deadline)
	}
	if err = ws.WriteMessage(websocket.TextMessage, []byte(result.Ticket)); err != nil {
		ws.Close()
		return nil, errors.New("could not send ADB relay ticket")
	}
	ws.SetWriteDeadline(time.Time{})
	return &adbRelay{Conn: ws}, nil
}
func (s *adbRelay) Read(b []byte) (int, error) {
	for {
		if s.reader == nil {
			kind, r, err := s.NextReader()
			if err != nil {
				return 0, err
			}
			if kind != websocket.BinaryMessage {
				return 0, errors.New("invalid relay response")
			}
			s.reader = r
		}
		n, err := s.reader.Read(b)
		if err == io.EOF {
			s.reader = nil
			if n > 0 {
				return n, nil
			}
			continue
		}
		return n, err
	}
}
func (s *adbRelay) Write(b []byte) (int, error) {
	if err := s.WriteMessage(websocket.BinaryMessage, b); err != nil {
		return 0, err
	}
	return len(b), nil
}
