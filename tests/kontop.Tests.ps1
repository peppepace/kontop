# Tiny test runner for kontop.ps1.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests\kontop.Tests.ps1 [-Filter <text>]
param([string]$Filter = '')

$ErrorActionPreference = 'Stop'
$script:Tests = New-Object System.Collections.Generic.List[object]

function Add-Test([string]$Name, [scriptblock]$Body) {
    $script:Tests.Add([pscustomobject]@{ Name = $Name; Body = $Body })
}

function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -cne $Actual) {
        throw "$What : expected <$Expected> but got <$Actual>"
    }
}

function Assert-True([bool]$Condition, [string]$What) {
    if (-not $Condition) { throw "$What : condition is false" }
}

$script:KontopPath = Join-Path $PSScriptRoot '..\kontop.ps1'
$script:TestsPath = $PSCommandPath

function Test-AsciiFile([string]$Path) {
    foreach ($b in [IO.File]::ReadAllBytes($Path)) {
        if ($b -ge 0x80) { return $false }
    }
    return $true
}

# ---------------- TESTS ----------------

Add-Test 'source is ASCII only' {
    Assert-True (Test-AsciiFile $script:KontopPath) 'kontop.ps1 has non-ASCII bytes'
    Assert-True (Test-AsciiFile $script:TestsPath) 'kontop.Tests.ps1 has non-ASCII bytes'
}

Add-Test 'source parses' {
    foreach ($p in @($script:KontopPath, $script:TestsPath)) {
        $tokens = $null
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($p, [ref]$tokens, [ref]$errors)
        Assert-Equal 0 $errors.Count "parse errors in $p"
    }
}

Add-Test 'dot-source does not start the UI' {
    # exit inside a dot-sourced file only returns to the caller, but it sets the exit code
    $global:LASTEXITCODE = 99
    $out = @(& { . $script:KontopPath })
    Assert-Equal 0 $out.Count 'output while dot-sourcing'
    Assert-Equal 99 $global:LASTEXITCODE 'script exited while dot-sourcing'
}

function Test-ConvertToNumber {
    Assert-Equal 12.5 (ConvertTo-Number '12.5%') '12.5%'
    Assert-Equal 12.5 (ConvertTo-Number '12,5%') '12,5%'
    Assert-Equal 0 (ConvertTo-Number '-') '-'
    Assert-Equal 0 (ConvertTo-Number '') 'empty'
    Assert-Equal 0 (ConvertTo-Number '.') '.'
    Assert-Equal 1.2 (ConvertTo-Number '1.2GiB') '1.2GiB'
    Assert-Equal 0 (ConvertTo-Number '1.2.3') '1.2.3'
}

Add-Test 'ConvertTo-Number' { Test-ConvertToNumber }

Add-Test 'ConvertTo-Number under it-IT' {
    $saved = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
        [Threading.Thread]::CurrentThread.CurrentCulture = 'it-IT'
        Test-ConvertToNumber
    }
    finally {
        [Threading.Thread]::CurrentThread.CurrentCulture = $saved
    }
}

Add-Test 'Format-Fit' {
    Assert-Equal 'abc  ' (Format-Fit 'abc' 5 'l') 'pad left-aligned'
    Assert-Equal '  abc' (Format-Fit 'abc' 5 'r') 'pad right-aligned'
    Assert-Equal 'abc' (Format-Fit 'abcdef' 3 'l') 'truncate'
    $wide = 'caf' + [char]0xE9 + [char]0x2192 + '80'
    Assert-Equal 7 (Format-Fit $wide 7 'l').Length 'non-ASCII length'
    Assert-Equal 500 (Format-Fit 'x' 500 'l').Length 'width 500'
}

# ---------------- ENGINE FIELDS ----------------

Add-Test 'Get-NormalizedState' {
    Assert-Equal 'running' (Get-NormalizedState 'running') 'running'
    Assert-Equal 'running' (Get-NormalizedState 'Up 5 minutes') 'Up 5 minutes'
    Assert-Equal 'exited' (Get-NormalizedState 'stopped') 'stopped'
    Assert-Equal 'created' (Get-NormalizedState 'Configured') 'Configured'
    Assert-Equal '-' (Get-NormalizedState '') 'empty'
}

Add-Test 'Test-ActiveState' {
    Assert-True (Test-ActiveState 'running') 'running'
    Assert-True (Test-ActiveState 'paused') 'paused'
    Assert-True (-not (Test-ActiveState 'exited')) 'exited'
    Assert-True (-not (Test-ActiveState '-')) 'dash'
}

Add-Test 'Get-HealthStatus' {
    Assert-Equal 'healthy' (Get-HealthStatus 'running' 'Up 5 minutes (healthy)') 'healthy'
    Assert-Equal 'unhealthy' (Get-HealthStatus 'running' 'Up 5 minutes (unhealthy)') 'unhealthy'
    Assert-Equal 'starting' (Get-HealthStatus 'running' 'Up 1 minute (health: starting)') 'docker starting'
    Assert-Equal 'starting' (Get-HealthStatus 'running' 'Up 1 minute (starting)') 'podman starting'
    Assert-Equal '-' (Get-HealthStatus 'exited' 'Up 5 minutes (unhealthy)') 'not running'
    Assert-Equal '-' (Get-HealthStatus 'running' 'Up 5 minutes') 'no health'
}

Add-Test 'Format-Uptime' {
    Assert-Equal '5m' (Format-Uptime 'Up 5 minutes (healthy)') 'minutes'
    Assert-Equal '1h' (Format-Uptime 'Up About an hour') 'about an hour'
    Assert-Equal '1m' (Format-Uptime 'Up About a minute') 'about a minute'
    Assert-Equal '3d' (Format-Uptime 'Up 3 days') 'days'
    Assert-Equal '<1s' (Format-Uptime 'Up Less than a second') 'less than a second'
    Assert-Equal '2mo' (Format-Uptime 'Up 2 months') 'months'
    Assert-Equal '-' (Format-Uptime 'Exited (0) 2 hours ago') 'exited'
    Assert-Equal '-' (Format-Uptime '') 'empty'
}

Add-Test 'Format-Image' {
    Assert-Equal 'keycloak:26.6.3' (Format-Image 'quay.io/keycloak/keycloak:26.6.3') 'registry path'
    Assert-Equal 'nginx' (Format-Image 'nginx@sha256:abc') 'digest'
    Assert-Equal '0123456789ab' (Format-Image 'sha256:0123456789abcdef') 'bare id'
    Assert-Equal '-' (Format-Image '') 'empty'
}

Add-Test 'Format-Ports' {
    $arrow = [string][char]0x2192
    Assert-Equal '8443,127.0.0.1:8025' (Format-Ports '0.0.0.0:8443->8443/tcp, :::8443->8443/tcp, 127.0.0.1:8025->8025/tcp, 9000/tcp') 'mixed'
    Assert-Equal "8080${arrow}80" (Format-Ports '0.0.0.0:8080->80/tcp') 'different container port'
    Assert-Equal '53/udp' (Format-Ports '0.0.0.0:53->53/udp') 'udp'
    Assert-Equal '-' (Format-Ports '9000/tcp') 'exposed only'
    Assert-Equal '-' (Format-Ports '') 'empty'
}

Add-Test 'Remove-ControlChar' {
    Assert-Equal 'a[2Jbc' (Remove-ControlChar "a$([char]27)[2Jb$([char]0x9B)c") 'ESC and C1'
}

Add-Test 'ConvertTo-SafeProject' {
    Assert-Equal 'shop__0_x' (ConvertTo-SafeProject "shop$([char]27)]0;x") 'escape sequence'
    Assert-Equal '-' (ConvertTo-SafeProject '') 'empty'
    Assert-Equal 'my-app_1.x' (ConvertTo-SafeProject 'my-app_1.x') 'safe name unchanged'
}

Add-Test 'ConvertTo-PrintableAscii' {
    Assert-Equal 'Error: no such container: x[31m' (ConvertTo-PrintableAscii "Error: no such container: x$([char]27)[31m") 'escape'
}

# ---------------- RUNNER ----------------

# A missing script makes every test FAIL instead of aborting the run.
if (Test-Path $script:KontopPath) {
    try { . $script:KontopPath }
    catch {
        $script:LoadError = $_.Exception.Message
        Add-Test 'kontop.ps1 loads' { throw $script:LoadError }
    }
}

$passed = 0
$failed = 0
foreach ($t in $script:Tests) {
    if ($Filter -and $t.Name.IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
    try {
        & $t.Body
        Write-Output "PASS $($t.Name)"
        $passed++
    }
    catch {
        Write-Output "FAIL $($t.Name): $($_.Exception.Message)"
        $failed++
    }
}
Write-Output "$passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
