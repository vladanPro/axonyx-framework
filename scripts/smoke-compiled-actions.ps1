param(
  [int] $Port = 3921,
  [string] $WorkDir = ""
)

$ErrorActionPreference = "Stop"

$frameworkRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$ownsWorkDir = [string]::IsNullOrWhiteSpace($WorkDir)
if ($ownsWorkDir) {
  $WorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("axonyx-compiled-actions-" + [guid]::NewGuid().ToString("N"))
}

$WorkDir = [System.IO.Path]::GetFullPath($WorkDir)
$appName = "compiled-actions-smoke"
$appRoot = Join-Path $WorkDir $appName
$stdout = Join-Path $WorkDir "server.out.log"
$stderr = Join-Path $WorkDir "server.err.log"
$serverProcess = $null
$originalLocation = Get-Location
$originalDbDialect = $env:AX_SECRET_DB_DIALECT
$originalDbUrl = $env:AX_SECRET_DB_URL
$originalSessionKey = $env:AX_SECRET_SESSION_KEY
$originalSessionCookieSecure = $env:AX_SECRET_SESSION_COOKIE_SECURE

function Invoke-AxRequest {
  param(
    [Parameter(Mandatory = $true)] [string] $Url,
    [string] $Body = "",
    [hashtable] $Headers = @{},
    [string] $Method = "POST",
    [int] $ExpectedStatus = 200
  )

  $request = [System.Net.HttpWebRequest]::Create($Url)
  $request.Method = $Method
  $request.AllowAutoRedirect = $false
  if ($Method -ne "GET" -and $Method -ne "HEAD") {
    $request.ContentType = "application/x-www-form-urlencoded"
  }
  foreach ($header in $Headers.GetEnumerator()) {
    if ($header.Key -ieq "Accept") {
      $request.Accept = [string] $header.Value
    } elseif ($header.Key -ieq "Origin") {
      $request.Headers["Origin"] = [string] $header.Value
    } elseif ($header.Key -ieq "Content-Type") {
      $request.ContentType = [string] $header.Value
    } elseif ($header.Key -ieq "Cookie") {
      $request.CookieContainer = New-Object System.Net.CookieContainer
      $request.CookieContainer.SetCookies([uri] $Url, [string] $header.Value)
    } else {
      $request.Headers[$header.Key] = [string] $header.Value
    }
  }

  if ($Method -ne "GET" -and $Method -ne "HEAD") {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $request.ContentLength = $bytes.Length
    $stream = $request.GetRequestStream()
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
  }

  try {
    $response = $request.GetResponse()
  } catch [System.Net.WebException] {
    if ($null -eq $_.Exception.Response) { throw }
    $response = $_.Exception.Response
  }

  try {
    $status = [int] $response.StatusCode
    if ($status -ne $ExpectedStatus) {
      throw "Expected HTTP $ExpectedStatus from $Url, got $status"
    }
    if ($response.Headers['Server-Timing'] -notmatch '(?:^|,)\s*axonyx;dur=\d+\.\d{3}(?:,|$)') {
      throw "Missing or invalid Axonyx Server-Timing from $Url (HTTP $status)"
    }
    $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
    try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
    return @{ Status = $status; Body = $text; Headers = $response.Headers }
  } finally {
    $response.Dispose()
  }
}

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null

try {
  Push-Location $WorkDir
  try {
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p create-axonyx -- $appName --yes --template minimal --runtime-source path
    if ($LASTEXITCODE -ne 0) { throw "create-axonyx failed" }
  } finally {
    Pop-Location
  }

  $actionsPath = Join-Path $appRoot "app/posts/actions.ax"
  $refreshRoot = Join-Path $appRoot "app/refresh-proof"
  New-Item -ItemType Directory -Path $refreshRoot -Force | Out-Null
  [IO.File]::WriteAllText((Join-Path $refreshRoot "page.asx"), @'
page RefreshProof() {
  data listing: String = loadListing()
  data selected: String = loadSelected(query.id ?? "")
  return ASX { <section><p>{listing}</p><p>{selected}</p></section> }
}
'@)
  [IO.File]::WriteAllText((Join-Path $refreshRoot "loader.ax"), @'
query loadListing() -> String {
  return "Listing"
}

query loadSelected(id: String) -> String {
  return input.id
}
'@)
  [IO.File]::WriteAllText((Join-Path $refreshRoot "actions.ax"), @'
action RefreshRoute() {
  revalidate "/refresh-proof"
  return ok()
}

action RefreshListing() {
  revalidate "listing"
  return ok()
}

action RedirectAfterRefresh() {
  revalidate "/refresh-proof"
  return redirect("/refresh-proof?id=explicit")
}
'@)
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/absent/[id]") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/absent/not-found.asx"), @'
page AbsentMissing() {
  return ASX {
    <h1>Absent section missing</h1>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/absent/[id]/not-found.asx"), @'
page AbsentRecordMissing() {
  return ASX {
    <h1>Specific absent record</h1>
  }
}
'@)
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/absent/fixed") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/absent/fixed/not-found.asx"), @'
page FixedRecordMissing() {
  return ASX {
    <h1>Fixed absent record</h1>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/absent/[id]/page.asx"), @'
page Missing() {
  data value: String = loadMissing(params.id)
  return ASX {
    <p>{value}</p>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/absent/[id]/loader.ax"), @'
export query loadMissing(id: String) -> String {
  require false else notFound()
  return input.id
}
route GET "/api/not-found-probe" {
  data missing = loadMissing("missing")
  return json(missing)
}
'@)
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/api/guide") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/api/guide/page.asx"), 'page ApiGuide() { return ASX { <p>API documentation page</p> } }')
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/forms/private") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/private/page.asx"), @'
page PrivateForm() {
  data posts: List<PrivatePost> = loadPrivatePosts()
  return ASX {
    <form method="post" action="/__axonyx/action?path=%2Fforms%2Fprivate&name=ValidateForm"><input name="email" /><span data-ax-field-error="email"></span></form>
    <Each items={posts} as="post"><p>{post.title}</p></Each>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/private/loader.ax"), @'
export type PrivatePost {
  title: String
}
query loadPrivatePosts() -> PrivatePost[] {
  require Auth.subject else error("private identity policy")
  data permission = db.user_permissions.where({ user_id: Auth.subject, permission: "forms.read" }).first()
  require permission else forbidden()
  data posts = db.posts.all()
  return posts
}
'@)
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/forms/loaded") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/layout.asx"), @'
page FormShell() {
  return ASX {
    <header>Form application header</header>
    <Slot />
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/not-found.asx"), @'
page FormsMissing() {
  return ASX {
    <h1>Forms section missing</h1>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/error.asx"), @'
page FormsFailure() {
  return ASX {
    <h1>Forms safe failure</h1>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/loaded/layout.asx"), @'
page NestedFormShell() {
  data banner: String = loadFormBanner()
  return ASX { <section id="nested-form-layout"><header>{banner}</header><Slot /></section> }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/page.asx"), @'
page Forms() {
  return ASX {
    <form method="post" action="/__axonyx/action?path=%2Fforms&name=ValidateForm" data-ax-retain-fields="email,password,hidden"><input name="email" /><input type="password" name="password" /><input type="hidden" name="hidden" value="server-owned" /><span data-ax-field-error="email"></span><button>Submit</button></form>
    <form method="post" action="/__axonyx/action?path=%2Fforms&name=Noop"><input name="email" /><span data-ax-field-error="email"></span></form>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/loaded/page.asx"), @'
page LoadedForms() {
  data posts: List<FormPost> = loadFormPosts()
  return ASX {
    <form method="post" action="/__axonyx/action?path=%2Fforms%2Floaded&name=ValidateForm"><input name="email" /><span data-ax-field-error="email"></span></form>
    <Each items={posts} as="post"><p>{post.title}</p></Each>
  }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/loaded/loader.ax"), @'
export type FormPost {
  title: String
}
query loadFormPosts() -> FormPost[] {
  data posts = db.posts.all()
  return posts
}

query deniedPosts() {
  require false else error("private loader policy detail")
  data posts = db.posts.all()
  return posts
}

query forbiddenPosts() {
  require false else forbidden()
  data posts = db.posts.all()
  return posts
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/forms/loader.ax"), @'
query loadFormBanner() -> String {
  return "Loaded layout banner"
}
'@)
  [System.IO.File]::AppendAllText(
    (Join-Path $appRoot "app/backend.ax"),
    ("`n" + '  data themes = ["silver", "bronze", "gold"]' + "`n  data noOptions = 42`n"),
    (New-Object System.Text.UTF8Encoding($false))
  )
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/login") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/login/page.asx"), @'
page Login() {
  return ASX {
    <form method="post" action="/__axonyx/action?path=%2Fposts&name=Logout">
      <input type="hidden" name="__ax_patch" value="1" />
      <button type="submit">Logout without JavaScript</button>
    </form>
  }
}
'@)
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/admin/redirect") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/admin/redirect/page.asx"), @'
page AdminRedirect() {
  data subject = loadAdminSubject()
  return ASX { <p>Private administrator page</p> }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/admin/redirect/loader.ax"), @'
query loadAdminSubject() {
  require Auth.subject else redirect("/login")
  return Auth.subject
}
'@)
  New-Item -ItemType Directory -Path (Join-Path $appRoot "app/setup/claimed") -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/setup/claimed/page.asx"), @'
page ClaimedSetup() {
  data ready = loadSetupState()
  return ASX { <p>Unclaimed setup</p> }
}
'@)
  [System.IO.File]::WriteAllText((Join-Path $appRoot "app/setup/claimed/loader.ax"), @'
query loadSetupState() {
  data installation = db.users.first()
  require installation == null else redirect("/admin")
  return true
}
'@)
  $actionSource = [System.IO.File]::ReadAllText($actionsPath) + @'

action SetTheme(theme: string) {
  require input.theme in ["silver", "bronze", "gold"] else error("Theme is required.")
  cookie "theme" = input.theme
  patch draftStatus = input.theme
  revalidate "/posts"
  return ok()
}

action Noop() {
  return ok()
}

action NotFoundProbe() {
  require false else notFound()
  return ok()
}

export type ActionRecordAuthor {
  name: String
}
export type ActionRecordInput {
  title: String
  summary?: String
  tags: String[]
  count: Int
  score: Float
  author: ActionRecordAuthor
}
action SaveRecord(post: ActionRecordInput) {
  cookie "record-probe" = "executed"
  return input.post
}

action ValidateForm(email: String) {
  require Validate.email(input.email) else invalid({email: "Enter a valid email address."})
  return ok()
}

action RedirectProbe(destination: String) {
  return redirect(input.destination)
}

action JsonRedirectProbe(destination: String) {
  data rows = db.query("SELECT ? AS destination", input.destination)
  return redirect(rows[0]["destination"])
}

action ExpressionProbe(name: String) {
  data missing = db.users.where({ id: "missing-expression-probe" }).first()
  require missing == null else forbidden()
  data users = db.users.all()
  require users.length >= 1 else forbidden()
  data user = db.users.where({ id: "user-42" }).first()
  require user != null else forbidden()
  require user["id"] == "user-42" else forbidden()
  return json({ length: input.name.length, count: users.length, existing: user?.role ?? "none", absent: missing?.role ?? "none", missingField: user?.unknown ?? "none", literal: "user?.role" })
}

action ConflictProbe() {
  transaction {
    db.users.insert({ id: "conflict-probe", email: "conflict-probe@example.com", role: "member" })
    db.users.insert({ id: "user-42", email: "duplicate@example.com", role: "member" })
  }
  Session.create("conflict-probe", {})
  return ok()
}

action CountInvalid() {
  db.posts.where({ slug: "fresh-compiled-post" }).update({ excerpt: "Invocation probe" })
  require false else invalid({email: "Test validation error."})
  return ok()
}

action ThrottleProbe(key: String) {
  before Login.throttle(input.key, 1, 60)
  db.posts.where({ slug: "fresh-compiled-post" }).update({ excerpt: "Throttle probe" })
  return ok()
}

action GuardProbe(id: Int, ratio: Float, flag: Bool, theme: String) {
  data idAllowed = input.id in [1, 2]
  require idAllowed else error "Choose 1, or 2."
  require input.ratio in [1.5, 2.5] else error("Choose 1.5, or 2.5.")
  require input.flag in [true] else error("Flag must be true, not false.")
  require input.theme in themes else error("Choose silver, bronze, or gold.")
  return ok()
}

action EmptyGuard(value: String) {
  require input.value in [] else error("No values, allowed.")
  return ok()
}

action NonArrayGuard(value: String) {
  require input.value in noOptions else error("Not a list, reject.")
  return ok()
}

action UploadImage(image: File) -> FileRef {
  data saved = Storage.save("media", input.image)
  return json(saved)
}

action Logout() {
  Session.destroy()
  return ok()
}

action RefreshSession() {
  require Auth.subject else error("Authentication required")
  Session.refresh()
  return ok()
}
'@
  [System.IO.File]::WriteAllText(
    $actionsPath,
    $actionSource,
    (New-Object System.Text.UTF8Encoding($false))
  )

  [System.IO.File]::AppendAllText(
    (Join-Path $appRoot "Axonyx.toml"),
    @'

[storage.media]
root = "storage/media"
access = "read-write"
max_file_bytes = "64kb"

[i18n]
locale = "sr-Latn"
fallback = "en"
'@,
    (New-Object System.Text.UTF8Encoding($false))
  )
  foreach ($locale in @("en", "sr-Latn")) {
    New-Item -ItemType Directory -Path (Join-Path $appRoot "locales/$locale") -Force | Out-Null
  }
  [IO.File]::WriteAllText((Join-Path $appRoot "locales/en/messages.json"), '{"posts.label":"Read post","posts.fallback":"English fallback"}')
  [IO.File]::WriteAllText((Join-Path $appRoot "locales/sr-Latn/messages.json"), '{"posts.label":"Procitaj objavu"}')

  $detailRoot = Join-Path $appRoot "app/posts/[slug]"
  New-Item -ItemType Directory -Path $detailRoot -Force | Out-Null
  [System.IO.File]::WriteAllText(
    (Join-Path $detailRoot "loader.ax"),
    @'
query loadPost(slug: String) {
  data post = db.posts.first()
    where slug = input.slug
  return post
}
'@,
    (New-Object System.Text.UTF8Encoding($false))
  )
  [System.IO.File]::WriteAllText(
    (Join-Path $detailRoot "actions.ax"),
    @'
action RenamePost(slug: string, title: string) {
  db.posts.where({ slug: input.slug }).update({ title: input.title })
  return ok()
}

action ValidateDetail(email: String) {
  require Validate.email(input.email) else invalid({email: "Enter a valid email address."})
  return ok()
}
'@,
    (New-Object System.Text.UTF8Encoding($false))
  )
  [System.IO.File]::WriteAllText(
    (Join-Path $detailRoot "page.asx"),
    @'
page PostDetail() {
data posts = loadPost(params.slug)
const label = t("posts.label")
const translate = I18n.withLocale(posts.slug)
const regionLabel = translate("posts.label")
return ASX {
  <Container max="xl">
    <Card title={posts.title}>
      <Copy>{posts.excerpt}</Copy>
      <p>{label} {t("posts.fallback")}</p>
      <p lang="en">{regionLabel}</p>
    </Card>
    <ActionForm name="ValidateDetail">
      <input name="email" />
      <span data-ax-field-error="email"></span>
      <button type="submit">Validate</button>
    </ActionForm>
  </Container>
}
}
'@,
    (New-Object System.Text.UTF8Encoding($false))
  )

  $apiRoot = Join-Path $appRoot "routes/api"
  New-Item -ItemType Directory -Path $apiRoot -Force | Out-Null
  [System.IO.File]::WriteAllText(
    (Join-Path $apiRoot "account.ax"),
    @'
type User {
  id: String
  email: String
  role: String
}

type UserPermission {
  id: Int
  user_id: String
  permission: String
}

type Credential {
  user_id: String
  email: String
  password_hash: String
}

query resolveCredential(email: String) -> Credential? {
  return db.credentials.where({ email: input.email }).first()
}

action QuerySignIn(email: String, password: String) {
  data credential = resolveCredential(input.email)
  data verified = Password.verifyOptional(input.password, credential?.password_hash)
  require verified else invalid({ email: "Invalid credentials." })
  require credential else invalid({ email: "Invalid credentials." })
  Session.create(credential.user_id, {})
  return ok()
}

query actionSubject() -> String {
  require Auth.subject else forbidden()
  return Auth.subject
}
action ReadSubject() {
  data subject = actionSubject()
  return json(subject)
}

route GET "/sitemap.xml" -> Binary {
  return Native.publicResponse("probe.xml", null)
}

route GET "/feeds/:slug" {
  return json({ slug: params.slug })
}

route POST "/hooks/root-probe" {
  input:
    value: String
  return json({ value: input.value })
}

route POST "/api/addition-probe" {
  input:
    count: Int
    ratio: Float
    enabled: Bool
  return json({ label: "Count: " + input.count, suffix: input.count + " items", total: input.count + input.ratio, reverse: input.ratio + input.count, enabled: "enabled=" + input.enabled, chained: "1" + 2 + 3, grouped: "1" + (2 + 3) })
}

export type ApiRecordAuthor {
  name: String
}
export type ApiRecordInput {
  title: String
  summary?: String
  tags: String[]
  count: Int
  score: Float
  author: ApiRecordAuthor
}
route POST "/api/record-probe" {
  input:
    post: ApiRecordInput
  return json(input.post)
}

route POST "/api/register" {
  input:
    email: String
    password: String
  before Login.throttle("register:" + input.email, 10, 60)
  require Validate.email(input.email) else invalid({email: "Enter a valid email address."})
  require Validate.password(input.password) else invalid({password: "Use at least 15 characters."})
  data userId = Uuid.new()
  data passwordHash = Password.hash(input.password)
  transaction {
    db.users.insert({ id: userId, email: input.email, role: "member" })
    db.credentials.insert({ user_id: userId, email: input.email, password_hash: passwordHash })
  }
  Session.create(userId, {})
  return json("ok")
}

route POST "/api/login" {
  input:
    email: String
    password: String
  before Login.throttle(input.email, 2, 60)
  data credential = resolveCredential(input.email)
  data verified = Password.verifyOptional(input.password, credential?.password_hash)
  require verified
  require credential
  Session.create(credential.user_id, {})
  return json("ok")
}

fn hasRole(user: User, role: String) -> Bool {
  return user.role == role
}

query resolveUser(subject: String) -> User? {
  return db.users.where({ id: input.subject }).first()
}

query resolvePermission(userId: String, permission: String) -> UserPermission? {
  return db.user_permissions.where({ user_id: input.userId, permission: input.permission }).first()
}

route GET "/api/account" -> User {
  require Auth.subject else redirect("/login")
  data user = resolveUser(Auth.subject)
  require user else notFound()
  return json(user)
}

route GET "/api/admin" -> User {
  require Auth.subject else redirect("/login")
  data user = resolveUser(Auth.subject)
  require user else notFound()
  data isAdmin = hasRole(user, "admin")
  require isAdmin else forbidden()
  return json(user)
}

route GET "/api/publish" -> User {
  require Auth.subject
  data user = resolveUser(Auth.subject)
  require user else notFound()
  data grant = resolvePermission(user.id, "articles.publish")
  require grant else forbidden()
  return json(user)
}

route POST "/api/password-probe" {
  data verified = Password.verify(request.form.password, request.form.hash)
  require verified
  return json("ok")
}

route POST "/api/password-hash-probe" {
  data hash = Password.hash(request.form.password)
  data verified = Password.verify(request.form.password, hash)
  require verified
  return json("ok")
}

route POST "/api/theme-guard" {
  input:
    theme: String
  require input.theme in themes else error "Choose silver, bronze, or gold."
  return json(input.theme)
}

route GET "/api/denied-loader" {
  data posts = deniedPosts()
  return json(posts)
}

route GET "/api/forbidden-loader" {
  data posts = forbiddenPosts()
  return json(posts)
}
'@,
    (New-Object System.Text.UTF8Encoding($false))
  )

  $dbPath = Join-Path $appRoot "compiled-smoke.db"
  $python = Get-Command python -ErrorAction SilentlyContinue
  if ($null -eq $python) { $python = Get-Command python3 -ErrorAction Stop }
  $postsMigration = Join-Path $appRoot "db/migrations/20260101000000_001_create_posts/up.sql"
  $schema = [System.IO.File]::ReadAllText($postsMigration) + @'

ALTER TABLE posts ADD COLUMN slug TEXT;
CREATE TABLE users (id TEXT PRIMARY KEY, email TEXT NOT NULL, role TEXT NOT NULL);
CREATE TABLE user_permissions (id INTEGER PRIMARY KEY, user_id TEXT NOT NULL, permission TEXT NOT NULL, UNIQUE(user_id, permission));
CREATE TABLE credentials (user_id TEXT NOT NULL REFERENCES users(id), email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL);
'@
  $seed = "INSERT INTO posts (slug,title,excerpt,status) VALUES (?,?,?,?)"
  $userSeed = "INSERT INTO users (id,email,role) VALUES (?,?,?)"
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.executescript(sys.argv[2]);db.execute(sys.argv[3],sys.argv[4:8]);db.execute(sys.argv[8],sys.argv[9:12]);db.commit();db.close()' $dbPath $schema $seed "fresh-compiled-post" "Original detail title" "Parameterized loader detail" "published" $userSeed "user-42" "foundry@example.com" "member"
  if ($LASTEXITCODE -ne 0) { throw "failed to seed compiled smoke SQLite database" }

  $passwordHash = cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p cargo-axonyx --example password_fixture --quiet
  if ($LASTEXITCODE -ne 0) { throw "failed to hash fixture password" }
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("insert into credentials (user_id,email,password_hash) values (?,?,?)", ("user-42", "foundry@example.com", sys.argv[2]));db.commit();db.close()' $dbPath ([string] $passwordHash)
  if ($LASTEXITCODE -ne 0) { throw "failed to seed fixture credential" }

  $env:AX_SECRET_DB_DIALECT = "sqlite"
  $env:AX_SECRET_DB_URL = $dbPath
  $env:AX_SECRET_SESSION_KEY = "compiled-smoke-session-secret-at-least-32-bytes"
  $env:AX_SECRET_SESSION_COOKIE_SECURE = "false"

  Push-Location $appRoot
  try {
    $configPath = Join-Path $appRoot "Axonyx.toml"
    $configSource = [System.IO.File]::ReadAllText($configPath).Replace('[server]', "[server]`npublic_origin = `"http://127.0.0.1:$Port`"")
    [System.IO.File]::WriteAllText($configPath, $configSource)
    [IO.File]::WriteAllText((Join-Path $appRoot 'src/native.rs'), @'
use axonyx_runtime::native::{AxNativeError, AxNativeRegistry};
use axonyx_runtime::native_response::AxNativeBinaryResponse;
pub fn register(registry: &mut AxNativeRegistry) -> Result<(), AxNativeError> {
    registry.register_public_response("probe.xml",1024,|_:()| {
        AxNativeBinaryResponse::xml(br#"<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"></urlset>"#.to_vec())
    })
}
'@)
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p cargo-axonyx --bin cargo-axonyx -- check
    if ($LASTEXITCODE -ne 0) { throw "cargo ax check failed" }
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p cargo-axonyx --bin cargo-axonyx -- build --clean --compiled
    if ($LASTEXITCODE -ne 0) { throw "compiled build failed" }
    if (Test-Path (Join-Path $appRoot "dist/forms/private/index.html")) { throw "Session-bound page was emitted as public static HTML" }
    if (Test-Path (Join-Path $appRoot "dist/admin/redirect/index.html")) { throw "Guarded admin page was emitted as public static HTML" }
    if (Test-Path (Join-Path $appRoot "dist/setup/claimed/index.html")) { throw "Database-guarded setup page was emitted as public static HTML" }
    if (!(Test-Path (Join-Path $appRoot "dist/forms/index.html"))) { throw "Unrelated public form was incorrectly excluded from static build" }
  } finally {
    Pop-Location
  }

  $args = @(
    "run", "--manifest-path", (Join-Path $frameworkRoot "Cargo.toml"),
    "-p", "cargo-axonyx", "--bin", "cargo-axonyx", "--",
    "run", "start", "--compiled", "--host", "127.0.0.1", "--port", "$Port"
  )
  $processArgs = @{
    FilePath = "cargo"
    ArgumentList = $args
    WorkingDirectory = $appRoot
    RedirectStandardOutput = $stdout
    RedirectStandardError = $stderr
    PassThru = $true
  }
  if ($env:OS -eq "Windows_NT") { $processArgs.WindowStyle = "Hidden" }
  $serverProcess = Start-Process @processArgs

  $baseUrl = "http://127.0.0.1:$Port"
  $ready = $false
  for ($attempt = 0; $attempt -lt 60; $attempt++) {
    Start-Sleep -Milliseconds 250
    try {
      $health = [System.Net.WebRequest]::Create("$baseUrl/__axonyx/health").GetResponse()
      $health.Dispose()
      $ready = $true
      break
    } catch {
      if ($serverProcess.HasExited) {
        throw "Compiled server exited early. stdout: $(Get-Content $stdout -Raw) stderr: $(Get-Content $stderr -Raw)"
      }
    }
  }
  if (!$ready) { throw "Compiled server did not become ready" }

  $wasm = Invoke-WebRequest "$baseUrl/_ax/runtime/axonyx-state-v2.wasm" -TimeoutSec 10
  $wasmBytes = $wasm.RawContentStream.ToArray()
  if ($wasm.Headers['Content-Type'] -ne 'application/wasm' -or $wasmBytes.Length -lt 8 -or
      [Convert]::ToHexString($wasmBytes, 0, 8) -ne '0061736D01000000') {
    throw "Compiled server must serve the state WebAssembly module as application/wasm"
  }

  $addition = Invoke-AxRequest -Url "$baseUrl/api/addition-probe" -Body "count=42&ratio=0.5&enabled=true"
  $recordBody = '{"post":{"title":"Hello","tags":["rust"],"count":3,"score":1.25,"author":{"name":"Ada","extra":true},"extra":true}}'
  $recordHeaders = @{ 'Content-Type' = 'application/json'; Accept = 'application/ax-patch+json' }
  $recordApi = Invoke-AxRequest -Url "$baseUrl/api/record-probe" -Body $recordBody -Headers $recordHeaders
  $record = $recordApi.Body | ConvertFrom-Json
  if ($record.title -ne 'Hello' -or $record.score -ne 1.25 -or $record.author.name -ne 'Ada' -or $null -ne $record.summary -or $record.PSObject.Properties.Name -contains 'extra' -or $record.author.PSObject.Properties.Name -contains 'extra') { throw 'Compiled record API did not preserve its type contract' }
  $recordAction = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=SaveRecord" -Body $recordBody -Headers $recordHeaders
  if (($recordAction.Body | ConvertFrom-Json).value.title -ne 'Hello' -or $recordAction.Headers['Set-Cookie'] -notmatch 'record-probe=executed') { throw 'Compiled record action did not decode input' }
  foreach ($body in @('{}', '{"post":{"title":"PRIVATE_VALUE"}}', '{"post":{"title":123,"tags":[],"count":3,"score":1.25}}', '{"post":"{}"}', 'broken-json')) {
    foreach ($url in @("$baseUrl/api/record-probe", "$baseUrl/__axonyx/action?path=%2Fposts&name=SaveRecord")) {
      $invalidRecord = Invoke-AxRequest -Url $url -Body $body -Headers $recordHeaders -ExpectedStatus 422
      if ($invalidRecord.Body.Contains('PRIVATE_VALUE') -or $invalidRecord.Headers['Cache-Control'] -notmatch 'no-store' -or $invalidRecord.Headers['Set-Cookie'] -match 'record-probe') { throw 'Compiled record error exposed input, allowed caching or executed action effects' }
    }
  }
  $invalidNumber = Invoke-AxRequest -Url "$baseUrl/api/addition-probe" -Body "count=secret-not-a-number&ratio=0.5&enabled=true" -ExpectedStatus 422
  $invalidNumberPayload = $invalidNumber.Body | ConvertFrom-Json
  if ($invalidNumberPayload.error -ne "invalid_input" -or !$invalidNumberPayload.fields.count -or $invalidNumber.Body.Contains("secret-not-a-number")) { throw "Numeric input failure was not safely classified" }
  $additionPayload = $addition.Body | ConvertFrom-Json
  if ($additionPayload.label -ne "Count: 42" -or $additionPayload.suffix -ne "42 items" -or $additionPayload.total -ne 42.5 -or $additionPayload.reverse -ne 42.5 -or $additionPayload.enabled -ne "enabled=true" -or $additionPayload.chained -ne "123" -or $additionPayload.grouped -ne "15") {
    throw "Compiled addition did not preserve scalar String and numeric semantics"
  }

  $hashProbe = Invoke-AxRequest -Url "$baseUrl/api/password-hash-probe" -Body "password=registration-secret"
  if (($hashProbe.Body | ConvertFrom-Json) -ne "ok") { throw "Compiled password hash round trip failed" }
  $hashFailure = Invoke-AxRequest -Url "$baseUrl/api/password-hash-probe" -Body "password=" -ExpectedStatus 500
  if ($hashFailure.Body -match "registration-secret|argon2|password_hash") {
    throw "Password hashing failure exposed secret material"
  }

  # Test-only probe; real login must load the hash from server-owned storage.
  $badHash = Invoke-AxRequest -Url "$baseUrl/api/password-probe" -Body "password=example&hash=invalid-secret-hash" -ExpectedStatus 500
  if ($badHash.Body -match "invalid-secret-hash" -or $badHash.Body -match "password=example") {
    throw "Password verification failure exposed secret input"
  }

  $readiness = Invoke-AxRequest -Url "$baseUrl/__axonyx/ready" -Method "GET"
  $readinessPayload = $readiness.Body | ConvertFrom-Json
  if (!$readinessPayload.ok -or !$readinessPayload.database.required -or !$readinessPayload.database.ok -or $readinessPayload.database.driver -ne "sqlite") {
    throw "Compiled database readiness response is invalid: $($readiness.Body)"
  }

  $actionUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=SetTheme"
  $apiPage = Invoke-AxRequest -Url "$baseUrl/api/guide" -Method GET
  if ($apiPage.Body -notmatch "API documentation page") { throw "API dispatcher shadowed an app page without a matching backend route" }
  $deniedLoader = Invoke-AxRequest -Url "$baseUrl/api/denied-loader" -Method GET -ExpectedStatus 401
  if ($deniedLoader.Body -match "Original detail title|private loader policy detail|Backend requirement") { throw "Denied loader exposed data or private guard details" }
  $forbiddenLoader = Invoke-AxRequest -Url "$baseUrl/api/forbidden-loader" -Method GET -ExpectedStatus 403
  if (($deniedLoader.Body | ConvertFrom-Json).error -ne "unauthorized" -or ($forbiddenLoader.Body | ConvertFrom-Json).error -ne "forbidden" -or $forbiddenLoader.Body -match "Original detail title" -or $forbiddenLoader.Headers["Cache-Control"] -ne "no-store") { throw "Typed loader denial status or safe payload was lost" }
  foreach ($body in @("email=invalid&__ax_patch=true", "__ax_patch=true")) {
    $formError = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=ValidateForm" -Body $body -Headers @{ Accept = "application/ax-patch+json" } -ExpectedStatus 422
    $formResult = ($formError.Body | ConvertFrom-Json).form
    if ($formResult.version -ne 1 -or $formResult.action -ne "ValidateForm" -or $formResult.route -ne "/posts" -or $formResult.status -ne 422 -or !$formResult.fields.email) { throw "Request-local form result contract failed" }
  }
  foreach ($body in @("email=invalid", "")) {
    $nativeError = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fmissing-form&name=ValidateForm" -Body $body -Headers @{ Accept = "text/html" } -ExpectedStatus 422
    if ($nativeError.Headers["Content-Type"] -notmatch "text/html" -or $nativeError.Body -notmatch 'Return to the form' -or $nativeError.Body -notmatch 'href="/missing-form"' -or $nativeError.Headers["Cache-Control"] -ne "no-store") { throw "Native form validation fallback failed" }
  }
  foreach ($path in @("/forms", "/forms/loaded")) {
    $formPage = Invoke-AxRequest -Url "$baseUrl$path" -Method GET
    if ($formPage.Body -notmatch "Form application header" -or $formPage.Body -notmatch "/__axonyx/action") { throw "Compiled GET did not render form layout" }
    foreach ($body in @("email=invalid", "")) {
      $encodedPath = [uri]::EscapeDataString($path)
      $renderedError = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=$encodedPath&name=ValidateForm" -Body $body -Headers @{ Accept = "text/html" } -ExpectedStatus 422
      if ($renderedError.Body -notmatch "Form application header" -or ([regex]::Matches($renderedError.Body, 'aria-invalid="true"')).Count -ne 1 -or $renderedError.Headers["Cache-Control"] -ne "no-store") { throw "Compiled POST did not rerender original form" }
      if ($path -eq "/forms/loaded" -and ($renderedError.Body -notmatch 'id="nested-form-layout"' -or $renderedError.Body -notmatch 'Original detail title' -or $renderedError.Body -notmatch 'Loaded layout banner')) { throw "Compiled POST lost nested layout loader or SQLite data" }
    }
  }
  $probeUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=GuardProbe"
  Invoke-AxRequest -Url $probeUrl -Body "id=1&ratio=1.5&flag=true&theme=gold&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" } | Out-Null
  foreach ($case in @(
    @{ Body = "id=9&ratio=1.5&flag=true&theme=gold"; Message = "Choose 1, or 2." },
    @{ Body = "id=1&ratio=9.5&flag=true&theme=gold"; Message = "Choose 1.5, or 2.5." },
    @{ Body = "id=1&ratio=1.5&flag=false&theme=gold"; Message = "Flag must be true, not false." },
    @{ Body = "id=1&ratio=1.5&flag=true&theme=unknown"; Message = "Choose silver, bronze, or gold." }
  )) {
    $rejected = Invoke-AxRequest -Url $probeUrl -Body ($case.Body + "&__ax_patch=true") -Headers @{ Accept = "application/ax-patch+json" } -ExpectedStatus 422
    if (($rejected.Body | ConvertFrom-Json).error.message -ne $case.Message) { throw "Generated guard changed its error message: $($rejected.Body)" }
  }
  foreach ($name in @("EmptyGuard", "NonArrayGuard")) {
    Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=$name" -Body "value=gold&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" } -ExpectedStatus 422 | Out-Null
  }
  $guardResult = Invoke-AxRequest -Url "$baseUrl/api/theme-guard" -Body "theme=gold"
  if (($guardResult.Body | ConvertFrom-Json) -ne "gold") { throw "Global membership rejected a valid route input" }
  $guardError = Invoke-AxRequest -Url "$baseUrl/api/theme-guard" -Body "theme=unknown" -ExpectedStatus 401
  if (($guardError.Body | ConvertFrom-Json).error -ne "Choose silver, bronze, or gold.") { throw "Route guard changed its comma message" }
  $success = Invoke-AxRequest -Url $actionUrl -Body "theme=gold&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" }
  if ($success.Headers["Content-Type"] -notmatch "application/ax-patch\+json") { throw "Missing patch content type" }
  $payload = $success.Body | ConvertFrom-Json
  if (!$payload.ok -or $payload.redirect -ne "/posts") { throw "Compiled success envelope is invalid" }
  if ($payload.patches[0].signal -ne "page:posts:draftStatus:1" -or $payload.patches[0].value -ne "gold") { throw "Compiled state patch is invalid: $($success.Body)" }
  if ($payload.invalidations[0].target -ne "/posts" -or $payload.invalidations[0].queryKey[0] -ne "posts") { throw "Compiled invalidation is invalid" }
  if ($payload.refreshes[0].name -ne "posts" -or $payload.refreshes[0].source -ne "loadPosts()") { throw "Compiled data refresh metadata is invalid: $($success.Body)" }
  $refreshProofRoute = [uri]::EscapeDataString("/refresh-proof")
  $refreshProofAction = "$baseUrl/__axonyx/action?path=$refreshProofRoute&name="
  $refreshProofHeaders = @{ Accept = "application/ax-patch+json" }
  $routeRefresh = (Invoke-AxRequest -Url "${refreshProofAction}RefreshRoute" -Headers $refreshProofHeaders).Body | ConvertFrom-Json
  if ($routeRefresh.redirect -ne "/refresh-proof" -or $routeRefresh.redirectFallback -ne $true -or
      (($routeRefresh.refreshes.name | Sort-Object) -join ",") -ne "listing,selected") {
    throw "Route revalidation did not refresh both bindings with a fallback redirect"
  }
  $listingRefresh = (Invoke-AxRequest -Url "${refreshProofAction}RefreshListing" -Headers $refreshProofHeaders).Body | ConvertFrom-Json
  if (($listingRefresh.refreshes.name -join ",") -ne "listing") { throw "Query key revalidation did not stay scoped to listing" }
  $explicitRedirect = (Invoke-AxRequest -Url "${refreshProofAction}RedirectAfterRefresh" -Headers $refreshProofHeaders).Body | ConvertFrom-Json
  if ($explicitRedirect.redirect -ne "/refresh-proof?id=explicit" -or $explicitRedirect.redirectFallback -ne $false) {
    throw "Explicit redirect was mistaken for the route revalidation fallback"
  }
  $selectedPath = [uri]::EscapeDataString("/refresh-proof?id=ignored&id=selected%2Frecord")
  $selectedRefresh = (Invoke-AxRequest -Url "$baseUrl/__axonyx/data?path=$selectedPath&name=selected" -Method GET).Body | ConvertFrom-Json
  if ($selectedRefresh.value -ne "selected/record" -or $selectedRefresh.html -notmatch "selected/record") {
    throw "Compiled refresh did not use the last decoded query parameter"
  }

  $uploadUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=UploadImage"
  $clientHandler = New-Object System.Net.Http.HttpClientHandler
  $clientHandler.AllowAutoRedirect = $false
  $client = New-Object System.Net.Http.HttpClient($clientHandler)
  $multipart = New-Object System.Net.Http.MultipartFormDataContent
  try {
    $multipart.Add((New-Object System.Net.Http.StringContent("true")), "__ax_patch")
    $fileContent = New-Object System.Net.Http.ByteArrayContent(,[System.Text.Encoding]::UTF8.GetBytes("compiled storage"))
    $fileContent.Headers.ContentType = New-Object System.Net.Http.Headers.MediaTypeHeaderValue("text/plain")
    $multipart.Add($fileContent, "image", "compiled.txt")
    $uploadRequest = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Post, $uploadUrl)
    $uploadRequest.Headers.Accept.ParseAdd("application/ax-patch+json")
    $uploadRequest.Content = $multipart
    $uploadResponse = $client.SendAsync($uploadRequest).GetAwaiter().GetResult()
    $uploadBody = $uploadResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    if ([int]$uploadResponse.StatusCode -ne 200) { throw "Compiled upload returned HTTP $([int]$uploadResponse.StatusCode): $uploadBody" }
    $uploadPayload = $uploadBody | ConvertFrom-Json
    if (!$uploadPayload.ok -or $uploadPayload.value.storage -ne "media" -or $uploadPayload.value.file_name -ne "compiled.txt") {
      throw "Compiled storage action response is invalid: $uploadBody"
    }
  } finally {
    if ($null -ne $uploadResponse) { $uploadResponse.Dispose() }
    if ($null -ne $uploadRequest) { $uploadRequest.Dispose() }
    $multipart.Dispose()
    $client.Dispose()
    $clientHandler.Dispose()
  }
  $storedObjects = @(Get-ChildItem (Join-Path $appRoot "storage/media/objects") -File -Recurse)
  if ($storedObjects.Count -ne 1) { throw "Compiled storage action did not persist exactly one object" }

  $createUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=CreatePost"
  $created = Invoke-AxRequest -Url $createUrl -Body "title=Fresh+compiled+post&excerpt=Rendered+without+reload&status=published&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" }
  $createdPayload = $created.Body | ConvertFrom-Json
  if (!$createdPayload.ok -or $createdPayload.refreshes[0].name -ne "posts") { throw "Compiled create action did not invalidate posts: $($created.Body)" }

  $themeCookie = Invoke-AxRequest -Url $actionUrl -Body "theme=gold&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" }
  if ($themeCookie.Headers["Set-Cookie"] -notmatch "theme=gold") { throw "Compiled action response did not emit its cookie" }

  $loginUrl = "$baseUrl/api/login"
  $nativeForm = Invoke-AxRequest -Url "$baseUrl/login" -Method "GET"
  if ($nativeForm.Body -notmatch 'name="__ax_csrf" value="axcsrf1\.[a-f0-9]{64}"' -or $nativeForm.Body.Contains('<!--axonyx:csrf-field-->') -or $nativeForm.Headers["Cache-Control"] -ne "no-store") { throw "Native form did not receive a private anonymous proof" }
  $builtForm = [System.IO.File]::ReadAllText((Join-Path $appRoot "dist/login/index.html"))
  if (!$builtForm.Contains('<!--axonyx:csrf-field-->') -or $builtForm.Contains('name="__ax_csrf"')) { throw "Build artifact must not contain a personalized CSRF proof" }
  Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -Headers @{ Origin = $baseUrl } -ExpectedStatus 403 | Out-Null
  $anonymousProof = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Origin = $baseUrl }
  $anonymousToken = ($anonymousProof.Body | ConvertFrom-Json).token
  $anonymousCookie = ([string] $anonymousProof.Headers["Set-Cookie"]).Split(';')[0]
  $anonymousHeaders = @{ Origin = $baseUrl; Cookie = $anonymousCookie; "X-Axonyx-CSRF" = $anonymousToken }
  $xmlResponse = Invoke-AxRequest -Url "$baseUrl/sitemap.xml?probe=1" -Method GET
  if ($xmlResponse.Headers['Content-Type'] -ne 'application/xml; charset=utf-8' -or
      $xmlResponse.Headers['Content-Disposition'] -ne 'inline' -or
      (($xmlResponse.Headers['Cache-Control'] -split '\s*,\s*' | Sort-Object) -join ',') -ne 'no-store,private' -or
      $xmlResponse.Body -ne '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"></urlset>') { throw ("Root backend XML did not survive compiled dispatch/finalization: MIME={0}; disposition={1}; cache={2}; body={3}" -f $xmlResponse.Headers['Content-Type'],$xmlResponse.Headers['Content-Disposition'],$xmlResponse.Headers['Cache-Control'],$xmlResponse.Body) }
  $feed = Invoke-AxRequest -Url "$baseUrl/feeds/story?probe=1" -Method GET
  if (($feed.Body | ConvertFrom-Json).slug -ne 'story') { throw 'Dynamic root backend route did not match' }
  Invoke-AxRequest -Url "$baseUrl/hooks/root-probe" -Body 'value=denied' -Headers @{Origin=$baseUrl} -ExpectedStatus 403 | Out-Null
  Invoke-AxRequest -Url "$baseUrl/hooks/root-probe" -Body 'value=denied' -Headers @{Origin='https://attacker.example'} -ExpectedStatus 403 | Out-Null
  $rootPost = Invoke-AxRequest -Url "$baseUrl/hooks/root-probe" -Body 'value=allowed' -Headers $anonymousHeaders
  if (($rootPost.Body | ConvertFrom-Json).value -ne 'allowed') { throw 'Root backend mutation failed with a valid CSRF proof' }
  Write-Host 'Root backend routes passed: XML bytes/MIME, dynamic parameters, query strings and unchanged mutation CSRF/origin guards.'
  Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -Headers @{ Origin = "https://127.0.0.1:$Port" } -ExpectedStatus 403 | Out-Null
  Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -Headers @{ Origin = "https://attacker.example"; "X-Forwarded-Host" = "attacker.example" } -ExpectedStatus 403 | Out-Null
  $crossSite = Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -Headers @{ Origin = "https://attacker.example" } -ExpectedStatus 403
  if ($crossSite.Headers["Set-Cookie"] -or $crossSite.Headers["Cache-Control"] -ne "no-store") {
    throw "Cross-site API login must not issue a cookie or be cached"
  }
  $wrongPassword = Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=wrong" -Headers $anonymousHeaders -ExpectedStatus 401
  $unknownUser = Invoke-AxRequest -Url $loginUrl -Body "email=unknown%40example.com&password=wrong" -Headers $anonymousHeaders -ExpectedStatus 401
  if ($wrongPassword.Body -ne $unknownUser.Body -or $wrongPassword.Headers["Set-Cookie"] -or $unknownUser.Headers["Set-Cookie"]) {
    throw "Failed login must use a generic response and must not create a session"
  }
  $failedSessions = & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);exists=db.execute("select 1 from sqlite_master where type = ? and name = ?", ("table", "ax_sessions")).fetchone();print(db.execute("select count(*) from ax_sessions").fetchone()[0] if exists else 0);db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or [int] $failedSessions -ne 0) { throw "Failed login persisted a session" }
  $anonymousAdmin = Invoke-AxRequest -Url "$baseUrl/admin/redirect" -Method GET -ExpectedStatus 302
  if ($anonymousAdmin.Headers["Location"] -ne "/login" -or $anonymousAdmin.Headers["Cache-Control"] -ne "no-store") { throw "Anonymous admin query guard did not redirect safely" }
  $claimedSetupAnonymous = Invoke-AxRequest -Url "$baseUrl/setup/claimed" -Method GET -ExpectedStatus 302
  if ($claimedSetupAnonymous.Headers["Location"] -ne "/admin" -or $claimedSetupAnonymous.Headers["Cache-Control"] -ne "no-store") { throw "Claimed SQLite setup query guard did not redirect an anonymous reader" }
  $login = Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -Headers $anonymousHeaders
  $sessionCookieHeader = [string] $login.Headers["Set-Cookie"]
  if ($sessionCookieHeader -notmatch "HttpOnly" -or $sessionCookieHeader -notmatch "session=") {
    throw "Compiled login did not emit a private session cookie: $sessionCookieHeader"
  }
  if ($login.Body -match "session" -or $login.Body -match "user-42" -or $login.Body.Contains([string] $passwordHash) -or $login.Body -match "compiled-smoke-password") {
    throw "Compiled login leaked session data into the action response"
  }
  $sessionCookie = $sessionCookieHeader.Split(';')[0]
  $claimedSetup = Invoke-AxRequest -Url "$baseUrl/setup/claimed" -Method GET -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 302
  if ($claimedSetup.Headers["Location"] -ne "/admin" -or $claimedSetup.Headers["Cache-Control"] -ne "no-store") { throw "Claimed setup query guard did not redirect safely" }
  $signedAdmin = Invoke-AxRequest -Url "$baseUrl/admin/redirect" -Method GET -Headers @{ Cookie = $sessionCookie }
  if ($signedAdmin.Body -notmatch "Private administrator page") { throw "Signed admin query guard rejected a valid session" }
  $tokenResponse = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl }
  $csrfToken = ($tokenResponse.Body | ConvertFrom-Json).token
  $privateAnonymous = Invoke-AxRequest -Url "$baseUrl/forms/private" -Method GET -ExpectedStatus 401
  $privateDenied = Invoke-AxRequest -Url "$baseUrl/forms/private" -Method GET -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 403
  if ($privateAnonymous.Body -match "Original detail title|private identity policy" -or $privateDenied.Body -match "Original detail title") { throw "Private page leaked data to an unauthorized reader" }
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("insert into user_permissions (user_id,permission) values (?,?)", ("user-42","forms.read"));db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "Could not grant private form permission" }
  $privateAllowed = Invoke-AxRequest -Url "$baseUrl/forms/private" -Method GET -Headers @{ Cookie = $sessionCookie }
  if ($privateAllowed.Body -notmatch "Original detail title" -or $privateAllowed.Headers["Cache-Control"] -ne "no-store") { throw "Private page did not preserve session identity" }
  $privateHeaders = @{ Accept = "text/html"; Cookie = $sessionCookie; Origin = $baseUrl }
  $privateRerender = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fforms%2Fprivate&name=ValidateForm" -Body "email=invalid&__ax_csrf=$csrfToken" -Headers $privateHeaders -ExpectedStatus 422
  if ($privateRerender.Body -notmatch "Original detail title" -or $privateRerender.Body -notmatch 'aria-invalid="true"') { throw "Private form rerender lost loader identity or field errors" }
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("delete from user_permissions where user_id = ? and permission = ?", ("user-42","forms.read"));db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "Could not revoke private form permission" }
  $privateRevoked = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fforms%2Fprivate&name=ValidateForm" -Body "email=invalid&__ax_csrf=$csrfToken" -Headers $privateHeaders -ExpectedStatus 403
  if ($privateRevoked.Body -match "Original detail title|Enter a valid email" -or $privateRevoked.Headers["Cache-Control"] -ne "no-store") { throw "Revoked loader access became a validation fallback or leaked page data" }
  if ($csrfToken -notmatch '^axcsrf1\.[a-f0-9]{64}$' -or $tokenResponse.Headers["Cache-Control"] -ne "no-store" -or $tokenResponse.Headers["Vary"] -ne "Cookie") { throw "Invalid private CSRF token response" }
  if ($tokenResponse.Body -match "user-42" -or $tokenResponse.Body.Contains($sessionCookie.Split('=')[1])) { throw "CSRF response leaked session identity" }
  $refreshUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=RefreshSession"
  Invoke-AxRequest -Url $refreshUrl -Body "" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl } -ExpectedStatus 403 | Out-Null
  $refreshed = Invoke-AxRequest -Url $refreshUrl -Body "__ax_csrf=$csrfToken" -Headers @{ Accept = "text/html"; Cookie = $sessionCookie; Origin = $baseUrl } -ExpectedStatus 303
  if (([string] $refreshed.Headers["Set-Cookie"]).Split(';')[0] -ne $sessionCookie) { throw "Refresh unexpectedly rotated session identity" }
  $refreshedProof = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl }
  if (($refreshedProof.Body | ConvertFrom-Json).token -ne $csrfToken) { throw "Refresh invalidated the live session CSRF proof" }
  Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Cookie = $sessionCookie; Origin = "https://attacker.example" } -ExpectedStatus 403 | Out-Null
  Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl } -ExpectedStatus 403 | Out-Null
  $limited = Invoke-AxRequest -Url $loginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password" -ExpectedStatus 429
  $retrySeconds = 0
  if (![int]::TryParse([string] $limited.Headers["Retry-After"], [ref] $retrySeconds) -or $retrySeconds -lt 1 -or $retrySeconds -gt 60) {
    throw "Login throttle must return a bounded Retry-After"
  }
  if ($limited.Headers["Set-Cookie"] -or $limited.Headers["Cache-Control"] -ne "no-store") {
    throw "Limited login must not issue cookies or be cached"
  }
  $activeSessions = & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);print(db.execute("select count(*) from ax_sessions").fetchone()[0]);db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or [int] $activeSessions -ne 1) { throw "Limited login created another session" }
  $anonymousPublish = Invoke-AxRequest -Url "$baseUrl/api/publish" -Method "GET" -ExpectedStatus 401
  if (($anonymousPublish.Body | ConvertFrom-Json).error -ne "unauthorized") {
    throw "Permission route did not reject an anonymous request"
  }
  $account = Invoke-AxRequest -Url "$baseUrl/api/account" -Method "GET" -Headers @{ Cookie = $sessionCookie }
  $accountPayload = $account.Body | ConvertFrom-Json
  if ($accountPayload.id -ne "user-42" -or $accountPayload.email -ne "foundry@example.com") {
    throw "Compiled protected route did not resolve the typed Auth user: $($account.Body)"
  }
  $admin = Invoke-AxRequest -Url "$baseUrl/api/admin" -Method "GET" -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 403
  $adminPayload = $admin.Body | ConvertFrom-Json
  if ($adminPayload.error -ne "forbidden") {
    throw "Compiled policy route did not return a safe forbidden response: $($admin.Body)"
  }
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("insert into user_permissions (user_id, permission) values (?, ?)", ("other-user", "articles.publish"));db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "failed to seed another user's permission" }
  $deniedPublish = Invoke-AxRequest -Url "$baseUrl/api/publish" -Method "GET" -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 403
  if (($deniedPublish.Body | ConvertFrom-Json).error -ne "forbidden") {
    throw "Permission route accepted another user's grant"
  }
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("insert into user_permissions (user_id, permission) values (?, ?)", ("user-42", "articles.publish"));db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "failed to grant compiled smoke permission" }
  $authorizedPublish = Invoke-AxRequest -Url "$baseUrl/api/publish" -Method "GET" -Headers @{ Cookie = $sessionCookie }
  if (($authorizedPublish.Body | ConvertFrom-Json).id -ne "user-42") {
    throw "Permission route did not allow a persisted grant"
  }
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("delete from user_permissions where user_id = ? and permission = ?", ("user-42", "articles.publish"));db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "failed to revoke compiled smoke permission" }
  Invoke-AxRequest -Url "$baseUrl/api/publish" -Method "GET" -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 403 | Out-Null
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("update users set role = ? where id = ?", ("admin", "user-42"));db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "failed to promote compiled smoke user" }
  $authorizedAdmin = Invoke-AxRequest -Url "$baseUrl/api/admin" -Method "GET" -Headers @{ Cookie = $sessionCookie }
  $authorizedAdminPayload = $authorizedAdmin.Body | ConvertFrom-Json
  if ($authorizedAdminPayload.id -ne "user-42" -or $authorizedAdminPayload.role -ne "admin") {
    throw "Compiled policy route did not return its narrowed typed user: $($authorizedAdmin.Body)"
  }
  $logoutUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=Logout"
  Invoke-AxRequest -Url $logoutUrl -Body "" -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 403 | Out-Null
  Invoke-AxRequest -Url $logoutUrl -Body "" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl } -ExpectedStatus 403 | Out-Null
  Invoke-AxRequest -Url $logoutUrl -Body "" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl; "X-Axonyx-CSRF" = "invalid" } -ExpectedStatus 403 | Out-Null
  $stillAuthenticated = Invoke-AxRequest -Url "$baseUrl/api/account" -Method "GET" -Headers @{ Cookie = $sessionCookie }
  if (($stillAuthenticated.Body | ConvertFrom-Json).id -ne "user-42") { throw "Rejected logout changed the session" }
  $sessionForm = Invoke-AxRequest -Url "$baseUrl/login" -Method "GET" -Headers @{ Cookie = $sessionCookie }
  if ($sessionForm.Body -notmatch 'name="__ax_csrf" value="(axcsrf1\.[a-f0-9]{64})"') { throw "Native form did not receive a session proof" }
  $nativeToken = $Matches[1]
  $logout = Invoke-AxRequest -Url $logoutUrl -Body "__ax_csrf=$nativeToken&__ax_patch=1" -Headers @{ Accept = "text/html"; Cookie = $sessionCookie; Origin = $baseUrl; "X-Forwarded-Host" = "ignored.invalid" } -ExpectedStatus 303
  if ($logout.Headers["Set-Cookie"] -notmatch "Max-Age=0") {
    throw "Compiled logout did not clear the session cookie"
  }

  $sessionCount = & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);print(db.execute("select count(*) from ax_sessions").fetchone()[0]);db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or [int] $sessionCount -ne 0) {
    throw "Compiled logout did not remove the persisted session"
  }
  Invoke-AxRequest -Url "$baseUrl/api/account" -Method "GET" -Headers @{ Cookie = $sessionCookie } -ExpectedStatus 303 | Out-Null
  $expiredToken = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Cookie = $sessionCookie; Origin = $baseUrl }
  if (($expiredToken.Body | ConvertFrom-Json).token -eq $csrfToken) { throw "Revoked session still issued its previous CSRF proof" }

  # Registration is an app-owned proof, not a public account-management service.
  $registerUrl = "$baseUrl/api/register"
  $registrationProof = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Origin = $baseUrl }
  $registrationToken = ($registrationProof.Body | ConvertFrom-Json).token
  $registrationAnonCookie = ([string] $registrationProof.Headers["Set-Cookie"]).Split(';')[0]
  $registrationHeaders = @{ Origin = $baseUrl; Cookie = $registrationAnonCookie; "X-Axonyx-CSRF" = $registrationToken }
  $expression = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=ExpressionProbe" -Body "name=A%F0%9F%94%A5&__ax_patch=true" -Headers $registrationHeaders
  $expressionPayload = $expression.Body | ConvertFrom-Json
  if ($expressionPayload.ok -ne $true -or $expressionPayload.value.length -ne 3 -or $expressionPayload.value.count -lt 1 -or $expressionPayload.value.existing -ne "admin" -or $expressionPayload.value.absent -ne "none" -or $expressionPayload.value.missingField -ne "none" -or $expressionPayload.value.literal -ne "user?.role") { throw "Compiled null/record/optional JSON member expression parity failed: $($expression.Body)" }
  $actionConflict = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=ConflictProbe" -Body "__ax_patch=true" -Headers $registrationHeaders -ExpectedStatus 409
  $conflictPayload = $actionConflict.Body | ConvertFrom-Json
  if ($conflictPayload.error.value.error -ne "conflict" -or $actionConflict.Headers["Set-Cookie"] -or $actionConflict.Headers["Cache-Control"] -ne "no-store" -or $actionConflict.Body -match 'unique_violation|INSERT|duplicate@example') { throw "Compiled action conflict boundary leaked internals or created a session" }
  $rolledBack = & $python.Source -c 'import sqlite3,sys;d=sqlite3.connect(sys.argv[1]);print(d.execute("select count(*) from users where id = ?", ("conflict-probe",)).fetchone()[0]);d.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or [int]$rolledBack -ne 0) { throw "Compiled action conflict did not roll back its earlier write" }
  $queryLoginUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=QuerySignIn"
  foreach ($email in @("unknown%40example.com", "foundry%40example.com")) {
    $rejected = Invoke-AxRequest -Url $queryLoginUrl -Body "email=$email&password=wrong&__ax_patch=true" -Headers $registrationHeaders -ExpectedStatus 422
    $rejectedPayload = $rejected.Body | ConvertFrom-Json
    if ($rejectedPayload.ok -ne $false -or $rejectedPayload.error.status -ne 422 -or $rejectedPayload.error.value.fields.email -ne "Invalid credentials." -or $rejected.Headers["Set-Cookie"]) { throw "Typed action query leaked account existence or issued a session" }
  }
  $queryLogin = Invoke-AxRequest -Url $queryLoginUrl -Body "email=foundry%40example.com&password=compiled-smoke-password&__ax_patch=true" -Headers $registrationHeaders
  $queryCookie = ([string]$queryLogin.Headers["Set-Cookie"]).Split(';')[0]
  if (!$queryCookie -or $queryLogin.Body -match 'password_hash|argon2') { throw "Typed action login failed" }
  $queryProof = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method GET -Headers @{ Origin = $baseUrl; Cookie = $queryCookie }
  $queryHeaders = @{ Origin = $baseUrl; Cookie = $queryCookie; "X-Axonyx-CSRF" = ($queryProof.Body | ConvertFrom-Json).token; Accept = "application/ax-patch+json" }
  $subject = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts%2Fforged&name=ReadSubject" -Body "__ax_patch=true" -Headers $queryHeaders
  if (($subject.Body | ConvertFrom-Json).value -ne "user-42") { throw "Action query lost its verified request session" }
  Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fadmin&name=ReadSubject" -Body "__ax_patch=true" -Headers $registrationHeaders -ExpectedStatus 403 | Out-Null
  Invoke-AxRequest -Url $logoutUrl -Body "__ax_patch=true" -Headers $queryHeaders | Out-Null
  $registrationBody = "email=registered%40example.com&password=registration-proof-secret&role=admin&id=user-42"
  foreach ($missingBody in @("password=registration-proof-secret", "email=invalid%40example.com")) {
    $missingRegistration = Invoke-AxRequest -Url $registerUrl -Body $missingBody -Headers $registrationHeaders -ExpectedStatus 422
    $missingPayload = $missingRegistration.Body | ConvertFrom-Json
    if ($missingPayload.error -ne "invalid_input" -or !$missingPayload.fields -or $missingRegistration.Headers["Set-Cookie"]) { throw "Missing registration input was not safely rejected" }
  }
  foreach ($invalidBody in @("email=&password=registration-proof-secret", "email=invalid%40example.com&password=", "email=invalid%40example.com&password=short", "email=not-an-email&password=registration-proof-secret", ("email=invalid%40example.com&password=" + ('x' * 1025)))) {
    $invalidRegistration = Invoke-AxRequest -Url $registerUrl -Body $invalidBody -Headers $registrationHeaders -ExpectedStatus 422
    $invalidPayload = $invalidRegistration.Body | ConvertFrom-Json
    if ($invalidPayload.error -ne "invalid_input" -or !$invalidPayload.fields -or $invalidRegistration.Headers["Set-Cookie"]) { throw "Registration guard failed or issued a session" }
  }
  $invalidCounts = & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);print(db.execute("select count(*) from users where email in (?, ?)", ("", "invalid@example.com")).fetchone()[0]);db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or [int] $invalidCounts -ne 0) { throw "Invalid registration persisted an account" }
  Invoke-AxRequest -Url $registerUrl -Body $registrationBody -Headers @{ Origin = $baseUrl } -ExpectedStatus 403 | Out-Null
  $registered = Invoke-AxRequest -Url $registerUrl -Body $registrationBody -Headers $registrationHeaders
  if (($registered.Body | ConvertFrom-Json) -ne "ok" -or $registered.Body -match "password|argon2|registration-proof-secret") { throw "Registration leaked credential data" }
  if ($registered.Headers["Set-Cookie"] -notmatch "HttpOnly") { throw "Registration did not issue a private session" }
  $registeredCookie = ([string] $registered.Headers["Set-Cookie"]).Split(';')[0]
  $registeredAccount = Invoke-AxRequest -Url "$baseUrl/api/account" -Method "GET" -Headers @{ Cookie = $registeredCookie }
  $registeredUser = $registeredAccount.Body | ConvertFrom-Json
  $parsedId = [guid]::Empty
  if (![guid]::TryParse($registeredUser.id, [ref] $parsedId) -or $registeredUser.id -eq "user-42" -or $registeredUser.role -ne "member" -or $registeredUser.email -ne "registered@example.com") { throw "Registration trusted caller identity/role or failed to persist account" }
  if ($registeredAccount.Body -match "password|argon2|registration-proof-secret") { throw "Public account response leaked credentials" }
  $credentialState = & $python.Source -c 'import sqlite3,sys,json;db=sqlite3.connect(sys.argv[1]);row=db.execute("select user_id,password_hash from credentials where email = ?", ("registered@example.com",)).fetchone();print(json.dumps({"id":row[0],"argon2":row[1].startswith("$argon2id$"),"plaintext":row[1]=="registration-proof-secret"}));db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "Registration credential inspection failed" }
  $credentialState = $credentialState | ConvertFrom-Json
  if ($credentialState.id -ne $registeredUser.id -or !$credentialState.argon2 -or $credentialState.plaintext) { throw "Registration did not persist a private password hash" }
  $duplicate = Invoke-AxRequest -Url $registerUrl -Body $registrationBody -Headers $registrationHeaders -ExpectedStatus 409
  if (($duplicate.Body | ConvertFrom-Json).error -ne "conflict" -or $duplicate.Headers["Cache-Control"] -ne "no-store") { throw "Registration conflict did not use the safe no-store boundary" }
  if ($duplicate.Headers["Set-Cookie"] -or $duplicate.Body -match "argon2|registration-proof-secret|UNIQUE|credentials") { throw "Failed registration leaked internals or created a session" }
  $registrationCounts = & $python.Source -c 'import sqlite3,sys,json;db=sqlite3.connect(sys.argv[1]);print(json.dumps([db.execute("select count(*) from users where email = ?", ("registered@example.com",)).fetchone()[0],db.execute("select count(*) from credentials where email = ?", ("registered@example.com",)).fetchone()[0]]));db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or $registrationCounts -ne "[1, 1]") { throw "Failed credential insert left a partial or duplicate user" }
  $registeredCsrf = Invoke-AxRequest -Url "$baseUrl/__axonyx/csrf" -Method "GET" -Headers @{ Cookie = $registeredCookie; Origin = $baseUrl }
  $registeredToken = ($registeredCsrf.Body | ConvertFrom-Json).token
  Invoke-AxRequest -Url $refreshUrl -Body "__ax_csrf=$registeredToken" -Headers @{ Cookie = $registeredCookie; Origin = $baseUrl; Accept = "text/html" } -ExpectedStatus 303 | Out-Null
  Invoke-AxRequest -Url $logoutUrl -Body "__ax_csrf=$registeredToken" -Headers @{ Cookie = $registeredCookie; Origin = $baseUrl; Accept = "text/html" } -ExpectedStatus 303 | Out-Null
  Invoke-AxRequest -Url "$baseUrl/api/account" -Method "GET" -Headers @{ Cookie = $registeredCookie } -ExpectedStatus 303 | Out-Null
  $registeredLogin = Invoke-AxRequest -Url $loginUrl -Body "email=registered%40example.com&password=registration-proof-secret" -Headers $registrationHeaders
  $registeredLoginCookie = ([string] $registeredLogin.Headers["Set-Cookie"]).Split(';')[0]
  $reloadedAccount = Invoke-AxRequest -Url "$baseUrl/api/account" -Method "GET" -Headers @{ Cookie = $registeredLoginCookie }
  if (($reloadedAccount.Body | ConvertFrom-Json).id -ne $registeredUser.id) { throw "Login did not verify the registered credential" }

  $raceHandler = [System.Net.Http.HttpClientHandler]::new()
  $raceHandler.AllowAutoRedirect = $false
  $raceHandler.UseCookies = $false
  $raceClient = [System.Net.Http.HttpClient]::new($raceHandler)
  $raceRequests = @()
  $raceResponses = @()
  try {
    $raceTasks = foreach ($attempt in 1..2) {
      $raceRequest = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, $registerUrl)
      $raceRequest.Content = [System.Net.Http.StringContent]::new("email=race%40example.com&password=concurrent-registration-secret", [System.Text.Encoding]::UTF8, "application/x-www-form-urlencoded")
      foreach ($key in $registrationHeaders.Keys) { $raceRequest.Headers.Add($key, [string] $registrationHeaders[$key]) }
      $raceRequests += $raceRequest
      $raceClient.SendAsync($raceRequest)
    }
    $raceStatuses = foreach ($task in $raceTasks) {
      $raceResponse = $task.GetAwaiter().GetResult()
      $raceResponses += $raceResponse
      $raceBody = $raceResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult()
      if ($raceBody -match "concurrent-registration-secret|argon2|UNIQUE|credentials") { throw "Concurrent registration leaked credential internals" }
      [int] $raceResponse.StatusCode
    }
    if ((($raceStatuses | Sort-Object) -join ',') -ne '200,409') { throw "Concurrent duplicate registration did not yield exactly one successful account: $raceStatuses" }
  } finally {
    foreach ($response in $raceResponses) { $response.Dispose() }
    foreach ($request in $raceRequests) { $request.Dispose() }
    $raceClient.Dispose()
    $raceHandler.Dispose()
  }
  $raceCounts = & $python.Source -c 'import sqlite3,sys,json;db=sqlite3.connect(sys.argv[1]);print(json.dumps([db.execute("select count(*) from users where email = ?", ("race@example.com",)).fetchone()[0],db.execute("select count(*) from credentials where email = ?", ("race@example.com",)).fetchone()[0]]));db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or $raceCounts -ne "[1, 1]") { throw "Concurrent registration left a partial or duplicate account" }

  $data = Invoke-AxRequest -Url "$baseUrl/__axonyx/data?path=%2Fposts&name=posts" -Method "GET" -Headers @{ Accept = "application/ax-data+json" }
  if ($data.Headers["Content-Type"] -notmatch "application/ax-data\+json") { throw "Missing compiled data content type" }
  $dataPayload = $data.Body | ConvertFrom-Json
  $createdRows = @($dataPayload.value | Where-Object { $_.title -eq "Fresh compiled post" })
  if (!$dataPayload.ok -or $dataPayload.binding.name -ne "posts" -or $createdRows.Count -ne 1) { throw "Compiled loader response is invalid: $($data.Body)" }
  if ($dataPayload.html -notmatch 'data-ax-root="page"' -or $dataPayload.html -notmatch "Fresh compiled post") { throw "Compiled page HTML was not regenerated: $($data.Body)" }

  $detailActionUrl = "$baseUrl/__axonyx/action?path=%2Fposts%2Ffresh-compiled-post&name=RenamePost"
  $renamed = Invoke-AxRequest -Url $detailActionUrl -Body "slug=fresh-compiled-post&title=Fresh+parameterized+title&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" }
  $renamedPayload = $renamed.Body | ConvertFrom-Json
  if (!$renamedPayload.ok -or $renamedPayload.refreshes[0].name -ne "posts" -or $renamedPayload.refreshes[0].source -ne "loadPost(params.slug)") { throw "Parameterized action refresh metadata is invalid: $($renamed.Body)" }

  $detailData = Invoke-AxRequest -Url "$baseUrl/__axonyx/data?path=%2Fposts%2Ffresh-compiled-post&name=posts" -Method "GET" -Headers @{ Accept = "application/ax-data+json" }
  $detailPayload = $detailData.Body | ConvertFrom-Json
  if (!$detailPayload.ok -or $detailPayload.value.title -ne "Fresh parameterized title") { throw "Parameterized loader response is invalid: $($detailData.Body)" }
  if ($detailPayload.html -notmatch 'data-ax-root="page"' -or $detailPayload.html -notmatch "Fresh parameterized title") { throw "Parameterized page HTML was not regenerated: $($detailData.Body)" }
  if ($detailPayload.html -notmatch "Procitaj objavu" -or $detailPayload.html -notmatch "English fallback") { throw "Compiled data fragment lost the configured translation or fallback" }
  if ($detailPayload.html -notmatch '<p lang="en">Read post</p>') { throw "Compiled data fragment lost the bound translator and locale fallback" }
  $detailPage = Invoke-AxRequest -Url "$baseUrl/posts/fresh-compiled-post" -Method GET
  if ($detailPage.Body -notmatch "Fresh parameterized title" -or $detailPage.Headers["Cache-Control"] -ne "no-store") { throw "Compiled GET lost dynamic route parameters or served stale HTML" }
  if ($detailPage.Body -notmatch '<html lang="sr-Latn"' -or $detailPage.Body -notmatch "Procitaj objavu" -or $detailPage.Body -notmatch "English fallback") { throw "Compiled GET did not render the configured locale and fallback" }
  if ($detailPage.Body -notmatch '<p lang="en">Read post</p>') { throw "Compiled GET lost the bound translator and locale fallback" }
  $detailHead = Invoke-AxRequest -Url "$baseUrl/posts/fresh-compiled-post" -Method HEAD
  if ($detailHead.Body -ne "" -or $detailHead.Headers["Content-Type"] -notmatch "text/html") { throw "Compiled HEAD returned a body or lost its document content type" }
  foreach ($body in @("email=invalid&slug=attacker-selected-post", "slug=attacker-selected-post")) {
    $detailError = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts%2Ffresh-compiled-post&name=ValidateDetail" -Body $body -Headers @{ Accept = "text/html" } -ExpectedStatus 422
    if ($detailError.Body -notmatch "Fresh parameterized title" -or $detailError.Body -notmatch 'aria-invalid="true"' -or $detailError.Body -notmatch 'name=ValidateDetail' -or $detailError.Body -match "attacker-selected-post" -or $detailError.Headers["Cache-Control"] -ne "no-store") { throw "Parameterized form rerender lost route identity, errors or private caching policy" }
  }
  Invoke-AxRequest -Url "$baseUrl/__axonyx/data?path=%2F%2Fevil.example&name=posts" -Method "GET" -ExpectedStatus 400 | Out-Null

  $invalid = Invoke-AxRequest -Url $actionUrl -Body "theme=&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" } -ExpectedStatus 422
  if ($invalid.Headers["Content-Type"] -notmatch "application/ax-error\+json") { throw "Missing action error content type" }
  $errorPayload = $invalid.Body | ConvertFrom-Json
  if ($errorPayload.ok -or $errorPayload.error.message -ne "Theme is required.") { throw "Compiled validation envelope is invalid" }

  Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=Missing" -Body "__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" } -ExpectedStatus 404 | Out-Null
  Invoke-AxRequest -Url $actionUrl -Body "theme=gold" -Headers @{ Origin = "https://attacker.example" } -ExpectedStatus 403 | Out-Null

  $fallback = Invoke-AxRequest -Url $actionUrl -Body "theme=silver" -ExpectedStatus 303
  if ($fallback.Headers["Location"] -ne "/posts") { throw "Compiled no-JS redirect fallback is invalid" }
  $explicitRedirect = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=RedirectProbe" -Body "destination=%2Fexplicit-target" -ExpectedStatus 303
  $missingPage = Invoke-AxRequest -Url "$baseUrl/absent/missing" -Method GET -ExpectedStatus 404
  if ($missingPage.Body -notmatch 'Specific absent record' -or $missingPage.Headers['Content-Type'] -notmatch '^text/html' -or $missingPage.Headers['Cache-Control'] -ne 'no-store') { throw "Missing loader did not render the nearest no-store 404 boundary" }
  $parentMissing = Invoke-AxRequest -Url "$baseUrl/absent" -Method GET -ExpectedStatus 404
  if ($parentMissing.Body -notmatch 'Absent section missing' -or $parentMissing.Body -match 'Specific absent record') { throw "Missing parent route did not use its parent boundary" }
  $nestedMissing = Invoke-AxRequest -Url "$baseUrl/absent/other/child" -Method GET -ExpectedStatus 404
  if ($nestedMissing.Body -notmatch 'Specific absent record') { throw "Missing nested route did not use the dynamic boundary" }
  $fixedMissing = Invoke-AxRequest -Url "$baseUrl/absent/fixed/child" -Method GET -ExpectedStatus 404
  if ($fixedMissing.Body -notmatch 'Fixed absent record' -or $fixedMissing.Body -match 'Specific absent record') { throw "Static boundary did not take precedence over a dynamic sibling" }
  $nestedHead = Invoke-AxRequest -Url "$baseUrl/absent/other/child" -Method HEAD -ExpectedStatus 404
  if ($nestedHead.Body -ne '' -or $nestedHead.Headers['Content-Type'] -notmatch '^text/html') { throw "Nested boundary HEAD returned a body or lost HTML content type" }
  $formsMissing = Invoke-AxRequest -Url "$baseUrl/forms/unknown" -Method GET -ExpectedStatus 404
  if ($formsMissing.Body -notmatch 'Forms section missing' -or $formsMissing.Body -notmatch 'Form application header') { throw "Forms subtree did not render its boundary with nested layout" }
  $rootMissing = Invoke-AxRequest -Url "$baseUrl/unknown-route" -Method GET -ExpectedStatus 404
  if ($rootMissing.Body -notmatch 'Page not found' -or $rootMissing.Body -match 'Forms section missing') { throw "Unknown root route did not use the global boundary" }
  Invoke-AxRequest -Url "$baseUrl/__axonyx/data?path=%2Fabsent%2Fmissing&name=value" -Method GET -ExpectedStatus 404 | Out-Null
  Invoke-AxRequest -Url "$baseUrl/api/not-found-probe" -Method GET -ExpectedStatus 404 | Out-Null
  Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=NotFoundProbe" -ExpectedStatus 404 | Out-Null
  Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=NotFoundProbe" -Body '__ax_patch=true' -Headers @{ Accept = 'application/ax-patch+json' } -ExpectedStatus 404 | Out-Null
  if ($explicitRedirect.Headers["Location"] -ne "/explicit-target") { throw "Explicit action redirect was replaced by the current route" }
  $jsonRedirect = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=JsonRedirectProbe" -Body "destination=%2Fposts%3Fpage%3D2%26q%3Dnews" -ExpectedStatus 303
  if ($jsonRedirect.Headers["Location"] -ne "/posts?page=2&q=news") { throw "JSON scalar redirect acquired serialization quotes or lost its query" }
  $jsonPatchRedirect = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=JsonRedirectProbe" -Body "destination=%2Fposts%3Fpage%3D2%26q%3Dnews&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" }
  if (($jsonPatchRedirect.Body | ConvertFrom-Json).redirect -ne "/posts?page=2&q=news") { throw "JSON patch redirect acquired serialization quotes" }
  $redirectPatch = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fposts&name=RedirectProbe" -Body "destination=%2Fexplicit-target&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" }
  if (($redirectPatch.Body | ConvertFrom-Json).redirect -ne "/explicit-target") { throw "Action patch lost the explicit redirect" }
  $unsafeSelector = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2F%2Fevil.example&name=Noop" -Body "noop=1" -ExpectedStatus 400
  if ($unsafeSelector.Headers["Location"] -or $unsafeSelector.Headers["Cache-Control"] -ne "no-store") { throw "Compiled action did not reject an unsafe selector without redirecting" }

  # A database trigger counts effects so an accidental second action dispatch is observable.
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.executescript("CREATE TABLE invocation_probe (id INTEGER); CREATE TRIGGER count_probe AFTER UPDATE ON posts BEGIN INSERT INTO invocation_probe VALUES (1); END;");db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "Could not prepare action invocation probe" }
  Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fforms%2Floaded&name=CountInvalid" -Body "" -Headers @{ Accept = "text/html" } -ExpectedStatus 422 | Out-Null
  $invocations = & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);print(db.execute("select count(*) from invocation_probe").fetchone()[0]);db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or $invocations -ne "1") { throw "Native validation rerender redispatched the action: $invocations effects" }

  $throttleUrl = "$baseUrl/__axonyx/action?path=%2Fposts&name=ThrottleProbe"
  Invoke-AxRequest -Url $throttleUrl -Body "key=probe&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" } | Out-Null
  $limited = Invoke-AxRequest -Url $throttleUrl -Body "key=probe&__ax_patch=true" -Headers @{ Accept = "application/ax-patch+json" } -ExpectedStatus 429
  $limitedPayload = $limited.Body | ConvertFrom-Json
  if ($limitedPayload.ok -or $limitedPayload.error.status -ne 429 -or [int]$limited.Headers["Retry-After"] -lt 1 -or $limited.Headers["Cache-Control"] -ne "no-store" -or $limited.Headers["Content-Type"] -notmatch "application/ax-error\+json") { throw "Compiled action throttle lost its JSON/header contract" }
  $limitedHtml = Invoke-AxRequest -Url $throttleUrl -Body "key=probe" -Headers @{ Accept = "text/html" } -ExpectedStatus 429
  if ($limitedHtml.Body -notmatch "Too many requests" -or $limitedHtml.Headers["Cache-Control"] -ne "no-store") { throw "Compiled action throttle lost its native HTML boundary" }
  $invocations = & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);print(db.execute("select count(*) from invocation_probe").fetchone()[0]);db.close()' $dbPath
  if ($LASTEXITCODE -ne 0 -or $invocations -ne "2") { throw "Blocked action executed a database mutation: $invocations effects" }

  $retained = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fforms&name=ValidateForm" -Body "email=%22%3E%3Cscript%3E&password=PRIVATE_PASSWORD&hidden=PRIVATE_HIDDEN" -Headers @{ Accept = "text/html" } -ExpectedStatus 422
  if ($retained.Body -notmatch 'value="&quot;&gt;&lt;script&gt;"' -or $retained.Body -notmatch 'value="server-owned"' -or $retained.Body -match 'PRIVATE_PASSWORD|PRIVATE_HIDDEN|value=""><script>') { throw "Native form replay lost escaping or retained private controls" }
  if ([regex]::Matches($retained.Body, 'value="&quot;&gt;&lt;script&gt;"').Count -ne 1) { throw "Native replay modified a foreign action form" }

  # Fail the disposable fixture's loader after all successful database scenarios.
  & $python.Source -c 'import sqlite3,sys;db=sqlite3.connect(sys.argv[1]);db.execute("drop table posts");db.commit();db.close()' $dbPath
  if ($LASTEXITCODE -ne 0) { throw "Could not prepare loader failure fixture" }
  $failedPage = Invoke-AxRequest -Url "$baseUrl/forms/loaded" -Method GET -ExpectedStatus 500
  if ($failedPage.Body -notmatch 'Forms safe failure' -or $failedPage.Body -notmatch 'Form application header' -or $failedPage.Body -match "Original detail title|Fresh parameterized title|SQL|sqlite|no such table|SELECT" -or $failedPage.Headers["Cache-Control"] -ne "no-store") { throw "Failed loader did not use the nested safe boundary" }
  $failedHead = Invoke-AxRequest -Url "$baseUrl/forms/loaded" -Method HEAD -ExpectedStatus 500
  if ($failedHead.Body -ne '' -or $failedHead.Headers['Content-Type'] -notmatch '^text/html') { throw "Nested error HEAD returned a body or lost HTML content type" }
  $failedRerender = Invoke-AxRequest -Url "$baseUrl/__axonyx/action?path=%2Fforms%2Floaded&name=ValidateForm" -Body "email=invalid" -Headers @{ Accept = "text/html" } -ExpectedStatus 422
  if ($failedRerender.Body -notmatch "Return to the form" -or $failedRerender.Body -match "Original detail title|SQL|sqlite|no such table|SELECT" -or $failedRerender.Headers["Cache-Control"] -ne "no-store") { throw "Failed form loader did not use a safe validation fallback" }

  Write-Host "Axonyx compiled action smoke passed."
} finally {
  if ($null -ne $serverProcess -and !$serverProcess.HasExited) {
    Stop-Process -Id $serverProcess.Id
    $serverProcess.WaitForExit(5000) | Out-Null
  }
  Set-Location $originalLocation
  if ($null -eq $originalDbDialect) {
    Remove-Item Env:AX_SECRET_DB_DIALECT -ErrorAction SilentlyContinue
  } else {
    $env:AX_SECRET_DB_DIALECT = $originalDbDialect
  }
  if ($null -eq $originalDbUrl) {
    Remove-Item Env:AX_SECRET_DB_URL -ErrorAction SilentlyContinue
  } else {
    $env:AX_SECRET_DB_URL = $originalDbUrl
  }
  if ($null -eq $originalSessionKey) {
    Remove-Item Env:AX_SECRET_SESSION_KEY -ErrorAction SilentlyContinue
  } else {
    $env:AX_SECRET_SESSION_KEY = $originalSessionKey
  }
  if ($null -eq $originalSessionCookieSecure) {
    Remove-Item Env:AX_SECRET_SESSION_COOKIE_SECURE -ErrorAction SilentlyContinue
  } else {
    $env:AX_SECRET_SESSION_COOKIE_SECURE = $originalSessionCookieSecure
  }
  if ($ownsWorkDir -and (Test-Path -LiteralPath $WorkDir)) {
    $resolved = [System.IO.Path]::GetFullPath($WorkDir)
    $temp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if ($resolved.StartsWith($temp)) { Remove-Item -LiteralPath $resolved -Recurse -Force }
  }
}
