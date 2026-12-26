package main

import (
	"context"
	"errors"
	"image"
	"testing"
	"time"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type recordedDesktop struct {
	rev    uint32
	img    *image.RGBA
	sent   []headless.Input
	onSend func()
}

func (d *recordedDesktop) Frame(context.Context) (*image.RGBA, uint32, error) {
	return d.img, d.rev, nil
}
func (d *recordedDesktop) Close() error { return nil }
func (d *recordedDesktop) Send(ctx context.Context, in headless.Input) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	d.sent = append(d.sent, in)
	if d.onSend != nil {
		d.onSend()
	}
	return nil
}

func TestDesktopObserveAct(t *testing.T) {
	d := &recordedDesktop{rev: 1, img: image.NewRGBA(image.Rect(0, 0, 200, 100))}
	s := remoteSession{protocol: "rdp", desktop: d}
	ctx := t.Context()
	res, meta, err := s.observe(ctx, screenArgs{Width: 100}, 0)
	if err != nil || res.Content[1].(*mcp.ImageContent).MIMEType != "image/jpeg" || meta["width"] != 100 {
		t.Fatal(meta, err)
	}
	id := meta["frame_id"].(string)
	res, meta, err = s.observe(ctx, screenArgs{Revision: 1, Wait: 1}, 0)
	if err != nil || res != nil || meta["changed"] != false || s.view.id != id {
		t.Fatal(meta, err)
	}
	click := map[string]any{"type": "click", "x": 99, "y": 49, "button": "right"}
	zero := 0
	in := actArgs{Frame: id, Settle: &zero, Steps: []map[string]any{click}}
	for _, bad := range []map[string]any{
		{"type": "move", "x": 100, "y": 1}, {"type": "click", "x": 0}, {"type": "drag", "x": 3, "y": 0, "to_x": 1},
		{"type": "key", "key": "ctrl+ctrl+c"}, {"type": "key", "key": "z+ctrl"}, {"type": "key", "key": "foo"},
		{"type": "type", "text": "x\x00"}, {"type": "wait", "ms": 1, "button": "right"}, {"type": "scroll", "x": 0, "y": 0, "dy": 0},
	} {
		in.Steps = []map[string]any{click, bad}
		if _, _, err := s.act(ctx, in); err == nil || len(d.sent) != 0 || s.view.id != id {
			t.Fatal("invalid plan not rejected before execution", bad)
		}
	}
	in.Steps = []map[string]any{click, {"type": "key", "key": "ctrl+a"}, {"type": "type", "text": "中😀"}, {"type": "scroll", "x": 1, "y": 2, "dy": -2}}
	d.rev++
	in.Strict = true
	if _, _, err := s.act(ctx, in); !errors.Is(err, staleFrame) || len(d.sent) != 0 {
		t.Fatal("accepted changed revision", err)
	}
	in.Strict = false
	res, meta, err = s.act(ctx, in)
	if err != nil || meta["completed_steps"] != 4 || meta["frame_id"] == id || len(res.Content) != 2 {
		t.Fatal(meta, err)
	}
	got := d.sent
	if len(got) != 16 || got[0].X != 198 || got[0].Y != 98 || got[0].Buttons != 4 || got[1].Buttons != 0 || got[12].Buttons != 8 || got[15].Buttons != 0 {
		t.Fatal(got)
	}
	for i, k := range []uint32{0x1d, 0x1e, 0x1e, 0x1d, '中', '中', 0xd83d, 0xd83d, 0xde00, 0xde00} {
		if e := got[i+2]; e.Key != k || e.Unicode != (i >= 4) || e.Down != (i < 2 || i >= 4 && i%2 == 0) {
			t.Fatal(i, e)
		}
	}
	if _, _, err := s.act(ctx, in); !errors.Is(err, staleFrame) {
		t.Fatal("replayed", err)
	}
	in.Frame = s.view.id
	d.img = image.NewRGBA(image.Rect(0, 0, 100, 50))
	if _, _, err := s.act(ctx, in); !errors.Is(err, staleFrame) {
		t.Fatal("accepted resize", err)
	}
	s.view.created = time.Now().Add(-3 * time.Minute)
	d.img = image.NewRGBA(image.Rect(0, 0, 200, 100))
	if _, _, err := s.act(ctx, in); !errors.Is(err, staleFrame) {
		t.Fatal("accepted expired view", err)
	}
}

func TestDesktopCancelReleasesInput(t *testing.T) {
	v := desktopView{width: 100, height: 50, nativeW: 100, nativeH: 50}
	steps := []map[string]any{{"type": "key", "key": "alt+f4"}, {"type": "drag", "x": 1, "y": 0, "to_x": 99, "to_y": 49}}
	plan, err := v.plan(steps, false)
	if err != nil || plan[0][0].Key != 0xffe9 || plan[0][1].Key != 0xffc1 {
		t.Fatal(plan, err)
	}
	for _, step := range plan {
		ctx, cancel := context.WithCancel(t.Context())
		d := &recordedDesktop{onSend: cancel}
		err := sendStep(ctx, d, step, v)
		cancel()
		if !errors.Is(err, context.Canceled) || len(d.sent) != 2 || d.sent[1].Down || d.sent[1].Buttons != 0 || d.sent[0].Key != d.sent[1].Key {
			t.Fatal(err, d.sent)
		}
	}
}
