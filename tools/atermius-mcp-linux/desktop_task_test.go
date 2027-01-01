package main

import (
	"context"
	"image"
	"testing"
	"time"
)

func TestDesktopPlannerGuards(t *testing.T) {
	expired, release := context.WithDeadline(t.Context(), time.Now().Add(-time.Second))
	defer release()
	if taskInterruption(expired) != "timeout" {
		t.Fatal("deadline reported as a user stop")
	}
	interrupted, cancel := context.WithTimeout(t.Context(), time.Minute)
	if taskInterruption(interrupted) != "" {
		t.Fatal("premature stop")
	}
	cancel()
	if taskInterruption(interrupted) != "stopped" {
		t.Fatal("user stop reported as a deadline")
	}

	cfg := plannerConfig{Key: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}
	for _, url := range []string{"ws://example.com", "ws://127.0.0.1@untrusted.tld", "https://example.com", "wss://x.example/?key=123", "ws://10.1.2.3:9000"} {
		cfg.URL = url
		if cfg.valid() {
			t.Fatal("unsafe endpoint", url)
		}
	}
	cfg.URL = "ws://127.0.0.1:18796"
	if !cfg.valid() || proof(cfg.Key, "server", "nonce") == proof(cfg.Key, "client", "nonce") {
		t.Fatal("invalid pairing")
	}
	view := desktopView{width: 100, height: 50}
	for _, step := range []map[string]any{
		{"type": "click", "x": 100, "y": 2}, {"type": "key", "key": "meta+r"},
		{"type": "type", "text": "not in goal"}, {"type": "type", "text": "a\nb"},
		{"type": "click", "x": 1, "y": 1, "button": "right"}, {"type": "scroll", "x": 1, "y": 1, "dy": 21},
		{"type": "shell"}, {"type": "wait", "ms": 9999},
	} {
		if safeStep("a\nb", view, step) {
			t.Fatal("unsafe proposal", step)
		}
	}
	for _, step := range []map[string]any{
		{"type": "click", "x": 99, "y": 49}, {"type": "type", "text": "hello"}, {"type": "key", "key": "tab"},
	} {
		if !safeStep("type hello", view, step) {
			t.Fatal("unexpected rejection", step)
		}
	}
}
func TestDesktopTaskUnpaired(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	d := &recordedDesktop{rev: 3, img: image.NewRGBA(image.Rect(0, 0, 128, 64))}
	s := remoteSession{desktop: d, protocol: "rdp"}
	res, meta, err := s.runDesktop(t.Context(), taskArgs{Goal: "inspect"}, func(context.Context) error { return nil })
	if err != nil || meta["state"] != "needs_action" || meta["engine"] != "caller" || meta["frame_id"] == "" || len(res.Content) != 2 || len(d.sent) != 0 {
		t.Fatal(err, meta)
	}
	if s.stopDesktopTask() {
		t.Fatal("idle")
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	s.stopTask = cancel
	if !s.stopDesktopTask() || ctx.Err() == nil {
		t.Fatal("stop")
	}
	started := time.Now()
	if s.settle(ctx, 3, nil, time.Second) == nil || time.Since(started) > time.Second {
		t.Fatal("cancellation")
	}
}
