package main

import (
	"context"
	"errors"
	"image"
	"reflect"
	"testing"

	"github.com/aterm-project/atermius/tools/atermius-mcp-linux/headless"
)

func TestADBHost(t *testing.T) {
	state := new(vaultState)
	record := multiHost(map[string]any{"protocol": "adb"}, map[string]any{"protocol": "rdp"}, map[string]any{"protocol": "vnc"}, map[string]any{"protocol": "telnet"})
	if err := state.validateHostRecord(record, "v"); err != nil {
		t.Fatal(err)
	}
	if got := hostProtocols(record); !reflect.DeepEqual(got, []string{"ssh", "rdp", "vnc", "telnet", "adb"}) {
		t.Fatal(got)
	}
	saved := cloudRecords{"v/h": record}
	_, adb, err := saved.endpoint("v/h", "adb")
	if err != nil || recordInt(adb, "port", 0) != 5555 || adb["login"] != nil || stringField(adb, "username") != "" {
		t.Fatal("ADB inherited credentials or port", err)
	}
	for k, v := range map[string]any{"login": map[string]any{"kind": "password", "password": "x"}, "username": "x", "credential_id": "secret", "port_forward_profiles": []any{map[string]any{}}, "auth_kind": "privateKey"} {
		bad := copyRecord(adb)
		bad[k] = v
		if state.validateHostEndpoint(bad, "v") == nil {
			t.Error(k)
		}
	}
	if err := hostWithDefault(record, "adb"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := saved.endpoint("v/h", "ssh"); err != nil {
		t.Fatal("lost SSH endpoint")
	}
	if err := hostWithout(record, "adb"); err != nil || hostProtocol(record) != "ssh" {
		t.Fatal(err)
	}
	if validateDaemonConfig(&daemonConfig{LocalADBSerial: "192.0.2.1:5555"}, "") != nil {
		t.Fatal("valid device")
	}
	if validateDaemonConfig(&daemonConfig{LocalADBSerial: "any"}, "") == nil {
		t.Fatal("unbounded device")
	}
}

type treeDesktop struct {
	recordedDesktop
	fault  error
	change bool
}

func (d *treeDesktop) AndroidControls(ctx context.Context, w, h int) ([]headless.AndroidControl, error) {
	if d.change {
		d.rev++
	}
	return []headless.AndroidControl{{Name: "Settings", Role: "Button", X: w / 2, Y: h / 2, Parent: -1, Clickable: true}}, d.fault
}
func TestADBTreeTask(t *testing.T) {
	for _, tt := range []struct {
		err    error
		change bool
		state  string
	}{{nil, false, "done"}, {nil, true, "needs_action"}, {headless.ErrAndroidProtected, false, "handoff"}, {headless.ErrAndroidChanged, false, "needs_action"}} {
		d := &treeDesktop{recordedDesktop: recordedDesktop{rev: 1, img: image.NewRGBA(image.Rect(0, 0, 1000, 500))}, fault: tt.err, change: tt.change}
		s := remoteSession{desktop: d, protocol: "adb"}
		res, meta, err := s.runDesktop(t.Context(), taskArgs{Goal: "controls", Width: 500}, func(context.Context) error { return nil })
		if err != nil || res != nil || meta["state"] != tt.state || meta["engine"] != "android-ui" || meta["frames"] != 0 || len(d.sent) > 0 || s.view.id != "" {
			t.Fatal(meta, err)
		}
		if tt.state == "done" {
			if meta["width"] != 500 || meta["height"] != 250 || meta["controls"] == nil {
				t.Fatal(meta)
			}
		} else if meta["controls"] != nil {
			t.Fatal("exposed protected/stale controls")
		}
	}
	t.Run("stop during a tree read discards results", func(t *testing.T) {
		d := &treeDesktop{recordedDesktop: recordedDesktop{rev: 1, img: image.NewRGBA(image.Rect(0, 0, 100, 50))}}
		s := remoteSession{desktop: d, protocol: "adb"}
		content, meta, err := s.runDesktop(t.Context(), taskArgs{Goal: "controls"}, func(ctx context.Context) error {
			s.stopDesktopTask()
			return ctx.Err()
		})
		if err != nil || content != nil || meta["state"] != "stopped" || meta["controls"] != nil || s.stopDesktopTask() {
			t.Fatal(meta, err)
		}
	})
	errDenied := errors.New("revoked")
	d := &treeDesktop{recordedDesktop: recordedDesktop{rev: 1, img: image.NewRGBA(image.Rect(0, 0, 4, 4))}}
	s := remoteSession{desktop: d, protocol: "adb"}
	if _, meta, err := s.runDesktop(t.Context(), taskArgs{Goal: "controls"}, func(context.Context) error { return errDenied }); !errors.Is(err, errDenied) || meta != nil {
		t.Fatal("revoked tree was returned")
	}
}

type rotatingDesktop struct {
	recordedDesktop
	generation uint32
}

func (d *rotatingDesktop) DisplayGeneration() uint32 { return d.generation }

func TestADBRotation(t *testing.T) {
	d := &rotatingDesktop{recordedDesktop: recordedDesktop{rev: 1, img: image.NewRGBA(image.Rect(0, 0, 8, 8))}, generation: 1}
	s := remoteSession{desktop: d, protocol: "adb"}
	_, meta, err := s.observe(t.Context(), screenArgs{}, 0)
	if err != nil {
		t.Fatal(err)
	}
	d.generation++
	_, _, err = s.act(t.Context(), actArgs{Frame: meta["frame_id"].(string), Steps: []map[string]any{{"type": "click", "x": 0, "y": 0}}})
	if !errors.Is(err, staleFrame) || len(d.sent) > 0 {
		t.Fatal("stale action accepted", err, d.sent)
	}
}
