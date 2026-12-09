package sshcore

import (
	"strings"
	"testing"
)

func TestAnswersPrompt(t *testing.T) {
	for prompt, want := range map[string]bool{
		"admin@192.0.2.1's password: ":                   true, // OpenSSH password method
		"(admin@192.0.2.1) Password: ":                   true, // Arista EOS keyboard-interactive
		"Password: ":                                     true,
		"Enter passphrase for key '/tmp/x/identity': ":   true,
		"(admin@192.0.2.1) Verification code: ":          false,
		"Are you sure you want to continue connecting? ": false,
		"": false,
	} {
		if got := answersPrompt(prompt); got != want {
			t.Errorf("answersPrompt(%q) = %v, want %v", prompt, got, want)
		}
	}
}

func TestSecretAuthentications(t *testing.T) {
	if got := (Target{}).secretAuthentications(); got != "password,keyboard-interactive" {
		t.Fatalf("a password login must also offer keyboard-interactive: %q", got)
	}
	if got := (Target{KeyAuthentication: true, Identity: "/tmp/id"}).secretAuthentications(); got != "publickey" {
		t.Fatalf("a saved key's passphrase is only for publickey: %q", got)
	}
}

func TestFirstUseKnownHosts(t *testing.T) {
	cases := []struct {
		target Target
		want   string
		strict string
	}{
		{Target{Host: "h"}, "", "yes"},
		{Target{Host: "h", AcceptNewHostKeys: true}, "", "yes"},
		{Target{Host: "h", KnownHosts: "/k"}, `UserKnownHostsFile="/k"`, "yes"},
		{Target{Host: "h", FirstUseKnownHosts: "/f"}, `UserKnownHostsFile="/f" "~/.ssh/known_hosts" "~/.ssh/known_hosts2"`, "yes"},
		{Target{Host: "h", FirstUseKnownHosts: "/f", KnownHosts: "/k", AcceptNewHostKeys: true}, `UserKnownHostsFile="/f" "/k"`, "accept-new"},
	}
	for _, c := range cases {
		args, err := c.target.sshArgs()
		if err != nil {
			t.Fatal(err)
		}
		joined := strings.Join(args, "\x00")
		if c.want == "" && strings.Contains(joined, "UserKnownHostsFile") || c.want != "" && !strings.Contains(joined, c.want) {
			t.Errorf("%+v: %q, want %s", c.target, args, c.want)
		}
		if got := c.target.strictHostKeyChecking(); got != c.strict {
			t.Errorf("%+v: StrictHostKeyChecking=%s, want %s", c.target, got, c.strict)
		}
	}
}

func TestLegacyRSAOnlyWhenAsked(t *testing.T) {
	for _, legacy := range []bool{false, true} {
		args, err := (Target{Host: "h", LegacyRSA: legacy}).sshArgs()
		if err != nil {
			t.Fatal(err)
		}
		if got := strings.Contains(strings.Join(args, " "), "HostKeyAlgorithms=+ssh-rsa"); got != legacy {
			t.Errorf("LegacyRSA=%v: %q", legacy, args)
		}
	}
}
