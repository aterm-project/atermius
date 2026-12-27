package remoteaccess

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"math/rand/v2"
	"net/http"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

// The control WebSocket (protocol §6): one-use ticket, hello/welcome,
// id/ack requests, heartbeat and the reconnect policy of design §7.1.

const (
	controlWelcomeTimeout = 10 * time.Second
	controlRequestTimeout = 15 * time.Second
	controlIdle           = 100 * time.Second
	controlWriteTimeout   = 10 * time.Second
	maxControlMessage     = 65536
)

// ErrStopped means the server ended this device's control access for
// good (4403 device revoked or account inactive, 4409 replaced, or the
// session is no longer valid).
var ErrStopped = errors.New("the server stopped remote access for this device")

// StopError ends the agent for good: retrying cannot help until the user
// signs in again or the server changes (systemd: RestartPreventExitStatus).
type StopError struct{ Err error }

func (e *StopError) Error() string { return e.Err.Error() }
func (e *StopError) Unwrap() error { return e.Err }

// ControlError is an `error` answer to a control request.
type ControlError struct {
	Code       string
	RetryAfter time.Duration
	CurrentSeq *int64
}

func (e *ControlError) Error() string {
	if e.Code == "HEADLESS_NODE_LIMIT" {
		return "the node is paused or all Headless slots are in use; manage nodes in the user center, then restart remote-access"
	}
	return "control request refused: " + e.Code
}

type controlSession struct {
	ws      *websocket.Conn
	writeMu sync.Mutex
	mu      sync.Mutex
	pending map[string]chan error
	closed  bool
	welcome map[string]any
}

type controlHooks struct {
	hello     func() map[string]any
	onWelcome func(*controlSession)
	onFrame   func(*controlSession, map[string]any)
	onClosed  func()
	logf      func(string, ...any)
}

func (s *controlSession) write(frame map[string]any) error {
	data, err := json.Marshal(frame)
	if err != nil {
		return err
	}
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	s.ws.SetWriteDeadline(time.Now().Add(controlWriteTimeout))
	return s.ws.WriteMessage(websocket.TextMessage, data)
}

// send writes a frame with a fresh id and does not wait for its ack.
func (s *controlSession) send(frame map[string]any) error {
	frame["id"] = NewUUID()
	return s.write(frame)
}

// request writes a frame and waits for its ack or error.
func (s *controlSession) request(ctx context.Context, frame map[string]any) error {
	id := NewUUID()
	frame["id"] = id
	answer := make(chan error, 1)
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return codeError(CodeLinkClosed)
	}
	s.pending[id] = answer
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		delete(s.pending, id)
		s.mu.Unlock()
	}()
	if err := s.write(frame); err != nil {
		return err
	}
	timer := time.NewTimer(controlRequestTimeout)
	defer timer.Stop()
	select {
	case err := <-answer:
		return err
	case <-timer.C:
		return errors.New("control request timed out")
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (s *controlSession) answer(frame map[string]any) {
	id, _ := frame["id"].(string)
	s.mu.Lock()
	channel := s.pending[id]
	delete(s.pending, id)
	s.mu.Unlock()
	if channel == nil {
		return
	}
	if frame["type"] == "ack" {
		channel <- nil
		return
	}
	failure := &ControlError{Code: stringField(frame, "code")}
	if n, ok := intField(frame["retry_after"], 0, 86400); ok {
		failure.RetryAfter = time.Duration(n) * time.Second
	}
	if n, ok := intField(frame["current_seq"], 0, 1<<53-1); ok {
		failure.CurrentSeq = &n
	}
	channel <- failure
}

func (s *controlSession) shutdown() {
	s.mu.Lock()
	s.closed = true
	pending := s.pending
	s.pending = map[string]chan error{}
	s.mu.Unlock()
	for _, channel := range pending {
		channel <- codeError(CodeLinkClosed)
	}
	s.ws.Close()
}

type controlOutcome int

const (
	outcomeBackoff controlOutcome = iota
	outcomeStop
)

// runControl keeps the control socket connected until ctx ends or the
// server stops this device.
func runControl(ctx context.Context, account *Account, instanceID string, hooks controlHooks) error {
	failures := 0
	for {
		outcome, minimum, err := connectControl(ctx, account, instanceID, hooks, &failures)
		if ctx.Err() != nil {
			return nil
		}
		if outcome == outcomeStop {
			return &StopError{Err: err}
		}
		ceiling := min(60, 1<<min(failures, 6))
		delay := time.Second + time.Duration(rand.Float64()*float64(ceiling)*float64(time.Second))
		if delay < minimum {
			delay = minimum
		}
		failures++
		if err != nil {
			hooks.logf("control connection: %v; retrying in %s", err, delay.Round(time.Second))
		}
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(delay):
		}
	}
}

func connectControl(ctx context.Context, account *Account, instanceID string, hooks controlHooks, failures *int) (controlOutcome, time.Duration, error) {
	var ticket struct {
		Ticket      string `json:"ticket"`
		ConnectPath string `json:"connect_path"`
	}
	err := account.Call(ctx, http.MethodPost, "/api/v1/remote/control-tickets", map[string]any{"instance_id": instanceID}, &ticket)
	var apiErr *APIError
	if errors.As(err, &apiErr) {
		switch {
		case apiErr.Status == http.StatusUnauthorized:
			return outcomeStop, 0, errors.New("the account session is no longer valid; run account login again")
		case apiErr.Status == http.StatusForbidden:
			return outcomeStop, 0, apiErr
		case apiErr.Status == http.StatusNotFound:
			return outcomeStop, 0, errors.New("this server does not offer remote access (ATERMIUS_REMOTE_ACCESS_ENABLED)")
		case apiErr.RetryAfter > 0:
			return outcomeBackoff, apiErr.RetryAfter, apiErr
		case apiErr.Status == http.StatusTooManyRequests || apiErr.Status == http.StatusServiceUnavailable:
			return outcomeBackoff, 30 * time.Second, apiErr
		}
		return outcomeBackoff, 0, apiErr
	}
	if err != nil {
		return outcomeBackoff, 0, err
	}
	if !ticketChars.MatchString(ticket.Ticket) {
		return outcomeBackoff, 0, errors.New("invalid control ticket")
	}
	target, err := wsURL(account.Server, "/remote/v1/control")
	if err != nil {
		return outcomeStop, 0, err
	}
	dialCtx, cancel := context.WithTimeout(ctx, controlWelcomeTimeout)
	ws, _, err := websocketDialer().DialContext(dialCtx, target, nil)
	cancel()
	if err != nil {
		return outcomeBackoff, 0, err
	}
	ws.SetReadLimit(maxControlMessage)
	session := &controlSession{ws: ws, pending: map[string]chan error{}}
	stop := context.AfterFunc(ctx, func() {
		session.writeMu.Lock()
		_ = ws.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(1000, ""), time.Now().Add(2*time.Second))
		session.writeMu.Unlock()
		ws.Close()
	})
	defer stop()
	defer session.shutdown()
	hello := hooks.hello()
	hello["type"], hello["v"], hello["ticket"], hello["instance_id"] = "hello", 1, ticket.Ticket, instanceID
	if err := session.write(hello); err != nil {
		return outcomeBackoff, 0, err
	}
	ws.SetPingHandler(func(data string) error {
		ws.SetReadDeadline(time.Now().Add(controlIdle))
		err := ws.WriteControl(websocket.PongMessage, []byte(data), time.Now().Add(5*time.Second))
		if errors.Is(err, websocket.ErrCloseSent) {
			return nil
		}
		return err
	})
	ws.SetReadDeadline(time.Now().Add(controlWelcomeTimeout))
	authenticated := false
	var readErr error
	for {
		kind, data, err := ws.ReadMessage()
		if err != nil {
			readErr = err
			break
		}
		ws.SetReadDeadline(time.Now().Add(controlIdle))
		if kind != websocket.TextMessage {
			continue
		}
		var frame map[string]any
		decoder := json.NewDecoder(bytes.NewReader(data))
		decoder.UseNumber()
		if decoder.Decode(&frame) != nil {
			continue
		}
		if !authenticated {
			if frame["type"] == "welcome" && frame["v"] == json.Number("1") {
				authenticated = true
				*failures = 0
				session.welcome = frame
				go hooks.onWelcome(session)
			}
			continue
		}
		switch frame["type"] {
		case "ack", "error":
			session.answer(frame)
		default:
			hooks.onFrame(session, frame)
		}
	}
	if authenticated && hooks.onClosed != nil {
		hooks.onClosed()
	}
	if ctx.Err() != nil {
		return outcomeBackoff, 0, nil
	}
	var closeErr *websocket.CloseError
	if errors.As(readErr, &closeErr) {
		switch closeErr.Code {
		case 4401:
			// The CLI session cannot be refreshed; a new ticket shows
			// whether it is still valid.
			return outcomeBackoff, 0, errors.New("control socket: authentication required (4401)")
		case 4403:
			return outcomeStop, 0, ErrStopped
		case 4409:
			return outcomeStop, 0, errors.New("another process connected with this instance id (4409)")
		case 4429:
			return outcomeBackoff, 30 * time.Second, errors.New("control socket rate limited (4429)")
		}
		return outcomeBackoff, 0, closeErr
	}
	return outcomeBackoff, 0, readErr
}
