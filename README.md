# Axonyx Framework

Axonyx is a Rust-first web framework and language layer for building low-JavaScript sites, docs, and future CMS-style applications with `.asx` pages, `.ax` backend modules, Cargo-native tooling, and Foundry UI.

Status: public beta loop.

Axonyx can already scaffold apps, render `.asx` pages, build static output, serve route-aware local previews, import Foundry UI from `axonyx-ui`, and publish deployable sites. It is not yet a full replacement for React, Next.js, or mature CMS platforms. The next runtime work is tracked in the GitHub issues and Wiki.

Current builds emit framework inspection artifacts under `dist/_ax`, including
the Melt graph, content manifests, and state manifests when Axonyx sources declare
state signals.

Opt-in [translation catalog validation](docs/translation-catalogs-v0.md)
checks JSON catalogs during build preflight and lists their sources in Melt.

## What Works Today

- JSX-like `.asx` authoring in `app/**/page.asx` and `app/**/layout.asx`
- nested app routes
- dynamic route params and query context
- route boundaries through `app/not-found.asx` and `app/error.asx`
- route-local `loader.ax` and `actions.ax` draft support
- first action patch response contract through `application/ax-patch+json`
- backend-oriented `.ax` files for loaders, actions, routes, and jobs
- static builds through `cargo ax build`
- route-aware dev/start server through `cargo ax run dev` and `cargo ax run start`
- strict project diagnostics through `cargo ax doctor --deny-warnings`
- early typed data checks for `type Post`, `List<Post>`, and `<Each>` field access
- first state bridge contracts through stable `SignalId`, `data-ax-signal`, and typed patch events
- first Melt state manifest for `state` declarations
- reusable Foundry UI imports through `@axonyx/ui/...`
- atomic SQLite/Postgres migrations through `cargo ax db ...`
- generated apps consuming published crates from crates.io

## Packages

This repository contains the public tooling packages:

- `create-axonyx` - project scaffolding CLI, similar in spirit to `create-next-app`
- `cargo-axonyx` - Cargo helper CLI exposed as `cargo ax ...`
- `axonyx-lsp` - persistent language server for editor diagnostics and formatting

Generated apps consume the runtime and UI packages through crates.io by default:

```toml
[dependencies]
axonyx-runtime = "0.9.1"
axonyx-ui = "0.0.86"
```

## Quick Start

Install the public CLI tools:

```bash
cargo install create-axonyx --version 0.8.10 --locked
cargo install cargo-axonyx --version 0.8.16 --locked
```

Install the published language server with `cargo install axonyx-lsp`, or use
`cargo install --path crates/axonyx-lsp` when developing it in this workspace.

Create and run a site:

```bash
create-axonyx my-site --yes --template site --runtime-version 0.9.1
cd my-site
cargo ax run dev
```

The default dev/start server uses the Tokio transport. The older standard
library transport remains available as a fallback while the production path
matures:

```bash
cargo ax run dev --transport std
```

For hosted starts, use the normal start command:

```bash
cargo ax run start --host 0.0.0.0 --port 3000
```

The legacy `--production-server` flag still selects Tokio for older deploy
scripts, but it is no longer required. The Tokio path installs a Ctrl+C
shutdown listener and a short connection drain window so hosted starts and
local previews can stop cleanly.

For Render-style deployment checks:

```bash
cargo ax doctor --deploy render
```

The Render check recommends the same Tokio-backed start command so local smoke
and hosted deploys exercise the same server path. It also reports the
recommended health-check path: `/__axonyx/ready`.

Production preview exposes a stable health probe for hosted platforms and load
balancers:

```text
GET /__axonyx/health
```

That endpoint is a cheap process liveness probe. Deployments should use the
separate readiness endpoint when traffic must wait for required database
connectivity:

```text
GET /__axonyx/ready
```

The Melt marks database-free applications as ready without requiring database
configuration. Database-backed applications run one non-retried SQLite or
Postgres probe and return `503` with a redacted error when the dependency is
unavailable.

Request reads default to a short production-safe timeout and can be tuned per
app:

```toml
[server]
request_timeout_seconds = 2
shutdown_grace_seconds = 5
max_connections = 1024
api_response_validation = "development"
```

Typed API routes can enforce their declared `-> Type` response at the runtime
boundary. `development` validates during `cargo ax run dev`, `always` also
validates compiled production responses, and `off` disables the check. A
mismatch is logged with its exact JSON path while clients receive a redacted
JSON `500` response.

This is intentionally a runtime choice, not an authoring burden: `.asx` pages,
`.ax` loaders and actions, and state patches keep the same shape while Axonyx chooses the
transport layer underneath.

The Tokio server path also exposes the first SSE probe:

```bash
cargo ax run dev
# open /__axonyx/events
```

This is the first `axonyx-server-net` step toward live patch streams, CMS event
feeds, and worker/build notifications.

Check and build:

```bash
cargo ax doctor --deny-warnings
cargo ax build --clean
```

The published-tool acceptance check is `scripts/smoke-registry-beta.ps1`.
It installs those exact CLI releases outside this checkout, scaffolds `site`,
`blog`, and `docs` against registry crates, then checks builds and the `site`
compiled HTTP server, guarded query redirects, UI assets, and 404 responses.
It checks loader-backed page metadata in both dev and compiled production.
It also rejects build output inside source folders without `--clean`.
A new scaffold pins `axonyx-ui 0.0.86`; the separate axonyx.dev site has
its own [runtime and UI versions](https://axonyx.dev/docs/getting-started).

See [Getting Started](docs/getting-started.md) for the app workflow and
[AGENTS.md](AGENTS.md) for a short map of the source and verification boundaries.

For full-stack apps, create and run ordered database migrations through the
same configured runtime adapter used by loaders, actions, and API routes:

```bash
cargo ax db migration create create_posts
cargo ax db status
cargo ax db migrate --dry-run
cargo ax db migrate
```

Production changes require `--env prod --confirm`. See
[Backend authoring](./docs/backend-authoring.md#database-migrations) for the
directory, checksum, rollback, and environment contracts.

Available templates today:

- `site` - the default static product/company site
- `blog` - a Markdown content collection with prerendered article routes
- `docs` - a static documentation shell with Getting Started, Components, Reference, and Examples
- `minimal` - the full-stack playground with loaders, actions, API routes, jobs, and database examples

The three static templates intentionally have different information
architectures, route trees, and output contracts. All of them build without a
database or application backend and include Aegis route/link checks.

From this repository, contributors can also run the scaffold locally:

```bash
cargo run -p create-axonyx -- my-site --yes --template site
```

## App Authoring Model

Recommended authoring path today:

- JSX-like `.asx` files in `app/**/page.asx` and `app/**/layout.asx`
- nested app routes with route-local `loader.ax` and `actions.ax` when needed
- imports from local app components via `@/components/...`
- imports from Axonyx UI packages via `@axonyx/ui/...`

Example route tree:

```text
app/
  layout.asx
  page.asx
  docs/
    page.asx
  components/
    page.asx
  blog/
    [slug]/
      page.asx
      loader.ax
```

Legacy indentation-first `.ax` syntax still exists for compatibility and reference work, but new examples and new framework authoring should prefer the JSX-like `.asx` direction.

Typed data is available in the JSX-like path:

```ax
page Blog() {

type Post {
  title: String
  slug: String
  summary?: String
}

data posts: List<Post> = loadPosts()

return ASX {
<Each items={posts} as="post">
  <Card title={post.title} />
</Each>
}
}
```

Route-local query functions can live next to the page:

```ax
query loadPosts() -> Post[] {
  data posts = db.posts.all()
  return posts
}
```

`cargo ax check` reports `axonyx-type` diagnostics when a typed page accesses a missing field such as `post.summary`.
Use `post?.summary` when a missing field is intentional and should render as an empty string.
Use `summary?: String` in the type when the field is part of the schema but optional.

Early UI state authoring is also available in JSX-like `.asx`:

```ax
page Settings() {

state theme = "silver"
state count: Number = 0

return ASX {
<select bind:value={theme}>
  <option value="silver">Silver</option>
  <option value="bronze">Bronze</option>
  <option value="gold">Gold</option>
</select>

<span bind:text={theme}>{theme}</span>
<input bind:value={count} />
}
}
```

Axonyx lowers this into stable `data-ax-signal` / `data-ax-bind` metadata and injects the small state bridge only when a page uses signal bindings. The browser bridge exposes `window.__axonyx.state` with `get`, `set`, `subscribe`, `applyPatch`, and `snapshot`.

The first Melt state manifest lives in `axonyx-core::state::build_state_manifest`.
It extracts top-level `.ax` state declarations into stable signal records with
`id`, `key`, `name`, `scope`, `ty`, and `initial`. Framework reports now assign
route-aware scopes such as `app:language:1`, `layout:docs:sidebarOpen:1`, and
`page:settings:filter:1`, while the runtime still keeps legacy `root:*` signal
keys compatible during the transition.

State declarations can be authored with explicit ownership:

```ax
app state language: String = "sr"
layout state sidebarOpen: Bool = false
page state filter: String = ""
```

Use `app state` for app-wide concerns like language or theme, `layout state` for
shared route shell state, and `page state` for local route state.
Action patch responses resolve short authoring names like `patch theme = ...`
through the route manifest before sending browser patches, so the client receives
the stable scoped signal key.

Use `ActionForm` to target route actions without manually wiring Axonyx transport
fields:

```ax
<ActionForm name="SetTheme">
  <select name="theme">
    <option value="silver">Silver</option>
    <option value="gold">Gold</option>
  </select>
  <ActionStatus state="pending">Saving theme...</ActionStatus>
  <ActionStatus state="complete">Theme saved.</ActionStatus>
  <ActionStatus state="error">Theme could not be saved.</ActionStatus>
  <ActionProgress />
  <Button type="submit">Apply</Button>
</ActionForm>
```

It renders a regular `form` pointed at `/__axonyx/action` and includes the
internal patch marker automatically. `ActionStatus` renders a status message that
is shown from the form lifecycle state managed by the small action runtime.
For multipart forms, `ActionProgress` exposes the actual transferred-byte
percentage without author-written JavaScript. The form also receives
`data-ax-upload-state`, `data-ax-upload-loaded`, `data-ax-upload-total`, and
`data-ax-upload-percent`; advanced components may listen for the stable
`axonyx:upload-start`, `axonyx:upload-progress`, `axonyx:upload-complete`, and
`axonyx:upload-error` events. Upload completion means request bytes reached the
server; `axonyx:action-complete` remains the signal that server processing
finished.
Route actions coerce declared `input:` fields before execution: `string` stays
text, `bool` accepts browser checkbox-style values such as `on`, and integer
fields such as `i64` / `u64` must parse successfully or the action fails with a
clear runtime error. Optional action inputs use `?`, for example
`summary?: string`; missing optional fields become `Null`, while missing required
non-boolean fields fail before the action body runs. Inputs can also define
literal defaults, such as `language?: string = "sr"` or `count: i64 = 0`.

## Common Commands

From an app root:

```bash
cargo ax doctor
cargo ax check
cargo ax fmt --check
cargo ax migrate asx --dry-run
cargo ax g component ThemeSwitcher
cargo ax g island CommandPalette
cargo ax g page settings/profile
cargo ax contracts
cargo ax api --openapi
cargo ax schema pull ./sample-posts.json --name Post
cargo ax actions
cargo ax content
cargo ax state
cargo ax build
cargo ax run dev
cargo ax test
```

`cargo ax fmt` formats project `.asx` and `.ax` sources through the same Rust
formatter that editor tooling can reuse. Use `cargo ax fmt --file app/page.asx`
for one file, `--stdout` for a non-mutating preview, `--stdin` for editor pipes,
or `--check` in CI. Formatter V0 owns whitespace only and does not rewrite
expressions, strings, imports, or embedded client code.

Axonyx uses `.asx` for pages, layouts, boundaries, and UI components while
keeping `.ax` for loaders, actions, API routes, domain code, and jobs. Existing
projects can preview and apply the mechanical migration with:

```bash
cargo ax migrate asx --dry-run
cargo ax migrate asx
```

`cargo ax api --openapi` writes `public/openapi.json` by default. Override the
path with `--out contracts/api.json`, use `--out -` for stdout, or set
`[api].openapi_output` in `Axonyx.toml`. The generated document title defaults
to `<app name> API` and its version follows the Cargo package version; both can
be overridden with `[api].title` and `[api].version`.

Inspect or pull another service's OpenAPI contract without executing remote
code:

```bash
cargo ax api inspect https://service.example/openapi.json
cargo ax api pull https://service.example/openapi.json --name service
cargo ax api pull https://service.example/openapi.json --name service \
  --expect-hash sha256:<canonical-document-hash>
```

Pull writes `.axonyx/contracts/service.openapi.json`. HTTPS is required for
remote hosts; loopback HTTP remains available for development and
`--allow-http` is an explicit escape hatch. Fetches have a ten-second timeout,
no redirects, and a 2 MiB response limit. Query strings are excluded from
reports so URL tokens are not persisted.

`cargo ax schema pull` accepts sample JSON as a draft, but it can also read a typed
envelope from an endpoint or file. When the source includes `schema`, Axonyx uses
that contract instead of guessing from `null` values:

```json
{
  "type": "List<Post>",
  "schema": {
    "Post": {
      "title": "String",
      "summary": "Optional<String>"
    }
  },
  "data": []
}
```

Use strict doctor mode in CI:

```bash
cargo ax doctor --deny-warnings
```

`cargo ax test` is reserved for Aegis, the future Rust-first QA runner for
component, route, and browser checks. In the current beta it is a preview
placeholder only; use `cargo ax check`, `cargo ax doctor --deny-warnings`, and
`cargo ax build --clean` for real validation today.

Use JSON output for editor tooling:

```bash
cargo ax doctor --format json
cargo ax routes --format json
cargo ax actions --format json
cargo ax state --format json
cargo ax contracts --format json
```

`cargo ax contracts` is the stable, versioned application contract surface for
tools. Contract V1 combines named `.ax` types, structured component props,
page data bindings, loader/action signatures, API routes, and scopes without
exposing the full internal Melt graph. Write it explicitly with:

```bash
cargo ax contracts --format json --out public/axonyx-contracts.json
```

Every production build also emits the same schema at
`dist/_ax/contracts/manifest.json`. Missing type annotations remain visible as
unknown/empty metadata unless a direct route-local loader call provides a
declared return contract. For example, `data posts = loadPosts()` inherits
`List<Post>` from `app/posts/loader.ax` when `loadPosts` returns `Post[]`.
Explicit page types are checked against that loader contract, and mismatches
fail `cargo ax check` instead of silently changing the public manifest.
When no route-local loader matches, a uniquely named shared query under
`app/**` can provide the same type contract. Route-local loaders take priority;
ambiguous shared query names fail diagnostics rather than depending on file
system traversal order.

UI package tooling uses the same structured prop shape. With `axonyx-ui`
installed, `cargo ax registry --format json` parses each registry component and
adds its `props` contract (`name`, `ty`, `required`, and `default`) without
changing the existing `cargo ax add` copy/install path.

## Build

`cargo ax build` scans backend-oriented `.ax` sources:

- `app/**/loader.ax`
- `app/**/actions.ax`
- `routes/**/*.ax`
- `jobs/**/*.ax`

and regenerates:

```text
src/generated/backend.rs
```

It also renders static page routes from `app/**/page.asx` into:

```text
dist/
  index.html
  docs/index.html
  components/index.html
  ...
```

Use a clean static output build when preparing deploy artifacts:

```bash
cargo ax build --clean
```

To choose another output directory:

```bash
cargo ax build --out-dir public-build --clean
```

Dynamic page routes are skipped unless they are listed in `Axonyx.toml`:

```toml
[prerender]
routes = [
  { route = "/blog/:slug", params = [{ slug = "hello-axonyx" }, { slug = "foundry-ui" }] },
]
```

That renders:

```text
dist/blog/hello-axonyx/index.html
dist/blog/foundry-ui/index.html
```

## Local Dev Server

Run the route-aware server:

```bash
cargo ax run dev
```

For a production-style process without dev live reload:

```bash
cargo ax run start --host 0.0.0.0 --port 3000
```

Inspect the route tree:

```bash
cargo ax routes
```

This lists `app/**/page.asx` page routes, `routes/**/*.ax` backend routes, dynamic params, nested layout count, and route-local `loader.ax` / `actions.ax` files.

Inspect route-local action contracts:

```bash
cargo ax actions
cargo ax actions --format json
cargo ax actions --route /posts
cargo ax actions --name CreatePost
cargo ax actions --name CreatePost --schema
```

This reports each `app/**/actions.ax` action, its route, and declared `input:`
fields with type, optional marker, and default value. It is the first small DX
step toward Axonyx endpoint/schema discovery without making developers guess
form contracts.

Inspect content collections:

```bash
cargo ax content
cargo ax content --format json
```

Configure early Melt-time content indexing in `Axonyx.toml`:

```toml
[content.collections.docs]
path = "content/docs"
extensions = ["md", "mdx"]
```

This indexes matching files into a content manifest today. Later runtime work can use the same manifest for docs, blog, and CMS routing.
During `cargo ax build`, configured collections are written to:

```text
dist/_ax/content/manifest.json
```

Route loaders can read configured content collections in preview/build:

```ax
query loadDocs() -> Doc[] {
  data docs = Content.Collection("docs")
    order slug asc
  return docs
}
```

Markdown entries expose `path`, `slug`, `extension`, `bytes`, `body`, and simple
frontmatter fields such as `title` or `description`.

## Adding Modules

Add a docs module into an existing app:

```bash
cargo ax add docs
```

Add the Foundry UI package when needed:

```bash
cargo ax add ui
```

`cargo ax add cms` and `cargo ax add blockbit` are reserved for the future
Blockbit CMS module. CMS stays outside framework core; Axonyx core provides the
runtime primitives that Blockbit will build on.

Today, `cargo ax add ui` and the `site` / `docs` templates use the published `axonyx-ui` Cargo package by default.

## Runtime Source Options

Generated apps can target:

- the crates.io package, `axonyx-runtime = "0.8.0"`
- a local Cargo `path` dependency into a checked-out runtime workspace
- the standalone Git repo at `https://github.com/vladanPro/axonyx-runtime`

Use `--runtime-source path` only when contributing to Axonyx itself from the framework workspace.

Use `--runtime-source git` when testing an unreleased runtime branch:

```bash
cargo run -p create-axonyx -- my-app --yes --runtime-source git
```

## Framework Development

When working on this monorepo itself:

```bash
git submodule update --init --recursive
cargo test
```

Run the core loop smoke test from the framework repo root:

```powershell
powershell -ExecutionPolicy Bypass -File scripts/smoke-core-loop.ps1 -Template site
```

The smoke test creates a temporary app, uses the local framework and local `axonyx-ui` when available, then runs:

```bash
cargo ax check
cargo ax doctor --deny-warnings
cargo ax build --clean
```

It passes only if the app has no strict doctor warnings/errors and `dist/index.html` is generated.

## Design Direction

Axonyx should stay Rust-first and compiler-assisted, not a React clone.

The preferred runtime direction is:

```txt
compile .ax
  -> static HTML with stable node ids
  -> dependency graph
  -> small runtime patcher
```

State and binding are separate concepts:

```txt
global/state = storage model
hard/soft = binding model
```

Preferred mental model:

```txt
Soft = snapshot
Hard = live handle
```

The server/runtime can be async internally, but Axonyx authoring should stay structured and declarative. Developers should place work into `loader`, `action`, `signal`, `<Await>`, and `job` instead of hand-orchestrating promise timing.

See [Structured Async In Axonyx](./docs/architecture/structured-async.md).

## Roadmap

The next framework spine is tracked as `Axonyx Runtime Core / The Melt`.

Primary GitHub issues:

- [#8 Epic: Axonyx Runtime Core / The Melt](https://github.com/vladanPro/axonyx-framework/issues/8)
- [#9 axonyx-server-net: migrate server to Hyper/Tokio](https://github.com/vladanPro/axonyx-framework/issues/9)
- [#10 axonyx-std-fs: capability FS and content collections](https://github.com/vladanPro/axonyx-framework/issues/10)
- [#11 axonyx-std-state: SignalId bridge and typed patches](https://github.com/vladanPro/axonyx-framework/issues/11)
- [#12 axonyx-std-auth: sessions, crypto, and policies](https://github.com/vladanPro/axonyx-framework/issues/12)
- [#13 axonyx-std-process: jobs, workers, and child processes](https://github.com/vladanPro/axonyx-framework/issues/13)
- [#14 Framework finishing layer after runtime core](https://github.com/vladanPro/axonyx-framework/issues/14)

Architecture references:

- [Next.js vs Axonyx](https://github.com/vladanPro/axonyx-framework/wiki/Next.js-vs-Axonyx)
- [The Melt](https://github.com/vladanPro/axonyx-framework/wiki/The-Melt)
- [Structured Async In Axonyx](https://github.com/vladanPro/axonyx-framework/wiki/Structured-Async-In-Axonyx)
- [Axonyx Modules](https://github.com/vladanPro/axonyx-framework/wiki/Axonyx-Modules)
- [Axonyx CLI](https://github.com/vladanPro/axonyx-framework/wiki/Axonyx-CLI)

## Docs

The structured docs index lives in:

```text
docs/README.md
```

Recommended reading order:

- `docs/overview.md`
- `docs/ax-v2-authoring.md`
- `docs/architecture/structured-async.md`
- `docs/templates.md`
- `docs/backend-authoring.md`
- `docs/release-runbook.md`

Drafts and lower-level architecture notes should live in `docs/`, not in the top-level README.

## Links

- Main site: https://axonyx.dev
- React adapter site: https://react.axonyx.dev
- Runtime repo: https://github.com/vladanPro/axonyx-runtime
- UI package: https://github.com/vladanPro/axonyx-ui
- React adapter: https://github.com/vladanPro/axonyx-react
- crates.io user: https://crates.io/users/vladanPro

## Repo Layout

```text
crates/
  axonyx-lsp/
  cargo-axonyx/
  create-axonyx/
vendor/
  axonyx-runtime/
docs/
```
