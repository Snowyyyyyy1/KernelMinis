package main

import (
	"reflect"
	"strings"
	"testing"
)

func TestParseArgsValid(t *testing.T) {
	cfg, err := parseArgs([]string{
		"__new__550e8400-e29b-41d4-a716-446655440000",
		"/var/minis/workspace",
		"--",
		"/bin/sh",
		"-lc",
		"printf '%s' \"$MINIS_TEST\"",
	})
	if err != nil {
		t.Fatalf("parseArgs returned error: %v", err)
	}
	if cfg.SessionID != "__new__550e8400-e29b-41d4-a716-446655440000" {
		t.Fatalf("SessionID = %q", cfg.SessionID)
	}
	if cfg.Cwd != "/var/minis/workspace" {
		t.Fatalf("Cwd = %q", cfg.Cwd)
	}
	wantCommand := []string{"/bin/sh", "-lc", "printf '%s' \"$MINIS_TEST\""}
	if !reflect.DeepEqual(cfg.Command, wantCommand) {
		t.Fatalf("Command = %#v, want %#v", cfg.Command, wantCommand)
	}
}

func TestParseArgsInvalidForms(t *testing.T) {
	tests := []struct {
		name    string
		args    []string
		wantErr string
	}{
		{"no args", nil, "expected"},
		{"missing cwd", []string{"sid"}, "expected"},
		{"missing separator", []string{"sid", "/"}, "expected"},
		{"extra operand before separator", []string{"sid", "/", "echo", "--", "echo"}, "expected --"},
		{"missing command", []string{"sid", "/", "--"}, "missing command"},
		{"empty command name", []string{"sid", "/", "--", ""}, "command name"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			_, err := parseArgs(tt.args)
			if err == nil {
				t.Fatal("parseArgs succeeded, want error")
			}
			if !strings.Contains(err.Error(), tt.wantErr) {
				t.Fatalf("error = %q, want substring %q", err.Error(), tt.wantErr)
			}
		})
	}
}

func TestValidateSessionID(t *testing.T) {
	valid := []string{
		"session",
		"550e8400-e29b-41d4-a716-446655440000",
		"__new__550e8400-e29b-41d4-a716-446655440000",
		"__new__550e8400-e29b-41d4-a716-446655440000__grp__group",
		"session.with_punctuation-and space",
	}
	for _, sessionID := range valid {
		t.Run("valid/"+sessionID, func(t *testing.T) {
			if err := validateSessionID(sessionID); err != nil {
				t.Fatalf("validateSessionID returned error: %v", err)
			}
		})
	}

	invalid := []struct {
		name      string
		sessionID string
	}{
		{"empty", ""},
		{"dot", "."},
		{"dot dot", ".."},
		{"leading traversal", "../session"},
		{"embedded traversal", "a/../b"},
		{"slash", "a/b"},
		{"nul", "a\x00b"},
		{"too long", strings.Repeat("a", 256)},
	}
	for _, tt := range invalid {
		t.Run("invalid/"+tt.name, func(t *testing.T) {
			if err := validateSessionID(tt.sessionID); err == nil {
				t.Fatalf("validateSessionID(%q) succeeded, want error", tt.sessionID)
			}
		})
	}
}

func TestValidateCwd(t *testing.T) {
	for _, cwd := range []string{"/", "/var/minis/workspace", "//double-slash"} {
		if err := validateCwd(cwd); err != nil {
			t.Fatalf("validateCwd(%q) returned error: %v", cwd, err)
		}
	}
	for _, cwd := range []string{"", "relative/directory", "bad\x00cwd"} {
		if err := validateCwd(cwd); err == nil {
			t.Fatalf("validateCwd(%q) succeeded, want error", cwd)
		}
	}
}
