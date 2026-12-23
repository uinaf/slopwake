# Releasing

A push to `main` releases by commit type ([`.releaserc.json`](../.releaserc.json)).
If a release stops after its draft exists, fix the failing step and resume it:

```sh
gh workflow run ci.yml --ref main -f "release_version=$(sed -n '1p' VERSION)"
```

Never publish a draft by hand or reuse a tag with different bytes.
