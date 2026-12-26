# Releasing

[CI](../.github/workflows/release.yml) queues pushes to `main` and verifies each revision.
The shared planner uses Conventional Commits. Breaking changes bump the major version, `feat` bumps the minor version,
and `fix`, `perf`, and `refactor` bump the patch version.
CI passes the version and run number to `make build`. Releases never write a version back to the repository.
Local builds use the default in [`project.yml`](../project.yml).

The shared signer signs and notarizes the unsigned universal app in an isolated job.
CI smoke-tests the signed ZIP and attests that ZIP on `main`.
The publisher receives the same artifact ID, including `SHA256SUMS`, and the planned notes.
Only a complete release goes to inspection. The shared cask workflow runs after inspection succeeds.

Manual dispatch only rehearses verification and unsigned packaging with `0.0.1`.
It cannot cut a version, sign, publish, or update Homebrew.

## Recovery

Resolve the failure, then select **Re-run failed jobs** on the original `main` push run.
This keeps the original revision and reuses artifacts from successful jobs.
From the CLI, use the original run ID:

```sh
gh run rerun RUN_ID --failed
```

If the original artifacts expired or a draft conflicts, stop and inspect the release.
Never publish a draft by hand, replace its assets, or move a tag.
