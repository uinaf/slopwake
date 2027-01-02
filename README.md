![slopwake — keep your slopshop awake.](https://uinaf.dev/og/banner/slopwake.png)

# uinaf/slopwake

[Keep your slopshop awake.](https://slopwake.uinaf.dev)

This macOS 26+ menu-bar app runs one `/usr/bin/caffeinate` process to keep
your Mac awake while a coding agent is active or a manual hold runs.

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

## Try a manual hold

Open `slopwake.app`, click its menu bar icon and choose **manual hold → 30 minutes**.
Reopen the menu and look for **awake · manual** and the time left at the top.
If automatic detection is also keeping your Mac awake, it shows **awake · manual + automatic**.
To end the timer early, choose **manual hold → end manual hold**.

If you see **battery limited**, plug in your Mac and check again. With a
cutoff set (15% by default), Slopwake suspends holds if the power source is
unknown. On battery, it suspends them when the charge is unreadable or at
or below the cutoff.

## Updates

Turn on **updates → automatic updates** to check GitHub at launch and daily
while Slopwake runs. **Check for updates…** does a one-time check. Both download
a newer stable release and install it when you quit. Open Slopwake again to
use the new version. You can cancel a pending update in the same menu.

Slopwake verifies the ZIP checksum, developer signature and Gatekeeper approval.
It needs permission to replace the app. If installation fails, automatic
downloads turn off until you enable them again. If you manage updates with
Homebrew, leave automatic updates off and run `brew upgrade --cask uinaf/tap/slopwake`.

## Use

Choose a [manual hold](#try-a-manual-hold) duration. Under **automatic detection**,
pause automatic holds for 30 minutes, an hour or until you resume them.
Under **options**, change or disable the battery cutoff, keep the display
awake or opt into starting at login. By default the display can sleep.

Under **detectors**, set **desktop** and **command line** independently
for OpenCode, Codex, Claude and Grok Build:

- **Off** ignores that detector.
- **While active** (default) holds during detected activity and for up to 30
  quiet minutes, or until the process exits. CLI activity includes tools the agent runs.
- **While running** keeps the Mac and display awake (`caffeinate -dims`) until
  the last matching app or process quits. Closing windows can leave an app running.
  **Background CLI services can keep both awake indefinitely.**

Automatic pause and battery cutoff still apply. Other holds keep their usual display setting.

Grok Build inherits your Cursor settings. The CLI detector supports unified and
standalone Grok binaries. The legacy Cursor CLI is no longer supported.

## Privacy

- Preferences and update failure status persist. Timers, detected processes, and activity reset on
  quit.
- Detection reads process identity, parents, terminal presence, and CPU
  counters. It never reads prompts, transcripts, files, windows, or network
  traffic.
- No accounts, analytics or telemetry. Update checks are off by default.
  If requested, Slopwake contacts GitHub for releases. Detection stays local.
- Detection is best-effort. `slopwake` does not bypass closed-lid sleep without
  an external display, or corporate policy.

## Links

- [Contributing](CONTRIBUTING.md)
- [Security](https://github.com/uinaf/slopwake/security/policy)
- [MIT license](LICENSE)

[GitHub Releases]: https://github.com/uinaf/slopwake/releases
