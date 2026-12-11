package main

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestBuildMountSpecsOrder(t *testing.T) {
	sessionID := "sid-1"
	want := []mountSpec{
		{Source: "/run/minis-host/sessions/sid-1/attachments", Target: "/var/minis/attachments"},
		{Source: "/run/minis-host/sessions/sid-1/offloads", Target: "/var/minis/offloads"},
		{Source: "/run/minis-host/sessions/sid-1/workspace", Target: "/var/minis/workspace"},
		{Source: "/run/minis-host/sessions/sid-1/browser", Target: "/var/minis/browser"},
		{Source: "/run/minis-host/global/memory", Target: "/var/minis/memory"},
		{Source: "/run/minis-host/global/skills", Target: "/var/minis/skills"},
		{Source: "/run/minis-host/global/shared", Target: "/var/minis/shared"},
		{Source: "/run/minis-host/global/mcp-servers", Target: "/var/minis/mcp-servers"},
	}
	if got := buildMountSpecs(sessionID); !reflect.DeepEqual(got, want) {
		t.Fatalf("buildMountSpecs() = %#v, want %#v", got, want)
	}
}

func TestPreflightMountEndpointsSuccess(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "source")
	target := filepath.Join(root, "target")
	if err := os.Mkdir(source, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(target, 0o755); err != nil {
		t.Fatal(err)
	}
	err := preflightMountEndpoints([]mountSpec{{Source: source, Target: target}}, os.Stat)
	if err != nil {
		t.Fatalf("preflightMountEndpoints returned error: %v", err)
	}
}

func TestPreflightMountEndpointsMissingSource(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "missing-source")
	target := filepath.Join(root, "target")
	if err := os.Mkdir(target, 0o755); err != nil {
		t.Fatal(err)
	}
	err := preflightMountEndpoints([]mountSpec{{Source: source, Target: target}}, os.Stat)
	if err == nil {
		t.Fatal("preflightMountEndpoints succeeded, want missing source error")
	}
	if !strings.Contains(err.Error(), "source path") || !strings.Contains(err.Error(), "does not exist") {
		t.Fatalf("error = %q, want missing source", err.Error())
	}
}

func TestPreflightMountEndpointsMissingTarget(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "source")
	target := filepath.Join(root, "missing-target")
	if err := os.Mkdir(source, 0o755); err != nil {
		t.Fatal(err)
	}
	err := preflightMountEndpoints([]mountSpec{{Source: source, Target: target}}, os.Stat)
	if err == nil {
		t.Fatal("preflightMountEndpoints succeeded, want missing target error")
	}
	if !strings.Contains(err.Error(), "target path") || !strings.Contains(err.Error(), "does not exist") {
		t.Fatalf("error = %q, want missing target", err.Error())
	}
}

func TestPreflightMountEndpointsRejectsNonDirectory(t *testing.T) {
	tests := []struct {
		name        string
		makeFileAt  func(source, target string) string
		wantMessage string
	}{
		{
			name: "source",
			makeFileAt: func(source, target string) string {
				return source
			},
			wantMessage: "source path",
		},
		{
			name: "target",
			makeFileAt: func(source, target string) string {
				return target
			},
			wantMessage: "target path",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			root := t.TempDir()
			source := filepath.Join(root, "source")
			target := filepath.Join(root, "target")
			if err := os.Mkdir(source, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.Mkdir(target, 0o755); err != nil {
				t.Fatal(err)
			}
			filePath := tt.makeFileAt(source, target)
			if err := os.Remove(filePath); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filePath, []byte("not a directory"), 0o644); err != nil {
				t.Fatal(err)
			}
			err := preflightMountEndpoints([]mountSpec{{Source: source, Target: target}}, os.Stat)
			if err == nil {
				t.Fatal("preflightMountEndpoints succeeded, want non-directory error")
			}
			if !strings.Contains(err.Error(), tt.wantMessage) || !strings.Contains(err.Error(), "is not a directory") {
				t.Fatalf("error = %q, want non-directory %s", err.Error(), tt.wantMessage)
			}
		})
	}
}

func TestPreflightMountEndpointsChecksFirstSpecFirst(t *testing.T) {
	first := mountSpec{Source: "/first-source", Target: "/first-target"}
	second := mountSpec{Source: "/second-source", Target: "/second-target"}
	err := preflightMountEndpoints([]mountSpec{first, second}, os.Stat)
	if err == nil {
		t.Fatal("preflightMountEndpoints succeeded, want error")
	}
	if !strings.Contains(err.Error(), first.Source) {
		t.Fatalf("error = %q, want first source %q", err.Error(), first.Source)
	}
	if strings.Contains(err.Error(), second.Source) {
		t.Fatalf("error = %q, unexpectedly names second source", err.Error())
	}
}
