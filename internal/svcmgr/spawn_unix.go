//go:build !windows

package svcmgr

import (
	"os"
	"os/exec"
	"syscall"
)

// Spawn starts sonicpid as a detached background process.
func Spawn(exe string, logPath string) error {
	out, err := os.OpenFile(logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		out = nil
	}
	cmd := exec.Command(exe, "run", "--mode", "user")
	cmd.Stdout, cmd.Stderr = out, out
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}
