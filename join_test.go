package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testPin = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
const testToken = "0123456789abcdef0123456789"

func TestJoinCodeRoundTrip(t *testing.T) {
	code := encodeJoinCode("203.0.113.10:443", testPin, testToken)
	entry, err := decodeJoinCode(code)
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if entry.Server != "203.0.113.10:443" || entry.Pin != testPin || entry.Token != testToken {
		t.Fatalf("unexpected entry: %+v", entry)
	}
	if _, err := decodeJoinCode("speedbond:" + strings.TrimPrefix(code, joinPrefix)); err != nil {
		t.Fatalf("prefixed code should decode: %v", err)
	}
}

func TestJoinCodeRejectsBadInput(t *testing.T) {
	longToken := testToken + "0123456789"
	cases := map[string]string{
		"not base64":   "!!!",
		"short fields": encodeJoinCode("203.0.113.10:443", testPin, longToken)[:12],
		"bad pin":      encodeJoinCode("203.0.113.10:443", "abcd", testToken),
		"short token":  encodeJoinCode("203.0.113.10:443", testPin, "short"),
		"missing port": encodeJoinCode("203.0.113.10", testPin, testToken),
	}
	for name, code := range cases {
		if _, err := decodeJoinCode(code); err == nil {
			t.Errorf("%s: expected error", name)
		}
	}
}

func TestJoinWritesConfig0600AndReplacesServer(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "relays.json")
	old := relayEntry{Name: "old", Server: "203.0.113.10:443", Pin: testPin, Token: "old-token-0123456789"}
	data, _ := json.Marshal(relayConfig{Selected: "old", Relays: []relayEntry{old}})
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatal(err)
	}

	code := encodeJoinCode("203.0.113.10:443", testPin, testToken)
	if err := runJoin([]string{code, "-config", path}); err != nil {
		t.Fatalf("join with trailing flag: %v", err)
	}
	if err := runJoin([]string{"-config", path, code}); err != nil {
		t.Fatalf("join: %v", err)
	}

	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("mode = %o, want 600", info.Mode().Perm())
	}
	var cfg relayConfig
	raw, _ := os.ReadFile(path)
	if err := json.Unmarshal(raw, &cfg); err != nil {
		t.Fatal(err)
	}
	if len(cfg.Relays) != 1 || cfg.Relays[0].Token != testToken {
		t.Fatalf("expected replaced single relay, got %+v", cfg.Relays)
	}
	if cfg.Selected != "old" {
		t.Fatalf("selected should be kept, got %q", cfg.Selected)
	}
}
