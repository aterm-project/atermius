package main

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
	"github.com/gorilla/websocket"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type taskArgs struct {
	sessionArgs
	Goal    string `json:"goal"`
	Observe bool   `json:"observe_only,omitempty"`
	Limit   int    `json:"max_steps,omitempty"`
	Seconds int    `json:"timeout_seconds,omitempty"`
	Width   int    `json:"max_width,omitempty"`
}
type plannerConfig struct {
	URL          string `json:"url"`
	Key          string `json:"key"`
	ControlsHost string `json:"controls_host,omitempty"`
}
type plannerMsg struct {
	Op       string           `json:"op"`
	State    string           `json:"state"`
	Nonce    string           `json:"nonce"`
	Proof    string           `json:"proof"`
	Frame    string           `json:"frame_id"`
	Step     map[string]any   `json:"step"`
	Controls []map[string]any `json:"controls"`
}

var errPlanner = errors.New("desktop planner unavailable or invalid response; inspect the current desktop before continuing")

const taskHelp = "Prefer desktop_task for multi-step RDP/VNC/ADB work. Call help with topic skydive for examples and model requirements. Open Skydive observes changed frames and verifies the goal. Use observe_only to forbid input. A trusted operator pairs the planner. Never pass credentials or planner URLs. On needs_action inspect the frame and act only if authorized. On handoff stop for the user. No logins, payments or destructive actions."

func registerDesktopTasks(srv *mcp.Server, p *sessionPool, id map[string]any) {
	stop := tool("desktop_stop", "Stop the current desktop_task without closing the RDP/VNC/ADB session. Does not undo input.", map[string]any{"session_id": id}, "session_id")
	stop.Annotations = &mcp.ToolAnnotations{}
	mcp.AddTool(srv, stop, func(ctx context.Context, _ *mcp.CallToolRequest, in sessionArgs) (*mcp.CallToolResult, map[string]any, error) {
		s, err := p.remoteSession(ctx, in.ID)
		if err != nil {
			return nil, nil, err
		}
		return nil, map[string]any{"stopping": s.stopDesktopTask()}, nil
	})
	t := tool("desktop_task", taskHelp, map[string]any{
		"session_id": id, "goal": map[string]any{"type": "string", "minLength": 1, "maxLength": 600, "writeOnly": true, "description": "For Android use controls for a local, image-free UI tree. Use inspect for a snapshot or a visible goal such as click Settings then wait for General. Never include secrets."},
		"observe_only": map[string]any{"type": "boolean", "default": false, "description": "Forbid all input. Inspection goals are always read-only."}, "max_steps": intParam(1, 16, 8),
		"timeout_seconds": intParam(3, 90, 45), "max_width": intParam(480, 1600, 1280),
	}, "session_id", "goal")
	t.Annotations = &mcp.ToolAnnotations{}
	mcp.AddTool(srv, t, func(ctx context.Context, _ *mcp.CallToolRequest, in taskArgs) (*mcp.CallToolResult, map[string]any, error) {
		s, err := p.lockDesktop(ctx, in.ID)
		if err != nil {
			return nil, nil, err
		}
		defer s.frameMu.Unlock()
		return s.runDesktop(ctx, in, func(ctx context.Context) error {
			current, err := p.remoteSession(ctx, in.ID)
			if err != nil {
				return err
			}
			if current != s {
				return staleFrame
			}
			return nil
		})
	})
}

func (s *remoteSession) stopDesktopTask() bool {
	s.taskMu.Lock()
	defer s.taskMu.Unlock()
	if s.stopTask == nil {
		return false
	}
	s.stopTask()
	return true
}

// Only the operator can pair an engine. Neither the address nor key is an MCP input.
func readPlanner() (plannerConfig, error) {
	var cfg plannerConfig
	dir, err := os.UserConfigDir()
	if err != nil {
		return cfg, errPlanner
	}
	path := filepath.Join(dir, "atermius-skydive", "client.json")
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if os.IsNotExist(err) {
		return cfg, nil
	}
	if err != nil {
		return cfg, errPlanner
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 || info.Size() > 4096 {
		return cfg, errPlanner
	}
	b, err := io.ReadAll(io.LimitReader(file, 4097))
	if err != nil || json.Unmarshal(b, &cfg) != nil || !cfg.valid() {
		return cfg, errPlanner
	}
	return cfg, nil
}
func (c plannerConfig) valid() bool {
	u, err := url.Parse(c.URL)
	_, bad := hex.DecodeString(c.Key)
	return err == nil && bad == nil && len(c.Key) == 64 && u.Hostname() != "" && u.User == nil && u.RawQuery == "" && u.Fragment == "" &&
		(u.Scheme == "wss" || (u.Scheme == "ws" && (u.Hostname() == "127.0.0.1" || u.Hostname() == "::1")))
}
func proof(key, role, nonce string) string {
	h := hmac.New(sha256.New, []byte(key))
	h.Write([]byte(role + ":" + nonce))
	return hex.EncodeToString(h.Sum(nil))
}
func pairPlanner(ctx context.Context, cfg plannerConfig) (*websocket.Conn, error) {
	d := websocket.Dialer{HandshakeTimeout: 4 * time.Second}
	ws, _, err := d.DialContext(ctx, cfg.URL, nil)
	if err != nil {
		return nil, errPlanner
	}
	ws.SetReadLimit(64 << 10)
	deadline := time.Now().Add(4 * time.Second)
	ws.SetWriteDeadline(deadline)
	ws.SetReadDeadline(deadline)
	nonce := rand.Text()
	var challenge plannerMsg
	if ws.WriteJSON(map[string]string{"nonce": nonce}) != nil || ws.ReadJSON(&challenge) != nil ||
		!hmac.Equal([]byte(challenge.Proof), []byte(proof(cfg.Key, "server", nonce))) || len(challenge.Nonce) < 20 ||
		ws.WriteJSON(map[string]string{"proof": proof(cfg.Key, "client", challenge.Nonce)}) != nil {
		ws.Close()
		return nil, errPlanner
	}
	return ws, nil
}

func safeStep(goal string, v desktopView, step map[string]any) bool {
	// Planner output is untrusted. Restrict keys, reject injected text and never
	// allow nested tasks, raw events, shell tools or a step array.
	switch step["type"] {
	case "click", "double_click", "move", "scroll":
		x, y := recordInt(step, "x", -1), recordInt(step, "y", -1)
		if x < 0 || x >= v.width || y < 0 || y >= v.height {
			return false
		}
		if step["type"] == "scroll" {
			dy := recordInt(step, "dy", 0)
			return len(step) == 4 && dy != 0 && dy >= -8 && dy <= 8
		}
		return len(step) == 3
	case "key":
		switch step["key"] {
		case "tab", "shift+tab", "up", "down", "left", "right", "escape", "page_up", "page_down", "home", "end", "ctrl+l", "ctrl+f":
			return len(step) == 2
		}
	case "type":
		t, ok := step["text"].(string)
		return ok && len(step) == 2 && len(t) > 0 && utf8.RuneCountInString(t) <= 256 && strings.Contains(goal, t) && strings.IndexFunc(t, unicode.IsControl) < 0
	}
	return false
}

type androidTreeReader interface {
	AndroidControls(context.Context, int, int) ([]headless.AndroidControl, error)
}

// goal=controls is a local snapshot. No planner, image encoding, input token
// or image sent back to the caller. Geometry only applies to this observation.
func (s *remoteSession) androidTree(ctx context.Context, reader androidTreeReader, maxWidth int, check func(context.Context) error) (map[string]any, error) {
	out := map[string]any{"engine": "android-ui", "state": "needs_action", "frames": 0, "completed_steps": 0}
	img, rev, err := s.desktop.Frame(ctx)
	if err != nil {
		return nil, err
	}
	w := min(maxWidth, img.Rect.Dx())
	h := max(1, w*img.Rect.Dy()/img.Rect.Dx())
	rows, err := reader.AndroidControls(ctx, w, h)
	if errors.Is(err, headless.ErrAndroidProtected) {
		out["state"] = "handoff"
		return out, nil
	}
	if errors.Is(err, headless.ErrAndroidChanged) {
		return out, nil
	}
	if err != nil {
		return nil, err
	}
	if err = check(ctx); err != nil {
		return nil, err
	}
	if len(rows) == 0 {
		return out, nil
	}
	current, err := s.revision(ctx)
	if err != nil {
		return nil, err
	}
	if current != rev {
		return out, nil
	}
	out["state"], out["controls"], out["width"], out["height"], out["revision"] = "done", rows, w, h, rev
	return out, nil
}

// A socket deadline can fire just before the context timer. Inspect both
// clocks, and preserve explicit cancellation even if cleanup took longer.
func taskInterruption(ctx context.Context) string {
	if errors.Is(ctx.Err(), context.Canceled) {
		return "stopped"
	}
	if deadline, ok := ctx.Deadline(); errors.Is(ctx.Err(), context.DeadlineExceeded) || ok && !time.Now().Before(deadline) {
		return "timeout"
	}
	return ""
}

func (s *remoteSession) runDesktop(parent context.Context, in taskArgs, check func(context.Context) error) (content *mcp.CallToolResult, metadata map[string]any, taskErr error) {
	if strings.TrimSpace(in.Goal) == "" {
		return nil, nil, errors.New("goal required")
	}
	if in.Width == 0 {
		in.Width = 1280
	}
	if in.Limit == 0 {
		in.Limit = 8
	}
	if in.Seconds == 0 {
		in.Seconds = 45
	}
	s.view = desktopView{}
	android, hasAndroid := s.desktop.(androidTreeReader)
	ctx, cancel := context.WithTimeout(parent, time.Duration(in.Seconds)*time.Second)
	s.taskMu.Lock()
	s.stopTask = cancel
	s.taskMu.Unlock()
	frames, completed := 0, 0
	engine := "caller"
	defer func() {
		s.taskMu.Lock()
		s.stopTask = nil
		s.taskMu.Unlock()
		defer cancel()
		// The timeout covers the planner, quiet-frame waits, tree reads and
		// final observation. Never emit a frame or preserve its input token
		// after an interruption. A partial-input error still takes priority.
		state := taskInterruption(ctx)
		if state == "" || parent.Err() != nil {
			return
		}
		s.view = desktopView{}
		if taskErr != nil && !errors.Is(taskErr, context.Canceled) && !errors.Is(taskErr, context.DeadlineExceeded) && !errors.Is(taskErr, errPlanner) {
			return
		}
		if metadata["state"] == "blocked" || metadata["state"] == "handoff" {
			return
		}
		content, metadata, taskErr = nil, map[string]any{"engine": engine, "state": state, "frames": frames, "completed_steps": completed}, nil
	}()
	goal := strings.ToLower(strings.TrimSpace(in.Goal))
	if hasAndroid && (goal == "controls" || goal == "查看控件" || goal == "读取控件树") {
		engine = "android-ui"
		meta, err := s.androidTree(ctx, android, in.Width, check)
		return nil, meta, err
	}
	cfg, err := readPlanner()
	if err != nil {
		return nil, nil, err
	}
	snapshot := false
	switch goal {
	case "inspect", "controls", "查看控件", "读取控件树":
		snapshot = true
		in.Observe = true
	}
	var androidRows []headless.AndroidControl
	finish := func(state string, controls []map[string]any) (*mcp.CallToolResult, map[string]any, error) {
		result := map[string]any{"engine": engine, "state": state, "frames": frames, "completed_steps": completed}
		if state == "handoff" || state == "blocked" || state == "stopped" || state == "timeout" {
			s.view = desktopView{}
			return nil, result, nil
		}
		if err := check(ctx); err != nil {
			return nil, nil, err
		}
		verifiedRevision := s.view.revision
		res, meta, err := s.observe(ctx, screenArgs{Width: in.Width}, completed)
		if err != nil {
			return nil, nil, err
		}
		if hasAndroid && (frames == 0 || s.view.revision != verifiedRevision) {
			// With no planner, or a repaint after its last check, screen the
			// final view locally before returning any pixels to the caller.
			_, e := android.AndroidControls(ctx, s.view.width, s.view.height)
			if errors.Is(e, headless.ErrAndroidProtected) || errors.Is(e, headless.ErrAndroidChanged) {
				s.view = desktopView{}
				result["state"] = "handoff"
				return nil, result, nil
			}
			if e != nil {
				return nil, nil, e
			}
		}
		if s.view.revision != verifiedRevision {
			controls = nil
			if !snapshot && state == "done" {
				result["state"] = "needs_action"
			}
		}
		for k, v := range result {
			meta[k] = v
		}
		if hasAndroid && snapshot && state == "done" && s.view.revision == verifiedRevision && len(androidRows) > 0 {
			meta["controls"] = androidRows
		} else if !hasAndroid && len(controls) > 0 {
			meta["controls"] = controls
		}
		caption, _ := json.Marshal(meta)
		res.Content[0] = &mcp.TextContent{Text: string(caption)}
		return res, meta, nil
	}
	if cfg.URL == "" {
		return finish("needs_action", nil)
	}
	ws, err := pairPlanner(ctx, cfg)
	if err != nil {
		return nil, nil, err
	}
	defer ws.Close()
	interrupt := context.AfterFunc(ctx, func() { ws.Close() })
	defer interrupt()
	deadline, _ := ctx.Deadline()
	ws.SetReadDeadline(deadline)
	ws.SetWriteDeadline(deadline)
	engine = "open-skydive"
	withTree := !hasAndroid && cfg.ControlsHost != "" && cfg.ControlsHost == s.hostID
	if ws.WriteJSON(map[string]any{"goal": in.Goal, "limit": in.Limit, "seconds": in.Seconds, "observe_only": in.Observe, "controls": withTree, "android": hasAndroid}) != nil {
		return nil, nil, errPlanner
	}
	lastCheck := time.Now()
	for {
		var msg plannerMsg
		if err = ws.ReadJSON(&msg); err != nil {
			return nil, nil, errPlanner
		}
		if err = ctx.Err(); err != nil {
			return nil, nil, err
		}
		if msg.Op == "finish" {
			switch msg.State {
			case "done", "handoff", "needs_action", "blocked", "timeout", "limit":
				if !withTree {
					msg.Controls = nil
				}
				if msg.State == "done" && (msg.Frame == "" || s.view.id != msg.Frame) {
					return finish("needs_action", nil)
				}
				return finish(msg.State, msg.Controls)
			}
			return nil, nil, errPlanner
		}
		if msg.Op != "observe" && msg.Op != "act" {
			return nil, nil, errPlanner
		}
		if msg.Op == "act" || time.Since(lastCheck) >= 3*time.Second {
			if err := check(ctx); err != nil {
				return nil, nil, err
			}
			lastCheck = time.Now()
		}
		if msg.Op == "act" {
			if in.Observe || completed >= in.Limit || s.view.id == "" || msg.Frame != s.view.id || !safeStep(in.Goal, s.view, msg.Step) {
				return finish("blocked", nil)
			}
			plan, err := s.view.plan([]map[string]any{msg.Step}, s.protocol == "rdp")
			if err != nil {
				return finish("blocked", nil)
			}
			v := s.view
			frame, rev, err := s.desktop.Frame(ctx)
			if err != nil {
				return nil, nil, err
			}
			s.view = desktopView{}
			if frame.Rect.Dx() != v.nativeW || frame.Rect.Dy() != v.nativeH || rev != v.revision {
				return finish("handoff", nil)
			}
			if err := sendStep(ctx, s.desktop, plan[0], v); err != nil {
				return nil, nil, errors.New("task interrupted; input may be partial, do not retry")
			}
			completed++
			if err := s.settle(ctx, rev, nil, settleLimit(msg.Step)); err != nil {
				return nil, nil, err
			}
		} else if s.view.id != "" {
			if err := pause(ctx, 170*time.Millisecond); err != nil {
				return nil, nil, err
			}
			rev, e := s.revision(ctx)
			if e != nil {
				return nil, nil, e
			}
			if rev == s.view.revision {
				if ws.WriteJSON(map[string]any{"idle": true}) != nil {
					return nil, nil, errPlanner
				}
				continue
			}
		}
		frame, rev, e := s.desktop.Frame(ctx)
		if e != nil {
			return nil, nil, e
		}
		pixels, _, w, h, e := headless.EncodeFrame(frame, "jpeg", in.Width)
		if e != nil {
			return nil, nil, e
		}
		var rows []headless.AndroidControl
		if hasAndroid {
			rows, e = android.AndroidControls(ctx, w, h)
			if errors.Is(e, headless.ErrAndroidProtected) || errors.Is(e, headless.ErrAndroidChanged) {
				return finish("handoff", nil)
			}
			if e != nil {
				return nil, nil, e
			}
			// Never bind a control to pixels that changed during inspection.
			now, e := s.revision(ctx)
			if e != nil {
				return nil, nil, e
			}
			if rev != now {
				rows = nil
			}
		}
		androidRows = rows
		frames++
		s.view = desktopView{id: rand.Text(), created: time.Now(), revision: rev, generation: s.displayGeneration(), width: w, height: h, nativeW: frame.Rect.Dx(), nativeH: frame.Rect.Dy()}
		packet := map[string]any{"image": base64.StdEncoding.EncodeToString(pixels), "frame_id": s.view.id, "width": w, "height": h, "native_width": s.view.nativeW, "native_height": s.view.nativeH}
		if len(rows) > 0 {
			packet["android_controls"] = rows
		}
		if ws.WriteJSON(packet) != nil {
			return nil, nil, errPlanner
		}
	}
}
