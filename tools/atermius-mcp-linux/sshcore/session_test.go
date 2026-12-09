package sshcore

import "testing"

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
