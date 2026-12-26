package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	desktopMCPPath    = "/desktop/mcp"
	defaultDesktopURL = "http://127.0.0.1:8765/mcp"
	desktopInputLimit = 1 << 20
	desktopReplyLimit = 9 << 20 // 6 MiB frame in base64 plus the JSON envelope
)

type desktopConfig struct {
	URL       string `yaml:"url,omitempty"`
	TokenFile string `yaml:"token_file"`
}

func desktopEndpoint(address string) (*url.URL, error) {
	if address == "" {
		address = defaultDesktopURL
	}
	u, err := url.Parse(address)
	if err != nil || u.Scheme != "http" || u.User != nil || u.RawQuery != "" || u.ForceQuery ||
		u.Fragment != "" || u.RawPath != "" || u.Path != "/mcp" {
		return nil, errors.New("desktop MCP URL must be http://<loopback IP>:<port>/mcp")
	}
	host := u.Hostname()
	if strings.EqualFold(host, "localhost") {
		host = "127.0.0.1"
	}
	ip, err := netip.ParseAddr(host)
	port, portErr := strconv.ParseUint(u.Port(), 10, 16)
	if err != nil || !ip.Unmap().IsLoopback() || ip.Zone() != "" || portErr != nil || port == 0 {
		return nil, errors.New("desktop MCP URL requires a loopback address and an explicit port")
	}
	u.Host = net.JoinHostPort(ip.String(), u.Port())
	return u, nil
}

func validDesktopToken(token string) bool {
	decoded, err := base64.RawURLEncoding.DecodeString(token)
	return len(token) == 43 && err == nil && len(decoded) == 32
}

func readDesktopToken(path string) (string, error) {
	file, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", errors.New("cannot read the desktop MCP token file")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 || info.Size() > 256 {
		return "", errors.New("desktop MCP token file must be a private regular file")
	}
	data, err := io.ReadAll(io.LimitReader(file, 257))
	if err != nil {
		return "", errors.New("cannot read the desktop MCP token file")
	}
	var saved struct {
		Version int    `json:"v"`
		Token   string `json:"token"`
	}
	if len(data) > 256 || json.Unmarshal(data, &saved) != nil || saved.Version != 1 || !validDesktopToken(saved.Token) {
		return "", errors.New("invalid desktop MCP token file")
	}
	return saved.Token, nil
}

type desktopBridge struct {
	endpoint *url.URL
	client   *http.Client
	token    func() (string, error)
}

func newDesktopBridge(endpoint *url.URL, tokenFile, envToken string) *desktopBridge {
	return &desktopBridge{endpoint: endpoint, client: &http.Client{
		Transport: &http.Transport{
			DialContext:           (&net.Dialer{Timeout: 5 * time.Second}).DialContext,
			MaxIdleConnsPerHost:   8,
			IdleConnTimeout:       30 * time.Second,
			ResponseHeaderTimeout: 150 * time.Second,
		},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}, token: func() (string, error) {
		if tokenFile != "" {
			return readDesktopToken(tokenFile)
		}
		return envToken, nil
	}}
}

var desktopRequestHeaders = []string{"Accept", "Content-Type", "Mcp-Protocol-Version", "Mcp-Method", "Mcp-Name", "Mcp-Session-Id"}

func (b *desktopBridge) request(ctx context.Context, method string, headers http.Header, body io.Reader) (*http.Response, error) {
	token, err := b.token()
	if err != nil {
		return nil, err
	}
	request, err := http.NewRequestWithContext(ctx, method, b.endpoint.String(), body)
	if err != nil {
		return nil, err
	}
	for _, name := range desktopRequestHeaders {
		for _, value := range headers.Values(name) {
			request.Header.Add(name, value)
		}
	}
	request.Header.Set("Authorization", "Bearer "+token)
	response, err := b.client.Do(request)
	if err != nil {
		return nil, errors.New("desktop MCP is unavailable")
	}
	if response.StatusCode >= 300 && response.StatusCode < 400 {
		response.Body.Close()
		return nil, errors.New("desktop MCP returned an unexpected redirect")
	}
	return response, nil
}

func (b *desktopBridge) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.ContentLength > desktopInputLimit {
		http.Error(w, "desktop MCP request too large", http.StatusRequestEntityTooLarge)
		return
	}
	var body io.Reader
	if r.Method == http.MethodPost {
		content, err := io.ReadAll(http.MaxBytesReader(w, r.Body, desktopInputLimit))
		if err != nil {
			http.Error(w, "invalid or oversized MCP request", http.StatusBadRequest)
			return
		}
		body = bytes.NewReader(content)
	}
	response, err := b.request(r.Context(), r.Method, r.Header, body)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	for _, name := range []string{"Content-Type", "Mcp-Session-Id", "Mcp-Protocol-Version", "Allow", "Retry-After"} {
		for _, value := range response.Header.Values(name) {
			w.Header().Add(name, value)
		}
	}
	w.WriteHeader(response.StatusCode)
	_, _ = io.Copy(w, response.Body)
}

type desktopMessage struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id"`
	Method  string          `json:"method"`
	Params  struct {
		Name string `json:"name"`
		URI  string `json:"uri"`
		Meta struct {
			Version string `json:"io.modelcontextprotocol/protocolVersion"`
		} `json:"_meta"`
	} `json:"params"`
}

func sameDesktopID(request, response json.RawMessage) bool {
	if bytes.Equal(request, response) {
		return true
	}
	var sent, received string
	return len(request) > 0 && request[0] == '"' && len(response) > 0 && response[0] == '"' &&
		json.Unmarshal(request, &sent) == nil && json.Unmarshal(response, &received) == nil && sent == received
}

func desktopStdio(ctx context.Context, b *desktopBridge, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var done sync.WaitGroup
	var lock sync.Mutex
	version, session := "2025-11-25", ""
	var outputErr error
	write := func(data []byte) {
		lock.Lock()
		defer lock.Unlock()
		if outputErr == nil {
			_, outputErr = out.Write(append(data, '\n'))
		}
	}
	replyError := func(id json.RawMessage, code int, message string) {
		data, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": id, "error": map[string]any{"code": code, "message": message}})
		write(data)
	}
	call := func(message desktopMessage, line []byte) {
		lock.Lock()
		requestVersion, sessionID := version, session
		lock.Unlock()
		if message.Params.Meta.Version != "" {
			requestVersion = message.Params.Meta.Version
		}
		headers := http.Header{"Accept": {"application/json, text/event-stream"}, "Content-Type": {"application/json"}}
		headers.Set("Mcp-Protocol-Version", requestVersion)
		if sessionID != "" {
			headers.Set("Mcp-Session-Id", sessionID)
		}
		if message.Params.Meta.Version != "" {
			headers.Set("Mcp-Method", message.Method)
			if name := message.Params.Name; name != "" {
				headers.Set("Mcp-Name", name)
			} else if uri := message.Params.URI; uri != "" {
				headers.Set("Mcp-Name", uri)
			}
		}
		requestCtx, stop := context.WithTimeout(ctx, 150*time.Second)
		defer stop()
		response, err := b.request(requestCtx, http.MethodPost, headers, bytes.NewReader(line))
		if err != nil {
			if message.ID != nil {
				replyError(message.ID, -32603, err.Error())
			}
			return
		}
		defer response.Body.Close()
		data, err := io.ReadAll(io.LimitReader(response.Body, desktopReplyLimit+1))
		if message.ID == nil {
			return
		}
		var result struct {
			ID     json.RawMessage `json:"id"`
			Result struct {
				ProtocolVersion string `json:"protocolVersion"`
			} `json:"result"`
		}
		if err != nil || len(data) > desktopReplyLimit || json.Unmarshal(data, &result) != nil || !sameDesktopID(message.ID, result.ID) {
			replyError(message.ID, -32603, fmt.Sprintf("desktop MCP returned HTTP %d without a matching JSON-RPC reply", response.StatusCode))
			return
		}
		if message.Method == "initialize" && result.Result.ProtocolVersion != "" {
			lock.Lock()
			version, session = result.Result.ProtocolVersion, response.Header.Get("Mcp-Session-Id")
			lock.Unlock()
		}
		var compact bytes.Buffer
		if err := json.Compact(&compact, data); err == nil {
			write(compact.Bytes())
		}
	}
	scanner := bufio.NewScanner(in)
	scanner.Buffer(make([]byte, 16<<10), desktopInputLimit)
	slots, notifications := make(chan struct{}, 32), make(chan struct{}, 8)
	for scanner.Scan() {
		var message desktopMessage
		if !json.Valid(scanner.Bytes()) {
			replyError(nil, -32700, "Invalid JSON.")
			continue
		}
		if json.Unmarshal(scanner.Bytes(), &message) != nil || message.JSONRPC != "2.0" || message.Method == "" {
			replyError(nil, -32600, "Invalid JSON-RPC request.")
			continue
		}
		if message.ID == nil && !strings.HasPrefix(message.Method, "notifications/") {
			replyError(nil, -32600, "Requests require an ID.")
			continue
		}
		capacity := slots
		if message.ID == nil {
			capacity = notifications
		}
		select {
		case capacity <- struct{}{}:
			line := bytes.Clone(scanner.Bytes())
			done.Add(1)
			go func() {
				defer done.Done()
				defer func() { <-capacity }()
				call(message, line)
			}()
		default:
			if message.ID != nil {
				replyError(message.ID, -32603, "Desktop MCP bridge has too many pending requests.")
			}
		}
	}
	cancel()
	done.Wait()
	return errors.Join(scanner.Err(), outputErr)
}

func bridgeCommand(args []string) error {
	flags := flag.NewFlagSet("bridge", flag.ContinueOnError)
	address := flags.String("url", os.Getenv("ATERMIUS_MCP_URL"), "local Atermius GUI MCP URL")
	tokenFile := flags.String("token-file", "", "private Atermius GUI mcp-token-v1.json")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if flags.NArg() != 0 {
		return errors.New("unexpected positional arguments")
	}
	endpoint, err := desktopEndpoint(*address)
	if err != nil {
		return err
	}
	envToken := os.Getenv("ATERMIUS_MCP_TOKEN")
	if *tokenFile == "" && !validDesktopToken(envToken) {
		return errors.New("provide --token-file or the GUI access token in ATERMIUS_MCP_TOKEN")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	unblock := context.AfterFunc(ctx, func() { _ = os.Stdin.Close() })
	defer unblock()
	bridge := newDesktopBridge(endpoint, *tokenFile, envToken)
	defer bridge.client.CloseIdleConnections()
	err = desktopStdio(ctx, bridge, os.Stdin, os.Stdout)
	if ctx.Err() != nil {
		return nil
	}
	return err
}
