package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"syscall"
)

func resolveCommand(name string) (string, error) {
	path, err := exec.LookPath(name)
	if err != nil {
		return "", fmt.Errorf("resolve command %q: %w", name, err)
	}
	return path, nil
}

func execCommand(argv []string) error {
	if len(argv) == 0 || argv[0] == "" {
		return fmt.Errorf("command name must not be empty")
	}

	path, err := resolveCommand(argv[0])
	if err != nil {
		return err
	}

	env := os.Environ()
	err = syscall.Exec(path, argv, env)
	if errors.Is(err, syscall.ENOEXEC) {
		shellArgv := make([]string, 0, len(argv)+1)
		shellArgv = append(shellArgv, "/bin/sh", path)
		shellArgv = append(shellArgv, argv[1:]...)
		err = syscall.Exec("/bin/sh", shellArgv, env)
	}
	return err
}
