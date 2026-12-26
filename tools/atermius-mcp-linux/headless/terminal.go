package headless

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const historyLimit = 128 << 10

// Terminal keeps a bounded byte cursor per session. It never records input or
// credentials. As with a physical console, a peer can echo what it receives.
type Terminal struct {
	stream   io.ReadWriteCloser
	telnet   bool
	send, mu sync.Mutex
	data     []byte
	cursor   int64
	closed   bool
	changed  chan struct{}
	once     sync.Once
}

func OpenTerminal(stream io.ReadWriteCloser, telnet bool) *Terminal {
	t := &Terminal{stream: stream, telnet: telnet, changed: make(chan struct{})}
	go t.loop()
	return t
}

func (t *Terminal) Close() error {
	t.once.Do(func() {
		_ = t.stream.Close()
		t.mu.Lock()
		t.closed = true
		close(t.changed)
		t.mu.Unlock()
	})
	return nil
}

func (t *Terminal) loop() {
	defer t.Close()
	buf := make([]byte, 8192)
	var parser telnetParser
	for {
		n, err := t.stream.Read(buf)
		data := buf[:n]
		if t.telnet {
			var response []byte
			data, response = parser.feed(data)
			if parser.replies > 4096 {
				return
			}
			if len(response) > 0 {
				t.send.Lock()
				_, e := t.stream.Write(response)
				t.send.Unlock()
				if e != nil {
					return
				}
			}
		}
		if len(data) > 0 {
			t.mu.Lock()
			if t.closed {
				t.mu.Unlock()
				return
			}
			t.data = append(t.data, data...)
			t.cursor += int64(len(data))
			if len(t.data) > historyLimit {
				t.data = t.data[len(t.data)-historyLimit:]
			}
			close(t.changed)
			t.changed = make(chan struct{})
			t.mu.Unlock()
		}
		if err != nil {
			return
		}
	}
}
func (t *Terminal) Write(ctx context.Context, text string) error {
	if text == "" || len(text) > 65536 {
		return errors.New("terminal input must be 1..65536 bytes")
	}
	if t.telnet {
		text = strings.NewReplacer("\r\n", "\r\n", "\n", "\r\n", "\r", "\r\x00", "\xff", "\xff\xff").Replace(text)
	}
	t.send.Lock()
	defer t.send.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	stop := context.AfterFunc(ctx, func() { t.Close() })
	defer stop()
	_, err := io.WriteString(t.stream, text)
	return err
}

func (t *Terminal) Read(ctx context.Context, after int64, wait time.Duration, until string) (map[string]any, error) {
	deadline := time.NewTimer(wait)
	defer deadline.Stop()
	for {
		t.mu.Lock()
		end, closed, changed := t.cursor, t.closed, t.changed
		if after > end || after < 0 {
			t.mu.Unlock()
			return nil, errors.New("invalid terminal cursor")
		}
		start := max(after, end-int64(len(t.data)))
		data := t.data[len(t.data)-int(end-start):]
		matched := until != "" && bytes.Contains(data, []byte(until))
		if wait <= 0 || closed || matched || until == "" && end > after {
			if !closed {
				for i := len(data) - 1; i >= max(0, len(data)-utf8.UTFMax); i-- {
					if utf8.RuneStart(data[i]) {
						if !utf8.FullRune(data[i:]) {
							data = data[:i]
						}
						break
					}
				}
			}
			result := map[string]any{"text": strings.ToValidUTF8(string(data), "�"), "cursor": start + int64(len(data)), "truncated": after < start, "closed": closed, "matched": matched}
			t.mu.Unlock()
			return result, nil
		}
		t.mu.Unlock()
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-deadline.C:
			wait = 0
		case <-changed:
		}
	}
}

// RFC 854 NVT. Refuse unsupported options, consume subnegotiations without
// accumulating untrusted data, and answer each accepted option only once.
type telnetParser struct {
	state   byte
	options [2][256]bool
	cr      bool
	replies int
}

func (p *telnetParser) feed(src []byte) (data, reply []byte) {
	for _, b := range src {
		switch p.state {
		case 0:
			if b == 255 {
				p.state = 255
				continue
			}
			if p.cr && b == 0 {
				p.cr = false
				continue
			}
			p.cr = b == '\r'
			p.replies = 0
			data = append(data, b)
		case 255:
			p.state = 0
			switch b {
			case 255:
				data = append(data, b)
			case 250, 251, 252, 253, 254:
				p.state = b
			}
		case 250:
			if b == 255 {
				p.state = 240
			}
		case 240:
			if b == 240 {
				p.state = 0
			} else {
				p.state = 250
			}
		default:
			side := 0
			positive, negative := byte(253), byte(254)
			if p.state >= 253 {
				side = 1
				positive, negative = 251, 252
			}
			if p.state == 251 || p.state == 253 {
				accept := b == 3 || b == 1 && side == 0
				if !accept {
					reply = append(reply, 255, negative, b)
					p.replies++
				} else if !p.options[side][b] {
					p.options[side][b] = true
					reply = append(reply, 255, positive, b)
					p.replies++
				}
			} else if p.options[side][b] {
				p.options[side][b] = false
				reply = append(reply, 255, negative, b)
				p.replies++
			}
			p.state = 0
		}
	}
	return
}
