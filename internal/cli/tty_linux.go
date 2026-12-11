//go:build !windows && !darwin

package cli

import "golang.org/x/sys/unix"

const ioctlGetTermios = unix.TCGETS
