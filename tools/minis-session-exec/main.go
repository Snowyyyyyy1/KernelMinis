package main

import (
	"fmt"
	"os"
)

const usage = "usage: minis-session-exec <sessionId> <cwd> -- <command...>\n"

func main() {
	cfg, err := parseArgs(os.Args[1:])
	if err != nil {
		fmt.Fprintf(os.Stderr, "minis-session-exec: %v\n%s", err, usage)
		os.Exit(2)
	}
	if err := run(cfg); err != nil {
		fmt.Fprintf(os.Stderr, "minis-session-exec: %v\n", err)
		os.Exit(1)
	}
}

func run(cfg config) error {
	specs := buildMountSpecs(cfg.SessionID)
	if err := preflightMountEndpoints(specs, os.Stat); err != nil {
		return err
	}
	if err := enterMountNamespace(); err != nil {
		return fmt.Errorf("create mount namespace: %w", err)
	}
	if err := makeRootPrivate(); err != nil {
		return fmt.Errorf("make / mount propagation private: %w", err)
	}
	for _, spec := range specs {
		if err := bindMount(spec); err != nil {
			return fmt.Errorf("bind mount %q -> %q: %w", spec.Source, spec.Target, err)
		}
	}
	if err := os.Chdir(cfg.Cwd); err != nil {
		return fmt.Errorf("chdir %q: %w", cfg.Cwd, err)
	}
	if err := execCommand(cfg.Command); err != nil {
		return fmt.Errorf("exec command %q: %w", cfg.Command[0], err)
	}
	return nil
}
