package main

import (
	"context"
	"errors"
	"net"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/remoteaccess"
	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/knownhosts"
)

// selfDevice is the device id of the signed-in CLI session.
func (cloudRecords) selfDevice() string {
	session, err := storedCloudAccount()
	if err != nil || session.Access == nil || session.Access.Device == nil {
		return ""
	}
	return session.Access.Device["device_id"]
}

const (
	sourceLocal  = "local"
	sourceServer = "server"
	sourceDevice = "device"
)

// hostConnectionSource is HostConnectionSource.ofHost (design §13.1): the
// stored connection_source, unless a legacy ssh_connection_mode written
// later by an older client disagrees with its projection, in which case
// the legacy value ("cloud" = Server, "device" = Local) wins. Unset means
// Local here. A device source naming this device itself is Local.
func hostConnectionSource(host map[string]any, self string) (kind, device string) {
	manifest, _ := host["_manifest"].(map[string]any)
	kind = ""
	switch stored, _ := manifest["connection_source"].(string); {
	case stored == "local":
		kind = sourceLocal
	case stored == "server":
		kind = sourceServer
	case strings.HasPrefix(stored, "device:"):
		id := strings.ToLower(strings.TrimSpace(stored[len("device:"):]))
		if remoteaccess.IsUUID(id) {
			kind, device = sourceDevice, id
		}
	}
	// The legacy key belongs to the Host's SSH protocol, default or not.
	if legacy, present := manifest["ssh_connection_mode"]; hostSupports(host, "ssh") && present && legacy != nil {
		var projection any
		switch kind {
		case sourceServer:
			projection = "cloud"
		case sourceLocal, sourceDevice:
			projection = "device"
		}
		if legacy != projection {
			switch legacy {
			case "cloud":
				kind, device = sourceServer, ""
			case "device":
				kind, device = sourceLocal, ""
			}
		}
	}
	if kind == "" || (kind == sourceDevice && device == strings.ToLower(self)) {
		return sourceLocal, ""
	}
	return kind, device
}

// streamConn adapts an egress stream for golang.org/x/crypto/ssh.
type streamConn struct {
	*remoteaccess.EgressStream
}

type viaAddr string

func (a viaAddr) Network() string { return "atermius-egress" }
func (a viaAddr) String() string  { return string(a) }

func (c streamConn) LocalAddr() net.Addr              { return viaAddr("local") }
func (c streamConn) RemoteAddr() net.Addr             { return viaAddr(c.Address) }
func (c streamConn) SetDeadline(time.Time) error      { return nil }
func (c streamConn) SetReadDeadline(time.Time) error  { return nil }
func (c streamConn) SetWriteDeadline(time.Time) error { return nil }

var errKeyCaptured = errors.New("host key captured")

// scanFamilies keeps the key families whose ssh-keyscan type is in types.
func scanFamilies(families [][]string, types []string) [][]string {
	var wanted [][]string
	for _, family := range families {
		if slices.Contains(types, keyScanType(family[0])) {
			wanted = append(wanted, family)
		}
	}
	return wanted
}

// scanHostKeysVia reads the host's public keys through the device, like
// ssh-keyscan: one SSH key exchange per key family, stopped before any
// authentication. types limits the families as ssh-keyscan -t does (all
// when empty). It never prompts: without a grant or the allow list the
// device refuses and the error says what to run.
func scanHostKeysVia(ctx context.Context, device, host string, port int, types []string) ([]byte, error) {
	dialer, err := remoteAccessDialer(nil)
	if err != nil {
		return nil, err
	}
	link, err := dialer.Connect(ctx, device)
	if err != nil {
		return nil, explainDialError(err, device)
	}
	defer link.Close()
	hostPort := net.JoinHostPort(host, strconv.Itoa(port))
	var lines []string
	families := [][]string{
		{ssh.KeyAlgoED25519},
		{ssh.KeyAlgoECDSA256, ssh.KeyAlgoECDSA384, ssh.KeyAlgoECDSA521},
		{ssh.KeyAlgoRSASHA512, ssh.KeyAlgoRSASHA256, ssh.KeyAlgoRSA},
	}
	if wanted := scanFamilies(families, types); len(wanted) > 0 {
		families = wanted
	}
	var firstErr error
	for _, algorithms := range families {
		if ctx.Err() != nil {
			break
		}
		stream, err := link.OpenEgress(ctx, host, port, "ssh")
		if err != nil {
			firstErr = err
			break
		}
		var captured ssh.PublicKey
		done := make(chan struct{})
		go func() {
			select {
			case <-ctx.Done():
				stream.Close()
			case <-done:
			}
		}()
		_, _, _, err = ssh.NewClientConn(streamConn{stream}, hostPort, &ssh.ClientConfig{
			User: "atermius-keyscan", HostKeyAlgorithms: algorithms, Timeout: 15 * time.Second,
			HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error {
				captured = key
				return errKeyCaptured
			},
		})
		close(done)
		stream.Close()
		if captured != nil {
			lines = append(lines, knownhosts.Line([]string{knownhosts.Normalize(hostPort)}, captured))
		} else if firstErr == nil && err != nil && !strings.Contains(err.Error(), "no common algorithm") {
			firstErr = err
		}
	}
	if len(lines) == 0 {
		if firstErr == nil {
			firstErr = errors.New("no host key")
		}
		return nil, firstErr
	}
	return []byte(strings.Join(lines, "\n") + "\n"), nil
}
