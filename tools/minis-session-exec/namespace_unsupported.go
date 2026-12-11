//go:build !linux

package main

import "errors"

func enterMountNamespace() error {
	return errors.New("mount namespaces are only supported on Linux")
}

func makeRootPrivate() error {
	return errors.New("mount propagation is only supported on Linux")
}

func bindMount(mountSpec) error {
	return errors.New("bind mounts are only supported on Linux")
}
