// Package remoteaccess implements the target role of Atermius Remote Access
// (docs/REMOTE-ACCESS-DESIGN.md, protocol/REMOTE-ACCESS-PROTOCOL.md) for the
// headless Linux tool: the control socket, signed adverts, the link
// handshake with the device PIN (SRP-6a over Argon2id) or a local allow
// list, the frame cipher, the channel multiplexer and the egress.tcp
// handler. It also contains the requester side of the handshake so the
// tool can dial through another device of the account.
package remoteaccess

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"
	"unicode/utf8"
)

var (
	b64uChars   = regexp.MustCompile(`^[A-Za-z0-9_-]*$`)
	uuidPattern = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
	tsPattern   = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$`)
	codePattern = regexp.MustCompile(`^[A-Z_]{1,64}$`)
	ticketChars = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)
)

var errProtocol = &Error{Code: CodeProtocolError}

// B64u encodes base64url without padding (protocol §1).
func B64u(data []byte) string { return base64.RawURLEncoding.EncodeToString(data) }

// DecodeB64u decodes canonical unpadded base64url. With n >= 0 the value
// must decode to exactly n bytes.
func DecodeB64u(value string, n int) ([]byte, bool) {
	if !b64uChars.MatchString(value) || len(value)%4 == 1 {
		return nil, false
	}
	data, err := base64.RawURLEncoding.DecodeString(value)
	if err != nil || (n >= 0 && len(data) != n) || B64u(data) != value {
		return nil, false
	}
	return data, true
}

// IsUUID reports a lowercase canonical UUID.
func IsUUID(value string) bool { return uuidPattern.MatchString(value) }

func uuidBytes(value string) ([]byte, error) {
	if !IsUUID(value) {
		return nil, errProtocol
	}
	return hex.DecodeString(strings.ReplaceAll(value, "-", ""))
}

// NewUUID returns a random v4 UUID.
func NewUUID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	h := hex.EncodeToString(b[:])
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:32]
}

func randomBytes(n int) []byte {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return b
}

// Timestamp formats the protocol `ts` (RFC 3339 UTC, seconds, Z).
func Timestamp(t time.Time) string { return t.UTC().Format("2006-01-02T15:04:05Z") }

// ParseTimestamp parses a strict protocol `ts`.
func ParseTimestamp(value string) (time.Time, bool) {
	if !tsPattern.MatchString(value) {
		return time.Time{}, false
	}
	t, err := time.Parse("2006-01-02T15:04:05Z", value)
	if err != nil || Timestamp(t) != value {
		return time.Time{}, false
	}
	return t, true
}

func wipe(b []byte) {
	for i := range b {
		b[i] = 0
	}
}

// JCS encodes value as RFC 8785 canonical JSON. Supported values: maps with
// string keys, slices, strings, booleans, nil, integers and json.Number
// holding an integer. Floats are refused: the protocol has none.
func JCS(value any) ([]byte, error) {
	var out bytes.Buffer
	if err := writeJCS(&out, value); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

func writeJCS(out *bytes.Buffer, value any) error {
	switch v := value.(type) {
	case nil:
		out.WriteString("null")
	case bool:
		if v {
			out.WriteString("true")
		} else {
			out.WriteString("false")
		}
	case string:
		return writeJCSString(out, v)
	case int:
		out.WriteString(strconv.FormatInt(int64(v), 10))
	case int64:
		out.WriteString(strconv.FormatInt(v, 10))
	case uint32:
		out.WriteString(strconv.FormatUint(uint64(v), 10))
	case json.Number:
		n, err := strconv.ParseInt(string(v), 10, 64)
		if err != nil || strconv.FormatInt(n, 10) != string(v) || n > 1<<53-1 || n < -(1<<53-1) {
			return errors.New("jcs: non-integer number")
		}
		out.WriteString(string(v))
	case []string:
		out.WriteByte('[')
		for i, item := range v {
			if i > 0 {
				out.WriteByte(',')
			}
			if err := writeJCSString(out, item); err != nil {
				return err
			}
		}
		out.WriteByte(']')
	case []any:
		out.WriteByte('[')
		for i, item := range v {
			if i > 0 {
				out.WriteByte(',')
			}
			if err := writeJCS(out, item); err != nil {
				return err
			}
		}
		out.WriteByte(']')
	case []map[string]any:
		out.WriteByte('[')
		for i, item := range v {
			if i > 0 {
				out.WriteByte(',')
			}
			if err := writeJCS(out, item); err != nil {
				return err
			}
		}
		out.WriteByte(']')
	case map[string]any:
		keys := make([]string, 0, len(v))
		for key := range v {
			keys = append(keys, key)
		}
		// RFC 8785 sorts by UTF-16 code units.
		sort.Slice(keys, func(i, j int) bool { return utf16Less(keys[i], keys[j]) })
		out.WriteByte('{')
		for i, key := range keys {
			if i > 0 {
				out.WriteByte(',')
			}
			if err := writeJCSString(out, key); err != nil {
				return err
			}
			out.WriteByte(':')
			if err := writeJCS(out, v[key]); err != nil {
				return err
			}
		}
		out.WriteByte('}')
	default:
		return fmt.Errorf("jcs: unsupported %T", value)
	}
	return nil
}

func utf16Less(a, b string) bool {
	ua, ub := utf16.Encode([]rune(a)), utf16.Encode([]rune(b))
	for i := 0; i < len(ua) && i < len(ub); i++ {
		if ua[i] != ub[i] {
			return ua[i] < ub[i]
		}
	}
	return len(ua) < len(ub)
}

func writeJCSString(out *bytes.Buffer, s string) error {
	if !utf8.ValidString(s) {
		return errors.New("jcs: invalid UTF-8")
	}
	out.WriteByte('"')
	for _, r := range s {
		switch r {
		case '"':
			out.WriteString(`\"`)
		case '\\':
			out.WriteString(`\\`)
		case '\b':
			out.WriteString(`\b`)
		case '\f':
			out.WriteString(`\f`)
		case '\n':
			out.WriteString(`\n`)
		case '\r':
			out.WriteString(`\r`)
		case '\t':
			out.WriteString(`\t`)
		default:
			if r < 0x20 {
				fmt.Fprintf(out, `\u%04x`, r)
			} else {
				out.WriteRune(r)
			}
		}
	}
	out.WriteByte('"')
	return nil
}

// decodeJSONObject decodes one JSON object, numbers as json.Number.
func decodeJSONObject(body []byte) (map[string]any, error) {
	decoder := json.NewDecoder(bytes.NewReader(body))
	decoder.UseNumber()
	var value map[string]any
	if err := decoder.Decode(&value); err != nil || value == nil {
		return nil, errProtocol
	}
	if decoder.More() {
		return nil, errProtocol
	}
	if _, err := decoder.Token(); err == nil {
		return nil, errProtocol
	}
	return value, nil
}

// decodeCanonical decodes a handshake body that must be the JCS form of a
// JSON object with a string `msg` (protocol §10).
func decodeCanonical(body []byte) (map[string]any, error) {
	if len(body) == 0 || len(body) > maxHelloBody {
		return nil, errProtocol
	}
	value, err := decodeJSONObject(body)
	if err != nil {
		return nil, errProtocol
	}
	canonical, err := JCS(value)
	if err != nil || !bytes.Equal(canonical, body) {
		return nil, errProtocol
	}
	if _, ok := value["msg"].(string); !ok {
		return nil, errProtocol
	}
	return value, nil
}

func fieldsExactly(m map[string]any, required []string, optional ...string) bool {
	for key := range m {
		found := false
		for _, name := range required {
			if name == key {
				found = true
				break
			}
		}
		for _, name := range optional {
			if name == key {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	for _, name := range required {
		if _, ok := m[name]; !ok {
			return false
		}
	}
	return true
}

func intField(value any, min, max int64) (int64, bool) {
	switch v := value.(type) {
	case json.Number:
		n, err := strconv.ParseInt(string(v), 10, 64)
		if err != nil || strconv.FormatInt(n, 10) != string(v) || n < min || n > max {
			return 0, false
		}
		return n, true
	case int:
		return int64(v), int64(v) >= min && int64(v) <= max
	case int64:
		return v, v >= min && v <= max
	case float64:
		n := int64(v)
		return n, float64(n) == v && n >= min && n <= max
	}
	return 0, false
}

func stringField(m map[string]any, key string) string {
	value, _ := m[key].(string)
	return value
}
