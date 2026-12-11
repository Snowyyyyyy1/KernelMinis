//go:build linux

package main

import (
	"runtime"
	"syscall"
	"unsafe"
)

func enterMountNamespace() error {
	runtime.LockOSThread()
	return syscall.Unshare(syscall.CLONE_NEWNS)
}

func makeRootPrivate() error {
	return mount("", "/", "", uintptr(syscall.MS_REC|syscall.MS_PRIVATE), "")
}

func bindMount(spec mountSpec) error {
	return mount(spec.Source, spec.Target, "", uintptr(syscall.MS_BIND|syscall.MS_REC), "")
}

func mount(source, target, fstype string, flags uintptr, data string) error {
	sourcePtr, err := bytePtrOrNil(source)
	if err != nil {
		return err
	}
	targetPtr, err := bytePtrOrNil(target)
	if err != nil {
		return err
	}
	fstypePtr, err := bytePtrOrNil(fstype)
	if err != nil {
		return err
	}
	dataPtr, err := bytePtrOrNil(data)
	if err != nil {
		return err
	}

	_, _, errno := syscall.Syscall6(
		syscall.SYS_MOUNT,
		uintptr(unsafe.Pointer(sourcePtr)),
		uintptr(unsafe.Pointer(targetPtr)),
		uintptr(unsafe.Pointer(fstypePtr)),
		flags,
		uintptr(unsafe.Pointer(dataPtr)),
		0,
	)
	runtime.KeepAlive(sourcePtr)
	runtime.KeepAlive(targetPtr)
	runtime.KeepAlive(fstypePtr)
	runtime.KeepAlive(dataPtr)
	if errno != 0 {
		return errno
	}
	return nil
}

func bytePtrOrNil(s string) (*byte, error) {
	if s == "" {
		return nil, nil
	}
	return syscall.BytePtrFromString(s)
}
