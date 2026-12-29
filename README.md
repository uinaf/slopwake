![slopwake — keep your slopshop awake.](https://uinaf.dev/og/banner/slopwake.png)

# uinaf/slopwake

[Keep your slopshop awake.](https://slopwake.uinaf.dev)

A macOS 26+ menu-bar app. It holds one `/usr/bin/caffeinate` child while a
coding agent is active or a manual hold runs.

## Install

```sh
brew trust --cask uinaf/tap/slopwake
brew install --cask uinaf/tap/slopwake
```

Without Homebrew:

```sh
curl -fsSL https://raw.githubusercontent.com/uinaf/slopwake/main/scripts/install.sh | bash
# options: ... | bash -s -- --help
```

The installer checks the digest, signature, and Gatekeeper, then installs to
`~/Applications` without administrator access. Or download the ZIP from
[GitHub Releases].

## Use

- Manual hold for a chosen time.
- Pause automatic holds for a while or until resumed.
- Detection for OpenCode, Codex, Claude, and Cursor, desktop and CLI, each
  toggled separately.
- Display sleep stays allowed by default.
- Battery cutoff, or off.
- Start at Login: opt-in.

To keep the Mac and display awake even when OpenCode Desktop is idle, enable
**Detectors → OpenCode → Desktop** and **Keep Mac and display awake while open**.
This runs `caffeinate -dims` until you quit the last OpenCode desktop app.
Closing its windows can leave it running. Automatic pause and battery cutoff
still apply. Other holds keep their usual display setting.

The command-line detector includes background services and the tools they
run. It starts a hold when it sees CPU activity and releases it after 30
quiet minutes or when the process exits.

## Privacy

- Only preferences persist. Timers, detected processes, and activity reset on
  quit.
- Detection reads process identity, parents, terminal presence, and CPU
  counters. It never reads prompts, transcripts, files, windows, or network
  traffic.
- No accounts, analytics, telemetry, or network calls at runtime.
- Detection is best-effort. `slopwake` does not bypass closed-lid sleep without
  an external display, or corporate policy.

## Links

- [Contributing](CONTRIBUTING.md)
- [Security](https://github.com/uinaf/slopwake/security/policy)
- [MIT license](LICENSE)

[GitHub Releases]: https://github.com/uinaf/slopwake/releases
