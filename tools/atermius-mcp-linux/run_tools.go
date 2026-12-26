package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"strings"
	"sync"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type runArgs struct {
	sessionArgs
	Host     string   `json:"host,omitempty"`
	Hosts    []string `json:"hosts,omitempty"`
	HostKey  string   `json:"host_key,omitempty"`
	Command  string   `json:"command"`
	Stdin    string   `json:"stdin,omitempty"`
	Timeout  int      `json:"timeout_seconds,omitempty"`
	Wait     *int     `json:"wait_seconds,omitempty"`
	MaxChars int      `json:"max_output_chars,omitempty"`
}
type followArgs struct {
	RunID    string `json:"run_id"`
	Wait     *int   `json:"wait_seconds,omitempty"`
	MaxChars int    `json:"max_output_chars,omitempty"`
}
type openHost func(context.Context, loginArgs, string, cloudRecords) (loginResult, error)
type pendingLogin struct {
	done   chan struct{}
	result loginResult
	err    error
}

// Only pool implicit logins. An explicit ssh_login may have used a one-off
// password, or belong to another client. Never borrow it by name.
func (p *sessionPool) reuse(ctx context.Context, key string, login func() (loginResult, error)) (loginResult, error) {
	p.mu.Lock()
	for id, s := range p.items {
		if s.autoKey != key {
			continue
		}
		select {
		case <-s.ssh.Done():
			continue
		default:
		}
		s.lastUse = time.Now()
		p.mu.Unlock()
		return loginResult{ID: id, Host: s.settings.target.Host}, nil
	}
	if existing := p.connecting[key]; existing != nil {
		p.mu.Unlock()
		select {
		case <-ctx.Done():
			return loginResult{}, ctx.Err()
		case <-existing.done:
			return existing.result, existing.err
		}
	}
	pending := &pendingLogin{done: make(chan struct{})}
	p.connecting[key] = pending
	p.mu.Unlock()
	pending.result, pending.err = login()
	p.mu.Lock()
	if s := p.items[pending.result.ID]; s != nil {
		s.autoKey = key
	}
	delete(p.connecting, key)
	close(pending.done)
	p.mu.Unlock()
	return pending.result, pending.err
}

type runScope struct {
	mode     string
	records  cloudRecords
	identity string
}

func loadScope(ctx context.Context, mode string) (runScope, error) {
	scope := runScope{mode: mode, identity: mode}
	if mode != "account" {
		return scope, nil
	}
	account, err := storedCloudAccount()
	if err != nil {
		return scope, err
	}
	scope.identity = account.Server + "\x00" + account.AccountID + "\x00" + account.AccessToken
	scope.records, err = readCloudRecords(ctx, account)
	return scope, err
}

// Bind reuse to the current account, saved login, route and host key
// decisions. The digest stays in memory. No secrets enter tool results.
func (s runScope) key(host, policy string) string {
	h := sha256.New()
	enc := json.NewEncoder(h)
	enc.Encode([]string{s.identity, host, policy})
	if s.mode == "account" {
		prefix := strings.SplitN(host, "/", 2)[0] + "/"
		record := s.records[host]
		enc.Encode(record)
		ssh, _ := hostForProtocol(record, "ssh")
		group := s.records[prefix+stringField(ssh, "group_id")]
		enc.Encode(group)
		enc.Encode(s.records[prefix+stringField(ssh, "credential_id")])
		enc.Encode(s.records[prefix+stringField(group, "default_credential_id")])
		for _, id := range sortedKeys(s.records) {
			row := s.records[id]
			if row["type"] == "knownHost" && stringField(row, "host") == stringField(record, "address") && (strings.HasPrefix(id, prefix) || row[ownAuthorField] == true) {
				enc.Encode(id)
				enc.Encode(row)
			}
		}
	}
	return fmt.Sprintf("%x", h.Sum(nil))
}

func registerRuns(srv *mcp.Server, p *sessionPool, mode func() string, open openHost, resolve func(string) (settings, error), host map[string]any, policy any, id map[string]any) {
	options := map[string]any{
		"host_key":         policy,
		"command":          map[string]any{"type": "string", "minLength": 1, "maxLength": 100000},
		"stdin":            map[string]any{"type": "string", "maxLength": 262144},
		"timeout_seconds":  intParam(1, 3600, 120),
		"wait_seconds":     intParam(0, 100, 30),
		"max_output_chars": intParam(1000, 200000, 30000),
	}
	props := maps.Clone(options)
	props["host"], props["session_id"] = host, id
	single := tool("ssh_run", "Execute on exactly one host (saved name, address, full ID or configured SSH alias) or session_id. Reuses an authenticated connection. Returns stdout, stderr, merged output and exit_code. If running, continue with ssh_run_output or stop with ssh_run_kill. Never retry automatically.", props, "command")
	single.Annotations = &mcp.ToolAnnotations{}
	start := func(ctx context.Context, in runArgs, scope runScope) (map[string]any, error) {
		if (in.ID == "") == (in.Host == "") {
			return nil, errors.New("give exactly one of host or session_id")
		}
		if len(in.Command) > 100000 || strings.ContainsRune(in.Command, 0) {
			return nil, errors.New("invalid command or more than 100000 bytes")
		}
		var notice string
		if in.ID == "" {
			key := scope.key(in.Host, in.HostKey)
			login, err := p.reuse(ctx, key, func() (loginResult, error) {
				return open(ctx, loginArgs{Host: in.Host, HostKey: in.HostKey}, scope.mode, scope.records)
			})
			if err != nil {
				return nil, err
			}
			in.ID, notice = login.ID, login.HostKeyNotice
		} else if _, err := resolve(in.ID); err != nil {
			return nil, err
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		r, err := p.startRun(in.ID, in)
		if err != nil {
			return nil, err
		}
		wait := 30
		if in.Wait != nil {
			wait = *in.Wait
		}
		result, err := r.wait(ctx, wait, in.MaxChars)
		if err != nil {
			r.cancel()
			return nil, err
		}
		if notice != "" {
			result["host_key_notice"] = notice
		}
		return result, nil
	}
	mcp.AddTool(srv, single, func(ctx context.Context, _ *mcp.CallToolRequest, in runArgs) (*mcp.CallToolResult, map[string]any, error) {
		var scope runScope
		if in.Host != "" {
			var err error
			scope, err = loadScope(ctx, mode())
			if err != nil {
				return nil, nil, err
			}
			if scope.mode == "account" {
				in.Host, err = scope.records.sshHostKey(in.Host)
				if err != nil {
					return nil, nil, err
				}
			}
		}
		result, err := start(ctx, in, scope)
		return nil, result, err
	})
	manyProps := maps.Clone(options)
	manyProps["hosts"] = map[string]any{"type": "array", "minItems": 1, "maxItems": 8, "items": host}
	many := tool("ssh_run_many", "Run a command on 1–8 distinct SSH hosts in parallel. Check each entry of results in input order for an error, exit_code or run_id. Never retry a batch automatically.", manyProps, "hosts", "command")
	many.Annotations = &mcp.ToolAnnotations{}
	mcp.AddTool(srv, many, func(ctx context.Context, _ *mcp.CallToolRequest, in runArgs) (*mcp.CallToolResult, map[string]any, error) {
		scope, err := loadScope(ctx, mode())
		if err != nil {
			return nil, nil, err
		}
		rows := make([]map[string]any, len(in.Hosts))
		seen := map[string]bool{}
		var wg sync.WaitGroup
		for i, ref := range in.Hosts {
			key := ref
			if scope.mode == "account" {
				resolved, e := scope.records.sshHostKey(ref)
				if e != nil {
					rows[i] = map[string]any{"host": ref, "error": "host_unavailable", "message": e.Error()}
					continue
				}
				key = resolved
			}
			if seen[key] {
				rows[i] = map[string]any{"host": ref, "error": "duplicate_host"}
				continue
			}
			seen[key] = true
			copy := in
			copy.Host = key
			wg.Go(func() {
				row, e := start(ctx, copy, scope)
				if e != nil {
					row = map[string]any{"error": "operation_failed", "message": e.Error()}
				}
				row["host"] = ref
				rows[i] = row
			})
		}
		wg.Wait()
		if ctx.Err() != nil {
			for _, row := range rows {
				if runID, ok := row["run_id"].(string); ok {
					p.mu.Lock()
					if r := p.runs[runID]; r != nil {
						r.cancel()
					}
					p.mu.Unlock()
				}
			}
			return nil, nil, ctx.Err()
		}
		return nil, map[string]any{"results": rows}, nil
	})
	for _, kill := range []bool{false, true} {
		follow := tool("ssh_run_output", "Wait for completion or wait_seconds, then consume new output. Results expire after ten minutes. missed_chars counts discarded text.", map[string]any{"run_id": id, "wait_seconds": intParam(0, 100, 15), "max_output_chars": options["max_output_chars"]}, "run_id")
		follow.Annotations.IdempotentHint = false
		if kill {
			follow = tool("ssh_run_kill", "Stop one SSH channel, leaving the session open. Returns remaining output. Detached remote processes can survive channel closure.", map[string]any{"run_id": id}, "run_id")
			follow.Annotations = &mcp.ToolAnnotations{}
		}
		mcp.AddTool(srv, follow, func(ctx context.Context, _ *mcp.CallToolRequest, in followArgs) (*mcp.CallToolResult, map[string]any, error) {
			p.mu.Lock()
			p.pruneRunsLocked()
			r := p.runs[in.RunID]
			p.mu.Unlock()
			if r == nil {
				return nil, nil, errors.New("unknown or expired run_id")
			}
			if _, err := resolve(r.session); err != nil {
				return nil, nil, err
			}
			wait := 15
			if in.Wait != nil {
				wait = *in.Wait
			}
			stopped := false
			if kill {
				wait = 5
				select {
				case <-r.done:
				default:
					stopped = true
					r.cancel()
				}
			}
			result, err := r.wait(ctx, wait, in.MaxChars)
			if err == nil && kill {
				result["stopped"] = stopped
			}
			return nil, result, err
		})
	}
}
