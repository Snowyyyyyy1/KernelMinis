package main

import (
	"fmt"
	"strings"
)

type config struct {
	SessionID string
	Cwd       string
	Command   []string
}

func parseArgs(args []string) (config, error) {
	var cfg config
	if len(args) < 3 {
		return cfg, fmt.Errorf("expected <sessionId> <cwd> -- <command...>")
	}
	if args[2] != "--" {
		return cfg, fmt.Errorf("expected -- after <cwd>, got %q", args[2])
	}
	if len(args) == 3 {
		return cfg, fmt.Errorf("missing command after --")
	}

	cfg.SessionID = args[0]
	cfg.Cwd = args[1]
	cfg.Command = append([]string(nil), args[3:]...)

	if err := validateSessionID(cfg.SessionID); err != nil {
		return config{}, err
	}
	if err := validateCwd(cfg.Cwd); err != nil {
		return config{}, err
	}
	if cfg.Command[0] == "" {
		return config{}, fmt.Errorf("command name must not be empty")
	}
	return cfg, nil
}

func validateSessionID(sessionID string) error {
	if sessionID == "" {
		return fmt.Errorf("sessionId must not be empty")
	}
	if len(sessionID) > 255 {
		return fmt.Errorf("sessionId must be at most 255 bytes")
	}
	if sessionID == "." || sessionID == ".." {
		return fmt.Errorf("sessionId %q is not a valid path component", sessionID)
	}
	if strings.Contains(sessionID, "/") {
		return fmt.Errorf("sessionId %q must not contain /", sessionID)
	}
	if strings.Contains(sessionID, "\x00") {
		return fmt.Errorf("sessionId must not contain NUL")
	}
	return nil
}

func validateCwd(cwd string) error {
	if cwd == "" {
		return fmt.Errorf("cwd must not be empty")
	}
	if !strings.HasPrefix(cwd, "/") {
		return fmt.Errorf("cwd %q must be an absolute path", cwd)
	}
	if strings.Contains(cwd, "\x00") {
		return fmt.Errorf("cwd must not contain NUL")
	}
	return nil
}
