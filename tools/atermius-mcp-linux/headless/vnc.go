package headless

import (
	"bytes"
	"context"
	"crypto/des"
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
	"image"
	"io"
	"math/bits"
	"net"
	"time"
)

type vnc struct {
	net.Conn
	image          *image.RGBA
	revision, hash uint32
}

var be = binary.BigEndian

func OpenVNC(ctx context.Context, conn net.Conn, password string) (Desktop, error) {
	v := &vnc{Conn: conn}
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	conn.SetDeadline(time.Now().Add(20 * time.Second))
	if err := v.handshake(password); err != nil {
		conn.Close()
		return nil, err
	}
	conn.SetDeadline(time.Time{})
	return v, nil
}

// Same RFB security and shared-desktop negotiation as the GUI client.
func (v *vnc) handshake(password string) error {
	var version [12]byte
	if _, err := io.ReadFull(v, version[:]); err != nil {
		return err
	}
	switch string(version[:]) {
	case "RFB 003.003\n", "RFB 003.007\n", "RFB 003.008\n":
	default:
		return errors.New("unsupported RFB version")
	}
	if _, err := v.Write(version[:]); err != nil {
		return err
	}
	var security uint32
	if version[10] == '3' {
		if err := binary.Read(v, be, &security); err != nil {
			return err
		}
	} else {
		var n [1]byte
		if _, err := io.ReadFull(v, n[:]); err != nil {
			return err
		}
		types := make([]byte, n[0])
		if _, err := io.ReadFull(v, types); err != nil {
			return err
		}
		switch {
		case bytes.Contains(types, []byte{2}):
			security = 2
		case bytes.Contains(types, []byte{1}):
			security = 1
		default:
			return errors.New("server offers no supported VNC security type")
		}
		if _, err := v.Write([]byte{byte(security)}); err != nil {
			return err
		}
	}
	switch security {
	case 1:
	case 2:
		if password == "" {
			return errors.New("VNC requires a saved password")
		}
		var key [8]byte
		var challenge [16]byte
		if _, err := io.ReadFull(v, challenge[:]); err != nil {
			return err
		}
		i := 0
		for _, c := range password {
			if i == 8 {
				break
			}
			if c > 255 {
				return errors.New("VNC password must be Latin-1")
			}
			key[i] = bits.Reverse8(byte(c))
			i++
		}
		block, err := des.NewCipher(key[:])
		clear(key[:])
		if err != nil {
			return err
		}
		for i := 0; i < 16; i += 8 {
			block.Encrypt(challenge[i:i+8], challenge[i:i+8])
		}
		if _, err := v.Write(challenge[:]); err != nil {
			return err
		}
	default:
		return errors.New("unsupported VNC security type")
	}
	if security == 2 || version[10] == '8' {
		var status uint32
		if err := binary.Read(v, be, &status); err != nil {
			return err
		}
		if status != 0 {
			return errors.New("VNC authentication failed")
		}
	}
	if _, err := v.Write([]byte{1}); err != nil {
		return err
	}
	var init [24]byte
	if _, err := io.ReadFull(v, init[:]); err != nil {
		return err
	}
	if err := v.resize(int(be.Uint16(init[:])), int(be.Uint16(init[2:]))); err != nil {
		return err
	}
	size := be.Uint32(init[20:])
	if size > 65536 {
		return errors.New("VNC name too long")
	}
	if _, err := io.CopyN(io.Discard, v, int64(size)); err != nil {
		return err
	}
	// Little-endian BGRX, raw rectangles and DesktopSize. No clipboard.
	_, err := v.Write([]byte{0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0,
		2, 0, 0, 2, 0, 0, 0, 0, 255, 255, 255, 33})
	return err
}

func (v *vnc) resize(w, h int) error {
	if !validSize(w, h) {
		return errors.New("VNC framebuffer exceeds limits")
	}
	v.image = image.NewRGBA(image.Rect(0, 0, w, h))
	return nil
}
func (v *vnc) Send(ctx context.Context, in Input) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	v.SetWriteDeadline(time.Now().Add(5 * time.Second))
	var packet []byte
	switch in.Kind {
	case "key":
		key := in.Key
		if in.Unicode && key > 255 {
			key |= 0x01000000
		}
		packet = []byte{4, 0, 0, 0, 0, 0, 0, 0}
		if in.Down {
			packet[1] = 1
		}
		be.PutUint32(packet[4:], key)
	case "pointer":
		if !image.Pt(in.X, in.Y).In(v.image.Rect) {
			return errors.New("pointer outside the VNC desktop")
		}
		packet = []byte{5, byte(in.Buttons), 0, 0, 0, 0}
		be.PutUint16(packet[2:], uint16(in.X))
		be.PutUint16(packet[4:], uint16(in.Y))
	default:
		return errors.New("unknown input kind")
	}
	_, err := v.Write(packet)
	return err
}

// An explicit request per frame avoids a continuous uncompressed RFB stream
// when a tool is idle. Only the most recent frame stays in memory.
func (v *vnc) Frame(ctx context.Context) (*image.RGBA, uint32, error) {
	stop := context.AfterFunc(ctx, func() { v.Close() })
	defer stop()
	v.SetDeadline(time.Now().Add(15 * time.Second))
	err := v.update()
	if err != nil {
		v.Close()
		return nil, 0, err
	}
	h := crc32.ChecksumIEEE(v.image.Pix) ^ uint32(v.image.Rect.Dx())<<16 ^ uint32(v.image.Rect.Dy())
	if h != v.hash || v.revision == 0 {
		v.revision++
		v.hash = h
	}
	return v.image, v.revision, nil
}
func (v *vnc) update() error {
	var request [10]byte
	request[0] = 3
	be.PutUint16(request[6:], uint16(v.image.Rect.Dx()))
	be.PutUint16(request[8:], uint16(v.image.Rect.Dy()))
	if _, err := v.Write(request[:]); err != nil {
		return err
	}
	for packet := 0; packet < 128; packet++ {
		var msg [1]byte
		if _, err := io.ReadFull(v, msg[:]); err != nil {
			return err
		}
		switch msg[0] {
		case 0:
			var head [3]byte
			if _, err := io.ReadFull(v, head[:]); err != nil {
				return err
			}
			n := int(be.Uint16(head[1:]))
			if n == 0 {
				return errors.New("VNC returned an empty update")
			}
			if n > 4096 {
				return errors.New("too many VNC rectangles")
			}
			pixels := 0
			for i := 0; i < n; i++ {
				var rect [12]byte
				if _, err := io.ReadFull(v, rect[:]); err != nil {
					return err
				}
				x, y := int(be.Uint16(rect[:])), int(be.Uint16(rect[2:]))
				w, h := int(be.Uint16(rect[4:])), int(be.Uint16(rect[6:]))
				encoding := int32(be.Uint32(rect[8:]))
				if encoding == -223 {
					if i != n-1 {
						return errors.New("misplaced DesktopSize rectangle")
					}
					if err := v.resize(w, h); err != nil {
						return err
					}
					be.PutUint16(request[6:], uint16(w))
					be.PutUint16(request[8:], uint16(h))
					if _, err := v.Write(request[:]); err != nil {
						return err
					}
					break
				}
				if encoding != 0 || !validSize(w, h) || !image.Rect(x, y, x+w, y+h).In(v.image.Rect) {
					return fmt.Errorf("unsupported or invalid VNC rectangle (encoding %d)", encoding)
				}
				pixels += w * h
				if pixels > 2*len(v.image.Pix)/4 {
					return errors.New("VNC update exceeds limits")
				}
				for row := y; row < y+h; row++ {
					i := v.image.PixOffset(x, row)
					line := v.image.Pix[i : i+4*w]
					if _, err := io.ReadFull(v, line); err != nil {
						return err
					}
					bgrx(line)
				}
				if i == n-1 {
					return nil
				}
			}
		case 2: // bell
		case 3:
			var meta [7]byte
			if _, err := io.ReadFull(v, meta[:]); err != nil {
				return err
			}
			size := be.Uint32(meta[3:])
			if size > 1<<20 {
				return errors.New("VNC clipboard exceeds limits")
			}
			if _, err := io.CopyN(io.Discard, v, int64(size)); err != nil {
				return err
			}
		default:
			return errors.New("unsupported VNC message")
		}
	}
	return errors.New("no VNC frame received")
}
