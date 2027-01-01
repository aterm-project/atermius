package headless

import (
	"bytes"
	"context"
	"crypto"
	"crypto/rsa"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"image"
	"image/jpeg"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Protocol vectors only. No listeners, devices, ADB service or stored keys.
type adbBytes struct {
	in     *bytes.Reader
	out    bytes.Buffer
	closed bool
}

func (b *adbBytes) Read(p []byte) (int, error)  { return b.in.Read(p[:min(3, len(p))]) }
func (b *adbBytes) Write(p []byte) (int, error) { return b.out.Write(p) }
func (b *adbBytes) Close() error                { b.closed = true; return nil }
func adbVector(cmd string, a, b uint32, data []byte) []byte {
	var packet bytes.Buffer
	packet.WriteString(cmd)
	for _, v := range []uint32{a, b, uint32(len(data)), adbSum(data), ^binary.LittleEndian.Uint32([]byte(cmd))} {
		binary.Write(&packet, binary.LittleEndian, v)
	}
	packet.Write(data)
	return packet.Bytes()
}

func TestADBTransportAndAuthorization(t *testing.T) {
	input := append(adbVector("AUTH", 1, 0, bytes.Repeat([]byte{1}, 20)), adbVector("AUTH", 1, 0, bytes.Repeat([]byte{2}, 20))...)
	input = append(input, adbVector("CNXN", adbVersion, 4096, []byte("device::\x00"))...)
	input = append(input, adbVector("OKAY", 8, 1, nil)...)
	input = append(input, adbVector("WRTE", 8, 1, []byte("frame"))...)
	input = append(input, adbVector("OKAY", 8, 1, nil)...)
	f := filepath.Join(t.TempDir(), "adb", "key")
	dst := &adbBytes{in: bytes.NewReader(input)}
	w := &adbWire{ReadWriteCloser: dst}
	if err := w.open(f, adbService()); err != nil {
		t.Fatal(err)
	}
	if n, err := w.Write([]byte{1}); n != 1 || err != nil {
		t.Fatal(n, err)
	}
	var out [5]byte
	if _, err := io.ReadFull(w, out[:]); err != nil || string(out[:]) != "frame" {
		t.Fatal(out, err)
	}
	emitted := &adbWire{ReadWriteCloser: &adbBytes{in: bytes.NewReader(dst.out.Bytes())}}
	stored, err := adbIdentity(f)
	if err != nil {
		t.Fatal(err)
	}
	for i, cmd := range []string{"CNXN", "AUTH", "AUTH", "OPEN", "WRTE", "OKAY"} {
		m, err := emitted.packet()
		if err != nil || m.command != cmd {
			t.Fatal(i, m.command, err)
		}
		switch i {
		case 1:
			if m.a != 2 || len(m.data) != 256 {
				t.Fatal("missing signature")
			}
			if err := rsa.VerifyPKCS1v15(&stored.PublicKey, crypto.SHA1, bytes.Repeat([]byte{1}, 20), m.data); err != nil {
				t.Fatal(err)
			}
		case 2:
			pub, err := base64.StdEncoding.DecodeString(strings.Fields(string(m.data))[0])
			if err != nil || m.a != 3 || len(pub) != 524 || binary.LittleEndian.Uint32(pub) != 64 || binary.LittleEndian.Uint32(pub[520:]) != 65537 {
				t.Fatal("invalid Android public key")
			}
		case 3:
			if !bytes.Equal(m.data, []byte(adbService()+"\x00")) {
				t.Fatal("wrong bootstrap")
			}
		}
	}
	if err := os.Chmod(f, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := adbIdentity(f); err == nil {
		t.Fatal("accepted readable private key")
	}
}
func TestADBBadPackets(t *testing.T) {
	bad := adbVector("CNXN", adbVersion, 4096, []byte("device::"))
	bad[21] ^= 1
	large := adbVector("CNXN", adbVersion, 4096, nil)
	binary.LittleEndian.PutUint32(large[12:], adbMaxPayload+1)
	corrupt := adbVector("CNXN", adbVersion-1, 4096, []byte("device::"))
	corrupt[16] ^= 1
	for _, input := range [][]byte{bad, large, corrupt, adbVector("CNXN", adbVersion, 100, []byte("device::")), adbVector("AUTH", 1, 0, []byte("short")), adbVector("STLS", 1, 0, nil), adbVector("CNXN", adbVersion, 4096, []byte("bootloader::"))} {
		stream := &adbBytes{in: bytes.NewReader(input)}
		if _, err := OpenADB(t.Context(), stream, ""); err == nil || !stream.closed {
			t.Fatal("accepted invalid handshake")
		}
	}
	for _, serial := range []string{"", "0.0.0.0", "emulator-5554", "127.0.0.1:0", "10.1.2.3:5555;echo", "192.0.2.1:65536", "host:5555", "[::1]:-3"} {
		if ValidLocalADBSerial(serial) {
			t.Fatal(serial)
		}
	}
}

func mirrorVector(kind byte, gen uint32, width, height uint16, data []byte) []byte {
	var b bytes.Buffer
	b.WriteByte(kind)
	for _, v := range []any{gen, width, height, uint32(len(data))} {
		binary.Write(&b, be, v)
	}
	b.Write(data)
	return b.Bytes()
}
func TestADBFrameAndControls(t *testing.T) {
	var frame bytes.Buffer
	if err := jpeg.Encode(&frame, image.NewRGBA(image.Rect(0, 0, 8, 6)), nil); err != nil {
		t.Fatal(err)
	}
	input := mirrorVector('F', 1, 8, 6, frame.Bytes())
	for _, kind := range []byte{'N', 'A', 'A', 'C', 'P', 'S'} {
		var data []byte
		if kind == 'C' {
			data = []byte(`[{"name":"设置","id":0,"parent":-1,"role":"Button","x":6,"y":2,"clickable":true,"extra":"ignored"}]`)
		}
		input = append(input, mirrorVector(kind, 1, 8, 6, data)...)
	}
	stream := &adbBytes{in: bytes.NewReader(input)}
	d := &adbDesktop{stream: stream}
	defer d.Close()
	for range 2 {
		img, rev, err := d.Frame(t.Context())
		if err != nil || rev != 1 || img.Rect.Dx() != 8 {
			t.Fatal(rev, err)
		}
	}
	if d.Send(t.Context(), Input{Kind: "pointer", X: 8}) == nil {
		t.Fatal("outside display")
	}
	if !errors.Is(d.Send(t.Context(), Input{Kind: "pointer", Width: 6, Height: 8}), ErrAndroidChanged) {
		t.Fatal("rotation")
	}
	if err := d.Send(t.Context(), Input{Kind: "pointer", X: 3, Y: 5, Buttons: 1}); err != nil {
		t.Fatal(err)
	}
	if err := d.Send(t.Context(), Input{Kind: "key", Key: 'A', Down: true, Unicode: true}); err != nil {
		t.Fatal(err)
	}
	req := stream.out.Bytes()
	if len(req) != 36 || req[2] != 'M' || req[19] != 'K' || be.Uint32(req[24:]) != 0x01000041 {
		t.Fatalf("unexpected input %x", req)
	}
	rows, err := d.AndroidControls(t.Context(), 4, 3)
	if err != nil || len(rows) != 1 || rows[0].Name != "设置" || rows[0].X != 3 || rows[0].Y != 1 {
		t.Fatal(rows, err)
	}
	if _, err = d.AndroidControls(t.Context(), 4, 3); !errors.Is(err, ErrAndroidProtected) {
		t.Fatal(err)
	}
	if _, err = d.AndroidControls(t.Context(), 4, 3); !errors.Is(err, ErrAndroidChanged) {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err = d.Send(ctx, Input{Kind: "pointer"}); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

func TestADBFrameLimits(t *testing.T) {
	for _, input := range [][]byte{mirrorVector('N', 1, 2, 2, nil), mirrorVector('F', 1, 4097, 2160, []byte("invalid")), mirrorVector('F', 1, 2, 2, []byte("not jpeg")), mirrorVector('?', 1, 2, 2, nil)} {
		src := &adbBytes{in: bytes.NewReader(input)}
		d := &adbDesktop{stream: src}
		if _, _, err := d.Frame(t.Context()); err == nil || !src.closed {
			t.Fatal("invalid frame was not rejected")
		}
	}
}
