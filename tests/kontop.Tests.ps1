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

# ---------------- RUNNER ----------------

# A missing script makes every test FAIL instead of aborting the run.
if (Test-Path $script:KontopPath) { . $script:KontopPath }

$passed = 0
$failed = 0
foreach ($t in $script:Tests) {
    if ($Filter -and $t.Name -notlike "*$Filter*") { continue }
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
