# Contributing

Requires full Xcode; [`project.yml`](project.yml) sets the deployment target.

```sh
make project              # generate Slopwake.xcodeproj from project.yml
open Slopwake.xcodeproj
make verify               # full local gate
```

Focused targets live in the [`Makefile`](Makefile).

## Website

Edit [`website/`](website/). Run `make website` and serve `dist/website/` at the
site root to check the download link. It points to the latest release page
until GitHub confirms the immutable ZIP download. Cloudflare Workers Builds
deploys [the Worker](wrangler.jsonc) to [slopwake.uinaf.dev](https://slopwake.uinaf.dev)
on each push to `main`. Keep the Worker build independent of Xcode.
