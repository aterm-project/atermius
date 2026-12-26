package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/sshcore"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const (
	retainedOutput = 1 << 20
	totalOutput    = 16 << 20
	maxRuns        = 16
	maxFinished    = 32
)

// Each pipe has its own UTF-8 boundary. The run lock orders completed
// chunks from the two pipes and makes draining their output atomic.
type runWriter struct {
	run     *commandRun
	stderr  bool
	pending string
}

func (w *runWriter) Write(data []byte) (int, error) {
	s := w.pending + string(data)
	n := len(s)
	for i := max(0, n-3); i < n; i++ {
		if utf8.RuneStart(s[i]) && !utf8.FullRuneInString(s[i:]) {
			n = i
			break
		}
	}
	w.pending = s[n:]
	w.run.append(strings.ToValidUTF8(s[:n], "�"), w.stderr)
	return len(data), nil
}

type outputChunk struct {
	text   string
	stderr bool
}
type commandRun struct {
	mu                                   sync.Mutex
	id, session, host                    string
	started, ended                       time.Time
	done                                 chan struct{}
	cancel                               context.CancelFunc
	chunks                               []outputChunk
	buffered, total, missed              int
	exit                                 int
	limited, cancelled, timedOut, failed bool
}

func (r *commandRun) append(s string, stderr bool) {
	if s == "" {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.limited {
		return
	}
	if len(s) > totalOutput-r.total {
		r.limited = true
		r.cancel()
		s = s[:totalOutput-r.total]
		for !utf8.ValidString(s) {
			s = s[:len(s)-1]
		}
	}
	r.total += len(s)
	r.buffered += len(s)
	r.chunks = append(r.chunks, outputChunk{s, stderr})
	for r.buffered > retainedOutput || len(r.chunks) > 32768 {
		dropped := r.chunks[0].text
		r.buffered -= len(dropped)
		r.missed += utf8.RuneCountInString(dropped)
		r.chunks[0] = outputChunk{}
		r.chunks = r.chunks[1:]
	}
}
func (r *commandRun) run(ctx context.Context, target sshcore.Target, command, stdin string) {
	out, errOut := &runWriter{run: r}, &runWriter{run: r, stderr: true}
	code, err := target.Command(ctx, command, stdin, out, errOut)
	for _, w := range []*runWriter{out, errOut} {
		if w.pending != "" {
			r.append("�", w.stderr)
		}
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.exit = code
	r.timedOut = errors.Is(err, context.DeadlineExceeded)
	r.cancelled = errors.Is(err, context.Canceled) && !r.limited
	r.failed = code == 255 || (err != nil && !errors.Is(err, context.Canceled) && !errors.Is(err, context.DeadlineExceeded))
	r.ended = time.Now()
	close(r.done)
}
func elide(text string, limit int) (string, int) {
	if len(text) <= limit {
		return text, 0
	}
	chars := []rune(text)
	if len(chars) <= limit {
		return text, 0
	}
	omitted := len(chars) - limit
	head := limit / 3
	return fmt.Sprintf("%s\n… %d characters omitted …\n%s", string(chars[:head]), omitted, string(chars[head+omitted:])), omitted
}

func (r *commandRun) read(limit int) map[string]any {
	r.mu.Lock()
	defer r.mu.Unlock()
	var merged, out, errOut strings.Builder
	for _, chunk := range r.chunks {
		merged.WriteString(chunk.text)
		if chunk.stderr {
			errOut.WriteString(chunk.text)
		} else {
			out.WriteString(chunk.text)
		}
	}
	r.chunks = nil
	r.buffered = 0
	result := map[string]any{"running": r.ended.IsZero()}
	if r.id != "" {
		result["run_id"] = r.id
		result["session_id"] = r.session
		result["host_id"] = r.host
	}
	end := r.ended
	if end.IsZero() {
		end = time.Now()
	} else if r.exit >= 0 {
		result["exit_code"] = r.exit
	}
	result["duration_ms"] = end.Sub(r.started).Milliseconds()
	shown, omitted := elide(merged.String(), limit)
	result["output"] = shown
	result["stdout"], _ = elide(out.String(), limit)
	result["stderr"], _ = elide(errOut.String(), limit)
	if omitted > 0 {
		result["truncated"] = true
		result["omitted_chars"] = omitted
	}
	if r.missed > 0 {
		result["missed_chars"] = r.missed
		r.missed = 0
	}
	if r.timedOut {
		result["timed_out"] = true
	}
	if r.cancelled {
		result["cancelled"] = true
	}
	if r.failed {
		result["failed"] = true
	}
	if r.limited {
		result["output_limit_reached"] = true
	}
	return result
}

func (r *commandRun) wait(ctx context.Context, seconds, maxChars int) (map[string]any, error) {
	timer := time.NewTimer(time.Duration(seconds) * time.Second)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-timer.C:
	case <-r.done:
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if maxChars == 0 {
		maxChars = 30000
	}
	return r.read(maxChars), nil
}

func executeShort(ctx context.Context, t sshcore.Target, command, stdin string, seconds int) (*mcp.CallToolResult, map[string]any, error) {
	ctx, cancel := context.WithTimeout(ctx, time.Duration(seconds)*time.Second)
	defer cancel()
	r := &commandRun{started: time.Now(), done: make(chan struct{}), cancel: cancel}
	r.run(ctx, t, command, stdin)
	result := r.read(65536)
	// Retain the original stdout-only field and MCP error semantics for ssh_exec.
	result["output"] = result["stdout"]
	result["truncated"] = result["truncated"] == true || result["missed_chars"] != nil || r.limited
	if r.exit != 0 {
		data, _ := json.Marshal(result)
		return &mcp.CallToolResult{IsError: true, StructuredContent: result, Content: []mcp.Content{&mcp.TextContent{Text: string(data)}}}, nil, nil
	}
	return nil, result, nil
}

// Caller holds the pool lock. A closed done channel publishes ended.
func (p *sessionPool) pruneRunsLocked() {
	finished := 0
	var oldest *commandRun
	for id, r := range p.runs {
		select {
		case <-r.done:
			if time.Since(r.ended) > 10*time.Minute {
				delete(p.runs, id)
				continue
			}
			finished++
			if oldest == nil || r.ended.Before(oldest.ended) {
				oldest = r
			}
		default:
		}
	}
	if finished > maxFinished {
		delete(p.runs, oldest.id)
		p.pruneRunsLocked()
	}
}
func (p *sessionPool) startRun(id string, in runArgs) (*commandRun, error) {
	p.mu.Lock()
	defer p.mu.Unlock()
	s := p.items[id]
	if s == nil || p.closed {
		return nil, errors.New("SSH session closed")
	}
	p.pruneRunsLocked()
	count := 0
	for _, r := range p.runs {
		select {
		case <-r.done:
		default:
			count++
		}
	}
	if count >= maxRuns {
		return nil, errors.New("too many commands running")
	}
	if in.Timeout == 0 {
		in.Timeout = 120
	}
	ctx, cancel := context.WithTimeout(p.ctx, time.Duration(in.Timeout)*time.Second)
	key := make([]byte, 16)
	rand.Read(key)
	host := s.settings.target.Host
	if s.settings.hostID != "" {
		host = s.settings.vaultID + "/" + s.settings.hostID
	}
	r := &commandRun{id: hex.EncodeToString(key), session: id, host: host, started: time.Now(), cancel: cancel, done: make(chan struct{})}
	p.runs[r.id] = r
	s.activeRuns++
	p.wg.Add(1)
	go func() {
		defer p.wg.Done()
		defer cancel()
		r.run(ctx, s.settings.target, in.Command, in.Stdin)
		p.mu.Lock()
		s.activeRuns--
		s.lastUse = time.Now()
		p.pruneRunsLocked()
		p.mu.Unlock()
	}()
	return r, nil
}
