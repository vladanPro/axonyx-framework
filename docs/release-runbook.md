# Axonyx Release Runbook

This is the framework-level release map for the first public Cargo release path.

It does not mean "publish now". Use it to decide when the system is ready and to avoid publishing crates in the wrong order.

## Release Goals

- Let new apps use a published `axonyx-runtime` dependency.
- Let Axonyx apps consume `axonyx-ui` as a Cargo package with `.ax` components and package CSS.
- Let developers install the public CLIs without cloning the framework repo.
- Keep the first release small, honest, and easy to explain.

## Package Order

Publish in dependency order:

1. `axonyx-core`
2. `axonyx-runtime`
3. `axonyx-lsp`
4. `create-axonyx`
5. `cargo-axonyx`

Why this order:

- `axonyx-core` depends on the already published, unchanged `axonyx-macros`.
- `axonyx-runtime` depends on `axonyx-core`.
- `axonyx-lsp` depends on `axonyx-core`.
- generated apps depend on `axonyx-runtime`.
- `axonyx-ui` is released independently and is not republished with every framework release.
- the CLIs should be published only after the packages they scaffold are available.

## Translation Catalogs V0 Patch

- Promote the runtime and framework release commits from `dev` through
  separate `main` PRs and wait for their `main` checks before publishing.
- Publish `axonyx-runtime` 0.8.4 first. It uses the existing `axonyx-core`
  0.8.3 package. After Cargo can resolve the runtime from crates.io, rehearse
  packaging and publish `cargo-axonyx` 0.8.9. No core, LSP, scaffold, or UI
  publication is required for this patch.
- Keep the existing registry CI pins until both packages are visible, then
  update the smoke pins in a separate change. In a clean Legura worktree,
  update its manifest, lockfile and tooling pin, use a fresh SQLite database,
  and run the language smoke against the compiled server. No local path patch
  or source-built CLI is allowed in this acceptance run.

## Current CI Gate

For the approved core 0.8.4 / CLI 0.8.10 redirect patch, follow the separate
[native redirect release gate](releases/native-redirect-0.8.10.md). Runtime
remains 0.8.4; only publish core and CLI, in that order, after green main CI.

## Server-rendered page metadata

Published Core and Runtime 0.8.6 fix metadata scope under nested layouts.
The published tools `create-axonyx 0.8.8` and `cargo-axonyx 0.8.12`
adopted 0.8.6 for preview, scaffold, and upgrade. The earlier 0.8.11
registry smoke could not build the metadata fixture under the stock site layout.
See the [0.8.12 tooling release gate](releases/metadata-tooling-0.8.12.md)
for the package checks and independent-user verification.

## PostgreSQL TLS roots tooling update

Published Runtime 0.8.7 uses the patched `webpki-roots 1.0.12` trust store.
The published tools `create-axonyx 0.8.9` and `cargo-axonyx 0.8.13`
adopt Runtime 0.8.7 for new apps, preview, and upgrade. Core remains at 0.8.6.
The locked CLI also resolves its HTTPS client to the same patched trust store.
The registry-only acceptance run passed with those exact pins.
Existing deployments must rebuild to pick up the fix.

## Reactive tables and first-posts tooling

The initial releases were Core and Runtime `0.9.0`, `axonyx-lsp 0.8.5`,
`create-axonyx 0.8.10`, and `cargo-axonyx 0.8.14`. Core's public
`AxEachBlock` changed for reactive expressions, so Core and Runtime move to a
new pre-1.0 minor. The tooling bundles that Runtime and also ships route-local
loader navigation, a SQLite first-posts scaffold, and better Melt and Doctor
output. The scaffold's UI 0.0.86 remains unchanged.

Promote the Runtime and framework candidates through `dev` to `main` and
verify both main CI runs. Publish Core first, wait for registry propagation,
then Runtime. Verify that the dependent tooling packages resolve the new
registry dependencies before publishing them. Do not publish macros or UI.

The initial registry run found that CLI `0.8.14` served WASM as
`application/octet-stream` in compiled production. CLI `0.8.15` fixes that.
The initial passing combination was scaffold `0.8.10`, CLI `0.8.15`,
and Runtime `0.9.0`. The default registry smoke's `reactive-table`
profile checks page metadata, table HTML, and the WASM
media type and bytes in both dev and compiled production. Use the three
release overrides together to check another published combination before
changing the defaults. Use `-Profile baseline` to reproduce the older toolchain.

## SQLite local environment patch

The published patch sequence was `axonyx-runtime 0.9.1` first, then
`cargo-axonyx 0.8.16` after Runtime was available on crates.io.
Core stays at `0.9.0`. The workspace
scaffolder default follows the new Runtime, but the published
`create-axonyx 0.8.10` is not republished. Run both repositories' main CI
before publishing their respective packages.

For registry acceptance, install `create-axonyx 0.8.10` and
`cargo-axonyx 0.8.16` with `--locked` in a separate tool directory and
create a new project outside the checkout:

```bash
create-axonyx sqlite-smoke --yes --template minimal --runtime-version 0.9.1
cd sqlite-smoke
cargo update -p axonyx-runtime --precise 0.9.1
```

Verify the lockfile resolves the runtime from crates.io, not Git or a local
path. Leave the generated `.env` on `memory` and configure direct SQLite
only in `.env.local` using `AX_SECRET_DB_DIALECT=sqlite` and
`AX_SECRET_DB_URL=sqlite://posts.db`. Run `cargo ax db migrate`,
`cargo ax db pull`, `cargo ax check`, and `cargo ax run dev`. Open the
home page before using the form, verify the empty-title error, and save a
draft. Verify the draft on both `/posts` and `GET /api/posts` before and
after restarting dev. This passed with the published packages and the
registry smoke and quickstart now use these pins.

Before publishing, `main` should be green in GitHub Actions.

The framework CI currently checks:

- formatting
- full framework workspace tests
- core smoke loop
- `cargo ax check`
- `cargo ax doctor --deny-warnings`
- `cargo ax build --clean`
- runtime workspace tests
- package-content rehearsal for runtime and CLI crates

The local equivalent from the framework repo is:

```bash
cargo fmt --all -- --check
cargo test
powershell -ExecutionPolicy Bypass -File scripts/smoke-core-loop.ps1 -Template site
powershell -ExecutionPolicy Bypass -File scripts/smoke-production-server.ps1 -Template site
powershell -ExecutionPolicy Bypass -File scripts/smoke-server-transports.ps1 -Template minimal
```

## Pre-Publish Checks

Run these before the first publish attempt:

```bash
git status --short
git submodule status
cargo fmt --all -- --check
cargo test
powershell -ExecutionPolicy Bypass -File scripts/smoke-core-loop.ps1 -Template site
powershell -ExecutionPolicy Bypass -File scripts/smoke-production-server.ps1 -Template site
powershell -ExecutionPolicy Bypass -File scripts/smoke-server-transports.ps1 -Template minimal
```

Then verify `axonyx-ui` from its repo:

```bash
cd H:/CODE/axonyx/axonyx-ui
cargo test
cargo package --list
npm run build
npm pack --dry-run
```

## Runtime Publish

Runtime has its own detailed runbook:

- `vendor/axonyx-runtime/docs/release-0.1.0.md`
- `vendor/axonyx-runtime/docs/publish-0.1.0.md`

The important rule is to wait for crates.io index propagation between crates:

```bash
cd H:/CODE/axonyx/axonyx-framework/vendor/axonyx-runtime
cargo publish -p axonyx-core
cargo publish -p axonyx-runtime
```

Do not continue to the next crate until Cargo can resolve the previous crate from crates.io.

## UI Publish

After runtime is available, publish `axonyx-ui` from the UI repo:

```bash
cd H:/CODE/axonyx/axonyx-ui
cargo test
cargo package
cargo publish
```

`axonyx-ui` public API includes:

- `Axonyx.package.toml`
- `@axonyx/ui` namespace metadata
- `src/foundry/*.ax`
- `src/css/index.css`
- package-served URL shape: `/_ax/pkg/axonyx-ui/index.css`

## CLI Publish

Publish CLIs only after runtime packages are available.

From the framework repo:

```bash
cd H:/CODE/axonyx/axonyx-framework
cargo package -p axonyx-lsp
cargo package -p create-axonyx
cargo package -p cargo-axonyx
cargo publish -p axonyx-lsp
cargo publish -p create-axonyx
cargo publish -p cargo-axonyx
```

After this, the desired install story is:

```bash
cargo install create-axonyx
cargo install cargo-axonyx
```

## Post-Publish Verification

### Action Refresh Patch

After Core 0.9.1, Runtime 0.9.2, and CLI 0.8.17 are available on crates.io:

- Run `pwsh -File scripts/smoke-registry-beta.ps1 -ScaffoldRelease 0.8.10 -CliRelease 0.8.17 -RuntimeRelease 0.9.2`.
- On the temporary Render pilot only, install CLI 0.8.17 with `--locked` from crates.io. Pin the pilot to Runtime 0.9.2, regenerate its lockfile before deploy, and verify that Core 0.9.1 and Runtime 0.9.2 resolve from the registry without Git or local patches.
- With an isolated PostgreSQL database, publish a test draft from an open `/posts?id=...` page. Verify that both the list and selected detail update in the same document, both data requests retain the query string, and anonymous users cannot see a second draft. Restart the web instance and check that both records persisted and the draft remains private.
- Keep the last verified baseline and public docs unchanged until the registry smoke and the Render pilot both pass.

### General Registry Smoke

Create one app in registry mode:

```bash
create-axonyx registry-site --yes --template site --runtime-source registry
cd registry-site
cargo ax check
cargo ax doctor --deny-warnings
cargo ax doctor --deploy render
cargo ax build --clean
cargo ax run dev
cargo ax run start --host 0.0.0.0 --port 3000
```

Expected result:

- app resolves `axonyx-runtime` from crates.io
- UI imports resolve through the package model
- package CSS is available through `/_ax/pkg/axonyx-ui/index.css`
- health probe returns JSON from `GET /__axonyx/health`
- readiness probe returns JSON from `GET /__axonyx/ready`
- Render deploy doctor reports `/__axonyx/ready` as the health-check path
- server request timeout resolves through `[server].request_timeout_seconds`
- server shutdown grace resolves through `[server].shutdown_grace_seconds`
- server max connections resolves through `[server].max_connections`
- Tokio production server logs graceful shutdown support
- Tokio production server logs the shutdown grace period
- `dist/index.html` is generated

## Git Tags And GitHub Releases

Create tags only after the matching crates.io publish and smoke verification pass.

Use package-scoped tags because the framework repository can publish multiple packages with different versions:

```bash
git tag create-axonyx-v0.1.34
git push origin create-axonyx-v0.1.34

git tag cargo-axonyx-v0.1.64
git push origin cargo-axonyx-v0.1.64
```

For runtime releases, tag from the standalone runtime repository:

```bash
cd H:/CODE/axonyx/axonyx-framework/vendor/axonyx-runtime
git tag axonyx-runtime-v0.1.28
git push origin axonyx-runtime-v0.1.28
```

For UI releases, tag from the UI repository:

```bash
cd H:/CODE/axonyx/axonyx-ui
git tag axonyx-ui-v0.0.0
git push origin axonyx-ui-v0.0.0
```

Then create a GitHub release for the tag with:

- the crates.io package name and version
- the Docker image tag, when relevant
- the most important user-facing changes
- upgrade notes such as `cargo ax upgrade && cargo ax build --clean`

Do not move published release tags. If a publish is wrong, ship a new patch version and tag the new version.

## Stop Conditions

Stop the release if:

- CI is red
- `cargo ax doctor --deny-warnings` fails on a fresh app
- `cargo package` changes the package contents unexpectedly
- crates.io cannot resolve an upstream crate after normal propagation time
- generated docs still describe only local path or Git-only flows

If a partial publish happens, do not rush the next crate. Update release notes honestly and continue only when the next package is ready.
