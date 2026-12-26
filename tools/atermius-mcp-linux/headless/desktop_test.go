package headless

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/png"
	"net"
	"os"
	"testing"
	"time"
)

// Feed wire bytes directly to the decoder; no socket or listener.
type rfbBytes struct {
	net.Conn
	*bytes.Reader
	output bytes.Buffer
}

func (r *rfbBytes) Read(p []byte) (int, error)       { return r.Reader.Read(p) }
func (r *rfbBytes) Write(p []byte) (int, error)      { return r.output.Write(p) }
func (r *rfbBytes) SetDeadline(time.Time) error      { return nil }
func (r *rfbBytes) SetWriteDeadline(time.Time) error { return nil }
func (r *rfbBytes) Close() error                     { return nil }

func TestRFBAndFrameEncoding(t *testing.T) {
	var wire bytes.Buffer
	wire.WriteString("RFB 003.008\n")
	wire.Write([]byte{1, 1, 0, 0, 0, 0})
	wire.Write([]byte{0, 2, 0, 1})
	wire.Write(make([]byte, 20))
	for range 2 {
		wire.Write([]byte{0, 0, 0, 1, 0, 0, 0, 0, 0, 2, 0, 1, 0, 0, 0, 0, 9, 8, 7, 0, 6, 5, 4, 0})
	}
	wire.Write([]byte{0, 0, 0, 1, 0, 1, 0, 0, 0, 2, 0, 1, 0, 0, 0, 0})
	stream := &rfbBytes{Reader: bytes.NewReader(wire.Bytes())}
	d, err := OpenVNC(t.Context(), stream, "")
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	if got := stream.output.Bytes(); len(got) != 46 || got[13] != 1 {
		t.Fatalf("expected shared truecolor handshake, got %x", got)
	}
	img, rev, err := d.Frame(t.Context())
	if err != nil || rev == 0 || img.RGBAAt(0, 0) != (color.RGBA{7, 8, 9, 255}) {
		t.Fatalf("frame %d %v", rev, err)
	}
	encoded, mime, w, h, err := EncodeFrame(img, "png", 1)
	if err != nil || mime != "image/png" || w != 1 || h != 1 {
		t.Fatal("bad PNG metadata")
	}
	if _, err := png.Decode(bytes.NewReader(encoded)); err != nil {
		t.Fatal(err)
	}
	if _, next, err := d.Frame(t.Context()); err != nil || next != rev {
		t.Fatal("identical frame changed revision")
	}
	if err := d.Send(t.Context(), Input{Kind: "pointer", X: 3}); err == nil {
		t.Fatal("out-of-range pointer accepted")
	}
	if err := d.Send(t.Context(), Input{Kind: "key", Key: 'A', Down: true}); err != nil {
		t.Fatal(err)
	}
	if _, _, err := d.Frame(t.Context()); err == nil {
		t.Fatal("out-of-range rectangle accepted")
	}
}

func TestFrameBoundaries(t *testing.T) {
	if validSize(8192, 8192) || validSize(-1, 8) || validSize(0, 1) {
		t.Fatal("bad frame dimensions")
	}
	img := image.NewRGBA(image.Rect(0, 0, 16, 8))
	data, mime, w, h, err := EncodeFrame(img, "jpeg", 8)
	if err != nil || len(data) == 0 || mime != "image/jpeg" || w != 8 || h != 4 {
		t.Fatal("scale or jpeg failed")
	}
}
func TestTelnetFragmented(t *testing.T) {
	var p telnetParser
	data, reply := p.feed([]byte{'h', 255, 251})
	if string(data) != "h" || len(reply) != 0 {
		t.Fatal("unexpected negotiation")
	}
	data, reply = p.feed([]byte{1, 255, 251, 1, 255, 253, 24, 'i', '\r'})
	if string(data) != "i\r" || !bytes.Equal(reply, []byte{255, 253, 1, 255, 252, 24}) {
		t.Fatalf("bad WILL/DO reply %v", reply)
	}
	data, reply = p.feed([]byte{0, 255, 250, 4, 22, 255, 240, '!', 255, 255})
	if !bytes.Equal(data, []byte{'!', 255}) || len(reply) != 0 {
		t.Fatal("bad NVT or subnegotiation handling")
	}
}
func TestTerminalCursor(t *testing.T) {
	term := Terminal{data: []byte("ok"), cursor: 9}
	got, err := term.Read(context.Background(), 0, 0, "ok")
	if err != nil || got["text"] != "ok" || got["truncated"] != true || got["matched"] != true {
		t.Fatal(got, err)
	}
	if _, err := term.Read(t.Context(), 10, 0, ""); err == nil {
		t.Fatal("accepted future cursor")
	}
}

func TestNativeEngineCreation(t *testing.T) {
	if os.Getenv("ATERMIUS_RDP_LIBRARY") == "" {
		t.Skip("no native engine configured")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	d, err := openRDP(ctx, "example.invalid", 3389, "", "", "", true)
	if err != nil {
		t.Fatal(err)
	}
	d.Close()
}
