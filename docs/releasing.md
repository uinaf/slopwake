# Releasing

[Release](../.github/workflows/release.yml) queues pushes to `main`. The shared planner uses Conventional Commits
and stops the run when there is nothing to release. Breaking changes bump the major version, `feat` bumps the minor version,
and `fix`, `perf`, and `refactor` bump the patch version.
Otherwise one job checks the release contract, runs every test and builds the universal app on that exact commit.
If any of them fails, nothing is signed or published. That job passes the version and run number to `make`. Releases never write a version back to the repository.
Local builds use the default in [`project.yml`](../project.yml).

The shared signer signs and notarizes the unsigned universal app in an isolated job.
The workflow smoke-tests the signed ZIP and attests that ZIP on `main`.
The publisher receives the same artifact ID, including `SHA256SUMS`, and the planned notes.
Only a complete release goes to inspection. The shared cask workflow runs after inspection succeeds.

Manual dispatch only rehearses verification and unsigned packaging with `0.0.1`. Use it on a branch that changes
the Release build, because pull requests only test the Debug build.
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
