package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"sync"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
)

type activeSession struct {
	ssh        *sshcore.Session
	settings   settings
	lastUse    time.Time
	activeRuns int
	autoKey    string
	// syncID and started describe the session to Session Sync.
	syncID  string
	started time.Time
}
type sessionPool struct {
	localADBSerial string // immutable operator setting, never an MCP argument
	mu             sync.Mutex
	items          map[string]*activeSession
	remote         map[string]*remoteSession
	runs           map[string]*commandRun
	connecting     map[string]*pendingLogin
	opening        int
	closed         bool
	ctx            context.Context
	cancel         context.CancelFunc
	wg             sync.WaitGroup
	// report publishes the open sessions for Session Sync (nil: off).
	report   func([]syncedSession)
	reportMu sync.Mutex
}

func newSessionPool() *sessionPool {
	ctx, cancel := context.WithCancel(context.Background())
	p := &sessionPool{
		runs: map[string]*commandRun{}, connecting: map[string]*pendingLogin{},
		remote: map[string]*remoteSession{}, items: map[string]*activeSession{},
		ctx: ctx, cancel: cancel, report: reportLocalSessions,
	}
	p.wg.Add(1)
	go func() {
		defer p.wg.Done()
		tick := time.NewTicker(time.Minute)
		defer tick.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
				p.reap()
			}
		}
	}()
	return p
}

func (p *sessionPool) reap() {
	p.mu.Lock()
	p.pruneRunsLocked()
	var stale []*sshcore.Session
	var closed []*remoteSession
	for id, s := range p.items {
		ended := false
		select {
		case <-s.ssh.Done():
			ended = true
		default:
		}
		if ended || s.activeRuns == 0 && time.Since(s.lastUse) >= 10*time.Minute {
			delete(p.items, id)
			stale = append(stale, s.ssh)
		}
	}
	for id, s := range p.remote {
		if s.protocol == "ssh" && p.items[id] == nil || time.Since(s.lastUse) >= 10*time.Minute && s.protocol != "ssh" {
			delete(p.remote, id)
			closed = append(closed, s)
		}
	}
	p.mu.Unlock()
	for _, s := range closed {
		s.close()
	}
	for _, s := range stale {
		s.Close()
	}
	if len(stale) > 0 {
		p.publish()
	}
}

func (p *sessionPool) login(ctx context.Context, s settings, password string) (string, error) {
	p.mu.Lock()
	if p.closed || len(p.items)+p.opening >= 32 {
		p.mu.Unlock()
		return "", errors.New("SSH session capacity unavailable")
	}
	p.opening++
	p.wg.Add(1)
	p.mu.Unlock()
	defer func() { p.mu.Lock(); p.opening--; p.mu.Unlock(); p.wg.Done() }()
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(p.ctx, cancel)
	defer stop()
	idBytes := make([]byte, 24)
	if _, err := rand.Read(idBytes); err != nil {
		return "", err
	}
	id := hex.EncodeToString(idBytes)
	conn, err := sshcore.OpenSession(ctx, s.target, password)
	if err != nil {
		return "", err
	}
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		conn.Close()
		return "", errors.New("server is stopping")
	}
	s.target = conn.Target
	p.items[id] = &activeSession{ssh: conn, settings: s, lastUse: time.Now(), syncID: newSyncID(), started: time.Now()}
	p.mu.Unlock()
	p.publish()
	return id, nil
}

func (p *sessionPool) get(id string) (settings, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if s := p.items[id]; s != nil {
		select {
		case <-s.ssh.Done():
			delete(p.items, id)
		default:
			s.lastUse = time.Now()
			return s.settings, nil
		}
	}
	return settings{}, errors.New("SSH session is closed or unknown; use ssh_login")
}

func (p *sessionPool) logout(id string) error {
	p.mu.Lock()
	s := p.items[id]
	delete(p.items, id)
	var remote *remoteSession
	if s != nil {
		remote = p.remote[id]
		delete(p.remote, id)
	}
	p.mu.Unlock()
	if remote != nil {
		remote.close()
	}
	if s == nil {
		return errors.New("SSH session is closed or unknown")
	}
	s.ssh.Close()
	p.publish()
	return nil
}

func (p *sessionPool) close() {
	p.mu.Lock()
	p.closed = true
	p.cancel()
	items := p.items
	remote := p.remote
	p.remote = map[string]*remoteSession{}
	p.items = map[string]*activeSession{}
	p.mu.Unlock()
	for _, s := range remote {
		s.close()
	}
	for _, s := range items {
		s.ssh.Close()
	}
	p.wg.Wait()
	p.publish()
}

// syncedSession is what Session Sync may know about an MCP SSH session.
type syncedSession struct {
	id, vaultID, hostID string
	started             time.Time
}

// publish reports the open sessions; writes are serialized so the last
// state wins.
func (p *sessionPool) publish() {
	if p.report == nil {
		return
	}
	p.reportMu.Lock()
	defer p.reportMu.Unlock()
	p.mu.Lock()
	sessions := make([]syncedSession, 0, len(p.items))
	for _, s := range p.items {
		select {
		case <-s.ssh.Done():
			continue
		default:
		}
		sessions = append(sessions, syncedSession{s.syncID, s.settings.vaultID, s.settings.hostID, s.started})
	}
	p.mu.Unlock()
	p.report(sessions)
}
