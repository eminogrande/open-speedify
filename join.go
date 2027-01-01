package main

import (
	"encoding/base64"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

const joinPrefix = "speedbond:"

// encodeJoinCode packs server|pin|token into one pastable string.
func encodeJoinCode(server, pin, token string) string {
	return joinPrefix + base64.RawURLEncoding.EncodeToString([]byte(server+"|"+pin+"|"+token))
}

func decodeJoinCode(code string) (relayEntry, error) {
	var entry relayEntry
	code = strings.TrimSpace(code)
	code = strings.TrimPrefix(code, "speedbond://")
	code = strings.TrimPrefix(code, joinPrefix)
	raw, err := base64.RawURLEncoding.DecodeString(code)
	if err != nil {
		return entry, fmt.Errorf("join code is not valid base64url: %w", err)
	}
	parts := strings.SplitN(string(raw), "|", 3)
	if len(parts) != 3 {
		return entry, fmt.Errorf("join code must hold server|pin|token")
	}
	server, pin, token := strings.TrimSpace(parts[0]), strings.TrimSpace(parts[1]), strings.TrimSpace(parts[2])
	if host, port, err := splitHostPort(server); err != nil || host == "" || port == "" {
		return entry, fmt.Errorf("join code server %q is not host:port", server)
	}
	pin = strings.ToLower(pin)
	if len(pin) != 64 || strings.Trim(pin, "0123456789abcdef") != "" {
		return entry, fmt.Errorf("join code pin must be 64 hex characters")
	}
	if len(token) < 16 {
		return entry, fmt.Errorf("join code token must be at least 16 characters")
	}
	host := server[:strings.LastIndex(server, ":")]
	return relayEntry{Name: "🌐 " + host, Server: server, Pin: pin, Token: token}, nil
}

func splitHostPort(server string) (string, string, error) {
	i := strings.LastIndex(server, ":")
	if i <= 0 || i == len(server)-1 {
		return "", "", fmt.Errorf("missing port")
	}
	return server[:i], server[i+1:], nil
}

// flagsBeforePositional lets `speedbond join CODE -config path` work as well as
// `speedbond join -config path CODE`.
func flagsBeforePositional(args []string) []string {
	var flagArgs, positional []string
	for i := 0; i < len(args); i++ {
		a := args[i]
		if !strings.HasPrefix(a, "-") {
			positional = append(positional, a)
			continue
		}
		flagArgs = append(flagArgs, a)
		if !strings.Contains(a, "=") && i+1 < len(args) && !strings.HasPrefix(args[i+1], "-") {
			flagArgs = append(flagArgs, args[i+1])
			i++
		}
	}
	return append(flagArgs, positional...)
}

// joinConfigPath keeps join and pick on the same file.
func joinConfigPath() string {
	return defaultRelayConfigPath()
}

func runJoin(args []string) error {
	flags := flag.NewFlagSet("join", flag.ExitOnError)
	configPath := flags.String("config", joinConfigPath(), "path to relays.json")
	flags.Parse(flagsBeforePositional(args))
	if flags.NArg() != 1 {
		return fmt.Errorf("usage: speedbond join <code> [-config relays.json]")
	}
	entry, err := decodeJoinCode(flags.Arg(0))
	if err != nil {
		return err
	}

	cfg := relayConfig{Selected: "auto"}
	if data, err := os.ReadFile(*configPath); err == nil {
		if err := json.Unmarshal(data, &cfg); err != nil {
			return fmt.Errorf("parse %s: %w", *configPath, err)
		}
	} else if !os.IsNotExist(err) {
		return fmt.Errorf("read %s: %w", *configPath, err)
	}
	if strings.TrimSpace(cfg.Selected) == "" {
		cfg.Selected = "auto"
	}

	relays := make([]relayEntry, 0, len(cfg.Relays)+1)
	for _, r := range cfg.Relays {
		if r.Server != entry.Server {
			relays = append(relays, r)
		}
	}
	relays = append(relays, entry)
	cfg.Relays = relays

	if err := os.MkdirAll(filepath.Dir(*configPath), 0o700); err != nil {
		return fmt.Errorf("create config dir: %w", err)
	}
	out, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	out = append(out, '\n')
	if err := os.WriteFile(*configPath, out, 0o600); err != nil {
		return fmt.Errorf("write %s: %w", *configPath, err)
	}
	if err := os.Chmod(*configPath, 0o600); err != nil {
		return err
	}

	fmt.Printf("Joined %s (%s) → %s\n", entry.Name, entry.Server, *configPath)
	fmt.Println("Next: run `speedbond` to start bonding, or `speedbond pick` to test the relay.")
	return nil
}
