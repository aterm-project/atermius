package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"sort"
	"strings"
	"sync"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// helpGroups orders the tools the way an agent meets them. A tool belongs
// to the first group that claims its name.
var helpGroups = []struct {
	key, about string
	names      []string // exact tool names
	prefixes   []string
}{
	{key: "help", about: "Look up what this server can do.", names: []string{"help"}},
	{key: "sessions", about: "Find a host, log in, check and close the SSH session. The other SSH and SFTP tools take the session_id that ssh_login returns.",
		names: []string{"account_status", "hosts_list", "host_get", "ssh_login", "ssh_logout", "ssh_check"}},
	{key: "interactive", about: "Open a saved Host with host_connect. Read or write its SSH or Telnet terminal, or capture and control its RDP or VNC desktop. Close the session when finished.", names: []string{"host_connect", "session_close", "sessions_list"}, prefixes: []string{"desktop_", "terminal_"}},
	{key: "commands", about: "Run commands and read system state over an SSH session.", prefixes: []string{"ssh_"}},
	{key: "files", about: "Read, write and move files over an SSH session.", prefixes: []string{"sftp_", "scp_"}},
	{key: "team", about: "Organizations, team Vaults and copying chosen hosts between Vaults. team_vault_create makes an empty Vault owned by " +
		"this account and attaches it to an organization; no member can open it until the user grants a team or member and confirms their " +
		"device in an Atermius app, which no tool does. host_copy_preview shows exactly which records host_copy would create (the chosen hosts, " +
		"their jump hosts, groups, credentials and trusted host keys), what already exists and what conflicts; host_copy takes its plan_digest. " +
		"Source records are never changed or removed. Running a copy again skips what it already copied.",
		names: []string{"org_list", "org_get", "team_vault_create", "team_vault_status", "host_copy_preview", "host_copy"}},
	{key: "vault", about: "Read and edit what the Atermius account saves for all its devices: hosts, groups, credentials, snippets, trusted host keys and the recycle bin.",
		prefixes: []string{"vault_", "host_", "group_", "credential_", "snippet_", "known_host_", "recycle_bin_", "record_"}},
	{key: "protocols", about: "A saved host is one machine. It can offer SSH, RDP, VNC and Telnet at its address at the same time, " +
		"each protocol with its own port and login; ports do not tell machines apart. One protocol is the default: the host's top-level " +
		"port, username and login, what a plain connection uses and what host_update changes. hosts_list, vault_records and the host_* " +
		"results show default_protocol and protocols (protocol, port, username; never a password). ssh_login, SFTP and known_host_trust " +
		"use a host's SSH protocol whatever its default. host_protocol_set adds or changes one protocol (make_default switches the default), " +
		"host_protocol_remove removes one, and host_merge joins hosts with the same address into one; host_create names the hosts already " +
		"saved at the same address.",
		names: []string{"host_protocol_set", "host_protocol_remove", "host_merge"}},
	{key: "other", about: "Other tools."},
}

func helpGroupOf(tool string) string {
	for _, group := range helpGroups {
		for _, exact := range group.names {
			if tool == exact {
				return group.key
			}
		}
	}
	for _, group := range helpGroups {
		for _, prefix := range group.prefixes {
			if strings.HasPrefix(tool, prefix) {
				return group.key
			}
		}
	}
	return "other"
}

// listServerTools returns the tools srv offers, read the way a client reads
// them, so help never describes a tool or parameter the server lacks.
func listServerTools(ctx context.Context, srv *mcp.Server) ([]*mcp.Tool, error) {
	clientSide, serverSide := mcp.NewInMemoryTransports()
	serving, err := srv.Connect(ctx, serverSide, nil)
	if err != nil {
		return nil, err
	}
	defer serving.Close()
	client, err := mcp.NewClient(&mcp.Implementation{Name: name + "-help", Version: version}, nil).Connect(ctx, clientSide, nil)
	if err != nil {
		return nil, err
	}
	defer client.Close()
	var tools []*mcp.Tool
	for tool, err := range client.Tools(ctx, nil) {
		if err != nil {
			return nil, err
		}
		tools = append(tools, tool)
	}
	sort.Slice(tools, func(i, j int) bool { return tools[i].Name < tools[j].Name })
	return tools, nil
}

// firstSentence shortens a description for the overview.
func firstSentence(text string) string {
	if end := strings.Index(text, ". "); end >= 0 {
		return text[:end+1]
	}
	return text
}

// toolEffect says what calling the tool can change.
func toolEffect(tool *mcp.Tool) string {
	switch notes := tool.Annotations; {
	case notes != nil && notes.ReadOnlyHint:
		return "reads"
	case notes != nil && notes.DestructiveHint != nil && !*notes.DestructiveHint:
		return "changes"
	default:
		return "changes or deletes"
	}
}

// schemaParameters lists the properties of a JSON Schema object, required
// ones first.
func schemaParameters(schema any) []map[string]any {
	object, _ := schema.(map[string]any)
	properties, _ := object["properties"].(map[string]any)
	required := map[string]bool{}
	if names, ok := object["required"].([]any); ok {
		for _, each := range names {
			required[fmt.Sprint(each)] = true
		}
	}
	parameters := []map[string]any{}
	for _, key := range sortedKeys(properties) {
		property, _ := properties[key].(map[string]any)
		parameter := map[string]any{"name": key, "required": required[key]}
		switch kind := property["type"].(type) {
		case string:
			parameter["type"] = kind
		case []any:
			names := make([]string, len(kind))
			for i, each := range kind {
				names[i] = fmt.Sprint(each)
			}
			parameter["type"] = strings.Join(names, " or ")
		}
		for _, field := range []string{"description", "enum", "default", "minimum", "maximum", "minLength", "maxLength", "minItems", "maxItems"} {
			if value, ok := property[field]; ok {
				parameter[field] = value
			}
		}
		if property["writeOnly"] == true {
			parameter["secret"] = true
		}
		if items, ok := property["items"].(map[string]any); ok {
			if fields := schemaParameters(items); len(fields) > 0 {
				parameter["item_fields"] = fields
			} else if kind, ok := items["type"].(string); ok {
				parameter["item_type"] = kind
			}
			if values, ok := items["enum"]; ok {
				parameter["item_enum"] = values
			}
		}
		parameters = append(parameters, parameter)
	}
	sort.SliceStable(parameters, func(i, j int) bool {
		return parameters[i]["required"] == true && parameters[j]["required"] != true
	})
	return parameters
}

func toolHelp(tool *mcp.Tool) map[string]any {
	return map[string]any{"tool": tool.Name, "group": helpGroupOf(tool.Name), "effect": toolEffect(tool),
		"description": tool.Description, "parameters": schemaParameters(tool.InputSchema)}
}

// Keep the full overview available for callers that omit topic.
func helpAnswer(tools []*mcp.Tool, guide, topic string) (map[string]any, error) {
	topic = strings.ToLower(strings.TrimSpace(topic))
	switch topic {
	case "guide":
		return map[string]any{"guide": guide}, nil
	case "index":
		index := map[string][]string{}
		for _, tool := range tools {
			group := helpGroupOf(tool.Name)
			index[group] = append(index[group], tool.Name)
		}
		return map[string]any{"index": index}, nil
	}
	hasDesktop := hasDesktopTasks(tools)
	if hasDesktop && desktopTopic(topic) {
		return desktopHelp(), nil
	}
	if topic == "" || topic == "tools" {
		groups := []map[string]any{}
		for _, group := range helpGroups {
			rows := []map[string]any{}
			for _, tool := range tools {
				if helpGroupOf(tool.Name) == group.key {
					rows = append(rows, map[string]any{"tool": tool.Name, "effect": toolEffect(tool), "summary": firstSentence(tool.Description)})
				}
			}
			if len(rows) > 0 {
				groups = append(groups, map[string]any{"group": group.key, "about": group.about, "tools": rows})
			}
		}
		more := "Call help with topic set to a tool name for its parameters, or to a group name for all tools of that group."
		if hasDesktop {
			more += " Use topic skydive for RDP/VNC examples, pairing status, vision requirements and handoff."
		}
		answer := map[string]any{"server": name, "version": version, "guide": guide, "groups": groups, "more": more}
		if hasDesktop {
			answer["related_topic"] = "skydive"
		}
		return answer, nil
	}
	for _, tool := range tools {
		if tool.Name == topic {
			answer := toolHelp(tool)
			if hasDesktop && (strings.HasPrefix(topic, "desktop_") || topic == "host_connect") {
				answer["related_topic"] = "skydive"
			}
			return answer, nil
		}
	}
	for _, group := range helpGroups {
		if group.key != topic {
			continue
		}
		rows := []map[string]any{}
		for _, tool := range tools {
			if helpGroupOf(tool.Name) == topic {
				rows = append(rows, toolHelp(tool))
			}
		}
		if len(rows) > 0 {
			about := group.about
			if hasDesktop && topic == "interactive" {
				about += " For desktop task examples, vision and handoff, use help skydive."
			}
			return map[string]any{"group": group.key, "about": about, "tools": rows}, nil
		}
	}
	// Not an exact name: offer the tools whose name contains the topic.
	var near []string
	for _, tool := range tools {
		if strings.Contains(tool.Name, topic) {
			near = append(near, tool.Name)
		}
	}
	if len(near) > 0 {
		return nil, fmt.Errorf("no tool or group is named %q; tools with that in their name: %s", topic, strings.Join(near, ", "))
	}
	return nil, fmt.Errorf("no tool or group is named %q; use help with topic index for available names", topic)
}

// registerHelp adds the help tool. Register it after every other tool.
func registerHelp(srv *mcp.Server, guide string, desktop bool) {
	var once sync.Once
	var tools []*mcp.Tool
	var listErr error
	extra := ""
	if desktop {
		extra = " Use skydive for desktop tasks and pairing."
	}
	call := tool("help", "Prefer a tool name as topic for its parameters and usage. Use index for names by group, a group name for details, or guide for server guidance. Omit topic only for the full overview."+extra,
		map[string]any{"topic": map[string]any{"type": "string", "maxLength": 64, "description": "Tool name (such as sftp_stat), group name or help topic."}})
	mcp.AddTool(srv, call, func(_ context.Context, _ *mcp.CallToolRequest, in struct {
		Topic string `json:"topic,omitempty"`
	}) (*mcp.CallToolResult, map[string]any, error) {
		// The tool set is fixed once the server is built. The listing must
		// outlive the request that happens to ask first.
		once.Do(func() { tools, listErr = listServerTools(context.Background(), srv) })
		if listErr != nil {
			return nil, nil, listErr
		}
		answer, err := helpAnswer(tools, guide, in.Topic)
		return nil, answer, err
	})
}

// printHelp writes a help answer as plain text for the command line.
func printHelp(out io.Writer, answer map[string]any) {
	parameterLines := func(indent string, parameters []map[string]any) {}
	parameterLines = func(indent string, parameters []map[string]any) {
		for _, parameter := range parameters {
			line := fmt.Sprintf("%s%s (%v", indent, parameter["name"], parameter["type"])
			if parameter["required"] == true {
				line += ", required"
			}
			if parameter["secret"] == true && parameter["name"] == "goal" {
				line += ", private"
			} else if parameter["secret"] == true {
				line += ", secret"
			}
			for _, field := range []string{"enum", "item_enum", "default", "minimum", "maximum"} {
				if value, ok := parameter[field]; ok {
					encoded, _ := json.Marshal(value)
					line += fmt.Sprintf(", %s %s", field, encoded)
				}
			}
			line += ")"
			for _, field := range []string{"minLength", "maxLength", "minItems", "maxItems"} {
				if value, ok := parameter[field]; ok {
					line += fmt.Sprintf(" %s %v", field, value)
				}
			}
			if description, ok := parameter["description"].(string); ok {
				line += "  " + description
			}
			fmt.Fprintln(out, line)
			if fields, ok := parameter["item_fields"].([]map[string]any); ok {
				parameterLines(indent+"    ", fields)
			}
		}
	}
	one := func(tool map[string]any) {
		fmt.Fprintf(out, "%s  [%s, %s]\n  %s\n", tool["tool"], tool["group"], tool["effect"], tool["description"])
		if parameters := tool["parameters"].([]map[string]any); len(parameters) > 0 {
			fmt.Fprintln(out, "  Parameters:")
			parameterLines("    ", parameters)
		}
	}
	switch {
	case answer["topic"] == "skydive":
		printDesktopHelp(out, answer)
	case answer["index"] != nil:
		index := answer["index"].(map[string][]string)
		for _, group := range helpGroups {
			if names := index[group.key]; len(names) > 0 {
				fmt.Fprintf(out, "%s: %s\n", group.key, strings.Join(names, ", "))
			}
		}
	case answer["groups"] != nil:
		for _, group := range answer["groups"].([]map[string]any) {
			fmt.Fprintf(out, "%s: %s\n", group["group"], group["about"])
			for _, row := range group["tools"].([]map[string]any) {
				fmt.Fprintf(out, "  %-22s %s\n", row["tool"], row["summary"])
			}
			fmt.Fprintln(out)
		}
		fmt.Fprintf(out, "Run %s help <tool or group> for parameters.\n", name)
		if answer["related_topic"] == "skydive" {
			fmt.Fprintf(out, "Run %s help skydive for desktop tasks and vision.\n", name)
		}
	case answer["guide"] != nil:
		fmt.Fprintln(out, answer["guide"])
	case answer["tools"] != nil:
		fmt.Fprintf(out, "%s: %s\n\n", answer["group"], answer["about"])
		for _, tool := range answer["tools"].([]map[string]any) {
			one(tool)
			fmt.Fprintln(out)
		}
	default:
		one(answer)
		if topic, ok := answer["related_topic"].(string); ok {
			fmt.Fprintf(out, "  See also: %s help %s\n", name, topic)
		}
	}
}

// helpCommand answers "help [topic]" on the command line: a subcommand's own
// help, or the MCP tools of the account service.
func helpCommand(args []string, out io.Writer) error {
	if len(args) == 0 {
		fmt.Fprintln(out, usage)
		return nil
	}
	if len(args) > 1 {
		return fmt.Errorf("help takes one topic\n%s", usage)
	}
	switch topic := args[0]; topic {
	case "call", "account", "remote-access", "bridge", "start", "http-config", "serve", "login", "logout", "mcp-config":
		return run([]string{topic, "--help"})
	}
	pool := newSessionPool()
	defer pool.close()
	// The tools of the HTTP service signed in to an account, with local
	// transfers configured: the full set.
	tools, err := listServerTools(context.Background(), newServer(nil, nil, pool, "/"))
	if err != nil {
		return err
	}
	answer, err := helpAnswer(tools, serverGuide(true), args[0])
	if err != nil {
		return err
	}
	printHelp(out, answer)
	return nil
}
