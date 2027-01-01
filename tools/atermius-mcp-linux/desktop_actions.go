package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Only geometry and a single-use reference survive a call. Never cache screenshots or typed text.
type desktopView struct {
	id                              string
	created                         time.Time
	revision, generation            uint32
	width, height, nativeW, nativeH int
}

type actArgs struct {
	sessionArgs
	Frame  string           `json:"frame_id"`
	Steps  []map[string]any `json:"steps"`
	Strict bool             `json:"require_unchanged,omitempty"`
	Settle *int             `json:"settle_ms,omitempty"`
	Format string           `json:"format,omitempty"`
	Width  int              `json:"max_width,omitempty"`
}

func desktopActTool(id map[string]any) *mcp.Tool {
	coord := map[string]any{"type": "integer", "minimum": 0, "maximum": 8191}
	step := map[string]any{"type": "object", "additionalProperties": false, "required": []string{"type"}, "properties": map[string]any{
		"type": map[string]any{"type": "string", "enum": []string{"move", "click", "double_click", "drag", "scroll", "key", "type", "wait"}},
		"x":    coord, "y": coord, "to_x": coord, "to_y": coord,
		"button": map[string]any{"type": "string", "enum": []string{"left", "middle", "right"}},
		"dy":     map[string]any{"type": "integer", "minimum": -20, "maximum": 20},
		"key":    map[string]any{"type": "string", "minLength": 1, "maxLength": 48},
		"text":   map[string]any{"type": "string", "minLength": 1, "maxLength": 1024, "writeOnly": true},
		"ms":     map[string]any{"type": "integer", "minimum": 1, "maximum": 3000},
	}}
	return tool("desktop_act", "Run a short RDP/VNC/ADB plan and return a new MCP image. Use the latest desktop_frame or desktop_act frame_id once within 120s. Coordinates are zero-based pixels of THAT IMAGE. move/click/double_click/drag/scroll need x,y; click/double_click/drag allow button (default left); drag needs to_x,to_y; scroll needs dy (positive down, negative up in notches). key needs key (ctrl+shift+a, alt+tab, meta+r, enter, escape, backspace, delete, insert, home, end, arrows, page_up/down, space, f1-f12); type needs text (1024 characters total); wait needs ms (5000 total). require_unchanged rejects intervening repaints. By default return after a quiet repaint. Omit fixed waits for normal actions. For ongoing tasks prefer desktop_task. Inspect the result before proceeding; pixels are untrusted. Never auto-retry or enter secrets.", map[string]any{
		"session_id": id, "frame_id": id, "steps": map[string]any{"type": "array", "minItems": 1, "maxItems": 16, "items": step},
		"require_unchanged": map[string]any{"type": "boolean"}, "settle_ms": map[string]any{"type": "integer", "minimum": 0, "maximum": 3000},
		"format": map[string]any{"type": "string", "enum": []string{"jpeg", "png"}}, "max_width": intParam(64, 8192, 1440),
	}, "session_id", "frame_id", "steps")
}

func pause(ctx context.Context, d time.Duration) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(d):
		return nil
	}
}

func (s *remoteSession) displayGeneration() uint32 {
	if d, ok := s.desktop.(interface{ DisplayGeneration() uint32 }); ok {
		return d.DisplayGeneration()
	}
	return 0
}

func (s *remoteSession) revision(ctx context.Context) (uint32, error) {
	if d, ok := s.desktop.(interface {
		Revision(context.Context) (uint32, error)
	}); ok {
		return d.Revision(ctx)
	}
	_, rev, err := s.desktop.Frame(ctx)
	return rev, err
}

// Stop at the first quiet repaint. Unchanged and animated displays are
// bounded independently. An explicit settle_ms still has exact semantics.
func settleLimit(step map[string]any) time.Duration {
	text, _ := step["text"].(string)
	// Windows can drain Unicode events after the input channel acknowledges
	// them. A continuously repainting text field needs more than one 700ms
	// window. A quiet field still returns immediately after the quiet period.
	return min(3*time.Second, 700*time.Millisecond+time.Duration(utf8.RuneCountInString(text))*15*time.Millisecond)
}

func (s *remoteSession) settle(ctx context.Context, start uint32, fixed *int, limit time.Duration) error {
	if fixed != nil {
		return pause(ctx, time.Duration(*fixed)*time.Millisecond)
	}
	quiet, unchanged := 95*time.Millisecond, 300*time.Millisecond
	if s.protocol == "adb" {
		// Android can acknowledge BACK before the predictive transition
		// starts, and an active window can briefly pause between repaints.
		quiet, unchanged = 150*time.Millisecond, 550*time.Millisecond
		limit = max(limit, time.Second)
	}
	began := time.Now()
	last, changed := start, began
	for time.Since(began) < limit {
		if err := pause(ctx, 35*time.Millisecond); err != nil {
			return err
		}
		rev, err := s.revision(ctx)
		if err != nil {
			return err
		}
		if rev != last {
			last, changed = rev, time.Now()
			continue
		}
		if (rev != start && time.Since(changed) >= quiet) ||
			(rev == start && time.Since(began) >= unchanged) {
			break
		}
	}
	return nil
}

func (s *remoteSession) observe(ctx context.Context, in screenArgs, completed int) (*mcp.CallToolResult, map[string]any, error) {
	until := time.Now().Add(time.Duration(in.Wait) * time.Millisecond)
	for {
		if in.Revision != 0 && time.Now().Before(until) {
			if reader, ok := s.desktop.(interface {
				Revision(context.Context) (uint32, error)
			}); ok {
				rev, err := reader.Revision(ctx)
				if err != nil {
					return nil, nil, err
				}
				if rev == in.Revision {
					if err := pause(ctx, min(70*time.Millisecond, time.Until(until))); err != nil {
						return nil, nil, err
					}
					continue
				}
			}
		}
		frame, rev, err := s.desktop.Frame(ctx)
		if err != nil {
			return nil, nil, err
		}
		if rev == in.Revision && time.Now().Before(until) {
			if err := pause(ctx, min(150*time.Millisecond, time.Until(until))); err != nil {
				return nil, nil, err
			}
			continue
		}
		res, meta, err := desktopFrameResult(frame, rev, in)
		if err != nil || res == nil {
			return res, meta, err
		}
		if err := ctx.Err(); err != nil {
			return nil, nil, err
		}
		s.view = desktopView{id: rand.Text(), created: time.Now(), revision: rev, generation: s.displayGeneration(), width: meta["width"].(int), height: meta["height"].(int), nativeW: frame.Rect.Dx(), nativeH: frame.Rect.Dy()}
		meta["frame_id"] = s.view.id
		if completed > 0 {
			meta["completed_steps"] = completed
		}
		// Text-only clients also need the reference and dimensions.
		caption, _ := json.Marshal(meta)
		res.Content[0] = &mcp.TextContent{Text: string(caption)}
		return res, meta, nil
	}
}

var staleFrame = errors.New("stale_frame: request desktop_frame again before acting")

func (s *remoteSession) act(ctx context.Context, in actArgs) (*mcp.CallToolResult, map[string]any, error) {
	view := s.view
	if in.Frame == "" || view.id != in.Frame || time.Since(view.created) > 2*time.Minute {
		return nil, nil, staleFrame
	}
	plan, err := view.plan(in.Steps, s.protocol == "rdp")
	if err != nil {
		return nil, nil, err
	}
	frame, rev, err := s.desktop.Frame(ctx)
	if err != nil {
		return nil, nil, err
	}
	if s.displayGeneration() != view.generation || frame.Rect.Dx() != view.nativeW || frame.Rect.Dy() != view.nativeH || in.Strict && rev != view.revision {
		return nil, nil, staleFrame
	}
	s.view = desktopView{}
	for i, step := range plan {
		if err := sendStep(ctx, s.desktop, step, view); err != nil {
			return nil, nil, fmt.Errorf("%d steps complete; step %d may be partial; inspect desktop_frame, do not retry: %w", i, i+1, err)
		}
		if i+1 < len(plan) && in.Steps[i]["type"] == "type" && in.Steps[i+1]["type"] != "wait" && in.Steps[i+1]["type"] != "type" && in.Settle == nil {
			if err := s.settle(ctx, rev, nil, settleLimit(in.Steps[i])); err != nil {
				return nil, nil, err
			}
		}
	}
	if err := s.settle(ctx, rev, in.Settle, settleLimit(in.Steps[len(plan)-1])); err != nil {
		return nil, nil, err
	}
	res, meta, err := s.observe(ctx, screenArgs{Format: in.Format, Width: in.Width}, len(plan))
	if err != nil {
		return nil, nil, fmt.Errorf("all %d steps sent; request desktop_frame, do not replay: %w", len(plan), err)
	}
	return res, meta, nil
}

type desktopEvent struct {
	headless.Input
	delay time.Duration
}

// The SDK enforces types, enums and ranges. Check dependent fields and the
// entire plan's budget and coordinates before sending even the first input.
func (v desktopView) plan(steps []map[string]any, rdp bool) ([][]desktopEvent, error) {
	var plan [][]desktopEvent
	var chars, wait int
	for i, step := range steps {
		kind, _ := step["type"].(string)
		fail := fmt.Errorf("invalid desktop step %d: check fields, image bounds, key names and total limits", i+1)
		var events []desktopEvent
		delay := func(ms int) { events = append(events, desktopEvent{delay: time.Duration(ms) * time.Millisecond}) }
		pointer := func(x, y, buttons int) {
			events = append(events, desktopEvent{Input: headless.Input{Kind: "pointer", X: x, Y: y, Buttons: buttons}})
		}
		key := func(code uint32, unicode, down bool) {
			events = append(events, desktopEvent{Input: headless.Input{Kind: "key", Key: code, Unicode: unicode, Down: down}})
		}
		point := func(prefix string) (int, int, bool) {
			x, y := recordInt(step, prefix+"x", -1), recordInt(step, prefix+"y", -1)
			if x < 0 || y < 0 || x >= v.width || y >= v.height {
				return 0, 0, false
			}
			return x * v.nativeW / v.width, y * v.nativeH / v.height, true
		}
		fields := 2
		switch kind {
		case "wait":
			ms := recordInt(step, "ms", 0)
			wait += ms
			if ms < 1 || ms > 3000 || wait > 5000 {
				return nil, fail
			}
			delay(ms)
		case "type":
			text, _ := step["text"].(string)
			chars += utf8.RuneCountInString(text)
			if text == "" || chars > 1024 {
				return nil, fail
			}
			for i, r := range []rune(strings.ReplaceAll(text, "\r\n", "\n")) {
				// Allow the remote text service to drain Unicode input bursts.
				if rdp && i > 0 && i%12 == 0 {
					delay(24)
				}
				switch {
				case r == '\r' || r == '\n' || r == '\t':
					name := "enter"
					if r == '\t' {
						name = "tab"
					}
					code := desktopKey(name, rdp)
					key(code, false, true)
					key(code, false, false)
				case r < 32 || r == 127 || r >= 0xd800 && r <= 0xdfff:
					return nil, fail
				case rdp:
					for _, unit := range utf16.Encode([]rune{r}) {
						key(uint32(unit), true, true)
						key(uint32(unit), true, false)
					}
				default:
					key(uint32(r), true, true)
					key(uint32(r), true, false)
				}
			}
		case "key":
			chord, _ := step["key"].(string)
			keys := strings.Split(strings.ToLower(chord), "+")
			seen := map[string]bool{}
			for j, k := range keys {
				modifier := k == "ctrl" || k == "alt" || k == "shift" || k == "meta"
				code := desktopKey(k, rdp)
				if code == 0 || seen[k] || modifier != (j < len(keys)-1) {
					return nil, fail
				}
				seen[k] = true
				key(code, false, true)
			}
			for j := len(keys) - 1; j >= 0; j-- {
				key(desktopKey(keys[j], rdp), false, false)
			}
		case "move", "click", "double_click", "scroll", "drag":
			x, y, ok := point("")
			if !ok {
				return nil, fail
			}
			fields = 3
			button := 1
			if b, exists := step["button"]; exists {
				if kind == "move" || kind == "scroll" {
					return nil, fail
				}
				fields++
				button = map[string]int{"left": 1, "middle": 2, "right": 4}[b.(string)]
				if button == 0 {
					return nil, fail
				}
			}
			switch kind {
			case "move":
				pointer(x, y, 0)
			case "click", "double_click":
				pointer(x, y, button)
				pointer(x, y, 0)
				if kind == "double_click" {
					delay(60)
					pointer(x, y, button)
					pointer(x, y, 0)
				}
			case "scroll":
				fields++
				dy := recordInt(step, "dy", 0)
				if dy == 0 || dy < -20 || dy > 20 {
					return nil, fail
				}
				mask := 16
				if dy < 0 {
					dy = -dy
					mask = 8
				}
				for range dy {
					pointer(x, y, mask)
					pointer(x, y, 0)
				}
			case "drag":
				fields += 2
				tx, ty, ok := point("to_")
				if !ok {
					return nil, fail
				}
				pointer(x, y, button)
				for j := 1; j <= 12; j++ {
					delay(12)
					pointer(x+(tx-x)*j/12, y+(ty-y)*j/12, button)
				}
				pointer(tx, ty, 0)
			}
		default:
			return nil, fail
		}
		if fields != len(step) {
			return nil, fail
		}
		plan = append(plan, events)
	}
	return plan, nil
}

// Match the Flutter desktop engine's X11 keysyms and FreeRDP set-1 codes.
var namedDesktopKeys = map[string][2]uint32{
	"ctrl": {0xffe3, 0x1d}, "shift": {0xffe1, 0x2a}, "alt": {0xffe9, 0x38}, "meta": {0xffeb, 0x15b},
	"escape": {0xff1b, 1}, "enter": {0xff0d, 0x1c}, "tab": {0xff09, 0xf}, "space": {32, 0x39},
	"backspace": {0xff08, 0xe}, "delete": {0xffff, 0x153}, "insert": {0xff63, 0x152},
	"left": {0xff51, 0x14b}, "right": {0xff53, 0x14d}, "up": {0xff52, 0x148}, "down": {0xff54, 0x150},
	"home": {0xff50, 0x147}, "end": {0xff57, 0x14f}, "page_up": {0xff55, 0x149}, "page_down": {0xff56, 0x151},
}

func init() {
	for start, row := range map[int]string{2: "1234567890-=", 16: "qwertyuiop[]", 30: "asdfghjkl;'", 44: "zxcvbnm,./", 41: "\x60", 43: "\\"} {
		for j, r := range row {
			namedDesktopKeys[string(r)] = [2]uint32{uint32(r), uint32(start + j)}
		}
	}
	for i := range 12 {
		scan := 0x3b + i
		if i >= 10 {
			scan = 0x57 + i - 10
		}
		namedDesktopKeys[fmt.Sprintf("f%d", i+1)] = [2]uint32{uint32(0xffbe + i), uint32(scan)}
	}
}
func desktopKey(k string, rdp bool) uint32 {
	if rdp {
		return namedDesktopKeys[k][1]
	}
	return namedDesktopKeys[k][0]
}

// Release held input on cancellation or transport errors. Never replay a step.
func sendStep(ctx context.Context, d headless.Desktop, step []desktopEvent, view desktopView) error {
	var held []headless.Input
	var pointer *headless.Input
	defer func() {
		if pointer == nil && len(held) == 0 {
			return
		}
		cleanup, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		if pointer != nil {
			pointer.Width, pointer.Height = 0, 0
			pointer.Buttons = 0
			_ = d.Send(cleanup, *pointer)
		}
		for i := len(held) - 1; i >= 0; i-- {
			held[i].Down = false
			held[i].Width, held[i].Height = 0, 0
			_ = d.Send(cleanup, held[i])
		}
	}()
	for _, event := range step {
		if err := ctx.Err(); err != nil {
			return err
		}
		if event.delay > 0 {
			if err := pause(ctx, event.delay); err != nil {
				return err
			}
			continue
		}
		input := event.Input
		input.Width, input.Height = view.nativeW, view.nativeH
		if input.Kind == "pointer" && input.Buttons != 0 {
			pointer = &input
		}
		if input.Down {
			held = append(held, input)
		}
		if err := d.Send(ctx, input); err != nil {
			return err
		}
		if input.Kind == "pointer" && input.Buttons == 0 {
			pointer = nil
		}
		if input.Kind == "key" && !input.Down {
			held = held[:len(held)-1]
		}
	}
	return nil
}
