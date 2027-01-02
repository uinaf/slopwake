# Agent guidance

## Start

- See [Contributing](CONTRIBUTING.md) for Xcode requirements and project generation.
- Run `make release-check` for docs-only changes. Run `make verify` for product,
  build, installer, release, or CI changes before handoff.
- Edit `project.yml`, never the generated `Slopwake.xcodeproj`.

## Boundaries

- Policy, detection, preferences persistence, and child-process contracts live in
  `Sources/SlopwakeCore/`.
- AppKit, SwiftUI, IOKit, and Service Management code lives in `SlopwakeApp/`.
- Keep signing and notarization credentials outside the repository; use them
  only at the release command boundary.
