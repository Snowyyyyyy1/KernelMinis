package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func writeTestExecutable(t *testing.T, path string) {
	t.Helper()
	if err := os.WriteFile(path, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
}

func TestResolveCommandFindsExecutableInAbsolutePath(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "bin")
	if err := os.Mkdir(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	tool := filepath.Join(bin, "tool")
	writeTestExecutable(t, tool)
	t.Setenv("PATH", bin)

	got, err := resolveCommand("tool")
	if err != nil {
		t.Fatalf("resolveCommand returned error: %v", err)
	}
	if got != tool {
		t.Fatalf("resolveCommand = %q, want %q", got, tool)
	}
}

func TestResolveCommandRejectsImplicitRelativePathHit(t *testing.T) {
	dir := t.TempDir()
	writeTestExecutable(t, filepath.Join(dir, "tool"))
	oldwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Chdir(dir); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := os.Chdir(oldwd); err != nil {
			t.Errorf("restore working directory: %v", err)
		}
	}()
	t.Setenv("PATH", ".")

	if _, err := resolveCommand("tool"); err == nil {
		t.Fatal("resolveCommand accepted implicit relative PATH hit, want ErrDot")
	} else if !errors.Is(err, exec.ErrDot) {
		t.Fatalf("resolveCommand error = %v, want ErrDot", err)
	}

	got, err := resolveCommand("./tool")
	if err != nil {
		t.Fatalf("resolveCommand explicit relative path returned error: %v", err)
	}
	if got != "./tool" {
		t.Fatalf("resolveCommand explicit relative path = %q, want %q", got, "./tool")
	}
}
