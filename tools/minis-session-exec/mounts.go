package main

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
)

var sessionBuckets = []string{"attachments", "offloads", "workspace", "browser"}
var globalBuckets = []string{"memory", "skills", "shared", "mcp-servers"}

type mountSpec struct {
	Source string
	Target string
}

type statFunc func(string) (os.FileInfo, error)

func buildMountSpecs(sessionID string) []mountSpec {
	specs := make([]mountSpec, 0, len(sessionBuckets)+len(globalBuckets))
	for _, bucket := range sessionBuckets {
		specs = append(specs, mountSpec{
			Source: "/run/minis-host/sessions/" + sessionID + "/" + bucket,
			Target: "/var/minis/" + bucket,
		})
	}
	for _, bucket := range globalBuckets {
		specs = append(specs, mountSpec{
			Source: "/run/minis-host/global/" + bucket,
			Target: "/var/minis/" + bucket,
		})
	}
	return specs
}

func preflightMountEndpoints(specs []mountSpec, stat statFunc) error {
	for _, spec := range specs {
		if err := requireDirectory(stat, spec.Source, "source"); err != nil {
			return fmt.Errorf("invalid mount %q -> %q: %w", spec.Source, spec.Target, err)
		}
		if err := requireDirectory(stat, spec.Target, "target"); err != nil {
			return fmt.Errorf("invalid mount %q -> %q: %w", spec.Source, spec.Target, err)
		}
	}
	return nil
}

func requireDirectory(stat statFunc, path, role string) error {
	info, err := stat(path)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("%s path %q does not exist", role, path)
		}
		return fmt.Errorf("cannot stat %s path %q: %w", role, path, err)
	}
	if !info.IsDir() {
		return fmt.Errorf("%s path %q is not a directory", role, path)
	}
	return nil
}
