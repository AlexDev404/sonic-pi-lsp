# Notes for coding agents

This repository is a command-line Sonic Pi:

- `cmd/` and `internal/`: the Go CLI (`sonicpi`) and service (`sonicpid`).
- `lint/`: the Ruby linter and formatter.
- `external/sonic-pi`: the Sonic Pi server, as a git submodule.
- `patches/`: the changes this repository makes to that submodule.
- `external/sonicpi-grandpiano`: the `:grandpiano` synth, as a git submodule.

Most tasks need no running server, so don't build or boot one unless your
task needs one:

| Task | Needs |
| --- | --- |
| Go code, the CLI's flags and output | `make build`, `go vet ./...`, `go test ./...` (the service tests use a fake server in `internal/service/testdata`) |
| The linter, the formatter, synth/FX/opt knowledge | `ruby -EUTF-8 lint/test/test_splint.rb` and `build/bin/sonicpi lint --use-defaults FILE`. These read the submodule's Ruby sources, not a built server. |
| Hearing that code plays (a new synth, `run`, `record`, the service) | The built server and the container setup below |
| macOS or Windows code (`*_darwin.go`, `*_windows.go`, `scripts/build-server-mac.sh`, the NSIS installer) | Cross-compile with `GOOS=darwin GOARCH=amd64 go vet ./...` (or `GOOS=windows`). The container can't run these, so the real check is CI: push, then read the `macos` and `windows` jobs of the Release workflow with `gh api`. |

## Running the server in a container

The container has no sound card. Sonic Pi 5's engine (SuperSonic) still
starts headless, but then it never answers the Ruby server's boot
handshake. The boot fails after 30 seconds with:

    The SuperSonic audio server did not respond within 30 seconds.
    It was started on port NNNNN but never answered the boot handshake.

Don't debug this, and don't try PipeWire, `snd-aloop` or ALSA settings.
Give the engine a dummy JACK server and tell Sonic Pi to use JACK. Two
routes are known to work. Try Route A first. If it doesn't boot, or you're
on a release package instead of a checkout, use Route B.

### Route A: build from the checkout and set `audio-driver`

```bash
# 1. Build dependencies (Ubuntu 24.04; the Rust toolchain must be on PATH too)
apt-get update && apt-get install -y --no-install-recommends \
  build-essential cmake ninja-build pkg-config git ruby ruby-dev libssl-dev \
  libaubio-dev libasound2-dev libjack-jackd2-dev libpipewire-0.3-dev libudev-dev \
  libfreetype-dev libcurl4-openssl-dev jackd2

# 2. The submodule, the server and the CLI. The first build takes several
#    minutes; build/external is reused after that.
git submodule update --init --recursive
scripts/build-server-linux.sh        # also applies patches/
make build                           # build/bin/sonicpi, build/bin/sonicpid

# 3. A JACK server with no hardware behind it (keep it running). Wait
#    for it: if the server boots before JACK is up, the engine starts
#    headless and the boot fails as above.
(jackd -d dummy -r 48000 > /tmp/jackd.log 2>&1 &)
jack_wait -w -t 10

# 4. A throwaway Sonic Pi home, so nothing touches ~/.sonic-pi
S=$(mktemp -d)
export SONIC_PI_HOME=$S/home SONICPI_LOG_DIR=$S/logs \
       SONICPI_STATE_DIR=$S/state XDG_RUNTIME_DIR=$S/xdg
mkdir -p $SONIC_PI_HOME $XDG_RUNTIME_DIR
build/bin/sonicpi config set audio-driver JACK

# 5. Boots on first use (about 4 seconds), then plays
build/bin/sonicpi eval 'play 60'
```

Export the four variables in every shell that runs `sonicpi`. The CLI
finds its running service through `SONICPI_STATE_DIR`/`XDG_RUNTIME_DIR`.
It finds the server through `SONIC_PI_HOME`, which also holds the
`audio-driver` setting. Without the variables it starts a second,
JACK-less service, and that one hangs at boot.

### Route B: name the JACK device in the audio settings file

Use this if Route A doesn't boot, or to run a release package without
building. Tested: Ubuntu 24.04 container, root, release
`sonicpi-cli_0.1.0-rc7_ubuntu-24.04_amd64.deb` (Sonic Pi 5.0.0,
SuperSonic 0.71.0), default home `~/.sonic-pi`, none of Route A's four
variables set.

How it differs from Route A: same dummy JACK server, but the device is
named in `v5-audio-settings.toml`. Sonic Pi passes `sound_card_name` to
SuperSonic as `-H`, so SuperSonic opens JACK directly.

```bash
# 1. Install the release (or build as in Route A and use build/bin/sonicpi below)
apt-get install -y --no-install-recommends ./sonicpi-cli_<version>_ubuntu-24.04_amd64.deb jackd2 ffmpeg

# 2. Dummy JACK, running BEFORE Sonic Pi boots
export XDG_RUNTIME_DIR=/tmp/xdg; mkdir -p -m 700 $XDG_RUNTIME_DIR
(jackd -n default -d dummy -r 48000 -p 1024 > /tmp/jackd.log 2>&1 &)
jack_wait -w -t 10               # prints "server is available"

# 3. Optional: check the device name SuperSonic sees ("JACK : system", 48000, 2 out)
/usr/lib/sonicpi-cli/sonic-pi/app/server/native/sonic-pi-supersonic --list-devices 2>&1 | grep -A3 'JACK :'

# 4. Name that device. Appending works whether or not the file exists yet
#    (the template only has commented-out keys and no [tables]).
F=${SONIC_PI_HOME:-$HOME}/.sonic-pi/config/v5-audio-settings.toml
mkdir -p "$(dirname "$F")"
grep -q '^sound_card_name' "$F" 2>/dev/null ||
  printf 'sound_card_name = "JACK : system"\nsound_card_sample_rate = 48000\n' >> "$F"

# 5. Play and record. The service starts on demand (systemd's user instance
#    isn't reachable in a container, so `sonicpi doctor` says so; ignore it).
#    If a server was already running from before step 4: sonicpi reboot
sonicpi run song.rb --record /abs/path/out.wav --no-synths
```

Success shows in `~/.sonic-pi/log/supersonic.log`:
`-H 'JACK : system' -> JACK : system` and
`aboutToStart: device='system' type='JACK' sr=48000`.
If it still says `headless (no audio device)`, JACK was down when the
server booted, or step 4 didn't write the file. Fix that, then `sonicpi reboot`.

Rules:
- `sound_card_sample_rate` must equal JACK's `-r`.
- Use the same `XDG_RUNTIME_DIR` in every shell that runs `sonicpi`. If you
  set Route A's four variables, export all of them in every shell too.
- `run --record` writes 48 kHz stereo 24-bit WAV, and it may include
  trailing silence: everything up to the code's last `sleep`, plus
  `--linger` (2 s by default). A 75 s piece can take over 90 s, so give the
  command a long timeout and wait for `Recorded to ...` before reading the file.

To make an MP3, find where the music ends, then trim, fade and encode:

```bash
ffmpeg -i out.wav -af "silencedetect=n=-50dB:d=1,volumedetect" -f null - 2>&1 | grep -E 'silence_start|max_volume'
# END = last silence_start + ~2 s; GAIN = about -1 minus max_volume (dB)
ffmpeg -i out.wav -af "atrim=0:END,afade=t=out:st=END-2.5:d=2.5,volume=GAINdB,alimiter=limit=0.95" \
  -c:a libmp3lame -q:a 2 out.mp3
```

### Checking that sound came out

`sonicpi record` captures the engine's output whether or not a device is
there. Start it in the background, play, then read the WAV's peak:

```bash
(build/bin/sonicpi record $S/out.wav --duration 6s > $S/rec.out 2>&1 &)
sleep 1
build/bin/sonicpi eval 'use_synth :grandpiano
play :c4
sleep 1
play :e4'
sleep 6; cat $S/rec.out
python3 - $S/out.wav <<'EOF'
import sys, wave
w = wave.open(sys.argv[1]); d = w.readframes(w.getnframes()); n = w.getsampwidth()
peak = max(abs(int.from_bytes(d[i:i+n], 'little', signed=True)) for i in range(0, len(d), n))
print('peak', peak / 2 ** (8 * n - 1))   # 0 means silence
EOF
```

### When it goes wrong

- **Look at the logs, not the processes.** Read `$SONIC_PI_HOME/.sonic-pi/log/supersonic.log` (the engine) and `daemon.log`, or run `build/bin/sonicpi logs --source daemon`.
  - `device-setup ... failed: no channels` or `headless (no audio device)` means JACK wasn't up when the server booted, or `audio-driver` isn't `JACK`. Check with `jack_lsp`, then `build/bin/sonicpi reboot`.
  - The engine's xrun warnings in `/tmp/jackd.log` and its `[overrun]` lines are normal here. The dummy driver keeps strict time on a shared CPU.
  - `open /dev/snd/seq failed` is MIDI. It's harmless.
- **Stopping and restarting.** `build/bin/sonicpi service stop` stops it, and `build/bin/sonicpi reboot` restarts the server after a config change. `sonicpi status` shows the state.
- **Killing processes.** Don't use `pkill -f sonicpi`: the pattern also matches the shell running the command, which kills your own tool call. Use `pkill -x sonicpid`, or kill the pid that `sonicpi status` shows.
- **Not this repository's job.** Don't install the `.deb` to test changes to this repository's code; build from the checkout. Route B installs a release `.deb` only to run music with a published release, and with `--no-install-recommends`, because its Recommends pull in PipeWire and none of the above needs it.

## Patching Sonic Pi

The submodule is pinned to a Sonic Pi release and isn't edited in place. Its
changes live in `patches/*.patch`, and `scripts/apply-patches.sh` applies
them. Applying is idempotent. `scripts/build-server-linux.sh`,
`scripts/stage.sh` and CI all run it.

`.gitmodules` sets `ignore = dirty`, so a patched submodule doesn't show in
`git status`. To change or add a patch:

```bash
cd external/sonic-pi
# edit files; for new files: git add -N PATH
git diff --binary > ../../patches/NAME.patch
git checkout -- . && git clean -fd   # back to the pinned release
cd ../.. && scripts/apply-patches.sh
```

After `scripts/update-sonic-pi.sh` moves the submodule to a new release, it
checks that the patches still apply. Refresh any patch that doesn't.

### patches/grandpiano.patch

This patch registers `:grandpiano`, an additive piano synth that uses only
core UGens, so it runs on SuperSonic. It adds `SynthGrandPiano` to
`app/server/ruby/lib/sonicpi/synths/synthinfo.rb`.

The synthdef itself isn't in the patch. It comes from the
`external/sonicpi-grandpiano` submodule (AlexDev404/sonicpi-grandpiano).
`scripts/apply-patches.sh` copies that repository's `grandpiano.scsyndef`
to `etc/synthdefs/compiled/sonic-pi-grandpiano.scsyndef`, using
`scripts/synthdef-rename.rb`. On the way it renames the def to
`sonic-pi-grandpiano` and its `decay` parameter to `decay_scale`.

- **Why `decay_scale`.** The opt is a stretch factor, and Sonic Pi treats an opt named `decay` as an envelope time: it scales it by the BPM and subtracts it in `duration:`.
- **Modulatable opts.** Only `amp` and `pan` are control-rate, so only they are marked modulatable.
- **Taking a new build of the synth:**
  1. Run `git submodule update --remote external/sonicpi-grandpiano`.
  2. Run `scripts/apply-patches.sh`.
  3. Commit the new submodule pointer.

  If the new build adds or renames opts, update `SynthGrandPiano` in the patch to match.
