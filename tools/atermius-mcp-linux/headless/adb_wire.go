package headless

import (
	"bytes"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"io"
	"math/big"
	"os"
	"path/filepath"
	"syscall"
)

// The embedded client needs one ADB logical stream, exec: with a fixed
// bootstrap. No shell service name, TCP target or command comes from a frame.
// https://android.googlesource.com/platform/packages/modules/adb/+/HEAD/docs/dev/protocol.md
const (
	adbVersion    = 0x01000001
	adbMaxPayload = 1 << 20
)

var errADBPacket = errors.New("invalid ADB message")
var errADBApproval = errors.New("ADB authorization required: approve the Atermius key on Android, then reconnect")
var errADBTLS = errors.New("this is a TLS wireless debugging port; use an authorized platform-tools connection or an ADB TCP endpoint on a trusted network")

type adbMessage struct {
	command string
	a, b    uint32
	data    []byte
}

type adbWire struct {
	io.ReadWriteCloser
	peer, maxData uint32
	checksum      bool
	pending       []byte
}

func (w *adbWire) packet() (adbMessage, error) {
	var header [24]byte
	var m adbMessage
	if _, err := io.ReadFull(w.ReadWriteCloser, header[:]); err != nil {
		return m, err
	}
	le := binary.LittleEndian
	size := le.Uint32(header[12:])
	if size > adbMaxPayload || le.Uint32(header[20:]) != ^le.Uint32(header[:]) {
		return m, errADBPacket
	}
	m = adbMessage{string(header[:4]), le.Uint32(header[4:]), le.Uint32(header[8:]), make([]byte, size)}
	if _, err := io.ReadFull(w.ReadWriteCloser, m.data); err != nil {
		return m, err
	}
	if (w.checksum || m.command == "CNXN" && m.a == adbVersion-1) && adbSum(m.data) != le.Uint32(header[16:]) {
		return m, errADBPacket
	}
	return m, nil
}

func adbSum(payload []byte) uint32 {
	var sum uint32
	for _, b := range payload {
		sum += uint32(b)
	}
	return sum
}

func (w *adbWire) send(command string, a, b uint32, payload []byte) error {
	header := make([]byte, 24, 24+len(payload))
	le := binary.LittleEndian
	copy(header, command)
	le.PutUint32(header[4:], a)
	le.PutUint32(header[8:], b)
	le.PutUint32(header[12:], uint32(len(payload)))
	if w.checksum || w.peer == 0 {
		le.PutUint32(header[16:], adbSum(payload))
	}
	le.PutUint32(header[20:], ^le.Uint32(header))
	return writeADB(w.ReadWriteCloser, append(header, payload...))
}

// A separate ADB-only key per account endpoint. Never borrow an SSH key or
// the host's platform-tools key. Link publishes the complete file atomically.
func adbIdentity(file string) (*rsa.PrivateKey, error) {
	dir := filepath.Dir(file)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
		return nil, errors.New("ADB identity directory must be private")
	}
	if _, err = os.Lstat(file); os.IsNotExist(err) {
		key, err := rsa.GenerateKey(rand.Reader, 2048)
		if err != nil {
			return nil, err
		}
		f, err := os.CreateTemp(dir, ".new-")
		if err != nil {
			return nil, err
		}
		defer os.Remove(f.Name())
		data := x509.MarshalPKCS1PrivateKey(key)
		defer clear(data)
		_, err = f.Write(data)
		closing := f.Close()
		if err != nil || closing != nil {
			return nil, errors.Join(err, closing)
		}
		if err = os.Link(f.Name(), file); err == nil {
			return key, nil
		}
		if !os.IsExist(err) {
			return nil, err
		}
	}
	f, err := os.OpenFile(file, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err = f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 || info.Size() > 4096 {
		return nil, errors.New("ADB identity file must be private")
	}
	data, err := io.ReadAll(io.LimitReader(f, 4097))
	defer clear(data)
	if err != nil {
		return nil, err
	}
	key, err := x509.ParsePKCS1PrivateKey(data)
	if err != nil || key.N.BitLen() != 2048 || key.E != 65537 {
		return nil, errors.New("invalid ADB identity")
	}
	return key, nil
}

// Android's fixed-size little-endian android_pubkey format (libcrypto_utils).
func adbPublicKey(pub *rsa.PublicKey) []byte {
	data := make([]byte, 524)
	le := binary.LittleEndian
	le.PutUint32(data, 64)
	word := new(big.Int).Lsh(big.NewInt(1), 32)
	inverse := new(big.Int).ModInverse(pub.N, word)
	le.PutUint32(data[4:], -uint32(inverse.Uint64()))
	rr := new(big.Int).Lsh(big.NewInt(1), 4096)
	rr.Mod(rr, pub.N)
	for i, n := range []*big.Int{pub.N, rr} {
		part := n.Bytes()
		for j, b := range part {
			data[8+256*i+len(part)-1-j] = b
		}
	}
	le.PutUint32(data[520:], uint32(pub.E))
	return []byte(base64.StdEncoding.EncodeToString(data) + " Atermius@Linux\x00")
}

func (w *adbWire) open(identity, service string) error {
	if err := w.send("CNXN", adbVersion, adbMaxPayload, []byte("host::\x00")); err != nil {
		return err
	}
	var key *rsa.PrivateKey
	for attempt := 0; ; attempt++ {
		m, err := w.packet()
		if err != nil {
			if attempt >= 2 {
				return errADBApproval
			}
			return err
		}
		if m.command == "STLS" {
			return errADBTLS
		}
		if m.command == "CNXN" {
			if m.a < adbVersion-1 || m.b < 4096 || !bytes.HasPrefix(m.data, []byte("device:")) {
				return errADBPacket
			}
			w.checksum = m.a == adbVersion-1
			w.maxData = min(m.b, 32<<10)
			break
		}
		if m.command != "AUTH" || m.a != 1 || m.b != 0 || len(m.data) != 20 {
			return errADBPacket
		}
		var reply []byte
		switch attempt {
		case 0:
			key, err = adbIdentity(identity)
			if err != nil {
				return err
			}
			// ADB supplies the digest, not a message to hash again.
			reply, err = rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA1, m.data)
			if err != nil {
				return err
			}
		case 1:
			reply = adbPublicKey(&key.PublicKey)
		default:
			return errADBApproval
		}
		if err = w.send("AUTH", uint32(2+attempt), 0, reply); err != nil {
			return err
		}
	}
	if err := w.send("OPEN", 1, 0, []byte(service+"\x00")); err != nil {
		return err
	}
	m, err := w.packet()
	if err != nil {
		return err
	}
	if m.command != "OKAY" || m.b != 1 || m.a == 0 || len(m.data) != 0 {
		return errors.New("Android refused the ADB display service")
	}
	w.peer = m.a
	return nil
}

func (w *adbWire) next() (string, error) {
	m, err := w.packet()
	if err != nil {
		return "", err
	}
	if m.a != w.peer || m.b != 1 {
		return "", errADBPacket
	}
	switch m.command {
	case "CLSE":
		return "", io.EOF
	case "WRTE":
		if len(w.pending) != 0 || len(m.data) == 0 {
			return "", errADBPacket
		}
		w.pending = m.data
	case "OKAY":
		if len(m.data) != 0 {
			return "", errADBPacket
		}
	default:
		return "", errADBPacket
	}
	return m.command, nil
}

func (w *adbWire) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	if len(w.pending) == 0 {
		command, err := w.next()
		if err != nil {
			return 0, err
		}
		if command != "WRTE" {
			return 0, errADBPacket
		}
	}
	n := copy(p, w.pending)
	w.pending = w.pending[n:]
	if len(w.pending) == 0 {
		return n, w.send("OKAY", 1, w.peer, nil)
	}
	return n, nil
}

func (w *adbWire) Write(p []byte) (int, error) {
	total := 0
	for len(p) > 0 {
		n := min(len(p), int(w.maxData))
		if n == 0 {
			return total, errADBPacket
		}
		if err := w.send("WRTE", 1, w.peer, p[:n]); err != nil {
			return total, err
		}
		for {
			command, err := w.next()
			if err != nil {
				return total, err
			}
			if command == "OKAY" {
				break
			}
		}
		p = p[n:]
		total += n
	}
	return total, nil
}
