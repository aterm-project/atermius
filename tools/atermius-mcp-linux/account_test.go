package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestAccountSSHRequiresSavedHost(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	for _, args := range [][]string{{"ssh"}, {"ssh", " "}, {"ssh", "one", "two"}, {"ssh", "--expect=", "one"}} {
		if err := accountCommand(args, &bytes.Buffer{}); err == nil || errors.Is(err, os.ErrNotExist) {
			t.Errorf("invalid arguments %q: %v", args, err)
		}
	}
	if err := accountCommand([]string{"ssh", "example.invalid"}, &bytes.Buffer{}); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("must stop at missing account: %v", err)
	}
}

func TestAccountSSHChecksEffectiveDestination(t *testing.T) {
	records := cloudRecords{
		"v/h": {"type": "host", "id": "h", "name": "desk", "address": "desk.example", "protocol": "rdp", "port": float64(3389),
			"_manifest": map[string]any{"connection_source": "server"},
			"endpoints": []any{map[string]any{"protocol": "ssh", "port": float64(22), "username": "ops"}}},
	}
	for _, expect := range []string{"ops@desk.example:3389", "other@desk.example:22", "ops@other.example:22"} {
		if _, _, err := records.targetFor(t.Context(), "v/h", hostKeyPolicy{}, expect); err == nil || !strings.Contains(err.Error(), "--expect") {
			t.Errorf("expected destination mismatch for %q, got %v", expect, err)
		}
	}
	// A match still obeys the saved connection source, without dialing.
	if _, _, err := records.targetFor(t.Context(), "desk", hostKeyPolicy{}, "ops@desk.example:22"); err == nil || !strings.Contains(err.Error(), "Server") {
		t.Fatalf("expected Server source rejection, got %v", err)
	}
}

func TestAccountCommandsCompleteDeviceLogin(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	pollCode := strings.Repeat("p", 43)
	token := "atcli_" + strings.Repeat("s", 43)
	var polls atomic.Int32
	var revoked atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, request *http.Request) {
		switch request.URL.Path {
		case accountAPI + "/start":
			json.NewEncoder(w).Encode(deviceGrant{
				DeviceCode: pollCode, UserCode: "ABCD-E346", VerificationURI: "/settings/device-login",
				ExpiresIn: 30, Interval: 1,
			})
		case accountAPI + "/poll":
			var body map[string]string
			if err := json.NewDecoder(request.Body).Decode(&body); err != nil || body["device_code"] != pollCode {
				t.Error("poll did not send the private device code")
			}
			if polls.Add(1) == 1 {
				w.WriteHeader(http.StatusAccepted)
				return
			}
			json.NewEncoder(w).Encode(accountSession{
				AccessToken: token, Username: "operator@example.test", AccountID: "account-id",
				ExpiresAt: time.Now().Add(time.Hour).Unix(),
			})
		case accountAPI + "/session":
			if request.Header.Get("Authorization") != "Bearer "+token || revoked.Load() {
				w.WriteHeader(http.StatusUnauthorized)
				return
			}
			if request.Method == http.MethodDelete {
				revoked.Store(true)
				w.WriteHeader(http.StatusNoContent)
				return
			}
			json.NewEncoder(w).Encode(accountSession{Username: "operator@example.test"})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()

	var output bytes.Buffer
	if err := accountCommand([]string{"login", "--server", server.URL, "--name", "Build terminal"}, &output); err != nil {
		t.Fatal(err)
	}
	if logs := output.String(); !strings.Contains(logs, "ABCD-E346") ||
		!strings.Contains(logs, server.URL+"/settings/device-login") ||
		strings.Contains(logs, token) || strings.Contains(logs, pollCode) {
		t.Fatal("login did not print the public instructions safely")
	}
	credentialPath := filepath.Join(os.Getenv("XDG_CONFIG_HOME"), name, "account", "session.json")
	if info, err := os.Stat(credentialPath); err != nil || info.Mode().Perm() != 0o600 {
		t.Fatal("the credentials file must have mode 0600")
	}
	output.Reset()
	if err := accountCommand([]string{"status"}, &output); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(output.String(), "operator@example.test") || strings.Contains(output.String(), token) {
		t.Fatal("status did not identify the signed-in account safely")
	}
	if err := accountCommand([]string{"logout"}, &output); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(credentialPath); !os.IsNotExist(err) || !revoked.Load() {
		t.Fatal("logout must remove the cached credential and revoke the server session")
	}
}

func TestHostedSubscriptionDenialIsActionable(t *testing.T) {
	err := (accountResponse{status: http.StatusForbidden, errorCode: "BASIC_REQUIRED"}).policyError()
	if err == nil || !strings.Contains(err.Error(), "Basic") {
		t.Fatal("missing hosted upgrade message")
	}
	if err = (accountResponse{status: http.StatusOK}).policyError(); err != nil {
		t.Fatal(err)
	}
}
