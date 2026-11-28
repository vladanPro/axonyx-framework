param(
  [ValidateSet("minimal", "site", "blog", "docs")]
  [string] $Template = "site",

  [int] $Port = 3917,

  [string] $WorkDir = ""
)

$ErrorActionPreference = "Stop"

$frameworkRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$ownsWorkDir = $false

if ([string]::IsNullOrWhiteSpace($WorkDir)) {
  $WorkDir = Join-Path ([System.IO.Path]::GetTempPath()) ("axonyx-production-server-smoke-" + [guid]::NewGuid().ToString("N"))
  $ownsWorkDir = $true
}

$WorkDir = [System.IO.Path]::GetFullPath($WorkDir)
$appName = "production-smoke"
$appRoot = Join-Path $WorkDir $appName
$originalLocation = Get-Location
$serverProcess = $null
$stdout = Join-Path $WorkDir "server.out.log"
$stderr = Join-Path $WorkDir "server.err.log"
$originalDbDriver = $env:AX_SECRET_DB_DRIVER
$originalDbDialect = $env:AX_SECRET_DB_DIALECT
$originalDbUrl = $env:AX_SECRET_DB_URL
$originalDbTransport = $env:AX_SECRET_DB_TRANSPORT

function Invoke-SmokeRequest {
  param(
    [Parameter(Mandatory = $true)]
    [string] $Url,

    [string] $Method = "GET",

    [int] $ExpectedStatus = 200,

    [string] $Body = "",

    [string] $ContentType = "application/x-www-form-urlencoded",

    [hashtable] $Headers = @{},

    [string] $Expect = "",

    [string] $ExpectHeader = "",

    [string] $ExpectHeaderValue = "",

    [switch] $SkipBody
  )

  $request = [System.Net.HttpWebRequest]::Create($Url)
  $request.Method = $Method
  $request.AllowAutoRedirect = $false
  $request.ServicePoint.Expect100Continue = $false
  foreach ($header in $Headers.GetEnumerator()) {
    if ($header.Key -ieq "Accept") {
      $request.Accept = [string] $header.Value
    } else {
      $request.Headers[$header.Key] = [string] $header.Value
    }
  }

  if (![string]::IsNullOrEmpty($Body)) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
    $request.ContentType = $ContentType
    $request.ContentLength = $bytes.Length
    $stream = $request.GetRequestStream()
    try {
      $stream.Write($bytes, 0, $bytes.Length)
    } finally {
      $stream.Dispose()
    }
  }

  $response = $null
  try {
    $response = $request.GetResponse()
  } catch [System.Net.WebException] {
    if ($_.Exception.Response -eq $null) {
      throw
    }
    $response = $_.Exception.Response
  }

  try {
    $status = [int] $response.StatusCode
    if ($status -ne $ExpectedStatus) {
      throw "Expected HTTP $ExpectedStatus from $Url, got $status"
    }

    $text = ""
    if ($Method -ne "HEAD" -and !$SkipBody) {
      $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
      try {
        $text = $reader.ReadToEnd()
      } finally {
        $reader.Dispose()
      }
    }

    if (![string]::IsNullOrEmpty($Expect) -and $text -notmatch $Expect) {
      throw "Expected response body from $Url to match '$Expect'"
    }

    if (![string]::IsNullOrEmpty($ExpectHeader)) {
      $actual = $response.Headers[$ExpectHeader]
      if ([string]::IsNullOrEmpty($actual)) {
        throw "Expected response header '$ExpectHeader' from $Url"
      }
      if (![string]::IsNullOrEmpty($ExpectHeaderValue)) {
        $matchesExpected = $actual -match $ExpectHeaderValue
        if ($ExpectHeader -ieq "Cache-Control") {
          $actualDirectives = @($actual.Split(",") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object)
          $expectedDirectives = @($ExpectHeaderValue.Split(",") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Sort-Object)
          $matchesExpected = ($actualDirectives -join ",") -eq ($expectedDirectives -join ",")
        }
        if (!$matchesExpected) {
          throw "Expected response header '$ExpectHeader' from $Url to match '$ExpectHeaderValue', got '$actual'"
        }
      }
    }

    return @{
      Status = $status
      Body = $text
      Headers = $response.Headers
    }
  } finally {
    $response.Dispose()
  }
}

function Assert-SqliteDraft {
  param([string] $BaseUrl, [string] $Title)

  $response = Invoke-SmokeRequest -Url "$BaseUrl/api/posts" -ExpectHeader "Content-Type" -ExpectHeaderValue "application/json"
  $posts = ConvertFrom-Json -InputObject $response.Body -NoEnumerate
  if ($posts -isnot [array]) { throw "Expected an array of SQLite rows, not a query preview" }
  $saved = @($posts | Where-Object { $_.title -eq $Title })
  if ($saved.Count -ne 1 -or $saved[0].status -ne "draft") {
    throw "Expected exactly one saved SQLite draft named '$Title'"
  }
  Invoke-SmokeRequest -Url "$BaseUrl/posts" -Expect ([regex]::Escape($Title)) | Out-Null
}

function Start-SmokeServer {
  param([string] $Mode)
  $args = @(
    "run", "--locked", "--manifest-path", (Join-Path $frameworkRoot "Cargo.toml"),
    "-p", "cargo-axonyx", "--bin", "cargo-axonyx", "--",
    "run", $Mode, "--host", "127.0.0.1", "--port", "$Port"
  )
  $windowOptions = @{}
  if ($IsWindows) { $windowOptions.WindowStyle = "Hidden" }
  Start-Process -FilePath "cargo" -ArgumentList $args -WorkingDirectory $appRoot -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru @windowOptions
}

function Wait-SmokeServer {
  param([Diagnostics.Process] $Process, [string] $BaseUrl)
  for ($attempt = 0; $attempt -lt 30; $attempt++) {
    Start-Sleep -Milliseconds 300
    if ($Process.HasExited) {
      throw "Server exited early. stdout: $(Get-Content -LiteralPath $stdout -Raw) stderr: $(Get-Content -LiteralPath $stderr -Raw)"
    }
    try {
      Invoke-SmokeRequest -Url "$BaseUrl/" -Expect "Axonyx" | Out-Null
      return
    } catch { }
  }
  throw "Server did not respond at $BaseUrl"
}

function Stop-SmokeServer {
  param([Diagnostics.Process] $Process)
  if (!$Process) { return }
  if (!$Process.HasExited) {
    $Process.Kill($true)
    if (!$Process.WaitForExit(5000)) { throw "Smoke server did not stop" }
  }
  $Process.Dispose()
}

function Invoke-TemplateRouteChecks {
  param(
    [Parameter(Mandatory = $true)]
    [string] $BaseUrl,

    [Parameter(Mandatory = $true)]
    [string] $Template
  )

  if ($Template -eq "docs") {
    Invoke-SmokeRequest -Url "$BaseUrl/getting-started" -ExpectedStatus 200 -Expect "Getting Started|getting started" | Out-Null
    Invoke-SmokeRequest -Url "$BaseUrl/components" -ExpectedStatus 200 -Expect "Component showcase" | Out-Null
    return
  }

  if ($Template -eq "site") {
    Invoke-SmokeRequest -Url "$BaseUrl/about" -ExpectedStatus 200 -Expect "Small team" | Out-Null
    Invoke-SmokeRequest -Url "$BaseUrl/contact" -ExpectedStatus 200 -Expect "Start with an email" | Out-Null
    return
  }

  if ($Template -eq "blog") {
    Invoke-SmokeRequest -Url "$BaseUrl/about" -ExpectedStatus 200 -Expect "public workbench" | Out-Null
    Invoke-SmokeRequest -Url "$BaseUrl/blog/hello-axonyx" -ExpectedStatus 200 -Expect "Hello from the Axonyx workbench" | Out-Null
    return
  }

  Invoke-SmokeRequest -Url "$BaseUrl/posts" -ExpectedStatus 200 -Expect "Posts" | Out-Null
  Invoke-SmokeRequest -Url "$BaseUrl/api/posts" -ExpectedStatus 200 -ExpectHeader "Content-Type" -ExpectHeaderValue "application/json" | Out-Null
  Invoke-SmokeRequest -Url "$BaseUrl/api/posts" -Method "POST" -Body "title=Smoke+Post&featured=true" -ExpectedStatus 200 -Expect "Smoke Post" | Out-Null
  $action = "$BaseUrl/__axonyx/action?path=%2Fposts&name=CreatePost"
  $headers = @{ Accept = "application/ax-patch+json"; Origin = $BaseUrl }
  Invoke-SmokeRequest -Url $action -Method POST -Body "title=&excerpt=Invalid&status=draft" -Headers $headers -ExpectedStatus 422 -Expect "Enter a title" | Out-Null
  Invoke-SmokeRequest -Url $action -Method POST -Body "title=Smoke+Action&excerpt=Action+body&status=draft" -Headers $headers -ExpectedStatus 200 -Expect '"ok":\s*true' | Out-Null
  Assert-SqliteDraft -BaseUrl $BaseUrl -Title "Smoke Action"
}

function Invoke-OversizedHeaderSmoke {
  param(
    [Parameter(Mandatory = $true)]
    [string] $HostName,

    [Parameter(Mandatory = $true)]
    [int] $Port
  )

  $client = New-Object System.Net.Sockets.TcpClient
  $client.Connect($HostName, $Port)
  try {
    $stream = $client.GetStream()
    $writer = New-Object System.IO.StreamWriter($stream, [System.Text.Encoding]::ASCII)
    $writer.NewLine = "`r`n"
    $writer.WriteLine("POST /__axonyx/health HTTP/1.1")
    $writer.WriteLine("Host: $HostName")
    $writer.WriteLine("Content-Type: application/x-www-form-urlencoded")
    $writer.WriteLine("Content-Length: 1048608")
    $writer.WriteLine("")
    $writer.Flush()

    $reader = New-Object System.IO.StreamReader($stream)
    $raw = $reader.ReadToEnd()
    if ($raw -notmatch "^HTTP/1\.1 413\b") {
      throw "Expected oversized header smoke to receive HTTP 413, got:`n$raw"
    }
    if ($raw -notmatch "Payload Too Large") {
      throw "Expected oversized header smoke to mention Payload Too Large"
    }
  } finally {
    $client.Dispose()
  }
}

function Invoke-ChunkedPostSmoke {
  param(
    [Parameter(Mandatory = $true)]
    [string] $HostName,

    [Parameter(Mandatory = $true)]
    [int] $Port
  )

  $client = New-Object System.Net.Sockets.TcpClient
  $client.ReceiveTimeout = 5000
  $client.Connect($HostName, $Port)
  try {
    $stream = $client.GetStream()
    $writer = New-Object System.IO.StreamWriter($stream, [System.Text.Encoding]::ASCII)
    $writer.NewLine = "`r`n"
    $writer.WriteLine("POST /api/posts HTTP/1.1")
    $writer.WriteLine("Host: $HostName")
    $writer.WriteLine("Content-Type: application/x-www-form-urlencoded")
    $writer.WriteLine("Transfer-Encoding: chunked")
    $writer.WriteLine("Connection: close")
    $writer.WriteLine("")
    $writer.WriteLine("12")
    $writer.WriteLine("title=Chunked+Post")
    $writer.WriteLine("e")
    $writer.WriteLine("&featured=true")
    $writer.WriteLine("0")
    $writer.WriteLine("")
    $writer.Flush()

    $reader = New-Object System.IO.StreamReader($stream)
    $raw = $reader.ReadToEnd()
    if ($raw -notmatch "^HTTP/1\.1 200\b") {
      throw "Expected chunked POST smoke to receive HTTP 200, got:`n$raw"
    }
    if ($raw -notmatch "Chunked Post") {
      throw "Expected chunked POST smoke response to include created post title"
    }
  } finally {
    $client.Dispose()
  }
}

function Invoke-MalformedRequestSmoke {
  param(
    [Parameter(Mandatory = $true)]
    [string] $HostName,

    [Parameter(Mandatory = $true)]
    [int] $Port
  )

  $client = New-Object System.Net.Sockets.TcpClient
  $client.ReceiveTimeout = 5000
  $client.Connect($HostName, $Port)
  try {
    $stream = $client.GetStream()
    $bytes = [System.Text.Encoding]::ASCII.GetBytes("NOT HTTP`r`n`r`n")
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()

    $reader = New-Object System.IO.StreamReader($stream)
    $raw = $reader.ReadToEnd()
    if ($raw -notmatch "^HTTP/1\.1 400\b") {
      throw "Expected malformed request smoke to receive HTTP 400, got:`n$raw"
    }
  } finally {
    $client.Dispose()
  }
}

Write-Host "Axonyx production server smoke"
Write-Host "  template: $Template"
Write-Host "  port:     $Port"
Write-Host "  workdir:  $WorkDir"

New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null

try {
  try {
    Push-Location $WorkDir
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p create-axonyx -- $appName --yes --template $Template --runtime-source path
    if ($LASTEXITCODE -ne 0) { throw "Starter scaffold failed" }
  } finally {
    Pop-Location
  }

  try {
    Push-Location $appRoot
    if ($Template -eq "minimal") {
      $env:AX_SECRET_DB_DRIVER = $null
      $env:AX_SECRET_DB_DIALECT = $null
      $env:AX_SECRET_DB_URL = $null
      $env:AX_SECRET_DB_TRANSPORT = $null
      if ((Get-Content -LiteralPath ".env") -notcontains "AX_SECRET_DB_DIALECT=memory") {
        throw "Expected the scaffold's memory default in .env"
      }
      Set-Content -LiteralPath ".env.local" -Value @(
        "AX_SECRET_DB_DIALECT=sqlite"
        "AX_SECRET_DB_URL=sqlite://posts.db"
        "AX_SECRET_DB_TRANSPORT=direct"
      )
      $manifest = Join-Path $frameworkRoot "Cargo.toml"
      foreach ($step in @("migrate", "pull")) {
        cargo run --locked --manifest-path $manifest -p cargo-axonyx --bin cargo-axonyx -- db $step
        if ($LASTEXITCODE -ne 0) { throw "Starter database step failed: $step" }
      }
    }
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p cargo-axonyx --bin cargo-axonyx -- check
    if ($LASTEXITCODE -ne 0) { throw "Starter check failed" }
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p cargo-axonyx --bin cargo-axonyx -- doctor --deny-warnings
    if ($LASTEXITCODE -ne 0) { throw "Starter doctor failed" }
    cargo run --manifest-path (Join-Path $frameworkRoot "Cargo.toml") -p cargo-axonyx --bin cargo-axonyx -- build --clean
    if ($LASTEXITCODE -ne 0) { throw "Starter build failed" }
  } finally {
    Pop-Location
  }

  if ($Template -ne "minimal") {
    $env:AX_SECRET_DB_DRIVER = "memory"
    $env:AX_SECRET_DB_DIALECT = "memory"
  }
  $baseUrl = "http://127.0.0.1:$Port"
  $url = "$baseUrl/"
  $serverProcess = Start-SmokeServer -Mode start
  Wait-SmokeServer -Process $serverProcess -BaseUrl $baseUrl

  Invoke-TemplateRouteChecks -BaseUrl $baseUrl -Template $Template
  Invoke-SmokeRequest -Url "$baseUrl/" -ExpectedStatus 200 -ExpectHeader "X-Content-Type-Options" -ExpectHeaderValue "nosniff" | Out-Null
  Invoke-SmokeRequest -Url "$baseUrl/" -Headers @{ "Accept-Encoding" = "gzip" } -ExpectHeader "Content-Encoding" -ExpectHeaderValue "^gzip$" -SkipBody | Out-Null
  Invoke-SmokeRequest -Url "$baseUrl/__axonyx/health" -ExpectedStatus 200 -Expect '"ok":true|"ok": true' -ExpectHeader "Content-Type" -ExpectHeaderValue "application/json" | Out-Null
  if ($Template -eq "minimal") {
    Invoke-SmokeRequest -Url "$baseUrl/__axonyx/ready" -ExpectedStatus 200 -Expect '"required":true|"required": true' -ExpectHeader "Content-Type" -ExpectHeaderValue "application/json" | Out-Null
  }
  Invoke-OversizedHeaderSmoke -HostName "127.0.0.1" -Port $Port
  if ($Template -eq "minimal") {
    Invoke-ChunkedPostSmoke -HostName "127.0.0.1" -Port $Port
  }
  Invoke-MalformedRequestSmoke -HostName "127.0.0.1" -Port $Port
  Invoke-SmokeRequest -Url "$baseUrl/favicon.svg" -ExpectedStatus 200 -ExpectHeader "Content-Type" -ExpectHeaderValue "image/svg\+xml" | Out-Null
  Invoke-SmokeRequest -Url "$baseUrl/favicon.svg" -ExpectedStatus 200 -ExpectHeader "Cache-Control" -ExpectHeaderValue "public, max-age=31536000, immutable" | Out-Null
  if ($Template -ne "minimal") {
    Invoke-SmokeRequest -Url "$baseUrl/_ax/pkg/axonyx-ui/index.css" -ExpectedStatus 200 -Expect "@import|--ax-" -ExpectHeader "Content-Type" -ExpectHeaderValue "text/css" | Out-Null
    Invoke-SmokeRequest -Url "$baseUrl/_ax/pkg/axonyx-ui/index.css" -ExpectedStatus 200 -ExpectHeader "Cache-Control" -ExpectHeaderValue "public, max-age=0, must-revalidate" | Out-Null
  }
  Invoke-SmokeRequest -Url "$baseUrl/" -Method "HEAD" -ExpectedStatus 200 | Out-Null
  Invoke-SmokeRequest -Url "$baseUrl/definitely-missing" -ExpectedStatus 404 -Expect "404|not found|Not found|Page not found|Back to home" | Out-Null

  $serverLog = Get-Content -LiteralPath $stdout -Raw
  if ($serverLog -notmatch "using tokio transport") {
    throw "Expected server log to use tokio transport"
  }

  if ($serverLog -notmatch "Tokio graceful shutdown is enabled") {
    throw "Expected server log to report Tokio graceful shutdown"
  }

  if ($serverLog -notmatch "Shutdown grace period: 5 seconds") {
    throw "Expected server log to report shutdown grace period"
  }

  if ($serverLog -notmatch "Tokio max connections: 1024") {
    throw "Expected server log to report Tokio max connections"
  }

  if ($serverLog -notmatch "Request read timeout: 2 seconds") {
    throw "Expected server log to report request read timeout"
  }

  if ($serverLog -notmatch "Compression: enabled") {
    throw "Expected server log to report compression"
  }

  if ($serverLog -notmatch "Security headers: enabled") {
    throw "Expected server log to report security headers"
  }

  if ($serverLog -notmatch "Request logging: enabled \(text\) to stdout") {
    throw "Expected server log to report request logging"
  }

  if ($serverLog -notmatch "\[axonyx\] GET / 200") {
    throw "Expected server log to include request log lines"
  }

  Write-Host "Axonyx production server smoke passed."
  Write-Host "  url: $url"
  if ($Template -eq "minimal") {
    Stop-SmokeServer -Process $serverProcess
    $serverProcess = $null
    $serverProcess = Start-SmokeServer -Mode dev
    Wait-SmokeServer -Process $serverProcess -BaseUrl $baseUrl
    Assert-SqliteDraft -BaseUrl $baseUrl -Title "Smoke Action"
    $action = "$baseUrl/__axonyx/action?path=%2Fposts&name=CreatePost"
    $headers = @{ Accept = "application/ax-patch+json"; Origin = $baseUrl }
    Invoke-SmokeRequest -Url $action -Method POST -Body "title=&excerpt=Invalid" -Headers $headers -ExpectedStatus 422 -Expect "Enter a title" | Out-Null
    Invoke-SmokeRequest -Url $action -Method POST -Body "title=Dev+SQLite+Draft&excerpt=Persisted" -Headers $headers -Expect '"ok":\s*true' | Out-Null
    Invoke-SmokeRequest -Url "$baseUrl/" -Expect "Axonyx" | Out-Null
    Assert-SqliteDraft -BaseUrl $baseUrl -Title "Dev SQLite Draft"

    Stop-SmokeServer -Process $serverProcess
    $serverProcess = $null
    $serverProcess = Start-SmokeServer -Mode dev
    Wait-SmokeServer -Process $serverProcess -BaseUrl $baseUrl
    Assert-SqliteDraft -BaseUrl $baseUrl -Title "Dev SQLite Draft"
    Write-Host "Minimal dev SQLite smoke passed (.env.local precedence, API/page parity, restart)."
  }
} finally {
  Stop-SmokeServer -Process $serverProcess

  Set-Location $originalLocation

  if ($null -eq $originalDbDriver) {
    Remove-Item Env:AX_SECRET_DB_DRIVER -ErrorAction SilentlyContinue
  } else {
    $env:AX_SECRET_DB_DRIVER = $originalDbDriver
  }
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
  $env:AX_SECRET_DB_TRANSPORT = $originalDbTransport

  if ($ownsWorkDir -and (Test-Path -LiteralPath $WorkDir)) {
    $resolved = Resolve-Path $WorkDir
    $temp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if ($resolved.Path.StartsWith($temp)) {
      Remove-Item -LiteralPath $resolved.Path -Recurse -Force
    }
  }
}
