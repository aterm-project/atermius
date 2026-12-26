package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"io"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
)

type bearerTransport struct {
	token string
	base  http.RoundTripper
}

func (t bearerTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	r := req.Clone(req.Context())
	r.Header.Set("Authorization", "Bearer "+t.token)
	return t.base.RoundTrip(r)
}

func publicStatus(s accountSession) map[string]any {
	if s.AccessToken == "" {
		return map[string]any{"signed_in": false, "next_step": "atermius-mcp-linux account login --server URL --json"}
	}
	return map[string]any{"signed_in": true, "server": s.Server, "account_id": s.AccountID, "username": s.Username,
		"expires_at": s.ExpiresAt, "workspace_access": s.Access != nil}
}

func registerAccountStatus(srv *mcp.Server) {
	mcp.AddTool(srv, tool("account_status", "Check the CLI account session and workspace access. Device approval is requested locally with account login --json. No session secret or Vault key is returned.", map[string]any{}),
		func(ctx context.Context, _ *mcp.CallToolRequest, _ struct{}) (*mcp.CallToolResult, map[string]any, error) {
			session, err := storedCloudAccount()
			if errors.Is(err, os.ErrNotExist) {
				return nil, publicStatus(accountSession{}), nil
			}
			if err != nil {
				return nil, nil, err
			}
			var current accountSession
			reply, err := callAccountAPI(ctx, session.Server, "GET", "/session", session.AccessToken, nil, &current)
			if err != nil {
				return nil, nil, err
			}
			if reply.status == http.StatusUnauthorized {
				return nil, publicStatus(accountSession{}), nil
			}
			if reply.status != http.StatusOK {
				return nil, nil, fmt.Errorf("account status failed (HTTP %d)", reply.status)
			}
			session.Username = current.Username
			return nil, publicStatus(session), nil
		})
}

// call goes through the actual daemon so separate CLI invocations share
// sessions and enforce exactly the same schemas and transfer restrictions.
func callCommand(args []string, in io.Reader, out io.Writer) error {
	def, err := defaultConfigPath()
	if err != nil {
		return err
	}
	fs := flag.NewFlagSet("call", flag.ContinueOnError)
	path := fs.String("config", def, "YAML file of the running HTTP MCP service")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if fs.NArg() != 1 {
		return errors.New("call [--config path] TOOL expects one JSON object on stdin")
	}
	if _, err := os.Stat(*path); err != nil {
		return err
	}
	data, err := io.ReadAll(io.LimitReader(in, (1<<20)+1))
	if err != nil {
		return err
	}
	if len(data) == 0 {
		data = []byte("{}")
	}
	var arguments map[string]json.RawMessage
	if len(data) > 1<<20 || json.Unmarshal(data, &arguments) != nil || arguments == nil {
		return errors.New("supply one JSON object up to 1 MiB on stdin")
	}
	cfg, err := loadDaemonConfig(*path)
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	transport := &mcp.StreamableClientTransport{Endpoint: daemonURL(cfg), DisableStandaloneSSE: true, MaxRetries: -1, HTTPClient: &http.Client{
		Timeout: 6 * time.Minute, Transport: bearerTransport{cfg.Token, http.DefaultTransport},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
	client, err := mcp.NewClient(&mcp.Implementation{Name: name + "-cli", Version: version}, nil).Connect(ctx, transport, nil)
	if err != nil {
		return err
	}
	defer client.Close()
	result, err := client.CallTool(ctx, &mcp.CallToolParams{Name: fs.Arg(0), Arguments: arguments})
	if err != nil {
		return err
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return err
	}
	if result.IsError {
		return errors.New("tool returned an error; see the MCP result on stdout")
	}
	return nil
}
