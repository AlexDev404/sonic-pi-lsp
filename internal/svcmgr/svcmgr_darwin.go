//go:build darwin

package svcmgr

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/AlexDev404/sonic-pi-lsp/internal/paths"
)

// Label is the launchd job's label.
const Label = "io.github.alexdev404.sonicpid"

// systemPath is where an install for every user puts the agent.
var systemPath = "/Library/LaunchAgents/" + Label + ".plist"

func userPlistPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "LaunchAgents", Label+".plist")
}

// domain is the user's GUI login session, where audio is available.
func domain() string { return fmt.Sprintf("gui/%d", os.Getuid()) }

func target() string { return domain() + "/" + Label }

func launchctl(args ...string) (string, error) {
	cmd := exec.Command("launchctl", args...)
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	err := cmd.Run()
	return strings.TrimSpace(out.String()), err
}

// usable reports whether this user has a GUI session for the agent to run
// in (there is none over a plain SSH login).
func usable() bool {
	_, err := launchctl("print", domain())
	return err == nil
}

func loaded() bool {
	_, err := launchctl("print", target())
	return err == nil
}

func plistPath() string {
	if _, err := os.Stat(userPlistPath()); err == nil {
		return userPlistPath()
	}
	return systemPath
}

// Describe names how the service is managed here.
func Describe() string { return "launchd user agent " + Label }

// Installed reports whether a launch agent exists for this user.
func Installed() bool {
	for _, p := range []string{systemPath, userPlistPath()} {
		if _, err := os.Stat(p); err == nil {
			return true
		}
	}
	return false
}

func xmlEscape(s string) string {
	var b bytes.Buffer
	for _, r := range s {
		switch r {
		case '&':
			b.WriteString("&amp;")
		case '<':
			b.WriteString("&lt;")
		case '>':
			b.WriteString("&gt;")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}

// Plist is the agent `sonicpi service install` writes. It runs at login,
// is restarted if it fails (not after a clean stop), and is marked
// interactive so macOS does not throttle the audio engine.
func Plist(exe, logPath string) string {
	return fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>%s</string>
	<key>ProgramArguments</key>
	<array>
		<string>%s</string>
		<string>run</string>
		<string>--mode</string>
		<string>service</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ThrottleInterval</key>
	<integer>5</integer>
	<key>ProcessType</key>
	<string>Interactive</string>
	<key>StandardOutPath</key>
	<string>%s</string>
	<key>StandardErrorPath</key>
	<string>%s</string>
</dict>
</plist>
`, Label, xmlEscape(exe), xmlEscape(logPath), xmlEscape(logPath))
}

// Install writes the user's launch agent and starts it.
func Install(exe string) error {
	if !usable() {
		return fmt.Errorf("%w: no GUI login session for launchd's %s domain (is this an SSH login?)", ErrNoManager, domain())
	}
	p := userPlistPath()
	logDir := paths.LogDir()
	os.MkdirAll(logDir, 0o755)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	if err := os.WriteFile(p, []byte(Plist(exe, filepath.Join(logDir, "launchd.log"))), 0o644); err != nil {
		return err
	}
	if loaded() {
		launchctl("bootout", target())
	}
	if out, err := launchctl("bootstrap", domain(), p); err != nil {
		return fmt.Errorf("launchctl bootstrap: %s", out)
	}
	launchctl("enable", target())
	return nil
}

// Uninstall stops and unloads the agent, removing it if this user owns it.
func Uninstall() error {
	if loaded() {
		launchctl("bootout", target())
	}
	if p := userPlistPath(); fileExists(p) {
		return os.Remove(p)
	}
	return nil
}

func fileExists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

// Start starts the installed agent, loading it first if needed.
func Start() error {
	if !Installed() || !usable() {
		return ErrNoManager
	}
	if !loaded() {
		if out, err := launchctl("bootstrap", domain(), plistPath()); err != nil && !loaded() {
			return fmt.Errorf("launchctl bootstrap: %s", out)
		}
	}
	if out, err := launchctl("kickstart", target()); err != nil {
		return fmt.Errorf("launchctl kickstart: %s", out)
	}
	return nil
}

// Stop stops the agent. It exits cleanly, so launchd does not restart it;
// it starts again at the next login or Start.
func Stop() error {
	if !Installed() || !usable() {
		return ErrNoManager
	}
	if !loaded() {
		return nil
	}
	if out, err := launchctl("kill", "SIGTERM", target()); err != nil && agentPID() != "" {
		return fmt.Errorf("launchctl kill: %s", out)
	}
	return nil
}

// Restart restarts the agent.
func Restart() error {
	if err := Start(); err != nil {
		return err
	}
	if out, err := launchctl("kickstart", "-k", target()); err != nil {
		return fmt.Errorf("launchctl kickstart -k: %s", out)
	}
	return nil
}

var (
	stateRe = regexp.MustCompile(`(?m)^\s*state = (\S+)`)
	pidRe   = regexp.MustCompile(`(?m)^\s*pid = (\d+)`)
)

func agentPID() string {
	out, err := launchctl("print", target())
	if err != nil {
		return ""
	}
	if m := pidRe.FindStringSubmatch(out); m != nil {
		return m[1]
	}
	return ""
}

// Status describes launchd's view of the agent.
func Status() string {
	if !Installed() {
		return "not installed"
	}
	if !usable() {
		return "installed, but there is no GUI login session to run it in"
	}
	out, err := launchctl("print", target())
	if err != nil {
		return "installed, not loaded"
	}
	state := "unknown"
	if m := stateRe.FindStringSubmatch(out); m != nil {
		state = m[1]
	}
	if m := pidRe.FindStringSubmatch(out); m != nil {
		return fmt.Sprintf("%s (pid %s)", state, m[1])
	}
	return state
}
