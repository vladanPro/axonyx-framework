# Backend Authoring

Axonyx backend authoring is moving toward a framework-native shape instead of a thin copy of another ecosystem.

## Current Top-Level Blocks

- `route`
- `loader`
- `query`
- `action`
- `job`

## Comments and Editor Documentation

Backend `.ax` files accept `//` on its own line or after a statement. `//`
inside a quoted string is part of the string, not a comment. Put `///` lines
immediately above a declaration to show Markdown documentation in editor hover.

```ax
/// Returns the default post visibility used by the editor.
export fn defaultStatus() -> String {
  return "draft" // Publishing is a separate action.
}
```

The formatter preserves comments. A blank line separates a doc comment from
the declaration below it. Block comments (`/* ... */`) are not supported in
backend `.ax` files.

## Example

```ax
query loadPosts() -> Post[] {
  data posts = db.posts.where({ status: "published" }).order({ created_at: "desc" }).limit(6).all()
  return posts
}
```

Pages can consume route-local query functions without a manual API fetch:

```ax
page Posts() {
  data posts = loadPosts()

  return ASX {
    <Each items={posts} as="post">
      <Card title={post.title} />
    </Each>
  }
}
```

`loader PostsList` and `load PostsList` remain supported for compatibility, but new templates prefer `query loadPosts()` and `data posts = loadPosts()`.

## Credential Login (Unreleased)

Credentials belong to the application database, separately from the public
user contract. Never accept a caller-supplied user ID as proof of identity or
return a credential record in an HTTP response.

```ax
type Credential {
  user_id: String
  email: String
  password_hash: String
}

query resolveCredential(email: String) -> Credential? {
  return db.credentials.where({ email: input.email }).first()
}

route POST "/api/login" {
  input:
    email: String
    password: String
  before Login.throttle(input.email, 5, 60)
  data credential = resolveCredential(input.email)
  data verified = Password.verifyOptional(input.password, credential?.password_hash)
  require verified
  require credential
  Session.create(credential.user_id, {})
  return json("ok")
}

action Logout() {
  Session.destroy()
  return ok()
}
```

Missing accounts and wrong passwords return the same `401` response, without
issuing a session. A corrupt stored hash is an operational failure, not a
successful login. Generate stored hashes server-side with
`axonyx_runtime::password::AxPassword::hash`; `.ax` hashing is not exposed yet.

This tested SQLite pattern is not complete production authentication. Add
login rate limiting, account-enumeration timing protection, CSRF protection,
password policy/reset flows, and secure-cookie configuration for deployment.
The smoke fixture uses a known test password and must never provision real users.

`before Login.throttle(key, attempts, seconds)` is a route-only admission guard.
Place it before data lookups or other operations. Attempts and seconds must be
integer literals in `1..1000` and `1..86400`. Each guard shares a process-local
fixed-window limiter across requests with at most 4096 keys. Every admitted
attempt counts, including success. A blocked request returns generic `429`,
`Retry-After` rounded up to whole seconds and `Cache-Control: no-store`.

The key must be a String selected by server policy. Do not use passwords,
sessions or untrusted forwarded headers. Account-only limits can be abused to
deny access to a victim. Canonicalize keys consistently with account lookup;
case-insensitive account lookup must not use a case-sensitive throttle key to
allow spelling variations to bypass the budget. This example is not a complete
multi-dimensional login policy. Limits reset on process restart and are not shared across replicas.
`Password.verifyOptional` runs dummy verification when the credential is absent.
Its second argument must be a String field on a typed optional record, before
`require credential` narrows it. Existing `Password.verify` behavior is unchanged.
This removes the missing-account hashing shortcut, not all end-to-end timing differences.

## Permission Policy

### Browser mutation boundary (unreleased)

Actions and unsafe backend HTTP requests reject mismatched Origin/Referer or
cross-site Fetch Metadata with 403 and no-store before handler execution.
GET, HEAD and OPTIONS are exempt: do not implement mutations in GET handlers.
Cookie-less CLI clients without origin metadata remain supported. Cookie-bearing
mutations must provide matching Origin/Referer or same-origin Fetch Metadata.
Same-site requests are not trusted as same-origin. Forwarded host headers are
ignored: reverse proxies must preserve the public Host including explicit port.
Both server modes use `axonyx_runtime::mutation_security::rejects_mutation_request`.
For production proxies, configure a canonical public origin:

```toml
[server]
public_origin = "https://axonyx.dev"
```

With this setting, Origin/Referer must match scheme, host and effective port;
default ports (HTTPS 443, HTTP 80) normalize consistently. Internal Host and
forwarded headers cannot change the configured target. Browser mutations need
Origin/Referer even with same-origin Fetch Metadata. Cookie-less metadata-free
CLI requests remain permitted. Invalid configuration fails check/build/start.
Rebuild compiled applications after changing this build-time setting.
This is not a session-bound CSRF token API or authentication. Explicit
cross-origin integrations and token policy remain follow-up work.

### Session-bound CSRF foundation (unreleased)

Managed session refresh is an explicit mutation, not an automatic request hook:

```ax
action RefreshSession() {
  require Auth.subject else redirect("/login")
  Session.refresh()
  return ok()
}
```

The same session ID and CSRF proof remain valid; refresh reissues the HttpOnly
cookie. Missing, expired or revoked sessions cannot be refreshed. Browser refresh
requests must pass origin and CSRF guards. GET/HEAD/OPTIONS cannot refresh.
`AX_SECRET_SESSION_TTL_SECONDS` controls sliding expiry;
`AX_SECRET_SESSION_ABSOLUTE_TTL_SECONDS` caps lifetime from creation (default
30 days). Refresh cannot move that absolute deadline. Cookie Max-Age is capped
to the remaining lifetime. This is not JWT refresh or session-ID rotation.
Built-in memory, SQLite and Postgres stores update live rows atomically rather
than upserting, so a delayed refresh cannot recreate a deleted session. Custom
session stores must implement atomic `refresh_live`; the default fails closed.

The Rust `AxSessionManager` now provides `csrf_token(request, secret, now)` and
`verify_csrf(request, token, secret, now)`. Proofs are HMAC-signed and checked
against the active server-side session. Logout, expiration, session replacement
and key rotation invalidate old proofs; refresh of the same session preserves
them. Use a cryptographically random signing secret with at least 32 bytes.

Projects using managed sessions now expose `GET /__axonyx/csrf`, returning a
private `no-store` response with `{ "token": "axcsrf1...." }` for an active session
or a signed anonymous proof before login. Cross-site token reads are rejected. Unsafe
requests with an active session require `X-Axonyx-CSRF` or an explicit `__ax_csrf`
form/JSON field before executing the action/API handler. Header proof takes
precedence; URLs and cookies are never proof sources. Errors fail closed.

The action bridge loads a fresh proof before submission and only sends it to a
same-origin action; requests carrying proofs do not follow redirects. Session
uploads use fetch rather than redirect-following XHR (upload progress is limited
on this path). Local action forms rendered by Axonyx receive a hidden `__ax_csrf`
field at HTTP delivery, including without JavaScript. Build artifacts contain only
a placeholder; personalized responses are no-store. Anonymous proofs use a signed,
30-minute HttpOnly, SameSite=Strict cookie (`__Host-axonyx-csrf`, Secure, Path=/,
no Domain in production; a separate non-Secure name on loopback development).
Browser mutations require this proof before login too. Metadata-free, cookie-free
API clients keep their existing authentication path. Legacy signed-cookie auth
and arbitrary raw-HTML forms are not automatically integrated. Form-containing
streamed responses are buffered for injection. Refresh an expired anonymous form.
Custom Rust servers must call the helpers themselves. Keep origin checking and
authorization; never place proofs in URLs, logs, public snapshots or shared caches.

Keep permissions in application-owned tables. `Auth.subject` identifies a valid
server-side session; it is not a role or permission claim. Resolve the user and
then look up a grant on each protected request:

```ax
type User {
  id: String
  email: String
}

type UserPermission {
  id: Int
  user_id: String
  permission: String
}

query resolveUser(subject: String) -> User? {
  return db.users.where({ id: input.subject }).first()
}

query resolvePermission(userId: String, permission: String) -> UserPermission? {
  return db.user_permissions.where({ user_id: input.userId, permission: input.permission }).first()
}

route GET "/api/publish" -> User {
  require Auth.subject
  data user = resolveUser(Auth.subject)
  require user else notFound()
  data grant = resolvePermission(user.id, "articles.publish")
  require grant else forbidden()
  return json(user)
}
```

Without a session, the route returns `401`. A signed-in user without the grant
gets `403`. Grant changes take effect on the next request because the database,
not the cookie, owns the permission. This is a route-level pattern, not a
built-in RBAC engine; the app owns its permission schema and assignment rules.

## Current Query Clauses

- `where`
- `order`
- `limit`
- `offset`

## Raw SQL Escape Hatch

Use `db.<table>.all()` for normal reads. When Axonyx does not have the query
shape yet, use `db.query(...)` with a SQL string and variadic parameters:

```ax
query loadPublishedPosts() -> Post[] {
  data posts = db.query("select * from posts where status = ?", "published")
  return posts
}
```

Current v0 rules:

- backend-only
- SELECT/WITH statements only
- parameters are passed separately; do not concatenate user input into SQL
- errors still pass through the Axonyx DB error translator

## Current Mutation Steps

- `insert`
- `update`
- `delete`
- `transaction`
- `patch`
- `revalidate`
- `return`
- `send`

## Runtime Contract

Generated backend handlers lower into runtime request types such as:

- `AxQueryRequest`
- `AxRawSqlRequest`
- `AxInsertRequest`
- `AxUpdateRequest`
- `AxDeleteRequest`
- `AxTransactionRequest`
- `AxSendRequest`

That separation is important:

- `.ax` authoring owns developer ergonomics
- lowering owns execution shape
- runtime owns environment and transport behavior

## OpenAPI Export

Axonyx API declarations remain the source of truth. Export their OpenAPI 3.1
view without choosing an output path on every run:

```bash
cargo ax api --openapi
```

The default output is `public/openapi.json`. Use `--out -` for stdout or
`--out path/to/openapi.json` for a one-off override. Project defaults can live
in `Axonyx.toml`:

```toml
[api]
openapi_output = "public/openapi.json"
title = "Acme Public API"
version = "1.0.0"
```

Without explicit title/version values, Axonyx uses `<app name> API` and the
Cargo package version. Parent output directories are created automatically.

Remote contracts use a separate inspect/pull flow so sample-payload type
inference and API interoperability cannot be confused:

```bash
cargo ax api inspect https://service.example/openapi.json
cargo ax api inspect https://service.example/openapi.json --format json
cargo ax api pull https://service.example/openapi.json --name service
```

`inspect` validates OpenAPI 3.x structure and reports title, API version, path,
operation, schema, Axonyx semantic contract hash, and canonical document hash.
`pull` performs the same validation before writing a deterministic pretty JSON
snapshot to `.axonyx/contracts/<name>.openapi.json`.

Use `--expect-hash sha256:<canonical-document-hash>` to pin the exact fetched
document. This compares computed content rather than trusting a hash declared
inside the remote document. Remote hosts require HTTPS by default. Loopback
HTTP is allowed for local development; other plain HTTP endpoints require the
explicit `--allow-http` flag. Requests do not follow redirects, time out after
ten seconds, and reject bodies larger than 2 MiB.

## Atomic Transactions

Use `transaction {}` when several database writes must either all succeed or
all roll back:

```ax
action publishPost(id: String, title: String) {
  transaction {
    db.posts.where({ id: input.id }).update({
      title: input.title,
      status: "published"
    })
    db.audit.insert({
      post_id: input.id,
      event: "post.published"
    })
    db.drafts.where({ post_id: input.id }).delete()
  }

  return ok()
}
```

Transaction V1 rules:

- the block must contain at least one operation
- only `insert`, `update`, and `delete` are allowed inside the block
- expressions are evaluated before preview data is changed
- SQLite uses one immediate transaction and Postgres uses one pooled client transaction
- every touched resource participates in normal action invalidation
- direct SQLite and Postgres transports are supported
- API transport, MySQL, and the memory adapter fail explicitly instead of pretending to be atomic

Do not place redirects, state patches, messages, or external side effects inside
the transaction. Perform those after the block succeeds. Nested transactions
and raw SQL transaction steps are intentionally outside the V1 contract.

## Action Patch Protocol

Actions can now emit state patches for progressive interactivity:

```ax
action SetTheme
  input:
    theme: string

  patch theme = input.theme
  return ok
```

When a form/action request sends `Accept: application/ax-patch+json` or
`__ax_patch=1`, the dev server returns:

```json
{
  "ok": true,
  "redirect": "/",
  "patches": [
    { "op": "set", "signal": "root:theme:1", "value": "gold", "source": "action" }
  ]
}
```

The browser can pass each patch to `window.__axonyx.state.applyPatch(...)`.
For the current V1 contract, a simple identifier such as `theme` lowers to
`root:theme:1`. Explicit signal strings such as `patch "root:theme:2" = value`
remain available as an escape hatch until The Melt owns a full cross-file signal
binding table.

When a rendered page contains a form whose `action` points at
`/__axonyx/action`, Axonyx injects a small action runtime. It submits the form as
`application/ax-patch+json`, adds `__ax_patch=1`, applies returned patches through
`window.__axonyx.state.applyPatch(...)`, and falls back to redirect navigation
when no patches are returned.

Patch responses are validated against the route's current state manifest when
the signal is known. For example, a patch targeting `state count: Number = 0`
must return a numeric patch value instead of a string.

## Env Convention

Examples:

- `Runtime.Env.public.app_name` -> `AX_PUBLIC_APP_NAME`
- `Runtime.Env.secret.db_url` -> `AX_SECRET_DB_URL`
- `Runtime.Env.secret.db_dialect` -> `AX_SECRET_DB_DIALECT`
- `Runtime.Env.secret.db_transport` -> `AX_SECRET_DB_TRANSPORT`

## Database Check

Use `cargo ax db check` to verify the active database contract from `.env`,
`.env.local`, and the shell environment.

SQLite introspection is available first:

```env
AX_SECRET_DB_URL=sqlite://data/app.db
AX_SECRET_DB_DIALECT=sqlite
AX_SECRET_DB_TRANSPORT=direct
```

For Supabase/Postgres, use the database connection string, not the Supabase
dashboard URL:

```env
AX_SECRET_DB_URL=postgresql://postgres:<password>@db.<project-ref>.supabase.co:5432/postgres
AX_SECRET_DB_DIALECT=postgres
AX_SECRET_DB_TRANSPORT=direct
DB_POOL_MAX_SIZE=10
DB_POOL_TIMEOUT_MS=5000
```

Current Postgres behavior:

- Direct runtime queries use a lazy, process-shared connection pool.
- Compiled Axum requests execute synchronous rendering and database work on
  Tokio's blocking pool instead of occupying async network workers.
- `DB_POOL_MAX_SIZE` controls the maximum open connections; the default is `10`.
- `DB_POOL_TIMEOUT_MS` controls how long checkout waits; the default is `5000`.
- `cargo ax db check` validates the connection and lists visible tables.
- The printed URL is redacted before display.
- The same contract works with local PostgreSQL and hosted providers such as Supabase.

## Database Schema Pull

Use `cargo ax db pull` to write the current database schema snapshot to:

```text
.axonyx/db/schema.json
```

In backend `.ax` files, the Axonyx language server suggests tables and views
when you type `db.`. It reads this local snapshot, never the live database.
Run `cargo ax db pull` after a schema change; the next completion uses the
updated snapshot without restarting the editor.
After `db.posts.`, completion suggests Axonyx query operations. Inside
`db.posts.where({ ... })`, it suggests columns from that resource, excluding
keys already present. For tables, write suggestions require an appropriate
chain: `insert` directly on the table, or `update` and `delete` after a filter.

Current behavior:

- SQLite and Postgres/Supabase table, view, and column introspection is supported.
- The JSON manifest includes a deterministic schema hash, raw SQL types, mapped
  Axonyx types, and generated row contract names.
- `app/generated/db.ax` is generated beside the manifest by default.
- `cargo ax check` rejects unknown `db.*` resources, unknown fields in
  `where`/`order`/`insert`/`update`, and writes through read-only views.
- `cargo ax db check` compares the live schema hash with the pulled manifest and
  fails when they differ.
- Existing schema output is overwritten, so rerun the command after changing the database.

Example:

```bash
cargo ax db pull
cargo ax db pull --out .axonyx/db/schema.json
cargo ax db pull --schema legura
```

Postgres defaults to `public`. Pass `--schema` to pull a different schema;
`cargo ax db check` reuses the selection from the default generated manifest.
The flag does not change database permissions or the runtime search path.
Configure the application's Postgres role to resolve unqualified table names
in the selected schema when running the app.

Example generated contract:

```ax
export type PostsRow {
  id: Int
  title: String
  summary: Optional<String>
  published_at: Optional<DateTime>
}

export type PostsCreateInput {
  id: Optional<Int>
  title: String
  summary: Optional<String>
  published_at: Optional<DateTime>
}

export type PostsUpdateInput {
  id: Optional<Int>
  title: Optional<String>
  summary: Optional<String>
  published_at: Optional<DateTime>
}
```

Use the generated row type in loader/action return contracts rather than
duplicating the database shape by hand:

```ax
export query loadPosts() -> List<PostsRow> {
  return db.posts.where({ status: "published" }).all()
}
```

The JSON manifest is the authoritative resource catalog. The generated `.ax`
file makes those rows available to the existing Axonyx type and API contract
pipeline. Commit both generated artifacts so CI and production builds stay
deterministic without live database credentials. Raw `db.query()` remains the
explicit escape hatch for database names that cannot be represented by the
Axonyx DSL.

For mutations, `cargo ax check` also verifies literal and direct `input.*`
values against pulled column types. Inserts must provide every non-null column
without a database default. Nullable/defaulted columns and SQLite integer
primary keys remain optional, while every generated update field is optional.
Complex runtime expressions stay allowed until their type can be proven by the
compiler; Axonyx does not guess and emit false-positive errors.

## Database Migrations

Axonyx V1 migrations are ordered SQL pairs owned by the application. Configure
their directory in `Axonyx.toml`:

```toml
[db]
migrations = "db/migrations"
```

Create a migration:

```bash
cargo ax db migration create create_posts
```

This creates one immutable migration directory:

```text
db/migrations/
  20260901123456_001_create_posts/
    up.sql
    down.sql
```

Both files must contain executable SQL. Axonyx owns the transaction boundary,
so migration files must not contain `BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`,
or `RELEASE` statements.

Use the safe inspection and execution flow:

```bash
cargo ax db status
cargo ax db status --format json
cargo ax db migrate --dry-run
cargo ax db migrate
cargo ax db rollback --dry-run
cargo ax db rollback
```

`status` and both dry-run commands are read-only. The first successful apply
creates `_axonyx_migrations`; applying SQL and recording its version/checksum
happen in the same database transaction. Rollback can only remove the latest
applied migration and also runs atomically.

The default profile loads `.env` followed by `.env.local`. Named profiles load
`.env` followed by `.env.<name>`, before shell values are applied:

```bash
cargo ax db status --env staging
cargo ax db migrate --env prod --dry-run
cargo ax db migrate --env prod --confirm
```

Production apply and rollback commands refuse to run without `--confirm`.
Axonyx prints the target driver and redacted URL, rejects missing/out-of-order
migration files, and fails if an already-applied checksum differs from disk.

V1 supports persistent direct SQLite files and Postgres transports. Ephemeral
SQLite `:memory:` databases are rejected because migration history would vanish
with the connection. API transport migrations, schema diff generation, seeds,
and multi-step rollback are deliberately not claimed yet.

For deeper draft details, see:

- [Reactivity v1](./reactivity-v1.md)
- [IR v1](./ir-v1.md)
