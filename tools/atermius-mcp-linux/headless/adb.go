package headless

import (
	"bytes"
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/draw"
	"image/jpeg"
	"io"
	"net"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// Built from tools/android-mirror. The JAR contains the Apache 2.0 license.
//
//go:embed adb/mirror.jar
var adbMirror []byte

// Only the bundled helper's length and digest enter this fixed command.
// Keep it in sync with the Flutter bootstrap. A private directory per session
// avoids overwriting a running copy. No installation or listener on Android.
func adbService() string {
	return fmt.Sprintf(`exec:umask 077; d=$(mktemp -d /data/local/tmp/atermius.XXXXXXXX) || exit 1; trap 'rm -f "$d/mirror.jar"; rmdir "$d" 2>/dev/null' EXIT HUP; head -c %d > "$d/mirror.jar" && chmod 400 "$d/mirror.jar" && [ "$(sha256sum "$d/mirror.jar" | cut -d' ' -f1)" = "%x" ] && CLASSPATH="$d/mirror.jar" app_process / io.atermius.mirror.Mirror 2>/dev/null`, len(adbMirror), sha256.Sum256(adbMirror))
}

// OpenADB owns the selected direct, relay or remote-device byte stream.
func OpenADB(ctx context.Context, transport io.ReadWriteCloser, identity string) (Desktop, error) {
	wire := &adbWire{ReadWriteCloser: transport}
	return openMirror(ctx, wire, func() error { return wire.open(identity, adbService()) })
}

// OpenLocalADB selects the operator-configured, already authorized network
// serial on the local platform-tools server. Never choose a default device,
// connect an arbitrary serial, disconnect it, or manage the shared ADB server.
func OpenLocalADB(ctx context.Context, serial string) (Desktop, error) {
	if !ValidLocalADBSerial(serial) {
		return nil, errors.New("invalid local ADB serial")
	}
	conn, err := new(net.Dialer).DialContext(ctx, "tcp", "127.0.0.1:5037")
	if err != nil {
		return nil, errors.New("local Android platform-tools server unavailable")
	}
	return openMirror(ctx, conn, func() error {
		for _, message := range []string{"host:transport:" + serial, adbService()} {
			if err := writeADB(conn, []byte(fmt.Sprintf("%04x%s", len(message), message))); err != nil {
				return err
			}
			var status [4]byte
			if _, err := io.ReadFull(conn, status[:]); err != nil || string(status[:]) != "OKAY" {
				return errors.New("local ADB device unavailable; check the configured network serial and its Android authorization")
			}
		}
		return nil
	})
}

func ValidLocalADBSerial(serial string) bool {
	host, port, err := net.SplitHostPort(serial)
	return err == nil && net.ParseIP(host) != nil && validPort(port)
}

func validPort(port string) bool {
	if len(port) == 0 || len(port) > 5 || port[0] == '0' {
		return false
	}
	n := 0
	for _, c := range port {
		if c < '0' || c > '9' {
			return false
		}
		n = n*10 + int(c-'0')
	}
	return n <= 65535
}

type adbDesktop struct {
	stream               io.ReadWriteCloser
	once                 sync.Once
	image                *image.RGBA
	generation, revision uint32
}

var errMirror = errors.New("invalid Android display response")
var ErrAndroidProtected = errors.New("protected Android control; hand off to the user")
var ErrAndroidChanged = errors.New("stale_frame: Android display changed; inspect again before acting")

func openMirror(ctx context.Context, stream io.ReadWriteCloser, open func() error) (Desktop, error) {
	d := &adbDesktop{stream: stream}
	err := d.exchange(ctx, func() error {
		if err := open(); err != nil {
			return err
		}
		if err := writeADB(stream, adbMirror); err != nil {
			return err
		}
		return d.receiveFrame()
	})
	if err != nil {
		d.Close()
		return nil, err
	}
	return d, nil
}

func (d *adbDesktop) Close() error {
	var err error
	d.once.Do(func() { err = d.stream.Close() })
	return err
}

// If a request is interrupted mid-packet the byte stream cannot be reused.
func (d *adbDesktop) exchange(ctx context.Context, work func() error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	// After connection, drain the single in-flight reply on desktop_stop.
	// A partial reply cannot be reused for the next call. An independent
	// I/O deadline still tears down an unresponsive or broken transport.
	lifetime, limit := ctx, 60*time.Second
	if d.image != nil {
		lifetime, limit = context.WithoutCancel(ctx), 12*time.Second
	}
	ioCtx, cancel := context.WithTimeout(lifetime, limit)
	defer cancel()
	stop := context.AfterFunc(ioCtx, func() { d.Close() })
	err := work()
	if !stop() && ioCtx.Err() != nil && !errors.Is(err, errADBApproval) {
		return ioCtx.Err()
	}
	if err != nil {
		d.Close()
		return err
	}
	return ctx.Err()
}

func writeADB(dst io.Writer, b []byte) error {
	for len(b) > 0 {
		n, err := dst.Write(b)
		if err != nil {
			return err
		}
		if n <= 0 || n > len(b) {
			return io.ErrShortWrite
		}
		b = b[n:]
	}
	return nil
}

type mirrorReply struct {
	kind          byte
	generation    uint32
	width, height int
	data          []byte
}

func (d *adbDesktop) readReply() (mirrorReply, error) {
	var h [13]byte
	if _, err := io.ReadFull(d.stream, h[:]); err != nil {
		return mirrorReply{}, err
	}
	r := mirrorReply{kind: h[0], generation: be.Uint32(h[1:]), width: int(be.Uint16(h[5:])), height: int(be.Uint16(h[7:]))}
	n := be.Uint32(h[9:])
	if r.generation == 0 || !validSize(r.width, r.height) || r.width > 2160 || r.height > 2160 {
		return r, errMirror
	}
	switch r.kind {
	case 'F':
		if n == 0 || n > 6<<20 {
			return r, errMirror
		}
	case 'C':
		if n == 0 || n > 48<<10 {
			return r, errMirror
		}
	case 'N', 'A', 'P', 'U', 'S', 'E':
		if n != 0 {
			return r, errMirror
		}
	default:
		return r, errMirror
	}
	if r.kind != 'F' && (d.image == nil || r.generation != d.generation || d.image.Rect.Dx() != r.width || d.image.Rect.Dy() != r.height) {
		return r, errMirror
	}
	r.data = make([]byte, n)
	_, err := io.ReadFull(d.stream, r.data)
	return r, err
}

func (d *adbDesktop) receiveFrame() error {
	r, err := d.readReply()
	if err != nil {
		return err
	}
	if r.kind == 'N' {
		return nil
	}
	if r.kind != 'F' {
		return errMirror
	}
	cfg, err := jpeg.DecodeConfig(bytes.NewReader(r.data))
	if err != nil || cfg.Width != r.width || cfg.Height != r.height {
		return errMirror
	}
	decoded, err := jpeg.Decode(bytes.NewReader(r.data))
	if err != nil {
		return errMirror
	}
	next := image.NewRGBA(decoded.Bounds())
	draw.Draw(next, next.Rect, decoded, image.Point{}, draw.Src)
	d.generation = r.generation
	d.image = next
	d.revision++
	return nil
}

func (d *adbDesktop) Frame(ctx context.Context) (*image.RGBA, uint32, error) {
	err := d.exchange(ctx, func() error {
		if err := writeADB(d.stream, []byte{'F'}); err != nil {
			return err
		}
		return d.receiveFrame()
	})
	if err != nil {
		return nil, 0, err
	}
	return d.image, d.revision, nil
}

// DisplayGeneration changes on device rotation, even at the same dimensions.
func (d *adbDesktop) DisplayGeneration() uint32 { return d.generation }

func (d *adbDesktop) Revision(ctx context.Context) (uint32, error) {
	_, rev, err := d.Frame(ctx)
	return rev, err
}

func (d *adbDesktop) command(ctx context.Context, kind byte, a, b, c uint32) (mirrorReply, error) {
	var r mirrorReply
	err := d.exchange(ctx, func() error {
		var request [17]byte
		request[0] = kind
		for i, v := range []uint32{d.generation, a, b, c} {
			be.PutUint32(request[1+i*4:], v)
		}
		if err := writeADB(d.stream, request[:]); err != nil {
			return err
		}
		var err error
		r, err = d.readReply()
		return err
	})
	if err == nil && r.kind == 'S' {
		return r, ErrAndroidChanged
	}
	return r, err
}

func (d *adbDesktop) Send(ctx context.Context, in Input) error {
	if (in.Width != 0 || in.Height != 0) && (d.image.Rect.Dx() != in.Width || d.image.Rect.Dy() != in.Height) {
		return ErrAndroidChanged
	}
	var r mirrorReply
	var err error
	switch in.Kind {
	case "pointer":
		if !image.Pt(in.X, in.Y).In(d.image.Rect) || in.Buttons < 0 || in.Buttons > 31 {
			return errors.New("pointer outside the Android display")
		}
		r, err = d.command(ctx, 'M', uint32(in.X), uint32(in.Y), uint32(in.Buttons))
	case "key":
		code := in.Key
		if in.Unicode {
			if !utf8.ValidRune(rune(code)) || code < 32 {
				return errors.New("invalid Android text")
			}
			code |= 0x01000000
		}
		var down uint32
		if in.Down {
			down = 1
		}
		r, err = d.command(ctx, 'K', code, down, 0)
	default:
		return errors.New("unknown Android input")
	}
	if err != nil {
		return err
	}
	if r.kind != 'A' {
		return errors.New("Android declined the input or cannot type that character; do not retry automatically")
	}
	return nil
}

// AndroidControl contains only the bounded fields that can cross to the
// planner. An untrusted peer cannot add arbitrary fields to the tool result.
type AndroidControl struct {
	ID        int    `json:"id"`
	Parent    int    `json:"parent"`
	Name      string `json:"name"`
	Role      string `json:"role"`
	X         int    `json:"x"`
	Y         int    `json:"y"`
	Clickable bool   `json:"clickable"`
}

func (d *adbDesktop) AndroidControls(ctx context.Context, width, height int) ([]AndroidControl, error) {
	r, err := d.command(ctx, 'C', 0, 0, 0)
	if err != nil {
		return nil, err
	}
	switch r.kind {
	case 'P':
		return nil, ErrAndroidProtected
	case 'U':
		return nil, nil
	case 'C':
	default:
		return nil, errMirror
	}
	var rows []AndroidControl
	if json.Unmarshal(r.data, &rows) != nil || len(rows) > 120 || width <= 0 || height <= 0 {
		return nil, errMirror
	}
	for i := range rows {
		row := &rows[i]
		if row.ID != i || row.Parent < -1 || row.Parent >= i || row.X < 0 || row.X >= r.width || row.Y < 0 || row.Y >= r.height ||
			utf8.RuneCountInString(row.Name) > 120 || utf8.RuneCountInString(row.Role) > 48 ||
			(strings.HasSuffix(row.Role, "EditText") && row.Name != "") {
			return nil, errMirror
		}
		row.X = row.X * width / r.width
		row.Y = row.Y * height / r.height
	}
	return rows, nil
}
