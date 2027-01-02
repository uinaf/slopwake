# Releasing

For Release build changes, run [Release](../.github/workflows/release.yml) manually on your branch.
Pull requests test only Debug. Manual runs verify and package an unsigned build with version `0.0.1`.
They cannot cut a version, sign, publish or update Homebrew.

On `main`, Release queues pushes and plans a version from Conventional Commits.
Breaking changes bump major, `feat` bumps minor, and `fix`, `perf` or `refactor` bumps patch.
Without a bump the run stops. Release passes the version and run number to `make` without writing a version back to the repo.
Local builds use the default version in [`project.yml`](../project.yml).

One job checks the release contract, runs all tests and builds the universal app on that commit.
Any failure blocks signing and publication. The shared signer signs and notarizes the app in isolation.
On `main`, Release smoke-tests and attests the signed ZIP. The publisher gets the same artifact ID,
including `SHA256SUMS`, and the planned notes.
Only complete releases go to inspection. Homebrew updates only after inspection passes.

## Recovery

Resolve the failure, then select **Re-run failed jobs** on the original `main` push run.
This keeps the original revision and reuses artifacts from successful jobs.
From the CLI, use the original run ID:

```sh
gh run rerun RUN_ID --failed
```

If the original artifacts expired or a draft conflicts, stop and inspect the release.
Never publish a draft by hand, replace its assets, or move a tag.
