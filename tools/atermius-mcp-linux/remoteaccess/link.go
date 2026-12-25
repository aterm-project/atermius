package remoteaccess

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

// The link WebSocket (protocol §9): pairing, the binary frame layout with
// strict per-direction seq, and the post-handshake AEAD.

const (
	linkWriteTimeout  = 30 * time.Second
	linkReadIdle      = 90 * time.Second
	linkPairTimeout   = 30 * time.Second
	maxLinkMessage    = 36864
	linkFrameQueue    = 64
	linkDialTimeout   = 15 * time.Second
	maxLinkFirstFrame = 1024
)

type linkedInfo struct {
	LinkID       string
	Role         string
	Terminator   string
	PeerDeviceID string
	PeerInstance string
	PeerKind     string
	MaxFrameBody int
}

type inFrame struct {
	header  []byte
	typ     byte
	channel uint32
	seq     uint64
	body    []byte
}

// linkSocket is one paired link socket. Writes are serialized by writeMu,
// which also owns the send seq and the send half of the cipher. Frames are
// read by one goroutine into frames; the link's frame loop consumes them.
type linkSocket struct {
	ws   *websocket.Conn
	info linkedInfo

	writeMu sync.Mutex
	sendSeq uint64
	sealer  *aeadHalf
	closed  bool

	frames   chan inFrame
	done     chan struct{}
	stop     chan struct{}
	stopOnce sync.Once
	stateMu  sync.Mutex
	local    string
	readErr  error
	status   int
	reason   string
	consumed uint64
	opener   *aeadHalf
}

// wsURL turns the account server URL into the WebSocket URL of path.
func wsURL(server, path string) (string, error) {
	base, err := url.Parse(server)
	if err != nil {
		return "", err
	}
	switch base.Scheme {
	case "https":
		base.Scheme = "wss"
	case "http":
		base.Scheme = "ws"
	default:
		return "", errors.New("unsupported server URL scheme")
	}
	base.Path = strings.TrimRight(base.Path, "/") + path
	base.RawQuery, base.Fragment = "", ""
	return base.String(), nil
}

func websocketDialer() *websocket.Dialer {
	return &websocket.Dialer{
		Proxy:            http.ProxyFromEnvironment,
		HandshakeTimeout: linkDialTimeout,
		ReadBufferSize:   64 * 1024,
		WriteBufferSize:  64 * 1024,
	}
}

// dialLink connects /remote/v1/link with ticket and waits for `linked`.
func dialLink(ctx context.Context, server, ticket string) (*linkSocket, error) {
	target, err := wsURL(server, "/remote/v1/link")
	if err != nil {
		return nil, err
	}
	ws, _, err := websocketDialer().DialContext(ctx, target, nil)
	if err != nil {
		return nil, err
	}
	ws.SetReadLimit(maxLinkMessage)
	first, _ := json.Marshal(map[string]any{"type": "link", "v": 1, "ticket": ticket})
	ws.SetWriteDeadline(time.Now().Add(linkWriteTimeout))
	if err := ws.WriteMessage(websocket.TextMessage, first); err != nil {
		ws.Close()
		return nil, err
	}
	stop := context.AfterFunc(ctx, func() { ws.Close() })
	defer stop()
	deadline := time.Now().Add(linkPairTimeout)
	for {
		ws.SetReadDeadline(deadline)
		kind, data, err := ws.ReadMessage()
		if err != nil {
			ws.Close()
			var closeErr *websocket.CloseError
			if errors.As(err, &closeErr) {
				return nil, &Error{Code: codeForClose(closeErr.Code, closeErr.Text)}
			}
			return nil, err
		}
		if kind != websocket.TextMessage {
			ws.Close()
			return nil, errProtocol
		}
		var message map[string]any
		if json.Unmarshal(data, &message) != nil {
			ws.Close()
			return nil, errProtocol
		}
		switch message["type"] {
		case "waiting":
			continue
		case "linked":
			info, ok := parseLinked(message)
			if !ok {
				ws.Close()
				return nil, errProtocol
			}
			socket := &linkSocket{
				ws: ws, info: info,
				frames: make(chan inFrame, linkFrameQueue), done: make(chan struct{}), stop: make(chan struct{}),
			}
			go socket.readLoop()
			return socket, nil
		default:
			ws.Close()
			return nil, errProtocol
		}
	}
}

func parseLinked(m map[string]any) (linkedInfo, bool) {
	info := linkedInfo{
		LinkID: stringField(m, "link_id"), Role: stringField(m, "role"), Terminator: stringField(m, "terminator"),
	}
	peer, _ := m["peer"].(map[string]any)
	if peer == nil || !IsUUID(info.LinkID) || (info.Role != "requester" && info.Role != "target") ||
		(info.Terminator != "device" && info.Terminator != "server") {
		return info, false
	}
	info.PeerDeviceID = stringField(peer, "device_id")
	info.PeerInstance = stringField(peer, "instance_id")
	info.PeerKind = stringField(peer, "kind")
	if !IsUUID(info.PeerDeviceID) {
		return info, false
	}
	info.MaxFrameBody = maxFrameBody
	if n, ok := m["max_frame_body"].(float64); ok && n >= 1024 && n < float64(maxFrameBody) {
		info.MaxFrameBody = int(n)
	}
	return info, true
}

func (l *linkSocket) readLoop() {
	defer close(l.done)
	defer close(l.frames)
	l.ws.SetPingHandler(func(data string) error {
		l.ws.SetReadDeadline(time.Now().Add(linkReadIdle))
		err := l.ws.WriteControl(websocket.PongMessage, []byte(data), time.Now().Add(5*time.Second))
		if errors.Is(err, websocket.ErrCloseSent) {
			return nil
		}
		return err
	})
	var expected uint64
	for {
		l.ws.SetReadDeadline(time.Now().Add(linkReadIdle))
		kind, data, err := l.ws.ReadMessage()
		if err != nil {
			l.stateMu.Lock()
			l.readErr = err
			var closeErr *websocket.CloseError
			if errors.As(err, &closeErr) {
				l.status, l.reason = closeErr.Code, closeErr.Text
			}
			l.stateMu.Unlock()
			return
		}
		if kind != websocket.BinaryMessage || len(data) < headerBytes || data[0] != frameVersion ||
			!knownFrameType(data[1]) || binary.BigEndian.Uint64(data[6:14]) != expected ||
			len(data)-headerBytes > maxFrameBody {
			l.stateMu.Lock()
			l.readErr = errProtocol
			l.stateMu.Unlock()
			return
		}
		expected++
		frame := inFrame{
			header: data[:headerBytes], typ: data[1], channel: binary.BigEndian.Uint32(data[2:6]),
			seq: binary.BigEndian.Uint64(data[6:14]), body: data[headerBytes:],
		}
		select {
		case l.frames <- frame:
		case <-l.stop:
			return
		}
	}
}

func (l *linkSocket) stopReading() { l.stopOnce.Do(func() { close(l.stop) }) }

// remoteCode explains why the socket ended: the code this side closed
// with, else the peer close code.
func (l *linkSocket) remoteCode() string {
	l.stateMu.Lock()
	defer l.stateMu.Unlock()
	if l.local != "" {
		return l.local
	}
	if errors.Is(l.readErr, errProtocol) {
		return CodeProtocolError
	}
	if l.status != 0 {
		return codeForClose(l.status, l.reason)
	}
	return CodeLinkClosed
}

// writeFrame sends one frame. With sealed, the body is encrypted (after the
// handshake); HELLO bodies and pre-handshake LINK_CLOSE stay plaintext.
func (l *linkSocket) writeFrame(typ byte, channel uint32, body []byte) error {
	l.writeMu.Lock()
	defer l.writeMu.Unlock()
	if l.closed {
		return codeError(CodeLinkClosed)
	}
	header := encodeHeader(typ, channel, l.sendSeq)
	payload := body
	if l.sealer != nil && typ != frameHello {
		sealed, err := l.sealer.seal(header, body)
		if err != nil {
			return err
		}
		payload = sealed
	} else if typ != frameHello && typ != frameLinkClose {
		return errProtocol
	}
	message := make([]byte, 0, len(header)+len(payload))
	message = append(append(message, header...), payload...)
	l.ws.SetWriteDeadline(time.Now().Add(linkWriteTimeout))
	if err := l.ws.WriteMessage(websocket.BinaryMessage, message); err != nil {
		l.closed = true
		l.stopReading()
		l.ws.Close()
		return err
	}
	l.sendSeq++
	return nil
}

// secure switches both directions to the AEAD after a completed
// handshake. Must be called from the frame loop.
func (l *linkSocket) secure(cipher *frameCipher) {
	l.writeMu.Lock()
	l.sealer = cipher.send
	l.writeMu.Unlock()
	l.opener = cipher.recv
}

// next returns the next frame (the frame loop only), decrypted when the
// link is secure.
func (l *linkSocket) next(deadline time.Time) (inFrame, error) {
	var timeout <-chan time.Time
	if !deadline.IsZero() {
		timer := time.NewTimer(time.Until(deadline))
		defer timer.Stop()
		timeout = timer.C
	}
	select {
	case frame, ok := <-l.frames:
		if !ok {
			return inFrame{}, &Error{Code: l.remoteCode()}
		}
		l.consumed++
		if l.opener != nil {
			plaintext, err := l.opener.open(frame.header, frame.body)
			if err != nil {
				return inFrame{}, errProtocol
			}
			frame.body = plaintext
		}
		return frame, nil
	case <-timeout:
		return inFrame{}, errHelloTimeout
	}
}

// close ends the link: LINK_CLOSE{code}, then the mapped close code.
func (l *linkSocket) close(code string) {
	l.stateMu.Lock()
	if l.local == "" {
		l.local = code
	}
	l.stateMu.Unlock()
	body, _ := json.Marshal(map[string]string{"code": code})
	_ = l.writeFrame(frameLinkClose, 0, body)
	l.writeMu.Lock()
	defer l.writeMu.Unlock()
	if l.closed {
		return
	}
	l.closed = true
	l.stopReading()
	status := linkCloseStatus(code)
	_ = l.ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(status, ""),
		time.Now().Add(5*time.Second))
	l.ws.Close()
}

// abort closes without LINK_CLOSE.
func (l *linkSocket) abort() {
	l.writeMu.Lock()
	defer l.writeMu.Unlock()
	l.closed = true
	l.stopReading()
	l.ws.Close()
}

// helloIO adapts the socket for the handshake.
type helloIO struct {
	socket  *linkSocket
	sent    uint64
	recv    uint64
	pending []byte
}

// unread puts back a HELLO body the caller already looked at.
func (h *helloIO) unread(body []byte) {
	h.pending = body
	h.recv--
}

func (h *helloIO) sendHello(body []byte) error {
	if err := h.socket.writeFrame(frameHello, 0, body); err != nil {
		return err
	}
	h.sent++
	return nil
}

func (h *helloIO) receiveHello(deadline time.Time) ([]byte, error) {
	if h.pending != nil {
		body := h.pending
		h.pending = nil
		h.recv++
		return body, nil
	}
	frame, err := h.socket.next(deadline)
	if err != nil {
		return nil, err
	}
	switch frame.typ {
	case frameHello:
		if frame.channel != 0 || len(frame.body) == 0 || len(frame.body) > maxHelloBody {
			return nil, errProtocol
		}
		h.recv++
		return frame.body, nil
	case frameLinkClose:
		// Plaintext during the handshake: only the code is used.
		var payload map[string]any
		code := CodeLinkClosed
		if json.Unmarshal(frame.body, &payload) == nil {
			if c, ok := payload["code"].(string); ok && codePattern.MatchString(c) {
				code = c
			}
		}
		return nil, &Error{Code: code, Detail: "peer closed the link"}
	}
	return nil, errProtocol
}

func (h *helloIO) helloCounts() (uint64, uint64) { return h.sent, h.recv }
