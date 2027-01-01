package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func daemonURL(c daemonConfig) string {
	scheme := "http"
	if c.Cert != "" {
		scheme = "https"
	}
	address := c.Listen
	host, port, err := net.SplitHostPort(address)
	if err == nil && (host == "" || net.ParseIP(host).IsUnspecified()) {
		address = net.JoinHostPort("localhost", port)
	}
	return scheme + "://" + address + "/mcp"
}

func httpHandler(c daemonConfig, pool *sessionPool) http.Handler {
	pool.localADBSerial = c.LocalADBSerial
	server := newServer(nil, c.Hosts, pool, c.LocalTransferRoot)
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
		Stateless: true, JSONResponse: true, MaxRequestBodyBytes: 1 << 20,
	})
	var desktop *desktopBridge
	if c.DesktopMCP != nil {
		if endpoint, err := desktopEndpoint(c.DesktopMCP.URL); err == nil {
			desktop = newDesktopBridge(endpoint, c.DesktopMCP.TokenFile, "")
		}
	}
	routes := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == desktopMCPPath {
			desktop.ServeHTTP(w, r)
			return
		}
		handler.ServeHTTP(w, r)
	})
	want := sha256.Sum256([]byte(c.Token))
	protected := http.NewCrossOriginProtection().Handler(routes)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/mcp" && (r.URL.Path != desktopMCPPath || desktop == nil) {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		headers := r.Header.Values("Authorization")
		if len(headers) == 1 {
			scheme, value, ok := strings.Cut(headers[0], " ")
			got := sha256.Sum256([]byte(value))
			if ok && strings.EqualFold(scheme, "Bearer") && value != "" && subtle.ConstantTimeCompare(want[:], got[:]) == 1 {
				if origins := r.Header.Values("Origin"); len(origins) > 0 {
					scheme := "http"
					if r.TLS != nil {
						scheme = "https"
					}
					if len(origins) != 1 || !strings.EqualFold(origins[0], scheme+"://"+r.Host) {
						http.Error(w, "untrusted origin", http.StatusForbidden)
						return
					}
				}
				protected.ServeHTTP(w, r)
				return
			}
		}
		w.Header().Set("WWW-Authenticate", `Bearer realm="atermius-mcp-linux"`)
		http.Error(w, "Bearer authentication required", http.StatusUnauthorized)
	})
}

func serveHTTP(ctx context.Context, c daemonConfig, path string) error {
	ln, err := net.Listen("tcp", c.Listen)
	if err != nil {
		return err
	}
	defer ln.Close()
	pool := newSessionPool()
	defer pool.close()
	server := &http.Server{Handler: httpHandler(c, pool), ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 35 * time.Second, IdleTimeout: 90 * time.Second,
		MaxHeaderBytes: 32 << 10, BaseContext: func(net.Listener) context.Context { return ctx }}
	stop := context.AfterFunc(ctx, func() { _ = server.Close() })
	defer stop()
	fmt.Fprintf(os.Stderr, "MCP endpoint %s (config %s)\n", daemonURL(c), path)
	if c.Cert != "" {
		err = server.ServeTLS(ln, c.Cert, c.Key)
	} else {
		err = server.Serve(ln)
	}
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

func daemonCommand(action string, args []string) error {
	def, err := defaultConfigPath()
	if err != nil {
		return err
	}
	flags := flag.NewFlagSet(action, flag.ContinueOnError)
	path := flags.String("config", def, "YAML configuration path")
	var output, format string
	var desktop bool
	if action == "http-config" {
		flags.StringVar(&format, "format", "json", "agent configuration format: json or toml")
		flags.StringVar(&output, "output", "", "save the agent configuration including its Bearer token to a new private file")
		flags.BoolVar(&desktop, "desktop", false, "generate configuration for the GUI MCP endpoint")
	}
	if err = flags.Parse(args); err != nil {
		return err
	}
	if flags.NArg() != 0 {
		return errors.New("unexpected positional arguments")
	}
	c, err := loadDaemonConfig(*path)
	if err != nil {
		return fmt.Errorf("configuration %s: %w", *path, err)
	}
	if action == "http-config" {
		endpointURL, entryName := daemonURL(c), name
		if desktop {
			if c.DesktopMCP == nil {
				return errors.New("configure desktop_mcp before generating a desktop endpoint entry")
			}
			endpointURL = strings.TrimSuffix(endpointURL, "/mcp") + desktopMCPPath
			entryName += "-desktop"
		}
		if format == "toml" {
			endpoint, _ := json.Marshal(endpointURL)
			authorization, _ := json.Marshal("Bearer " + c.Token)
			data := fmt.Sprintf("[mcp_servers.%s]\nurl = %s\nhttp_headers = { Authorization = %s }\n", entryName, endpoint, authorization)
			return publishConfig(output, []byte(data), os.Stdout)
		}
		if format != "json" {
			return errors.New("format must be json or toml")
		}
		entry := map[string]any{"type": "http", "url": endpointURL, "headers": map[string]string{"Authorization": "Bearer " + c.Token}}
		data, err := json.MarshalIndent(map[string]any{"mcpServers": map[string]any{entryName: entry}}, "", "  ")
		if err != nil {
			return err
		}
		return publishConfig(output, append(data, '\n'), os.Stdout)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return serveHTTP(ctx, c, *path)
}
