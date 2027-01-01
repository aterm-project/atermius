package remoteaccess

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"sort"
	"sync"
	"time"
	"unicode"
)

// Agent is the long-running target of one headless device: it keeps the
// control socket, advertises, answers link offers and reports sessions.
type Agent struct {
	Account    *Account
	Store      *Store
	AppVersion string
	// DefaultName is used when settings.json has no device name.
	DefaultName string
	Logf        func(format string, args ...any)
	// Sessions returns this machine's sessions for Session Sync.
	Sessions func() []SessionEntry

	instanceID string
	grants     *grantBook
	dialer     *egressDialer
	gate       *storeGate
	now        func() time.Time
	ctx        context.Context
	stop       context.CancelCauseFunc

	mu            sync.Mutex
	settings      *Settings
	pin           PinStatus
	stamps        string
	control       *controlSession
	advertMu      sync.Mutex
	advertisedKey string
	rejectedKey   string
	reported      map[string]string
	stateSent     time.Time
	links         map[string]*inboundLink
	pairing       int
	since         time.Time
	stateName     string
	lastErr       string
	readErr       string
}

// SessionEntry is one session reported with Session Sync (protocol §8).
type SessionEntry struct {
	SessionID string
	Protocol  string
	Kind      string
	State     string
	StartedAt time.Time
	VaultID   string
	HostID    string
}

type inboundLink struct {
	id            string
	requester     string
	socket        *linkSocket
	mux           *targetMux
	secured       *securedLink
	name          string
	opened        time.Time
	authenticated bool
}

const (
	maxInboundLinks   = 32
	maxDeviceChannels = 64
	maxStateSessions  = 64
	tickInterval      = time.Second
	stateCoalesce     = 250 * time.Millisecond
)

func (a *Agent) logf(format string, args ...any) {
	if a.Logf != nil {
		a.Logf(format, args...)
	}
}

// Run serves until ctx ends or the server stops this device.
func (a *Agent) Run(ctx context.Context) error {
	release, err := a.Store.HoldAgentLock()
	if err != nil {
		return err
	}
	defer release()
	a.now = time.Now
	a.ctx = ctx
	a.instanceID = B64u(randomBytes(16))
	a.grants = newGrantBook(a.now)
	a.dialer = newEgressDialer()
	a.links = map[string]*inboundLink{}
	a.since = a.now()
	a.gate = &storeGate{store: a.Store, now: a.now, poll: 300 * time.Millisecond, wait: func() time.Duration {
		a.mu.Lock()
		defer a.mu.Unlock()
		return a.settings.ApprovalWaitDuration()
	}}
	if err := a.reload(true); err != nil {
		// A damaged or foreign settings file needs a person.
		return &StopError{Err: err}
	}
	a.setState("connecting", "")
	defer func() {
		a.closeAllLinks(CodeRemoteAccessOff, CodeRemoteAccessOff)
		a.setState("stopped", "")
	}()
	ctx, a.stop = context.WithCancelCause(ctx)
	defer a.stop(nil)
	tickCtx, stopTick := context.WithCancel(ctx)
	defer stopTick()
	go a.tickLoop(tickCtx)
	err = runControl(ctx, a.Account, a.instanceID, controlHooks{
		hello:     a.hello,
		onWelcome: a.onWelcome,
		onFrame:   a.onFrame,
		onClosed:  a.onControlClosed,
		logf:      a.logf,
	})
	if cause := context.Cause(ctx); err == nil && errors.Is(cause, errStateRemoved) {
		err = &StopError{Err: cause}
	}
	if err != nil {
		a.setState("stopped", err.Error())
	}
	return err
}

// errStateRemoved stops the agent after `account logout` removed its
// state directory.
var errStateRemoved = errors.New("the remote access state was removed (signed out)")

func (a *Agent) setState(state, message string) {
	a.mu.Lock()
	a.stateName = state
	a.lastErr = message
	a.mu.Unlock()
	a.writeStatus()
}

// deviceName is the advert name: settings, else the default, else the
// platform (1-64 characters, no control characters).
func (a *Agent) deviceName() string {
	a.mu.Lock()
	name := a.settings.DeviceName
	a.mu.Unlock()
	for _, candidate := range []string{name, a.DefaultName, "Linux"} {
		if clean := SanitizeDeviceName(candidate); clean != "" {
			return clean
		}
	}
	return "Linux"
}

// SanitizeDeviceName returns name without control characters, trimmed
// and cut to 64 characters, or "".
func SanitizeDeviceName(name string) string {
	cleaned := []rune{}
	for _, r := range name {
		if !unicode.IsControl(r) && !unicode.Is(unicode.Cf, r) {
			cleaned = append(cleaned, r)
		}
	}
	text := []rune(trimSpace(string(cleaned)))
	if len(text) > 64 {
		text = []rune(trimSpace(string(text[:64])))
	}
	return string(text)
}

func trimSpace(s string) string {
	for len(s) > 0 && (s[0] == ' ' || s[0] == '\t') {
		s = s[1:]
	}
	for len(s) > 0 && (s[len(s)-1] == ' ' || s[len(s)-1] == '\t') {
		s = s[:len(s)-1]
	}
	return s
}

func (a *Agent) hello() map[string]any {
	return map[string]any{
		"primary":     true,
		"roles":       []string{"target"},
		"client":      map[string]any{"platform": "linux", "version": a.AppVersion},
		"device_name": a.deviceName(),
	}
}

func (a *Agent) accepting() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.settings.RemoteAccess
}

func (a *Agent) isDenied(deviceID string) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	record := a.settings.Requesters[deviceID]
	return record != nil && record.State == RequesterDenied
}

// reload reads settings.json and pin.json when they changed and applies
// the differences (design §7.3, §7.10, §7.12).
func (a *Agent) reload(force bool) error {
	stamps := a.Store.stamp("settings.json") + "|" + a.Store.stamp("pin.json") + "|" + a.Store.stamp("pin.key")
	a.mu.Lock()
	unchanged := stamps == a.stamps
	lockEnded := a.pin.State == PinLockedTemp && !a.pin.LockedUntil.After(a.now())
	a.mu.Unlock()
	if unchanged && !force && !lockEnded {
		return nil
	}
	// Settings and the PIN are read independently, and both fail closed:
	// unreadable settings keep the last deny list but stop accepting, an
	// unreadable PIN counts as hard-locked.
	settings, settingsErr := a.Store.ReadSettings()
	pin, pinErr := a.Store.PinStatus(a.now())
	a.mu.Lock()
	previous, previousPin := a.settings, a.pin
	a.mu.Unlock()
	if settingsErr != nil {
		if previous == nil {
			return settingsErr
		}
		kept := *previous
		kept.Requesters = make(map[string]*Requester, len(previous.Requesters))
		for id, record := range previous.Requesters {
			copied := *record
			kept.Requesters[id] = &copied
		}
		kept.RemoteAccess, kept.SessionSync = false, false
		settings = &kept
	}
	if pinErr != nil {
		pin = PinStatus{State: PinHardLock, Generation: previousPin.Generation}
	}
	readErr := ""
	if settingsErr != nil || pinErr != nil {
		readErr = fmt.Sprint(errors.Join(settingsErr, pinErr))
		stamps = "" // read again on the next tick
	}
	a.mu.Lock()
	a.settings, a.pin, a.stamps = settings, pin, stamps
	reportErr := readErr != a.readErr
	a.readErr = readErr
	a.mu.Unlock()
	if reportErr && readErr != "" {
		a.logf("not accepting until fixed: %s", readErr)
	} else if reportErr {
		a.logf("remote access settings are readable again")
	}
	if previous == nil {
		return nil
	}
	if previous.RemoteAccess && !settings.RemoteAccess {
		a.logf("remote access turned off: closing every link")
		a.closeAllLinks(CodeRemoteAccessOff, CodeRemoteAccessOff)
		a.grants.revokeWhere(func(*grant) bool { return true })
		a.clearState()
	} else if previous.SessionSync && !settings.SessionSync {
		a.clearState()
	}
	if !previous.SessionSync && settings.SessionSync {
		a.mu.Lock()
		a.reported = nil
		a.mu.Unlock()
	}
	if settings.RevocationEpoch != previous.RevocationEpoch {
		a.logf("revoked every grant")
		a.revokeLinks(func(*inboundLink) bool { return true }, CodeGrantRevoked, CodeGrantRevoked)
		a.grants.revokeWhere(func(*grant) bool { return true })
	}
	for id, record := range settings.Requesters {
		before := previous.Requesters[id]
		if record.State == RequesterDenied && (before == nil || before.State != RequesterDenied) {
			a.logf("denied device %s: closing its links", id)
			a.revokeLinks(func(l *inboundLink) bool { return l.requester == id }, CodePeerDenied, CodePeerDenied)
			a.grants.revokeWhere(func(g *grant) bool { return g.requester == id })
		}
	}
	if pin.Generation != previousPin.Generation {
		a.logf("the PIN changed: every grant is revoked")
		a.revokeLinks(func(*inboundLink) bool { return true }, CodePinChanged, CodeGrantRevoked)
		a.grants.revokeWhere(func(*grant) bool { return true })
	}
	if pin.State != previousPin.State {
		switch pin.State {
		case PinLockedTemp:
			a.logf("the PIN is locked until %s after wrong attempts", Timestamp(pin.LockedUntil))
		case PinHardLock:
			a.logf("the PIN is hard-locked; set it again with `remote-access pin reset`")
		}
	}
	go a.advertise(false)
	return nil
}

func (a *Agent) tickLoop(ctx context.Context) {
	ticker := time.NewTicker(tickInterval)
	defer ticker.Stop()
	statusEvery := 0
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
		if _, err := os.Lstat(a.Store.Dir); errors.Is(err, os.ErrNotExist) {
			a.logf("%v: stopping", errStateRemoved)
			a.stop(errStateRemoved)
			return
		}
		if err := a.reload(false); err != nil {
			a.logf("could not read remote access settings: %v", err)
		}
		a.grants.expire()
		// Links whose grant ended (expired, evicted or revoked) close.
		a.revokeLinks(func(l *inboundLink) bool {
			return l.authenticated && l.secured != nil && !a.grants.isValid(l.secured.grantID, l.requester)
		}, CodeGrantRevoked, CodeGrantRevoked)
		a.reportSessions()
		statusEvery++
		if statusEvery >= 5 {
			statusEvery = 0
			a.writeStatus()
		}
	}
}

// --- control socket -------------------------------------------------------

func (a *Agent) onWelcome(session *controlSession) {
	a.mu.Lock()
	a.control = session
	a.reported = nil
	a.mu.Unlock()
	a.advertMu.Lock()
	a.advertisedKey, a.rejectedKey = "", ""
	a.advertMu.Unlock()
	a.logf("connected to %s as device %s", a.Account.Server, a.Account.DeviceID)
	a.setState("online", "")
	a.advertise(false)
	a.reportSessions()
}

func (a *Agent) onControlClosed() {
	a.mu.Lock()
	a.control = nil
	a.mu.Unlock()
	a.setState("connecting", "")
}

func (a *Agent) currentControl() *controlSession {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.control
}

func (a *Agent) advertContent() map[string]any {
	a.mu.Lock()
	defer a.mu.Unlock()
	remoteAccess := a.settings.RemoteAccess
	pinLocked := a.pin.State == PinHardLock || (a.pin.State == PinLockedTemp && a.pin.LockedUntil.After(a.now()))
	return map[string]any{
		"format":        advertFormat,
		"account_id":    a.Account.AccountID,
		"device_id":     a.Account.DeviceID,
		"remote_access": remoteAccess,
		"locked":        false,
		"session_sync":  remoteAccess && a.settings.SessionSync,
		"pin_required":  a.pin.Enabled(),
		"pin_locked":    pinLocked,
		"features":      []string{"egress"},
		"platform":      "linux",
		"app_version":   a.AppVersion,
	}
}

// advertise signs and sends the current advert with seq+1 (persisted),
// re-signing with current_seq+1 after STALE_ADVERT (protocol §6.3).
func (a *Agent) advertise(force bool) {
	a.advertMu.Lock()
	defer a.advertMu.Unlock()
	session := a.currentControl()
	if session == nil {
		return
	}
	content := a.advertContent()
	content["device_name"] = a.deviceName()
	keyBytes, _ := json.Marshal(content)
	key := string(keyBytes)
	if !force && (key == a.advertisedKey || key == a.rejectedKey) {
		return
	}
	var floor int64
	for attempt := 0; attempt < 3; attempt++ {
		stored, err := a.Store.UpdateSettings(func(s *Settings) error {
			s.AdvertSeq = max(s.AdvertSeq, floor) + 1
			return nil
		})
		if err != nil {
			a.logf("could not store the advert sequence: %v", err)
			return
		}
		advert := map[string]any{}
		for k, v := range content {
			advert[k] = v
		}
		advert["seq"] = stored.AdvertSeq
		advert["issued_at"] = Timestamp(a.now())
		signature, err := SignAdvert(a.Account.Signer, advert)
		if err != nil {
			a.logf("could not sign the advert: %v", err)
			return
		}
		err = session.request(a.ctx, map[string]any{"type": "advertise", "advert": advert, "signature": signature})
		if err == nil {
			a.advertisedKey, a.rejectedKey = key, ""
			return
		}
		var refused *ControlError
		if errors.As(err, &refused) && refused.Code == "STALE_ADVERT" && refused.CurrentSeq != nil {
			floor = *refused.CurrentSeq
			continue
		}
		if errors.As(err, &refused) {
			a.rejectedKey = key
		}
		a.logf("advert refused: %v", err)
		return
	}
}

// SignAdvert returns b64u(Ed25519(sk, "atermius-remote-advert-v1\x00" ||
// JCS(advert))) (protocol §7).
func SignAdvert(signer ed25519.PrivateKey, advert map[string]any) (string, error) {
	body, err := JCS(advert)
	if err != nil {
		return "", err
	}
	if len(body) > 4096 {
		return "", errors.New("advert too large")
	}
	return B64u(ed25519.Sign(signer, append([]byte(advertFormat+"\x00"), body...))), nil
}

func (a *Agent) onFrame(session *controlSession, frame map[string]any) {
	switch frame["type"] {
	case "link.offer":
		a.onOffer(session, frame)
	case "peer.revoked":
		id := stringField(frame, "device_id")
		if IsUUID(id) {
			a.logf("device %s was revoked or signed out: dropping its grants", id)
			a.revokeLinks(func(l *inboundLink) bool { return l.requester == id }, CodeGrantRevoked, CodeGrantRevoked)
			a.grants.revokeWhere(func(g *grant) bool { return g.requester == id })
		}
	case "bye":
		a.logf("server closing the control socket: %s", stringField(frame, "code"))
	}
}

func (a *Agent) onOffer(session *controlSession, frame map[string]any) {
	linkID, ticket := stringField(frame, "link_id"), stringField(frame, "ticket")
	requester, _ := frame["requester"].(map[string]any)
	terminator := stringField(frame, "terminator")
	if !IsUUID(linkID) || !ticketChars.MatchString(ticket) || requester == nil ||
		(terminator != "device" && terminator != "server") {
		return
	}
	requesterID := stringField(requester, "device_id")
	if !IsUUID(requesterID) {
		return
	}
	decline := ""
	a.mu.Lock()
	switch {
	case !a.settings.RemoteAccess:
		decline = CodeRemoteAccessOff
	case a.settings.Requesters[requesterID] != nil && a.settings.Requesters[requesterID].State == RequesterDenied:
		decline = CodePeerDenied
	case len(a.links)+a.pairing >= maxInboundLinks:
		decline = CodeLimit
	default:
		a.pairing++
	}
	a.mu.Unlock()
	if decline != "" {
		_ = session.send(map[string]any{"type": "link.decline", "link_id": linkID, "code": decline})
		a.logf("declined a link from %s: %s", requesterID, decline)
		return
	}
	go a.acceptOffer(linkID, ticket, requesterID, terminator)
}

func (a *Agent) acceptOffer(linkID, ticket, requesterID, terminator string) {
	ctx, cancel := context.WithTimeout(a.ctx, linkPairTimeout)
	socket, err := dialLink(ctx, a.Account.Server, ticket)
	cancel()
	a.mu.Lock()
	a.pairing--
	a.mu.Unlock()
	if err != nil {
		a.logf("could not pair link %s: %v", linkID, err)
		return
	}
	info := socket.info
	if info.Role != "target" || info.LinkID != linkID || info.PeerDeviceID != requesterID || info.Terminator != terminator {
		socket.close(CodeProtocolError)
		return
	}
	if !a.accepting() {
		socket.close(CodeRemoteAccessOff)
		return
	}
	link := &inboundLink{id: linkID, requester: requesterID, socket: socket, opened: a.now()}
	a.mu.Lock()
	a.links[linkID] = link
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		if a.links[linkID] == link {
			delete(a.links, linkID)
		}
		a.mu.Unlock()
		a.writeStatus()
	}()
	if terminator == "server" {
		// This target offers no server-terminated desktop bridge.
		helloIO := &helloIO{socket: socket}
		if _, err := helloIO.receiveHello(a.now().Add(handshakeTimeout)); err == nil {
			_ = helloIO.sendHello(encodeReject(codeError(CodeServerGrantInvalid)))
		}
		socket.close(CodeServerGrantInvalid)
		return
	}
	a.serveDevice(link)
}

func (a *Agent) serveDevice(link *inboundLink) {
	socket := link.socket
	io := &helloIO{socket: socket}
	started := a.now()
	first, err := io.receiveHello(started.Add(handshakeTimeout))
	if err != nil {
		var remote *Error
		if errors.As(err, &remote) && remote.Detail != "" {
			socket.abort()
			return
		}
		code := CodeProtocolError
		if errors.Is(err, errHelloTimeout) {
			code = CodeHandshakeTimeout
		}
		socket.close(code)
		return
	}
	if message, err := decodeJSONObject(first); err == nil && message["msg"] == "server_open" {
		_ = io.sendHello(encodeReject(codeError(CodeProtocolError)))
		socket.close(CodeProtocolError)
		return
	}
	if !a.accepting() {
		_ = io.sendHello(encodeReject(codeError(CodeRemoteAccessOff)))
		socket.close(CodeRemoteAccessOff)
		return
	}
	if a.isDenied(link.requester) {
		_ = io.sendHello(encodeReject(codeError(CodePeerDenied)))
		socket.close(CodePeerDenied)
		return
	}
	io.unread(first)
	ctx, cancel := context.WithCancel(a.ctx)
	defer cancel()
	go func() {
		select {
		case <-socket.done:
			cancel()
		case <-ctx.Done():
		}
	}()
	handshake := &targetHandshake{
		deadline: started.Add(handshakeTimeout),
		store:    a.Store, signer: a.Account.Signer, accountID: a.Account.AccountID, deviceID: a.Account.DeviceID,
		instanceID: a.instanceID, grants: a.grants, now: a.now, entropy: osEntropy{},
		directory: a.Account.AccountDevices, gate: a.gate,
		epoch: func() int64 {
			a.mu.Lock()
			defer a.mu.Unlock()
			return a.settings.RevocationEpoch
		},
		logf: a.logf,
	}
	secured, err := handshake.run(ctx, io, link.id, link.requester)
	if err != nil {
		var remote *Error
		code := CodeInternal
		if errors.As(err, &remote) {
			code = remote.Code
		}
		a.logf("handshake with %s failed: %s", link.requester, code)
		socket.close(code)
		return
	}
	defer a.grants.linkClosed(secured.grantID)
	socket.secure(secured.cipher)
	if !a.accepting() {
		socket.close(CodeRemoteAccessOff)
		return
	}
	if a.isDenied(link.requester) {
		socket.close(CodePeerDenied)
		return
	}
	mux := newTargetMux(socket, func(ch *muxChannel, params map[string]any) (*openDecision, *Error) {
		return a.decideOpen(ctx, link, params)
	})
	mux.onChange = a.writeStatus
	name := link.requester
	if requester, _ := a.Store.ReadSettings(); requester != nil && requester.Requesters[link.requester] != nil {
		name = cleanName(requester.Requesters[link.requester].Name, link.requester)
	}
	a.mu.Lock()
	link.mux = mux
	link.name = name
	link.secured = secured
	link.authenticated = true
	a.mu.Unlock()
	a.logf("device %s (%s) connected (%s, %s)", link.name, link.requester, secured.auth, secured.tier)
	a.writeStatus()
	if secured.auth != "resume" && !secured.web {
		grantCtrl, _ := json.Marshal(map[string]any{
			"t": "grant", "grant_id": secured.grantID, "expires_at": Timestamp(secured.grantExpires),
			"idle_ttl": idleTTLSecs,
		})
		if err := socket.writeFrame(frameCtrl, 0, grantCtrl); err != nil {
			socket.abort()
			return
		}
	}
	a.grants.touch(secured.grantID)
	code := a.frameLoop(link, secured)
	link.mux.closeAll(code)
	a.logf("link with %s ended: %s", link.requester, code)
}

func (a *Agent) frameLoop(link *inboundLink, secured *securedLink) string {
	socket := link.socket
	for {
		frame, err := socket.next(time.Time{})
		if err != nil {
			var remote *Error
			if errors.As(err, &remote) && remote.Code != CodeProtocolError {
				socket.abort()
				return remote.Code
			}
			socket.close(CodeProtocolError)
			return CodeProtocolError
		}
		if frame.channel != 0 {
			if err := link.mux.handle(frame); err != nil {
				socket.close(CodeProtocolError)
				return CodeProtocolError
			}
			continue
		}
		switch frame.typ {
		case frameLinkClose:
			code := CodeLinkClosed
			if payload, err := decodeJSONObject(frame.body); err == nil {
				if c, ok := payload["code"].(string); ok && codePattern.MatchString(c) {
					code = c
				}
			}
			socket.abort()
			return code
		case framePing:
			if len(frame.body) != 8 {
				socket.close(CodeProtocolError)
				return CodeProtocolError
			}
			_ = socket.writeFrame(framePong, 0, frame.body)
		case framePong:
		case frameCtrl:
			message, err := decodeJSONObject(frame.body)
			if err != nil {
				continue
			}
			if message["t"] == "server_grant.request" {
				denied, _ := json.Marshal(map[string]any{"t": "server_grant.denied", "code": CodeFeatureOff})
				_ = socket.writeFrame(frameCtrl, 0, denied)
			}
		default:
			socket.close(CodeProtocolError)
			return CodeProtocolError
		}
	}
}

func (a *Agent) decideOpen(ctx context.Context, link *inboundLink, params map[string]any) (*openDecision, *Error) {
	if !a.accepting() {
		return nil, codeError(CodeRemoteAccessOff)
	}
	if a.isDenied(link.requester) {
		go a.revokeLinks(func(l *inboundLink) bool { return l == link }, CodePeerDenied, CodePeerDenied)
		return nil, codeError(CodePeerDenied)
	}
	if !a.grants.isValid(link.secured.grantID, link.requester) {
		go a.revokeLinks(func(l *inboundLink) bool { return l == link }, CodeGrantRevoked, CodeGrantRevoked)
		return nil, codeError(CodeGrantRevoked)
	}
	kind, _ := params["kind"].(string)
	if kind != egressKind {
		if featureKinds[kind] {
			return nil, codeError(CodeFeatureOff)
		}
		return nil, codeError(CodeUnsupportedKind)
	}
	if a.channelCount() > maxDeviceChannels {
		return nil, codeError(CodeChannelLimit)
	}
	decision, rejection := a.dialer.open(ctx, params)
	if rejection != nil {
		a.logf("egress for %s refused: %s", link.requester, rejection.Code)
		return nil, rejection
	}
	if ctx.Err() != nil || !a.accepting() {
		decision.cancel()
		return nil, codeError(CodeRemoteAccessOff)
	}
	a.grants.touch(link.secured.grantID)
	return decision, nil
}

// channelCount counts open and pending channels of every link (the
// channel deciding now included).
func (a *Agent) channelCount() int {
	a.mu.Lock()
	muxes := make([]*targetMux, 0, len(a.links))
	for _, link := range a.links {
		if link.mux != nil {
			muxes = append(muxes, link.mux)
		}
	}
	a.mu.Unlock()
	total := 0
	for _, mux := range muxes {
		total += mux.count()
	}
	return total
}

// revokeLinks closes matching links: CTRL revoked, then LINK_CLOSE.
func (a *Agent) revokeLinks(match func(*inboundLink) bool, revokedCode, linkCode string) {
	a.mu.Lock()
	var chosen []*inboundLink
	for _, link := range a.links {
		if match(link) {
			chosen = append(chosen, link)
		}
	}
	a.mu.Unlock()
	for _, link := range chosen {
		a.mu.Lock()
		secured := link.authenticated
		a.mu.Unlock()
		if secured {
			body, _ := json.Marshal(map[string]string{"t": "revoked", "code": revokedCode})
			_ = link.socket.writeFrame(frameCtrl, 0, body)
		}
		link.socket.close(linkCode)
	}
}

func (a *Agent) closeAllLinks(revokedCode, linkCode string) {
	a.revokeLinks(func(*inboundLink) bool { return true }, revokedCode, linkCode)
}

// --- Session Sync ------------------------------------------------------------

func (a *Agent) clearState() {
	a.mu.Lock()
	session := a.control
	alreadyEmpty := a.reported != nil && len(a.reported) == 0
	a.reported = map[string]string{}
	a.mu.Unlock()
	if session != nil && !alreadyEmpty {
		_ = session.send(map[string]any{"type": "state.clear"})
	}
}

func entryJSON(e SessionEntry) map[string]any {
	optional := func(value string) any {
		if IsUUID(value) {
			return value
		}
		return nil
	}
	return map[string]any{
		"session_id": e.SessionID, "protocol": e.Protocol, "kind": e.Kind, "state": e.State,
		"attachable": false, "via": "local", "started_at": Timestamp(e.StartedAt),
		"vault_id": optional(e.VaultID), "host_id": optional(e.HostID),
		"viewers": 0, "remote_controller": false, "spawned_by": nil, "label_ct": nil,
	}
}

var (
	sessionProtocols = map[string]bool{"ssh": true, "telnet": true, "rdp": true, "vnc": true, "adb": true, "console": true, "serial": true}
	sessionKinds     = map[string]bool{"host": true, "quick": true, "console": true}
	sessionStates    = map[string]bool{"connecting": true, "connected": true, "reconnecting": true, "disconnected": true}
)

// reportSessions sends state.snapshot after (re)connect and state.update
// deltas afterwards, at most every 250 ms.
func (a *Agent) reportSessions() {
	a.mu.Lock()
	session := a.control
	enabled := a.settings.RemoteAccess && a.settings.SessionSync && a.Sessions != nil
	reported := a.reported
	recent := a.now().Sub(a.stateSent) < stateCoalesce
	a.mu.Unlock()
	if session == nil || !enabled || recent {
		return
	}
	current := map[string]map[string]any{}
	keys := map[string]string{}
	for _, entry := range a.Sessions() {
		if !IsUUID(entry.SessionID) || !sessionProtocols[entry.Protocol] || !sessionKinds[entry.Kind] ||
			!sessionStates[entry.State] || len(current) >= maxStateSessions {
			continue
		}
		value := entryJSON(entry)
		encoded, _ := JCS(value)
		current[entry.SessionID] = value
		keys[entry.SessionID] = string(encoded)
	}
	ids := make([]string, 0, len(current))
	for id := range current {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	var frame map[string]any
	if reported == nil {
		sessions := make([]any, 0, len(ids))
		for _, id := range ids {
			sessions = append(sessions, current[id])
		}
		frame = map[string]any{"type": "state.snapshot", "sessions": sessions}
	} else {
		upsert, remove := []any{}, []any{}
		for _, id := range ids {
			if reported[id] != keys[id] {
				upsert = append(upsert, current[id])
			}
		}
		for id := range reported {
			if _, ok := keys[id]; !ok {
				remove = append(remove, id)
			}
		}
		if len(upsert) == 0 && len(remove) == 0 {
			return
		}
		frame = map[string]any{"type": "state.update", "upsert": upsert, "remove": remove}
	}
	a.mu.Lock()
	a.stateSent = a.now()
	a.mu.Unlock()
	if err := session.request(a.ctx, frame); err != nil {
		var refused *ControlError
		if errors.As(err, &refused) {
			a.logf("session state refused: %s", refused.Code)
		}
		a.mu.Lock()
		a.reported = nil
		a.mu.Unlock()
		return
	}
	a.mu.Lock()
	if a.control == session {
		a.reported = keys
	}
	a.mu.Unlock()
}

// --- status ------------------------------------------------------------------

func (a *Agent) writeStatus() {
	a.mu.Lock()
	status := &AgentStatus{
		PID: os.Getpid(), State: a.stateName, Since: Timestamp(a.since), UpdatedAt: Timestamp(a.now()),
		Error: a.lastErr, Instance: a.instanceID, Links: []LinkStatus{},
	}
	// Snapshot under the lock: serveDevice sets these fields under it.
	type linkView struct {
		entry  LinkStatus
		opened time.Time
		mux    *targetMux
	}
	views := make([]linkView, 0, len(a.links))
	for _, link := range a.links {
		if link.authenticated && link.secured != nil {
			views = append(views, linkView{entry: LinkStatus{
				LinkID: link.id, RequesterID: link.requester, Name: link.name, Platform: link.secured.peerPlatform,
				Auth: link.secured.auth, Tier: link.secured.tier, OpenedAt: Timestamp(link.opened), Channels: []string{},
			}, opened: link.opened, mux: link.mux})
		}
	}
	a.mu.Unlock()
	sort.Slice(views, func(i, j int) bool { return views[i].opened.Before(views[j].opened) })
	for _, view := range views {
		if view.mux != nil {
			view.entry.Channels = append(view.entry.Channels, view.mux.kinds()...)
		}
		status.Links = append(status.Links, view.entry)
	}
	if err := a.Store.WriteStatus(status); err != nil {
		a.logf("could not write status: %v", err)
	}
}

// Describe formats one link for the CLI.
func (l LinkStatus) Describe() string {
	name := l.Name
	if name == "" {
		name = l.RequesterID
	}
	return fmt.Sprintf("%s (%s, %s) via %s since %s, %d channel(s)", name, l.Platform, l.Tier, l.Auth, l.OpenedAt, len(l.Channels))
}
