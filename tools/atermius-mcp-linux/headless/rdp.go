package headless

import (
	"bufio"
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

//go:embed rdp_worker.py
var worker string

type rdp struct {
	cmd    *exec.Cmd
	in     io.WriteCloser
	out    *os.File
	reader *bufio.Reader
	once   sync.Once
	done   chan struct{}
}

type response struct {
	Error, Fingerprint string
	Width, Height      int
	Revision           uint32
}

func EnginePath() (string, error) {
	path := os.Getenv("ATERMIUS_RDP_LIBRARY")
	if path == "" {
		exe, err := os.Executable()
		if err != nil {
			return "", err
		}
		path = filepath.Join(filepath.Dir(exe), "libatermius_rdp.so")
	}
	if info, err := os.Stat(path); err != nil || !filepath.IsAbs(path) || !info.Mode().IsRegular() {
		return "", errors.New("install the Linux libatermius_rdp.so beside the executable or set ATERMIUS_RDP_LIBRARY to its absolute path")
	}
	return path, nil
}

func OpenRDP(ctx context.Context, host string, port int, user, password, pin string) (Desktop, error) {
	return openRDP(ctx, host, port, user, password, pin, false)
}

func openRDP(ctx context.Context, host string, port int, user, password, pin string, probe bool) (Desktop, error) {
	for _, field := range []string{host, user, password, pin} {
		if strings.ContainsRune(field, 0) {
			return nil, errors.New("NUL is invalid in RDP connection settings")
		}
	}
	path, err := EnginePath()
	if err != nil {
		return nil, err
	}
	cmd := exec.Command("python3", "-I", "-S", "-u", "-c", worker, path)
	// Pass credentials only over a private pipe. Separate the responses from
	// native logs and the MCP server's stdout. Terminate with the daemon.
	cmd.Env = []string{"PATH=/usr/bin:/bin", "HOME=" + os.Getenv("HOME"), "WLOG_LEVEL=OFF", "LANG=C.UTF-8"}
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
	out, child, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	defer child.Close()
	cmd.ExtraFiles = []*os.File{child}
	in, err := cmd.StdinPipe()
	if err != nil {
		out.Close()
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		out.Close()
		in.Close()
		return nil, err
	}
	child.Close()
	d := &rdp{cmd: cmd, in: in, out: out, reader: bufio.NewReader(out), done: make(chan struct{})}
	go func() { _ = cmd.Wait(); close(d.done) }()
	if _, err := d.request(ctx, map[string]any{"probe": probe, "host": host, "port": port, "user": user, "password": password, "pin": pin}); err != nil {
		d.Close()
		return nil, err
	}
	return d, nil
}

func (d *rdp) Close() error {
	d.once.Do(func() {
		d.in.Close()
		d.out.Close()
		select {
		case <-d.done:
		case <-time.After(500 * time.Millisecond):
			_ = d.cmd.Process.Kill()
			<-d.done
		}
	})
	return nil
}

func (d *rdp) request(ctx context.Context, req any) (response, error) {
	stop := context.AfterFunc(ctx, func() { d.Close() })
	defer stop()
	var res response
	if err := json.NewEncoder(d.in).Encode(req); err != nil {
		return res, errors.New("RDP worker is closed")
	}
	line, err := d.reader.ReadSlice('\n')
	if err != nil || json.Unmarshal(line, &res) != nil {
		return res, errors.New("RDP worker stopped; check the engine, its libraries and the remote session")
	}
	if res.Fingerprint != "" {
		return res, fmt.Errorf("RDP certificate SHA-256 %s is untrusted or changed; verify the fingerprint and save it on this Host before reconnecting", res.Fingerprint)
	}
	if res.Error != "" {
		return res, errors.New(res.Error)
	}
	return res, nil
}

// Revision avoids copying the entire remote framebuffer on idle polls.
func (d *rdp) Revision(ctx context.Context) (uint32, error) {
	meta, err := d.request(ctx, Input{Kind: "revision"})
	return meta.Revision, err
}

func (d *rdp) Frame(ctx context.Context) (*image.RGBA, uint32, error) {
	stop := context.AfterFunc(ctx, func() { d.Close() })
	defer stop()
	meta, err := d.request(ctx, Input{Kind: "frame"})
	if err != nil {
		return nil, 0, err
	}
	if !validSize(meta.Width, meta.Height) {
		d.Close()
		return nil, 0, errors.New("invalid RDP frame size")
	}
	img := image.NewRGBA(image.Rect(0, 0, meta.Width, meta.Height))
	if _, err = io.ReadFull(d.reader, img.Pix); err != nil {
		d.Close()
		return nil, 0, err
	}
	bgrx(img.Pix)
	return img, meta.Revision, nil
}
func (d *rdp) Send(ctx context.Context, in Input) error {
	if in.Kind != "key" && in.Kind != "pointer" {
		return errors.New("unsupported RDP input")
	}
	if in.Kind == "key" && in.Key > 65535 {
		return errors.New("RDP expects a scan code or UTF-16 code unit")
	}
	_, err := d.request(ctx, in)
	return err
}
