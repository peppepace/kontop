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

function Assert-False([bool]$Condition, [string]$What) {
    if ($Condition) { throw "$What : condition is true" }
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
    Assert-Equal '5foo' (Format-Uptime 'Up 5 foo') 'unknown unit'
    Assert-Equal '2w' (Format-Uptime 'Up 2 weeks') 'weeks'
    Assert-Equal '1y' (Format-Uptime 'Up 1 year') 'year'
    Assert-Equal '30s' (Format-Uptime 'Up 30 seconds') 'seconds'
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
    Assert-Equal "a`tb`nc" (Remove-ControlChar "a`tb`nc") 'tab and newline kept'
    foreach ($cp in @(0x0B, 0x1F, 0x7F, 0x80)) {
        Assert-Equal 'ab' (Remove-ControlChar ('a' + [char]$cp + 'b')) ('removed U+{0:X4}' -f $cp)
    }
    Assert-Equal ('a' + [char]0xA0) (Remove-ControlChar ('a' + [char]0xA0)) 'U+00A0 kept'
}

Add-Test 'ConvertTo-SafeName' {
    Assert-Equal 'shop__0_x' (ConvertTo-SafeName "shop$([char]27)]0;x") 'escape sequence'
    Assert-Equal '-' (ConvertTo-SafeName '') 'empty'
    Assert-Equal 'my-app_1.x' (ConvertTo-SafeName 'my-app_1.x') 'safe name unchanged'
}

Add-Test 'ConvertTo-PrintableAscii' {
    Assert-Equal 'Error: no such container: x[31m' (ConvertTo-PrintableAscii "Error: no such container: x$([char]27)[31m") 'escape'
    Assert-Equal 'ab' (ConvertTo-PrintableAscii "a`nb") 'newline dropped'
}

# ---------------- LOG FILTER ----------------

# Makes ESC and other invisible characters readable in failure messages.
function Show-Escaped([string]$Text) {
    $sb = New-Object System.Text.StringBuilder
    foreach ($c in $Text.ToCharArray()) {
        $n = [int]$c
        if ($n -eq 27) { [void]$sb.Append('<ESC>') }
        elseif ($n -lt 32 -or $n -ge 127) { [void]$sb.Append(('<U+{0:X4}>' -f $n)) }
        else { [void]$sb.Append($c) }
    }
    return $sb.ToString()
}

function Assert-Filtered([string]$Expected, [string]$Line, [string]$What) {
    $actual = Protect-LogLine $Line
    if ($Expected -cne $actual) {
        throw ('{0} : input <{1}> expected <{2}> but got <{3}>' -f $What, (Show-Escaped $Line), (Show-Escaped $Expected), (Show-Escaped $actual))
    }
}

Add-Test 'Protect-LogLine keeps colours' {
    $e = [char]27
    Assert-Filtered "$e[31mred$e[0m" "$e[31mred$e[0m" 'colour'
    Assert-Filtered "$e[1;38;5;196mx$e[m" "$e[1;38;5;196mx$e[m" 'multi-parameter and bare reset'
}

Add-Test 'Protect-LogLine removes non-colour escapes' {
    $e = [char]27
    Assert-Filtered 'a]0;HACKEDb' "a$e]0;HACKED$([char]7)b" 'OSC title'
    Assert-Filtered '[2J[Hx' "$e[2J$e[Hx" 'CSI clear'
    Assert-Filtered '[?1049lx' "$e[?1049lx" 'CSI private mode'
}

Add-Test 'Protect-LogLine removes C1 controls' {
    Assert-Filtered 'a31mb' "a$([char]0x9B)31mb" 'C1 CSI'
}

Add-Test 'Protect-LogLine control characters' {
    Assert-Filtered "a`tb" "a`r`tb$([char]7)" 'CR and BEL removed, TAB kept'
    Assert-Filtered ('a' + [char]0xA0 + 'b') ('a' + [char]0xA0 + 'b') 'U+00A0 kept'
}

Add-Test 'Protect-LogLine does not recompose sequences' {
    $e = [char]27
    Assert-Filtered "$e[31m" "$e$e[31m" 'lone ESC before a colour'
    Assert-Filtered '[31m' "[${e}31m" 'ESC inside a would-be sequence'
}

Add-Test 'Protect-LogLine is linear' {
    $e = [char]27
    $line = "$e$e[" * 66666
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = Protect-LogLine $line
    $sw.Stop()
    Assert-True ($sw.ElapsedMilliseconds -lt 2000) "$($line.Length) chars took $($sw.ElapsedMilliseconds) ms"
    Assert-Equal 66666 $out.Length 'output length'
}

Add-Test 'Protect-LogLine is linear on unterminated colour runs' {
    $e = [char]27
    # many "ESC[" starts, each followed by a digit run with no final m
    $line = ("$e[" + ('1;' * 50)) * 1960
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = Protect-LogLine $line
    $sw.Stop()
    Assert-True ($sw.ElapsedMilliseconds -lt 2000) "$($line.Length) chars took $($sw.ElapsedMilliseconds) ms"
    Assert-Equal ($line.Length - 1960) $out.Length 'only the ESC characters removed'
}

Add-Test 'Protect-LogLine does not recompose across removed controls' {
    $e = [char]27
    Assert-Filtered '[31m' "$e[3$([char]7)1m" 'C0 inside a would-be sequence'
    Assert-Filtered '[31m' "$e[3$([char]0x9B)1m" 'C1 inside a would-be sequence'
}

# ---------------- ENGINE AND SNAPSHOT ----------------

$script:TabChar = [string][char]9

function New-PsLine([string[]]$Fields) { return ($Fields -join $script:TabChar) }

Add-Test 'Get-PsCommand and Get-StatsFormat' {
    $base = '{{.ID}}' + "`t" + '{{.Names}}' + "`t" + '{{.State}}' + "`t" + 'S:{{.Status}}' + "`t" + '{{.Image}}' + "`t" + 'P:{{.Ports}}'
    # docker: the command of kontop 1.3.3
    $docker = Get-PsCommand 'docker'
    Assert-Equal ("ps|-a|--format|$base" + "`t" + 'L:{{.Label `com.docker.compose.project`}}') ($docker -join '|') 'docker variant'
    $podman = Get-PsCommand 'podman'
    Assert-Equal ("ps|-a|--pod|--format|$base" + "`t" + 'L:{{index .Labels `com.docker.compose.project`}}' + "`t" + 'D:{{.PodName}}' + "`t" + 'I:{{.IsInfra}}') ($podman -join '|') 'podman variant'
    Assert-True (-not (($docker + $podman) -join ' ').Contains('"')) 'ps formats have no double quote'
    Assert-Equal "ps|-a|--format|$base" ((Get-PsCommand 'base') -join '|') 'base variant'
    Assert-Equal 'podman,docker,base' ((Get-PsVariantOrder 'podman') -join ',') 'podman first for podman'
    Assert-Equal 'podman,docker,base' ((Get-PsVariantOrder 'C:\bin\podman.exe') -join ',') 'podman first for a podman path'
    Assert-Equal 'docker,podman,base' ((Get-PsVariantOrder 'docker') -join ',') 'docker first otherwise'
    Assert-Equal ('{{.ID}}' + "`t" + '{{.CPUPerc}}' + "`t" + '{{.MemPerc}}' + "`t" + '{{.MemUsage}}' + "`t" + '{{.PIDS}}' + "`t" + '{{.NetIO}}' + "`t" + '{{.BlockIO}}') (Get-StatsFormat 'PIDS') 'stats format'
    Assert-True ((Get-StatsFormat 'PIDs').Contains('{{.PIDs}}')) 'stats format PIDs'
}

Add-Test 'ConvertTo-Snapshot active container with stats' {
    $arrow = [string][char]0x2192
    $ps = @(New-PsLine @('abc123', 'web', 'running', 'S:Up 5 minutes (healthy)', 'quay.io/x/web:1.0', 'P:0.0.0.0:8080->80/tcp', 'L:shop'))
    $st = @(New-PsLine @('abc123', '12.5%', '3.0%', '10MiB / 1GiB', '7', '1kB / 2kB', '0B / 0B'))
    $s = @(ConvertTo-Snapshot $ps $st)
    Assert-Equal 1 $s.Count 'rows'
    Assert-Equal 'web' $s[0].Name 'Name'
    Assert-Equal 'abc123' $s[0].Id 'Id'
    Assert-Equal 'running' $s[0].State 'State'
    Assert-Equal 'healthy' $s[0].Health 'Health'
    Assert-Equal '12.5%' $s[0].Cpu 'Cpu'
    Assert-Equal '3.0%' $s[0].Mem 'Mem'
    Assert-Equal '10M / 1.0G' $s[0].MemUsage 'MemUsage compact'
    Assert-Equal 10485760 $s[0].MemUsed 'MemUsed bytes'
    Assert-Equal '7' $s[0].Pids 'Pids'
    Assert-Equal '1kB / 2kB' $s[0].Net 'Net'
    Assert-Equal '0B / 0B' $s[0].Block 'Block'
    Assert-Equal "8080${arrow}80" $s[0].Ports 'Ports'
    Assert-Equal 'web:1.0' $s[0].Image 'Image'
    Assert-Equal '5m' $s[0].Uptime 'Uptime'
    Assert-Equal 'stack:shop' $s[0].Group 'Group'
}

Add-Test 'ConvertTo-Snapshot ignores stale stats of a stopped container' {
    $ps = @(New-PsLine @('abc123', 'web', 'exited', 'S:Exited (0) 2 hours ago', 'web:1', 'P:', 'L:'))
    $st = @(New-PsLine @('abc123', '12.5%', '3.0%', '10MiB / 1GiB', '7', '1kB / 2kB', '0B / 0B'))
    $s = @(ConvertTo-Snapshot $ps $st)
    foreach ($f in @('Cpu', 'Mem', 'MemUsage', 'Pids', 'Net', 'Block', 'Uptime', 'Ports', 'Health')) {
        Assert-Equal '-' $s[0].$f $f
    }
    Assert-Equal 0 $s[0].MemUsed 'no used bytes'
}

Add-Test 'Get-ExitCode reads 0-255 from the status, -1 otherwise' {
    Assert-Equal 137 (Get-ExitCode 'Exited (137) 6 days ago') '137'
    Assert-Equal 0 (Get-ExitCode 'Exited (0) 1 hour ago') '0'
    foreach ($s in @('Exited (-1) 1 hour ago', 'Exited', 'Created', 'Up 5 minutes', 'Exited (300) x', '')) {
        Assert-Equal -1 (Get-ExitCode $s) "<$s>"
    }
}

function New-ExitPsLines {
    return @(
        (New-PsLine @('k1', 'oom', 'exited', 'S:Exited (137) 1 hour ago', 'img', 'P:', 'L:')),
        (New-PsLine @('k2', 'killed', 'exited', 'S:Exited (137) 1 hour ago', 'img', 'P:', 'L:')),
        (New-PsLine @('k3', 'failed', 'exited', 'S:Exited (255) 1 hour ago', 'img', 'P:', 'L:')),
        (New-PsLine @('k4', 'done', 'exited', 'S:Exited (0) 1 hour ago', 'img', 'P:', 'L:')),
        (New-PsLine @('k5', 'odd', 'exited', 'S:Exited', 'img', 'P:', 'L:')),
        (New-PsLine @('k6', 'up', 'running', 'S:Up 5 minutes', 'img', 'P:', 'L:'))
    )
}

Add-Test 'ConvertTo-Snapshot StateText shows the exit code and OOM kills' {
    $s = @(ConvertTo-Snapshot (New-ExitPsLines) @() @{ 'k1' = $true; 'k2' = $false })
    Assert-Equal 'oom-killed|exited 137|exited 255|exited 0|exited|running' (($s | ForEach-Object { $_.StateText }) -join '|') 'texts'
    Assert-Equal 'exited' $s[0].State 'state stays exited'
    Assert-Equal 137 $s[0].ExitCode 'exit code'
    Assert-Equal -1 $s[4].ExitCode 'no code'
    $s = @(ConvertTo-Snapshot (New-ExitPsLines) @())
    Assert-Equal 'exited 137' $s[0].StateText 'not in the cache'
}

Add-Test 'Update-OomCache asks inspect once for new 137 containers and forgets restarted ones' {
    $calls = New-Object System.Collections.Generic.List[string]
    $ok = { param([string[]]$Arguments) $calls.Add($Arguments -join ' '); [pscustomobject]@{ ExitCode = 0; Out = @('true', 'false'); Err = @() } }
    $cache = @{}
    Update-OomCache $cache (New-ExitPsLines) $ok
    Assert-Equal 1 $calls.Count 'one call'
    Assert-Equal 'inspect --format {{.State.OOMKilled}} k1 k2' $calls[0] 'arguments'
    Assert-True ($cache['k1'] -eq $true) 'k1 oom'
    Assert-True ($cache['k2'] -eq $false) 'k2 not oom'
    Update-OomCache $cache (New-ExitPsLines) $ok
    Assert-Equal 1 $calls.Count 'cached: no new call'
    $restarted = @(New-ExitPsLines | ForEach-Object { if ($_.StartsWith("k1`t")) { New-PsLine @('k1', 'oom', 'running', 'S:Up 1 second', 'img', 'P:', 'L:') } else { $_ } })
    Update-OomCache $cache $restarted $ok
    Assert-False ($cache.ContainsKey('k1')) 'restarted container forgotten'
    $fresh = @{}
    $fail = { param([string[]]$Arguments) $calls.Add('fail'); [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @('No such object') } }
    Update-OomCache $fresh (New-ExitPsLines) $fail
    Assert-Equal 0 $fresh.Count 'failure caches nothing'
    $before = $calls.Count
    Update-OomCache @{} @((New-ExitPsLines)[3], (New-ExitPsLines)[5]) $ok
    Assert-Equal $before $calls.Count 'no 137: no call'
}

Add-Test 'Update-OomCache: oom, restarted, killed again shows exited 137' {
    $cache = @{}
    $oom = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 0; Out = @('true', 'false'); Err = @() } }
    Update-OomCache $cache (New-ExitPsLines) $oom
    $restarted = @(New-ExitPsLines | ForEach-Object { if ($_.StartsWith("k1`t")) { New-PsLine @('k1', 'oom', 'running', 'S:Up 1 second', 'img', 'P:', 'L:') } else { $_ } })
    Update-OomCache $cache $restarted $oom
    $killed = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 0; Out = @('false'); Err = @() } }
    Update-OomCache $cache (New-ExitPsLines) $killed
    $s = @(ConvertTo-Snapshot (New-ExitPsLines) @() $cache)
    Assert-Equal 'exited 137' $s[0].StateText 'killed again, not oom'
}

Add-Test 'New-Frame shows the exit reason, dim for exit 0 and red otherwise' {
    $snap = @(ConvertTo-Snapshot (New-ExitPsLines) @() @{ 'k1' = $true })
    $v = Get-ViewRows $snap '' $true $false 'name' $false
    $S = New-FrameState $v
    $S.ShowAll = $true; $S.Group = $false; $S.Selected = 5
    $frame = @(New-Frame $S 160 30)
    $text = ($frame | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains('oom-killed') 'oom-killed'
    Assert-True $text.Contains('exited 255') 'exited 255'
    $raw = $frame -join "`n"
    Assert-True $raw.Contains($script:Dim + 'exited 0') 'exit 0 dim'
    Assert-True $raw.Contains($script:FgRed + 'exited 255') 'exit 255 red'
}

Add-Test 'ConvertTo-Snapshot without project label' {
    $with = New-PsLine @('a1', 'one', 'running', 'S:Up 1 second', 'img', 'P:', 'L:')
    $without = New-PsLine @('b2', 'two', 'running', 'S:Up 1 second', 'img', 'P:')
    $s = @(ConvertTo-Snapshot @($with, $without) @())
    Assert-Equal 2 $s.Count 'rows'
    Assert-Equal '-' $s[0].Group 'empty label'
    Assert-Equal '-' $s[1].Group 'missing label field'
    Assert-Equal '-' $s[1].Cpu 'no stats line'
}

Add-Test 'ConvertTo-Snapshot sanitizes engine text' {
    $esc = [string][char]27
    $ps = @(New-PsLine @('a1', "we${esc}[31mb", 'running', 'S:Up 1 second', 'img', 'P:', "L:my proj${esc}"))
    $s = @(ConvertTo-Snapshot $ps @())
    Assert-Equal 'we[31mb' $s[0].Name 'escape removed from name'
    Assert-Equal 'stack:my_proj' $s[0].Group 'project alphabet'
}

Add-Test 'ConvertTo-Snapshot skips blank lines and rows without id or name' {
    $ps = @('', (New-PsLine @('', 'x', 'running', 'S:', 'i', 'P:')), (New-PsLine @('a1', '', 'running', 'S:', 'i', 'P:')), (New-PsLine @('a2', 'ok', 'running', 'S:', 'i', 'P:')))
    $s = @(ConvertTo-Snapshot $ps @())
    Assert-Equal 1 $s.Count 'rows'
    Assert-Equal 'ok' $s[0].Name 'Name'
}

Add-Test 'ConvertTo-Snapshot with no input returns no rows' {
    Assert-Equal 0 @(ConvertTo-Snapshot @() @()).Count 'rows'
}

Add-Test 'Update-Snapshot publishes snapshot, version and clears error' {
    $invoker = {
        param([string[]]$Arguments)
        $t = [string][char]9
        if ($Arguments[0] -eq 'ps') {
            return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', 'web', 'running', 'S:Up 1 minute', 'img', 'P:', 'L:p') -join $t) }
        }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', '1.0%', '2.0%', '1MiB / 2MiB', '3', '0B / 0B', '0B / 0B') -join $t) }
    }
    $shared = @{ Error = 'old' }
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 1 $shared.Version 'version after first round'
    Assert-Equal '' $shared.Error 'error cleared'
    Assert-Equal 1 @($shared.Snapshot).Count 'rows'
    Assert-Equal '1.0%' @($shared.Snapshot)[0].Cpu 'cpu'
    Assert-Equal 1 @($shared.StatsLines).Count 'stats lines kept'
    Update-Snapshot 'docker' $shared $invoker $false
    Assert-Equal 2 $shared.Version 'version after second round'
    Assert-Equal '1.0%' @($shared.Snapshot)[0].Cpu 'cpu from the last stats'
}

Add-Test 'Update-Snapshot falls back to the ps format without label (base variant)' {
    $invoker = {
        param([string[]]$Arguments)
        $t = [string][char]9
        $a = $Arguments -join ' '
        if ($a.Contains('com.docker.compose.project')) {
            return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('bad template'); Out = [string[]]@() }
        }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', 'web', 'running', 'S:Up 1 minute', 'img', 'P:') -join $t) }
    }
    $shared = @{}
    Update-Snapshot 'docker' $shared $invoker $false
    Assert-Equal 'base' $shared.PsVariant 'PsVariant'
    Assert-Equal 1 @($shared.Snapshot).Count 'rows'
    Assert-Equal '-' @($shared.Snapshot)[0].Group 'group'
}

Add-Test 'Update-Snapshot keeps the variant unknown when every ps fails' {
    $invoker = {
        param([string[]]$Arguments)
        return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('daemon down'); Out = [string[]]@() }
    }
    $shared = @{}
    Update-Snapshot 'docker' $shared $invoker $false
    Assert-Equal '' $shared.PsVariant 'PsVariant still unknown'
    Assert-Equal 0 @($shared.Snapshot).Count 'rows'
}

Add-Test 'Update-Snapshot reports a failed ps and still publishes' {
    $invoker = {
        param([string[]]$Arguments)
        return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('first', 'Cannot connect to the Docker daemon'); Out = [string[]]@() }
    }
    $shared = @{ Snapshot = @([pscustomobject]@{ Name = 'old' }); Version = 2 }
    Update-Snapshot 'docker' $shared $invoker $false
    Assert-Equal 0 @($shared.Snapshot).Count 'snapshot empty'
    Assert-True ($shared.Error.Contains('ps failed')) 'error says ps failed'
    Assert-True ($shared.Error.Contains('Cannot connect')) 'error has the engine message'
    Assert-True ($shared.Error.StartsWith('docker ')) 'error names the engine'
    Assert-Equal 3 $shared.Version 'version incremented'
    $noErr = { param([string[]]$Arguments) return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@(); Out = [string[]]@() } }
    Update-Snapshot 'docker' $shared $noErr $false
    Assert-Equal 'docker ps failed: unknown error' $shared.Error 'empty Err'
}

Add-Test 'Update-Snapshot switches the PID field name' {
    $invoker = {
        param([string[]]$Arguments)
        $t = [string][char]9
        if ($Arguments[0] -eq 'ps') {
            return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', 'web', 'running', 'S:Up 1 minute', 'img', 'P:', 'L:p') -join $t) }
        }
        if (($Arguments -join ' ') -cmatch '\.PIDS\}') {
            return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('bad field'); Out = [string[]]@() }
        }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', '1.0%', '2.0%', '1MiB / 2MiB', '3', '0B / 0B', '0B / 0B') -join $t) }
    }
    $shared = @{}
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 'PIDs' $shared.PidsField 'PidsField'
    Assert-Equal '3' @($shared.Snapshot)[0].Pids 'pids'
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 'PIDs' $shared.PidsField 'PidsField kept'
}

Add-Test 'Update-Snapshot remembers the fallbacks in the next round' {
    $log = New-Object System.Collections.Generic.List[string]
    $invoker = {
        param([string[]]$Arguments)
        $a = $Arguments -join ' '
        $log.Add($Arguments[0] + $(if ($a.Contains('com.docker.compose.project')) { '+label' } else { '' }) + $(if ($a -cmatch '\.PIDS\}') { '+PIDS' } else { '' }))
        $t = [string][char]9
        if ($a.Contains('com.docker.compose.project') -or $a -cmatch '\.PIDS\}') {
            return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('rejected'); Out = [string[]]@() }
        }
        if ($Arguments[0] -eq 'ps') {
            return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', 'web', 'running', 'S:Up 1 minute', 'img', 'P:') -join $t) }
        }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', '1.0%', '2.0%', '1MiB / 2MiB', '3', '0B / 0B', '0B / 0B') -join $t) }
    }.GetNewClosure()
    $shared = @{}
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 5 $log.Count 'calls in round 1 (ps+label docker, ps+label podman, ps, stats+PIDS, stats)'
    $log.Clear()
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 'ps,stats' ($log -join ',') 'round 2 calls'
    Assert-Equal 1 @($shared.Snapshot).Count 'rows'
}

Add-Test 'Update-Snapshot: failed stats empties the metrics and leaves error and PID field alone' {
    $mode = @{ StatsOk = $true }
    $invoker = {
        param([string[]]$Arguments)
        $t = [string][char]9
        if ($Arguments[0] -eq 'ps') {
            return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', 'web', 'running', 'S:Up 1 minute', 'img', 'P:', 'L:p') -join $t) }
        }
        if (-not $mode.StatsOk) {
            return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('stats broke'); Out = [string[]]@() }
        }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', '1.0%', '2.0%', '1MiB / 2MiB', '3', '0B / 0B', '0B / 0B') -join $t) }
    }.GetNewClosure()
    $shared = @{}
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 1 @($shared.StatsLines).Count 'stats lines after good round'
    $mode.StatsOk = $false
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-Equal 0 @($shared.StatsLines).Count 'stats lines emptied'
    Assert-Equal '' $shared.Error 'error untouched'
    Assert-Equal 'PIDS' $shared.PidsField 'PidsField restored'
    Assert-Equal '-' @($shared.Snapshot)[0].Cpu 'metrics gone'
    Assert-Equal 2 $shared.Version 'version'
}

Add-Test 'Update-Snapshot: a good round after a failed ps clears the error' {
    $mode = @{ Ok = $false }
    $invoker = {
        param([string[]]$Arguments)
        if (-not $mode.Ok) {
            return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('daemon down'); Out = [string[]]@() }
        }
        $t = [string][char]9
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(('a1', 'web', 'running', 'S:Up 1 minute', 'img', 'P:', 'L:p') -join $t) }
    }.GetNewClosure()
    $shared = @{}
    Update-Snapshot 'docker' $shared $invoker $false
    Assert-True ($shared.Error.Contains('daemon down')) 'error set by the failed round'
    $mode.Ok = $true
    Update-Snapshot 'docker' $shared $invoker $false
    Assert-Equal '' $shared.Error 'error cleared'
    Assert-Equal 1 @($shared.Snapshot).Count 'rows'
}

Add-Test 'Update-Snapshot reports an exception and keeps the previous snapshot' {
    $invoker = { param([string[]]$Arguments) throw "engine gone$([char]0xE8)" }
    $old = @([pscustomobject]@{ Name = 'old' })
    $shared = @{ Snapshot = $old; Version = 4; Error = '' }
    Update-Snapshot 'docker' $shared $invoker $true
    Assert-True ($shared.Error.Length -gt 0) 'error set'
    Assert-True ($shared.Error -cmatch '^[\x20-\x7E]+$') 'error is printable ASCII'
    Assert-True ([object]::ReferenceEquals($old, $shared.Snapshot)) 'snapshot untouched'
    Assert-Equal 4 $shared.Version 'version untouched'
}

Add-Test 'Invoke-Engine rejects a double quote in an argument' {
    $threw = $false
    try { [void](Invoke-Engine 'docker' @('ps', '--format', '{{"x"}}')) }
    catch { $threw = $true }
    Assert-True $threw 'no exception'
}

Add-Test 'Invoke-Engine separates stdout, stderr and exit code' {
    $r = Invoke-Engine 'cmd' @('/c', 'echo out1& echo err1 1>&2& exit 3')
    Assert-Equal 3 $r.ExitCode 'ExitCode'
    Assert-Equal 'out1' (@($r.Out)[0]).Trim() 'Out'
    Assert-Equal 1 @($r.Out).Count 'Out count'
    Assert-Equal 'err1' (@($r.Err)[0]).Trim() 'Err'
    Assert-Equal 1 @($r.Err).Count 'Err count'
}

Add-Test 'Invoke-Engine reports success' {
    $r = Invoke-Engine 'cmd' @('/c', 'echo hello')
    Assert-Equal 0 $r.ExitCode 'ExitCode'
    Assert-Equal 'hello' (@($r.Out)[0]).Trim() 'Out'
    Assert-Equal 0 @($r.Err).Count 'Err count'
}

# ---------------- VIEW MODEL TESTS ----------------

function New-Row([string]$Name, [string]$Id, [string]$State, [string]$Cpu, [string]$Project, [string]$Mem = '0%', [double]$MemUsed = 0) {
    [pscustomobject]@{
        Name = $Name; Id = $Id; State = $State; Health = '-'; Cpu = $Cpu; Mem = $Mem; MemUsage = '-'; MemUsed = $MemUsed
        Pids = '-'; Net = '-'; Block = '-'; Ports = '-'; Image = 'img'; Uptime = '-'
        Group = $(if ($Project -ceq '-') { '-' } else { "stack:$Project" }); Pod = '-'; Infra = $false
    }
}

function New-ViewSnapshot {
    return , @(
        (New-Row 'shop-web' 'id1' 'running' '12,5%' 'shop'),
        (New-Row 'shop-db' 'id2' 'running' '3.0%' 'shop'),
        (New-Row 'shop-cache' 'id3' 'running' '-' 'shop'),
        (New-Row 'blog-app' 'id4' 'running' '1.0%' 'blog'),
        (New-Row 'blog-old' 'id5' 'exited' '0.0%' 'blog'),
        (New-Row 'solo' 'id6' 'running' '2.0%' '-')
    )
}

function Get-Keys($View) { return (@($View.Rows | ForEach-Object { $_.Key }) -join ',') }

Add-Test 'Get-ViewRows default: groups, active only, by name' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    Assert-Equal '@G:stack:blog,id4,@G:stack:shop,id3,id2,id1,@G:-,id6' (Get-Keys $v) 'keys'
    $g = $v.Rows[0]
    Assert-Equal 'group' $g.Kind 'kind'
    Assert-Equal 2 $g.Total 'blog total'
    Assert-Equal 1 $g.Active 'blog active'
    Assert-Equal 6 $v.NTotal 'NTotal'
    Assert-Equal 5 $v.NShown 'NShown'
    Assert-Equal 'solo' $v.Rows[7].Item.Name 'item'
}

Add-Test 'Get-ViewRows ShowAll includes inactive, Group off has no group rows' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $true $true 'name' $false
    Assert-Equal '@G:stack:blog,id4,id5,@G:stack:shop,id3,id2,id1,@G:-,id6' (Get-Keys $v) 'all'
    $v = Get-ViewRows (New-ViewSnapshot) '' $true $false 'name' $false
    Assert-Equal 'id4,id5,id3,id2,id1,id6' (Get-Keys $v) 'flat'
    Assert-Equal 6 $v.NShown 'NShown'
}

Add-Test 'Get-ViewRows TotalMemUsed counts containers hidden by the filter' {
    $snap = @((New-Row 'web' 'm1' 'running' '1%' 'p' '1%' 199229440), (New-Row 'db' 'm2' 'running' '1%' 'p' '1%' 1073741824),
        (New-Row 'odd' 'm3' 'running' '1%' 'p' '1%' 0))
    $v = Get-ViewRows $snap 'web' $false $false 'name' $false
    Assert-Equal 1 $v.NShown 'filter applied'
    Assert-Equal (199229440 + 1073741824) $v.TotalMemUsed 'sum over all containers'
}

Add-Test 'Get-ViewRows sorts by cpu, reverse and ties by name' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $false 'cpu' $false
    Assert-Equal 'id1,id2,id6,id4,id3' (Get-Keys $v) 'cpu desc'
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $false 'cpu' $true
    Assert-Equal 'id3,id4,id6,id2,id1' (Get-Keys $v) 'cpu asc'
    $snap = @((New-Row 'b' 'x2' 'running' '-' 'p'), (New-Row 'A' 'x1' 'running' '0%' 'p'), (New-Row 'c' 'x3' 'running' '5%' 'p'))
    $v = Get-ViewRows $snap '' $false $false 'cpu' $false
    Assert-Equal 'x3,x1,x2' (Get-Keys $v) 'ties by name, case-insensitive'
    $v = Get-ViewRows $snap '' $false $false 'cpu' $true
    Assert-Equal 'x1,x2,x3' (Get-Keys $v) 'reverse ties by name'
}

Add-Test 'Get-ViewRows sorts when the functions are not global (.\kontop.ps1 case)' {
    # A fresh session running a script, as with .\kontop.ps1: in this runner the functions are also global, which would hide the defect.
    $child = Join-Path ([IO.Path]::GetTempPath()) ('kontop-nonglobal-' + [guid]::NewGuid().ToString('N') + '.ps1')
    $code = @'
param($Path)
function NewR($n, $i, $c, $p) {
    [pscustomobject]@{ Name = $n; Id = $i; State = 'running'; Health = '-'; Cpu = $c; Mem = '0%'; MemUsage = '-'; Pids = '-'; Net = '-'; Block = '-'; Ports = '-'; Image = 'img'; Uptime = '-'; Group = "stack:$p"; Pod = '-'; Infra = $false }
}
# Dot-sourced into this script's scope, so the functions are script-scoped, not global.
. $Path
$snap = @((NewR 'b' 'x2' '1%' 'p2'), (NewR 'a' 'x1' '5%' 'p1'), (NewR 'c' 'x3' '9%' 'p1'))
foreach ($s in 'name', 'cpu') {
    $k = (Get-ViewRows $snap '' $true $true $s $false).Rows | ForEach-Object { $_.Key }
    "$s=" + (@($k) -join ',')
}
'@
    try {
        [IO.File]::WriteAllText($child, $code)
        $exe = (Get-Process -Id $PID).Path
        $out = (@(& $exe -NoProfile -ExecutionPolicy Bypass -Command "& '$child' '$((Resolve-Path $script:KontopPath).Path)'" 2>&1) | ForEach-Object { "$_" }) -join ' | '
    }
    finally { Remove-Item $child -ErrorAction SilentlyContinue }
    Assert-True ($out.Contains('name=@G:stack:p1,x1,x3,@G:stack:p2,x2')) "name sort: $out"
    Assert-True ($out.Contains('cpu=@G:stack:p1,x3,x1,@G:stack:p2,x2')) "cpu sort: $out"
}

Add-Test 'Get-ViewRows sorts by used bytes for mem, and by name reversed' {
    $snap = @((New-Row 'wrk' 'x1' 'running' '-' 'p' '74.90%' 804257792),
        (New-Row 'db' 'x2' 'running' '-' 'p' '12.75%' 1086626610),
        (New-Row 'idle' 'x3' 'running' '-' 'p' '-' 0))
    $v = Get-ViewRows $snap '' $false $false 'mem' $false
    Assert-Equal 'x2,x1,x3' (Get-Keys $v) 'bytes desc, not MEM%'
    $v = Get-ViewRows $snap '' $false $false 'mem' $true
    Assert-Equal 'x3,x1,x2' (Get-Keys $v) 'bytes asc'
    $v = Get-ViewRows $snap '' $false $true 'mem' $false
    Assert-Equal '@G:stack:p,x2,x1,x3' (Get-Keys $v) 'inside a group'
    $v = Get-ViewRows $snap '' $false $false 'name' $true
    Assert-Equal 'x1,x3,x2' (Get-Keys $v) 'name desc'
}

Add-Test 'Get-ViewRows filter matches name or project, ignoring case' {
    $v = Get-ViewRows (New-ViewSnapshot) 'SHO' $false $true 'name' $false
    Assert-Equal '@G:stack:shop,id3,id2,id1' (Get-Keys $v) 'keys'
    Assert-Equal 3 $v.NShown 'NShown'
    Assert-Equal 6 $v.NTotal 'NTotal'
    Assert-Equal 3 $v.Rows[0].Total 'group total ignores filter'
    $v = Get-ViewRows (New-ViewSnapshot) 'SOL' $false $true 'name' $false
    Assert-Equal '@G:-,id6' (Get-Keys $v) 'name match'
}

Add-Test 'Get-ViewRows totals cover the whole snapshot' {
    $v = Get-ViewRows (New-ViewSnapshot) 'SHO' $false $true 'name' $false
    Assert-True ([Math]::Abs($v.TotalCpu - 18.5) -lt 0.0001) "TotalCpu $($v.TotalCpu)"
    Assert-True ($v.TotalCpu -is [double]) 'TotalCpu is double'
}

Add-Test 'Get-ViewRows widths are clamped, group adds 2 to the name' {
    $snap = @((New-Row 'abcdefghijkl' 'x1' 'running' '-' 'p'))
    Assert-Equal 12 (Get-ViewRows $snap '' $false $false 'name' $false).NameWidth 'min'
    Assert-Equal 14 (Get-ViewRows $snap '' $false $true 'name' $false).NameWidth 'group +2'
    $long = New-Row ('n' * 60) 'x2' 'running' '-' 'p'
    $long.Ports = 'p' * 60; $long.Image = 'i' * 60
    $v = Get-ViewRows @($long) '' $false $true 'name' $false
    Assert-Equal 40 $v.NameWidth 'name max'
    Assert-Equal 36 $v.PortsWidth 'ports max'
    Assert-Equal 28 $v.ImageWidth 'image max'
    $v = Get-ViewRows @() '' $false $true 'name' $false
    Assert-True ($v.Rows -is [object[]]) 'Rows is an array'
    Assert-Equal 0 $v.Rows.Count 'empty'
    Assert-Equal 5 $v.PortsWidth 'ports min'
    Assert-Equal 5 $v.ImageWidth 'image min'
}

Add-Test 'Get-ViewRows hides a project with no active container' {
    $snap = @((New-Row 'a' 'x1' 'exited' '-' 'dead'), (New-Row 'b' 'x2' 'running' '-' 'live'))
    Assert-Equal '@G:stack:live,x2' (Get-Keys (Get-ViewRows $snap '' $false $true 'name' $false)) 'hidden'
}

Add-Test 'Get-ViewRows keeps projects that differ only by case as separate groups' {
    $snap = @((New-Row 'a1' 'x1' 'running' '-' 'Shop'), (New-Row 'a2' 'x2' 'running' '-' 'shop'),
        (New-Row 'a3' 'x3' 'exited' '-' 'shop'), (New-Row 'a4' 'x4' 'running' '-' 'Shop'))
    $v = Get-ViewRows $snap '' $true $true 'name' $false
    $groups = @($v.Rows | Where-Object { $_.Kind -eq 'group' })
    Assert-Equal 2 $groups.Count 'two headers'
    Assert-Equal 'stack:Shop,stack:shop' (($groups | ForEach-Object { $_.Group }) -join ',') 'deterministic order'
    Assert-Equal '2,2' (($groups | ForEach-Object { $_.Total }) -join ',') 'totals'
    Assert-Equal '2,1' (($groups | ForEach-Object { $_.Active }) -join ',') 'active'
    Assert-Equal '@G:stack:Shop,x1,x4,@G:stack:shop,x2,x3' (Get-Keys $v) 'keys'
}

Add-Test 'Get-ViewRows ordering ignores the culture' {
    $old = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('it-IT')
        $snap = @((New-Row 'b-x' 'x1' 'running' '-' 'p'), (New-Row 'ba' 'x2' 'running' '-' 'p'), (New-Row 'B' 'x3' 'running' '-' 'p'))
        Assert-Equal 'x3,x1,x2' (Get-Keys (Get-ViewRows $snap '' $false $false 'name' $false)) 'ordinal'
    }
    finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
}

Add-Test 'Select-ViewRow follows the key or clamps' {
    $r = Select-ViewRow @('a', 'b', 'c') 'c' 0
    Assert-Equal 2 $r.Selected 'followed'
    Assert-Equal 'c' $r.CurKey 'key kept'
    $r = Select-ViewRow @('a', 'b') 'gone' 5
    Assert-Equal 1 $r.Selected 'clamped'
    Assert-Equal 'b' $r.CurKey 'key updated'
    $r = Select-ViewRow @('a', 'b') '' -3
    Assert-Equal 0 $r.Selected 'negative'
    $r = Select-ViewRow @() 'x' 4
    Assert-Equal 0 $r.Selected 'empty'
    Assert-Equal 'x' $r.CurKey 'empty keeps the key'
    $r = Select-ViewRow $null 'x' 4
    Assert-Equal 0 $r.Selected 'null keys'
    Assert-Equal 'x' $r.CurKey 'null keeps the key'
    $r = Select-ViewRow @('only') 'gone' 3
    Assert-Equal 0 $r.Selected 'single'
    Assert-Equal 'only' $r.CurKey 'single key'
    $r = Select-ViewRow 'only' 'only' 0
    Assert-Equal 'only' $r.CurKey 'single string'
}

Add-Test 'Select-ViewRow reselects the container after an empty view' {
    $r = Select-ViewRow @('a', 'b', 'c') 'b' 0
    Assert-Equal 1 $r.Selected 'first'
    $r = Select-ViewRow @() $r.CurKey $r.Selected
    $r = Select-ViewRow @('a', 'b', 'c') $r.CurKey $r.Selected
    Assert-Equal 1 $r.Selected 'after empty'
    Assert-Equal 'b' $r.CurKey 'key after empty'
}

Add-Test 'Get-GroupIds uses the full snapshot' {
    $s = New-ViewSnapshot
    Assert-Equal 'id4' ((Get-GroupIds $s 'stack:blog' 'active') -join ',') 'active'
    Assert-Equal 'id5' ((Get-GroupIds $s 'stack:blog' 'inactive') -join ',') 'inactive'
    Assert-Equal 'id4,id5' ((Get-GroupIds $s 'stack:blog' 'all') -join ',') 'all'
    Assert-Equal 0 @(Get-GroupIds $s 'nope' 'all').Count 'none'
}

# ---------------- FRAME ----------------

function Remove-Escape([string]$Text) {
    return [regex]::Replace($Text, "$([char]27)\[[0-9;?]*[A-Za-z]", '')
}

function New-FrameState([object]$View) {
    return @{
        Engine = 'docker'; Cores = 4; View = $View; Selected = 0; Offset = 0
        Sort = 'name'; SortRev = $false; Filter = ''; FilterEdit = $false
        ShowAll = $false; Group = $true; Msg = ''; MsgTime = [datetime]::Now
    }
}

Add-Test 'Format-Meter shows the percentage, also under it-IT' {
    Assert-True ((Remove-Escape (Format-Meter 'CPU ' 12.5 40)).Contains('12.5%')) 'en'
    $old = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('it-IT')
        Assert-True ((Remove-Escape (Format-Meter 'CPU ' 12.5 40)).Contains('12.5%')) 'it-IT'
    }
    finally { [Threading.Thread]::CurrentThread.CurrentCulture = $old }
}

Add-Test 'Format-Meter copes with out-of-range input and tiny widths' {
    Assert-True ((Remove-Escape (Format-Meter 'MEM ' -5 3)).Contains('0.0%')) 'negative'
    Assert-True ((Remove-Escape (Format-Meter 'MEM ' 250 0)).Contains('250.0%')) 'over 100'
}

Add-Test 'Format-Meter does not overflow on a huge percentage' {
    $text = Remove-Escape (Format-Meter 'CPU ' 1e12 40)
    Assert-True ($text.Contains('1000000000000.0%')) 'label'
    Assert-True ($text.Contains('|')) 'bar drawn'
}

Add-Test 'Add-ClearToEnd clears unless the row is exactly as wide as the window' {
    $e = [string][char]27
    Assert-Equal "abc${e}[K" (Add-ClearToEnd 'abc' 3 4) 'shorter: cleared'
    Assert-Equal 'abcd' (Add-ClearToEnd 'abcd' 4 4) 'as wide as the window: not cleared'
    # wider: with autowrap off the extra characters land on the last column; the clear empties it
    Assert-Equal "abcde${e}[K" (Add-ClearToEnd 'abcde' 5 4) 'wider: cleared'
}

Add-Test 'New-Frame keeps the last character of rows that reach the window' {
    $e = [string][char]27
    $long = 'x' * 40
    $snap = @((New-Row 'web' 'id1' 'running' '1.0%' 'shop'), (New-Row $long 'id2' 'running' '1.0%' 'shop'))
    $v = Get-ViewRows $snap '' $true $false 'name' $false
    $S = New-FrameState $v
    $S.ShowAll = $true
    $S.Group = $false
    # 'web' is selected (first by name); the long row is not
    $at = { param([int]$W) @(New-Frame $S $W 20) }
    $row75 = @(& $at 75 | Where-Object { $_.Contains($long) })[0]
    Assert-True $row75.EndsWith("${e}[K") 'container row wider than the window (75): cleared'
    $row78 = @(& $at 78 | Where-Object { $_.Contains($long) })[0]
    Assert-False $row78.EndsWith("${e}[K") 'container row as wide as the window (78): not cleared'
    $row79 = @(& $at 79 | Where-Object { $_.Contains($long) })[0]
    Assert-True $row79.EndsWith("${e}[K") 'container row shorter than the window (79): cleared'
    # under 40 columns the frame is composed 40 wide: status line 39, footer as measured here
    $f30 = @(& $at 30)
    $status = @($f30 | Where-Object { $_.Contains('Containers:') })[0]
    Assert-True $status.EndsWith("${e}[K") 'status line wider than the window (30): cleared'
    $status = @(@(& $at 39) | Where-Object { $_.Contains('Containers:') })[0]
    Assert-False $status.EndsWith("${e}[K") 'status line as wide as the window (39): not cleared'
    $footVis = $script:ColourRegex.Replace(($f30[$f30.Count - 1] -replace '\x1B\[K$', ''), '').Length
    Assert-True ($footVis -gt 30) 'test premise: the footer is wider than 30'
    Assert-True $f30[$f30.Count - 1].EndsWith("${e}[K") 'footer wider than the window (30): cleared'
    $fEq = @(& $at $footVis)
    Assert-False $fEq[$fEq.Count - 1].EndsWith("${e}[K") 'footer as wide as the window: not cleared'
    $f100 = @(& $at 100)
    Assert-True $f100[$f100.Count - 1].EndsWith("${e}[K") 'footer shorter than the window: cleared'
    Assert-True (@($f100 | Where-Object { $_ -ceq "${e}[K" }).Count -gt 0) 'empty rows under the list: cleared'
    $S.Msg = 'm' * 120
    $S.MsgTime = [datetime]::Now
    $msg = @(@(New-Frame $S 80 20 ([datetime]::Now)) | Where-Object { $_.Contains('mmmmmmmmmm') })[0]
    Assert-True $msg.EndsWith("${e}[K") 'long message cut at cols - 1: shorter than the window, cleared'
    $msg = @(@(New-Frame $S 39 20 ([datetime]::Now)) | Where-Object { $_.Contains('mmmmmmmmmm') })[0]
    Assert-False $msg.EndsWith("${e}[K") 'message as wide as the window (39): not cleared'
    $msg = @(@(New-Frame $S 30 20 ([datetime]::Now)) | Where-Object { $_.Contains('mmmmmmmmmm') })[0]
    Assert-True $msg.EndsWith("${e}[K") 'message wider than the window (30): cleared'
    $S.Msg = ''
    $S.FilterEdit = $true
    $S.Filter = 'f' * 60
    $f = @(New-Frame $S 100 20)
    Assert-True $f[$f.Count - 1].EndsWith("${e}[K") 'filter footer shorter than the window: cleared'
}

Add-Test 'New-Frame shows engine, counts, sort and flags' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    $S = New-FrameState $v
    $text = (New-Frame $S 160 30 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    foreach ($want in @('docker', 'Containers: 5/6', 'Sort: NAME', '[groups]', '[active only]',
                        'blog-app', 'shop-web', 'shop-db', 'shop-cache', 'solo', '(1/2 active)', '(no project)')) {
        Assert-True $text.Contains($want) "missing <$want>"
    }
}

Add-Test 'Get-EngineInfo reads CPUs and memory with one info call' {
    $calls = New-Object System.Collections.Generic.List[string]
    $ok = { param([string[]]$Arguments) $calls.Add($Arguments -join ' '); [pscustomobject]@{ ExitCode = 0; Out = @('8 16706711552'); Err = @() } }
    $i = Get-EngineInfo $ok
    Assert-Equal 8 $i.Cores 'NCPU'
    Assert-Equal 16706711552 $i.MemTotal 'MemTotal'
    Assert-Equal 1 $calls.Count 'one call'
    Assert-Equal 'info --format {{.NCPU}} {{.MemTotal}}' $calls[0] 'docker fields'
}

Add-Test 'Get-EngineInfo falls back to the podman fields, field by field' {
    $calls = New-Object System.Collections.Generic.List[string]
    $podman = {
        param([string[]]$Arguments)
        $calls.Add($Arguments -join ' ')
        if ($Arguments[2] -like '*.NCPU*') { return [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @('template') } }
        return [pscustomobject]@{ ExitCode = 0; Out = @('4 8000000000'); Err = @() }
    }
    $i = Get-EngineInfo $podman
    Assert-Equal 4 $i.Cores 'Host.CPUs'
    Assert-Equal 8000000000 $i.MemTotal 'Host.MemTotal'
    Assert-Equal 'info --format {{.Host.CPUs}} {{.Host.MemTotal}}' $calls[1] 'podman fields'
    $half = {
        param([string[]]$Arguments)
        if ($Arguments[2] -like '*.NCPU*') { return [pscustomobject]@{ ExitCode = 0; Out = @('8 <no value>'); Err = @() } }
        return [pscustomobject]@{ ExitCode = 0; Out = @('4 8000000000'); Err = @() }
    }
    $i = Get-EngineInfo $half
    Assert-Equal 8 $i.Cores 'valid NCPU kept'
    Assert-Equal 8000000000 $i.MemTotal 'memory from the second call'
}

Add-Test 'Get-EngineInfo without usable answers: host processors and no memory total' {
    foreach ($out in @('abc', '0 0', '')) {
        $bad = [scriptblock]::Create("param([string[]]`$Arguments) [pscustomobject]@{ ExitCode = 0; Out = @('$out'); Err = @() }")
        $i = Get-EngineInfo $bad
        Assert-Equal ([Environment]::ProcessorCount) $i.Cores "cores for <$out>"
        Assert-Equal 0 $i.MemTotal "memory for <$out>"
    }
    $fail = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 1; Out = @('8 16706711552'); Err = @('boom') } }
    $i = Get-EngineInfo $fail
    Assert-Equal ([Environment]::ProcessorCount) $i.Cores 'failing engine cores'
    Assert-Equal 0 $i.MemTotal 'failing engine memory'
}

Add-Test 'Format-Meter shows a detail before the percentage' {
    $text = Remove-Escape (Format-Meter 'MEM ' 14.7 60 '2.3G/15.6G')
    Assert-True ($text.Contains('2.3G/15.6G 14.7%')) 'detail and percentage'
    $plain = Remove-Escape (Format-Meter 'MEM ' 14.7 60)
    Assert-True ($plain.Contains('14.7%')) 'percentage without detail'
    Assert-False ($plain.Contains('/')) 'no detail'
}

function New-MemSnapshot {
    return , @(
        (New-Row 'big' 'k1' 'running' '1%' 'p' '3.0%' 1610612736),
        (New-Row 'small' 'k2' 'running' '1%' 'p' '4.0%' 858993459)
    )
}

Add-Test 'New-Frame MEM bar shows used/total and the percentage of the total' {
    $S = New-FrameState (Get-ViewRows (New-MemSnapshot) '' $false $false 'name' $false)
    $S.MemTotal = [double]16706711552
    $mem = Remove-Escape @(New-Frame $S 160 30)[1]
    Assert-True ($mem.Contains('2.3G/15.6G 14.8%')) "MEM line <$mem>"
}

Add-Test 'New-Frame MEM bar without a total keeps the sum of MEM%' {
    $S = New-FrameState (Get-ViewRows (New-MemSnapshot) '' $false $false 'name' $false)
    $S.MemTotal = [double]0
    $mem = Remove-Escape @(New-Frame $S 160 30)[1]
    Assert-True ($mem.Contains('7.0%')) "MEM line <$mem>"
    Assert-False ($mem.Contains('/')) 'no detail'
}

Add-Test 'New-Frame puts MEM USAGE right after MEM%' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    $text = (New-Frame (New-FrameState $v) 200 30 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True ($text -match 'MEM%\s+MEM USAGE\s+PORTS') 'column order'
}

Add-Test 'New-Frame header and selected row use black text without bold' {
    # Windows Terminal shows bold black as grey: unreadable on green or cyan
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    $S = New-FrameState $v
    $S.Selected = 1
    $frame = @(New-Frame $S 160 30)
    $header = @($frame | Where-Object { (Remove-Escape $_).Contains('STATE') })[0]
    $container = @($frame | Where-Object { $_.StartsWith($script:BgCyan) })[0]
    $S.Selected = 0
    $group = @(@(New-Frame $S 160 30) | Where-Object { $_.StartsWith($script:BgCyan) })[0]
    Assert-True ((Remove-Escape $group).Contains('blog')) 'selected group row found'
    foreach ($pair in @(@('header', $header), @('selected container', $container), @('selected group', $group))) {
        Assert-True ($pair[1].Contains($script:FgBlack)) "$($pair[0]) has black text"
        Assert-False ($pair[1].Contains($script:Bold)) "$($pair[0]) has no bold"
    }
}

Add-Test 'New-Frame has one line per screen row' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    Assert-Equal 30 @(New-Frame (New-FrameState $v) 160 30).Count 'lines'
    Assert-Equal 6 @(New-Frame (New-FrameState $v) 160 2).Count 'tiny height'
}

Add-Test 'New-Frame shows a recent message instead of the status line, not an old one' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    $now = [datetime]::Now
    $S = New-FrameState $v
    $S.Msg = 'Started shop-web'; $S.MsgTime = $now.AddSeconds(-2)
    $text = (New-Frame $S 160 30 $now | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains('Started shop-web') 'message'
    Assert-True (-not $text.Contains('Containers:')) 'status line hidden'
    $S.MsgTime = $now.AddSeconds(-6)
    $text = (New-Frame $S 160 30 $now | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True (-not $text.Contains('Started shop-web')) 'expired message'
    Assert-True $text.Contains('Containers:') 'status line back'
    Assert-Equal '' $S.Msg 'message cleared'
}

Add-Test 'New-Frame marks the sort column and shows the filter' {
    $v = Get-ViewRows (New-ViewSnapshot) 'shop' $false $false 'cpu' $false
    $S = New-FrameState $v
    $S.Sort = 'cpu'; $S.Filter = 'shop'; $S.Group = $false
    $text = (New-Frame $S 160 30 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains('CPU%' + $script:Sym.Down) 'header arrow'
    Assert-True $text.Contains('Sort: CPU') 'sort label'
    Assert-True $text.Contains('Filter: shop') 'filter'
    Assert-True (-not $text.Contains('[groups]')) 'no groups flag'
    $S.SortRev = $true
    $text = (New-Frame $S 160 30 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains('CPU%' + $script:Sym.Up) 'reversed arrow'
    $S.SortRev = $false
    $S.Sort = 'mem'
    $text = (New-Frame $S 200 30 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains('MEM USAGE' + $script:Sym.Down) 'mem arrow on MEM USAGE'
    Assert-False $text.Contains('MEM%' + $script:Sym.Down) 'no arrow on MEM%'
    $S.Sort = 'name'
    $text = (New-Frame $S 200 30 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains('NAME' + $script:Sym.Up) 'name arrow'
}

Add-Test 'New-Frame scrolls the window to keep the selection visible' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    $S = New-FrameState $v
    $S.Selected = 7
    $text = (New-Frame $S 160 8 | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-Equal 5 $S.Offset 'offset'
    Assert-True $text.Contains('solo') 'selected row visible'
    Assert-True (-not $text.Contains('blog-app')) 'scrolled away'
}

Add-Test 'New-Frame works with no rows and a narrow screen' {
    $v = Get-ViewRows @() '' $false $true 'name' $false
    $S = New-FrameState $v
    $S.Offset = 3
    $lines = @(New-Frame $S 10 12)
    Assert-Equal 12 $lines.Count 'lines'
    Assert-Equal 0 $S.Offset 'offset reset'
}

Add-Test 'Format-Footer lists keys, and shows the filter field while editing' {
    $text = Remove-Escape (Format-Footer 160 $false '')
    Assert-True $text.Contains('Quit') 'Quit'
    Assert-True $text.Contains('L LogView') 'LogView'
    $edit = Remove-Escape (Format-Footer 160 $true 'abc')
    Assert-True $edit.Contains('Filter:') 'Filter:'
    Assert-True $edit.Contains('abc') 'typed text'
    Assert-True $edit.Contains('Enter: apply') 'Enter: apply'
    Assert-True ((Remove-Escape (Format-Footer 20 $false '')).Length -lt 20) 'narrow footer fits'
    Assert-Equal 79 (Remove-Escape (Format-Footer 80 $true ('x' * 60))).Length 'filter footer at 80 leaves the last column free'
    Assert-Equal 39 (Remove-Escape (Format-Footer 40 $true ('x' * 60))).Length 'filter footer at 40 leaves the last column free'
}

Add-Test 'Format-Footer shows I Infra after t Groups, only with podman (#45)' {
    Assert-True (Remove-Escape (Format-Footer 200 $false '' 'podman')).Contains('t Groups  I Infra  a Stopped') 'podman'
    foreach ($v in @('docker', 'base', '')) {
        Assert-False (Remove-Escape (Format-Footer 200 $false '' $v)).Contains('I Infra') "variant '$v'"
        Assert-True (Remove-Escape (Format-Footer 200 $false '' $v)).Contains('i Inspect') "variant '$v' keeps i Inspect"
    }
    Assert-Equal (Format-Footer 120 $false '' 'docker') (Format-Footer 120 $false '' 'podman') 'unchanged at 120 columns'
}

Add-Test 'Get-FrameDiff returns only the changed lines' {
    Assert-Equal '' (Get-FrameDiff @('a', 'b') @('a', 'b')) 'identical'
    $d = Get-FrameDiff @('aaa', 'bbb', 'ccc') @('aaa', 'XXX', 'ccc')
    $e = [string][char]27
    Assert-True $d.StartsWith($e + '[?2026h' + $e + '[?7l') 'begin'
    Assert-True $d.EndsWith($e + '[?7h' + $e + '[?2026l') 'end'
    Assert-True $d.Contains($e + '[2;1Hbbb') 'changed line'
    Assert-True (-not $d.Contains('aaa')) 'unchanged line 1'
    Assert-True (-not $d.Contains('ccc')) 'unchanged line 3'
    Assert-True ((Get-FrameDiff @('a') $null).Contains('a')) 'no previous frame'
}

# ---------------- STARTUP CONFIGURATION ----------------

Add-Test 'Resolve-SortSetting defaults to name and accepts name, cpu, mem in any case' {
    Assert-Equal 'name' (Resolve-SortSetting '') 'empty'
    Assert-Equal 'name' (Resolve-SortSetting $null) 'null'
    Assert-Equal 'cpu' (Resolve-SortSetting 'CPU') 'CPU'
    Assert-Equal 'mem' (Resolve-SortSetting 'Mem') 'Mem'
    Assert-Equal 'name' (Resolve-SortSetting 'NAME') 'NAME'
}

Add-Test 'Resolve-SortSetting rejects other values with the bash message' {
    $msg = ''
    try { [void](Resolve-SortSetting 'x') } catch { $msg = $_.Exception.Message }
    Assert-Equal "Error: invalid KONTOP_SORT='x' (allowed values: name, cpu, mem)." $msg 'message'
}

Add-Test 'Select-Engine prefers docker, or podman when the script name starts with p' {
    Assert-Equal 'docker' (Select-Engine '' 'kontop' @('docker', 'podman')) 'default'
    Assert-Equal 'podman' (Select-Engine '' 'ptop' @('docker', 'podman')) 'p prefix'
    Assert-Equal 'podman' (Select-Engine '' 'C:\tools\PTOP.ps1' @('docker', 'podman')) 'path, extension, case'
    Assert-Equal 'docker' (Select-Engine '' 'kontop.ps1' @('docker', 'podman')) 'kontop.ps1'
    Assert-Equal 'podman' (Select-Engine '' 'kontop' @('podman')) 'only podman'
    Assert-Equal 'docker' (Select-Engine '' 'ptop' @('docker')) 'only docker, p prefix'
    Assert-Equal 'docker' (Select-Engine '' '' @('docker', 'podman')) 'empty name'
}

Add-Test 'Select-Engine honours the requested engine and fails clearly' {
    Assert-Equal 'podman' (Select-Engine 'podman' 'kontop' @('docker', 'podman')) 'requested wins'
    Assert-Equal 'podman' (Select-Engine 'podman' 'kontop' @('Docker', 'PODMAN')) 'case-insensitive'
    $msg = ''
    try { [void](Select-Engine 'podman' 'kontop' @('docker')) } catch { $msg = $_.Exception.Message }
    Assert-Equal "Error: 'podman' not found in PATH." $msg 'requested missing'
    $msg = ''
    try { [void](Select-Engine '' 'kontop' @()) } catch { $msg = $_.Exception.Message }
    Assert-Equal "Error: neither 'podman' nor 'docker' found in PATH." $msg 'none installed'
}

Add-Test 'Get-LastErrorLine skips empty lines and removes control characters' {
    Assert-Equal 'b' (Get-LastErrorLine @('a', 'b', '', '')) 'trailing empty records'
    Assert-Equal 'b' (Get-LastErrorLine @("a`r`nb`r`n")) 'one record, several lines'
    Assert-Equal 'a' (Get-LastErrorLine @('a', ([string][char]27 + [char]7))) 'last line only control characters'
    Assert-Equal 'redtext' (Get-LastErrorLine @(([string][char]27 + [char]7 + 'red' + [char]9 + 'text'))) 'controls removed'
    Assert-Equal '' (Get-LastErrorLine @()) 'none'
    $esc = [string][char]27
    Assert-Equal 'real message' (Get-LastErrorLine @('real message', ($esc + '[0m'))) 'last line only a colour sequence'
    Assert-Equal 'ab' (Get-LastErrorLine @(('a' + $esc + '[31mb'))) 'sequence inside a line'
    Assert-Equal 'x' (Get-LastErrorLine @(('x'), ($esc + ']0;title' + [char]7))) 'OSC ending in BEL'
    Assert-Equal '' (Get-LastErrorLine $null) 'null'
}

Add-Test 'Resolve-EnginePath ignores an alias or function with the engine name' {
    $script:shadowCalls = 0
    function cmd { $script:shadowCalls++ }
    try {
        Assert-Equal 'Function' ([string](Get-Command -Name 'cmd' | Select-Object -First 1).CommandType) 'the function shadows the program'
        $path = Resolve-EnginePath 'cmd'
        Assert-True ([IO.Path]::IsPathRooted($path)) 'a full path'
        Assert-Equal 'cmd.exe' ([IO.Path]::GetFileName($path).ToLowerInvariant()) 'the program'
        $r = Invoke-Engine $path @('/c', 'echo hello')
        Assert-Equal 'hello' (@($r.Out)[0].Trim()) 'ran the program'
        Assert-Equal 0 $script:shadowCalls 'the function was not called'
    }
    finally { Remove-Item function:\cmd -ErrorAction SilentlyContinue }
}

Add-Test 'Test-EngineReady is empty on success and reports the last ASCII line of stderr on failure' {
    $ok = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 0; Out = @(); Err = @() } }
    Assert-Equal '' (Test-EngineReady 'docker' $ok) 'ok'
    $bad = { param([string[]]$Arguments)
        [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @('first line', ('cannot connect ' + [char]0xE8 + ' daemon' + [char]0x2014 + 'down'), '') } }
    Assert-Equal "Error: 'docker ps' is not responding: cannot connect  daemondown" (Test-EngineReady 'docker' $bad) 'last line'
    $one = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @("a`r`nb") } }
    Assert-Equal "Error: 'podman ps' is not responding: b" (Test-EngineReady 'podman' $one) 'multi-line record'
    $silent = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @() } }
    Assert-Equal "Error: 'docker ps' is not responding: " (Test-EngineReady 'docker' $silent) 'no stderr'
}

# ---------------- REFRESHER ----------------

# Polls Condition every 10 ms until it holds or TimeoutMs elapses; returns whether it held.
function Wait-Until([scriptblock]$Condition, [int]$TimeoutMs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 10
    }
    return [bool](& $Condition)
}

function Test-DockerAvailable {
    try { return ((Invoke-Engine 'docker' @('ps', '-q')).ExitCode -eq 0) }
    catch { return $false }
}

# Names of the functions defined in kontop.ps1 that the body of Name calls, directly or not.
function Get-CalleeClosure([string]$Name) {
    $tokens = $null
    $errors = $null
    $file = [Management.Automation.Language.Parser]::ParseFile($script:KontopPath, [ref]$tokens, [ref]$errors)
    $defs = @{}
    foreach ($f in $file.FindAll({ param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        $defs[$f.Name] = $f
    }
    $seen = New-Object System.Collections.Generic.List[string]
    $todo = New-Object System.Collections.Generic.Queue[string]
    $todo.Enqueue($Name)
    while ($todo.Count -gt 0) {
        $n = $todo.Dequeue()
        if ($seen.Contains($n)) { continue }
        $seen.Add($n)
        foreach ($c in $defs[$n].FindAll({ param($a) $a -is [Management.Automation.Language.CommandAst] }, $true)) {
            $callee = $c.GetCommandName()
            if ($callee -and $defs.ContainsKey($callee)) { $todo.Enqueue($callee) }
        }
    }
    return $seen.ToArray()
}

Add-Test 'Refresher functions are exactly the loop and its callees' {
    $expected = @(Get-CalleeClosure 'Invoke-RefresherLoop' | Sort-Object) -join ','
    $actual = @($script:RefresherFunctions | Sort-Object) -join ','
    Assert-Equal $expected $actual 'function list'
}

Add-Test 'Start-Refresher fails fast when a refresher function is missing' {
    $saved = $script:RefresherFunctions
    $msg = ''
    try {
        $script:RefresherFunctions = @($saved) + @('Get-KontopNoSuchFunction')
        $r = Start-Refresher 'kontop-no-such-engine' 'kontop-no-such-engine'
        Stop-Refresher $r
    }
    catch { $msg = $_.Exception.Message }
    finally { $script:RefresherFunctions = $saved }
    Assert-Equal 'Error: refresher function not found: Get-KontopNoSuchFunction' $msg 'message'
}

Add-Test 'Refresher surfaces an engine failure without publishing' {
    $r = $null
    try {
        $r = Start-Refresher 'kontop-no-such-engine' 'kontop-no-such-engine'
        Assert-Equal 'PIDS' $r.Shared.PidsField 'PID field of a non-docker engine'
        Assert-True (Wait-Until { $r.Shared.Error -ne '' } 5000) 'error within 5 s'
        Assert-True ($r.Shared.Error -cmatch '^[\x20-\x7E]+$') 'error is printable ASCII'
        # an exception keeps the previous snapshot: nothing is published
        Assert-Equal 0 $r.Shared.Version 'version'
    }
    finally { Stop-Refresher $r }
}

Add-Test 'Refresher publishes the docker containers' {
    if (-not (Test-DockerAvailable)) { Write-Output 'SKIP Refresher publishes the docker containers'; return }
    $r = $null
    try {
        $r = Start-Refresher 'docker' 'docker'
        Assert-Equal 'PIDs' $r.Shared.PidsField 'PID field of docker'
        Assert-True (Wait-Until { $r.Shared.Version -ge 1 } 5000) 'version within 5 s'
        Assert-Equal '' $r.Shared.Error 'error'
        Assert-True ($r.Shared.Snapshot -is [object[]]) 'snapshot is an array'
    }
    finally { Stop-Refresher $r }
}

Add-Test 'Request-Refresh wakes the refresher for a snapshot and a stats round' {
    if (-not (Test-DockerAvailable)) { Write-Output 'SKIP Request-Refresh wakes the refresher for a snapshot and a stats round'; return }
    $r = $null
    try {
        # the timer cannot fire during the test: only the wake can start a round
        $r = Start-Refresher 'docker' 'docker' 60000
        Assert-True (Wait-Until { $r.Shared.Version -ge 2 } 10000) 'first snapshot and stats round'
        # a lower bound only: with the 60 s interval honoured nothing can move here
        Start-Sleep -Milliseconds 1500
        $v = $r.Shared.Version
        Assert-Equal 2 $v 'no round before the wake'
        Request-Refresh $r
        # the forced snapshot and then a stats round
        Assert-True (Wait-Until { $r.Shared.Version -ge $v + 2 } 10000) "two rounds after the wake (version $v -> $($r.Shared.Version))"
    }
    finally { Stop-Refresher $r }
}

Add-Test 'Refresher keeps cycling without wakes' {
    if (-not (Test-DockerAvailable)) { Write-Output 'SKIP Refresher keeps cycling without wakes'; return }
    $r = $null
    try {
        $r = Start-Refresher 'docker' 'docker' 50
        Assert-True (Wait-Until { $r.Shared.Version -ge 2 } 10000) 'first snapshot and stats round'
        $v = $r.Shared.Version
        Assert-True (Wait-Until { $r.Shared.Version -ge $v + 3 } 10000) "rounds go on (version $v -> $($r.Shared.Version))"
    }
    finally { Stop-Refresher $r }
}

Add-Test 'Stop-Refresher lets the loop end on its own and twice is a no-op' {
    if (-not (Test-DockerAvailable)) { Write-Output 'SKIP Stop-Refresher lets the loop end on its own and twice is a no-op'; return }
    $r = Start-Refresher 'docker' 'docker' 60000
    try { Assert-True (Wait-Until { $r.Shared.Version -ge 2 } 10000) 'first snapshot and stats round' }
    finally { Stop-Refresher $r }
    Stop-Refresher $r
    Stop-Refresher $null
    # Completed: the loop saw the flag and the event; the Stop() fallback would leave 'Stopped'
    Assert-Equal 'Completed' ([string]$r.PowerShell.InvocationStateInfo.State) 'pipeline state'
    Assert-True $r.Shared.Stop 'stop flag'
}

Add-Test 'Request-Refresh after Stop-Refresher does not throw' {
    $r = Start-Refresher 'kontop-no-such-engine' 'kontop-no-such-engine'
    Stop-Refresher $r
    Request-Refresh $r
    Request-Refresh $null
}

function New-KeyState([int]$Rows) {
    $list = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $Rows; $i++) { $list.Add([pscustomobject]@{ Kind = 'container'; Key = "k$i" }) }
    return @{
        View = [pscustomobject]@{ Rows = $list.ToArray() }; Selected = 0; Offset = 0; CurKey = ''
        Sort = 'name'; SortRev = $false; Filter = ''; FilterEdit = $false
        ShowAll = $false; Group = $true; NeedView = $false
    }
}

function New-Key([ConsoleKey]$Key, [char]$Char = [char]0, [switch]$Shift, [switch]$Ctrl, [switch]$Alt) {
    return [ConsoleKeyInfo]::new($Char, $Key, $Shift.IsPresent, $Alt.IsPresent, $Ctrl.IsPresent)
}

function New-CharKey([char]$Char) {
    $k = [ConsoleKey]::Oem2
    if ([char]::IsLetter($Char)) { $k = [ConsoleKey]([string]$Char).ToUpperInvariant() }
    return New-Key $k $Char -Shift:([char]::IsUpper($Char))
}

Add-Test 'Invoke-KeyCommand moves the selection within the view' {
    $S = New-KeyState 25
    Assert-Equal '' (Invoke-KeyCommand $S (New-CharKey 'j')) 'j result'
    Assert-Equal 1 $S.Selected 'j'
    Assert-Equal 'k1' $S.CurKey 'j key'
    $S.Selected = 0
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::PageDown)))
    Assert-Equal 10 $S.Selected 'PageDown'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::End)))
    Assert-Equal 24 $S.Selected 'End'
    Assert-Equal 'k24' $S.CurKey 'End key'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::PageDown)))
    Assert-Equal 24 $S.Selected 'PageDown at the end'
    [void](Invoke-KeyCommand $S (New-CharKey 'g'))
    Assert-Equal 0 $S.Selected 'g'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::UpArrow)))
    Assert-Equal 0 $S.Selected 'UpArrow at the top'
    [void](Invoke-KeyCommand $S (New-CharKey 'G'))
    Assert-Equal 24 $S.Selected 'G'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::Home)))
    Assert-Equal 0 $S.Selected 'Home'
    Assert-False $S.NeedView 'navigation does not rebuild the view'
}

Add-Test 'PgUp and PgDn move by the rows New-Frame shows' {
    $S = New-KeyState 40
    $S.PageRows = 25
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::PageDown)))
    Assert-Equal 25 $S.Selected 'PageDown one page'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::PageDown)))
    Assert-Equal 39 $S.Selected 'PageDown stops at the last row'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::PageUp)))
    Assert-Equal 14 $S.Selected 'PageUp one page'
    $S.PageRows = 3
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::PageUp)))
    Assert-Equal 11 $S.Selected 'short window'
}

Add-Test 'New-Frame saves the visible list rows for PgUp and PgDn' {
    $v = Get-ViewRows (New-ViewSnapshot) '' $false $true 'name' $false
    $S = New-FrameState $v
    [void](New-Frame $S 160 30)
    Assert-Equal 25 $S.PageRows 'height 30'
    [void](New-Frame $S 160 6)
    Assert-Equal 1 $S.PageRows 'height 6'
}

Add-Test 'Invoke-KeyCommand on an empty view keeps the selected key' {
    $S = New-KeyState 0
    $S.CurKey = 'gone'
    [void](Invoke-KeyCommand $S (New-CharKey 'j'))
    Assert-Equal 0 $S.Selected 'selected'
    Assert-Equal 'gone' $S.CurKey 'key'
}

Add-Test 'Invoke-KeyCommand sorts, and the same key reverses' {
    $S = New-KeyState 3
    [void](Invoke-KeyCommand $S (New-CharKey 'c'))
    Assert-Equal 'cpu' $S.Sort 'sort'
    Assert-False $S.SortRev 'new key'
    Assert-True $S.NeedView 'NeedView'
    [void](Invoke-KeyCommand $S (New-CharKey 'c'))
    Assert-True $S.SortRev 'same key reverses'
    [void](Invoke-KeyCommand $S (New-CharKey 'm'))
    Assert-Equal 'mem' $S.Sort 'mem'
    Assert-False $S.SortRev 'mem resets the direction'
    [void](Invoke-KeyCommand $S (New-CharKey 'n'))
    Assert-Equal 'name' $S.Sort 'name'
}

Add-Test 'Invoke-KeyCommand toggles stopped containers and groups' {
    $S = New-KeyState 3
    [void](Invoke-KeyCommand $S (New-CharKey 'a'))
    Assert-True $S.ShowAll 'a'
    Assert-True $S.NeedView 'a NeedView'
    $S.NeedView = $false
    [void](Invoke-KeyCommand $S (New-CharKey 't'))
    Assert-False $S.Group 't'
    Assert-True $S.NeedView 't NeedView'
}

Add-Test 'Invoke-KeyCommand edits the filter without running commands' {
    $S = New-KeyState 25
    $results = @()
    $results += Invoke-KeyCommand $S (New-CharKey '/')
    Assert-True $S.FilterEdit 'editing'
    foreach ($c in @('s', 'h', 'o')) { $results += Invoke-KeyCommand $S (New-CharKey $c) }
    $results += Invoke-KeyCommand $S (New-Key ([ConsoleKey]::Backspace) ([char]8))
    $results += Invoke-KeyCommand $S (New-Key ([ConsoleKey]::Enter) ([char]13))
    Assert-Equal 'sh' $S.Filter 'filter'
    Assert-False $S.FilterEdit 'Enter ends editing'
    Assert-True $S.NeedView 'NeedView'
    Assert-Equal '' ($results -join '') 'commands returned'
}

Add-Test 'Invoke-KeyCommand filter: 40 characters at most, arrows still move, ESC clears and ends' {
    $S = New-KeyState 25
    [void](Invoke-KeyCommand $S (New-CharKey '/'))
    for ($i = 0; $i -lt 45; $i++) { [void](Invoke-KeyCommand $S (New-CharKey 'j')) }
    Assert-Equal ('j' * 40) $S.Filter 'capped'
    Assert-Equal 0 $S.Selected 'j is text while editing'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::DownArrow)))
    Assert-Equal 1 $S.Selected 'arrow moves while editing'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::Tab) ([char]9)))
    Assert-Equal ('j' * 40) $S.Filter 'control character ignored'
    [void](Invoke-KeyCommand $S (New-Key ([ConsoleKey]::Escape) ([char]27)))
    Assert-Equal '' $S.Filter 'cleared'
    Assert-False $S.FilterEdit 'ended'
}

Add-Test 'Invoke-KeyCommand ESC outside editing clears the filter' {
    $S = New-KeyState 3
    $S.Filter = 'web'
    Assert-Equal '' (Invoke-KeyCommand $S (New-Key ([ConsoleKey]::Escape) ([char]27))) 'result'
    Assert-Equal '' $S.Filter 'filter'
    Assert-True $S.NeedView 'NeedView'
}

Add-Test 'Invoke-KeyCommand returns the commands' {
    $S = New-KeyState 3
    # pairs, not a hashtable: its keys are case-insensitive ('l' and 'L')
    $want = @('q', 'quit', '?', 'help', 'h', 'help', 'l', 'logs', 'L', 'logview', 's', 'shell',
        'i', 'inspect', 'S', 'startstop', 'p', 'pause', 'x', 'kill', 'd', 'remove', 'r', 'restart')
    for ($i = 0; $i -lt $want.Count; $i += 2) {
        Assert-Equal $want[$i + 1] (Invoke-KeyCommand $S (New-CharKey ([char]$want[$i]))) "key $($want[$i])"
    }
    Assert-Equal 'interrupt' (Invoke-KeyCommand $S (New-Key ([ConsoleKey]::C) ([char]3) -Ctrl)) 'Ctrl+C'
    $S.FilterEdit = $true
    Assert-Equal 'interrupt' (Invoke-KeyCommand $S (New-Key ([ConsoleKey]::C) ([char]3) -Ctrl)) 'Ctrl+C while editing'
    Assert-Equal '' (Invoke-KeyCommand $S (New-CharKey 'q')) 'q is text while editing'
}

Add-Test 'Invoke-KeyCommand: AltGr+C (Ctrl+Alt) is a character, not an interrupt' {
    # e.g. the Polish layout types U+0107 with AltGr+C
    $c = [char]0x0107
    $S = New-KeyState 3
    Assert-Equal '' (Invoke-KeyCommand $S (New-Key ([ConsoleKey]::C) $c -Ctrl -Alt)) 'outside editing'
    $S.FilterEdit = $true
    Assert-Equal '' (Invoke-KeyCommand $S (New-Key ([ConsoleKey]::C) $c -Ctrl -Alt)) 'while editing'
    Assert-Equal ([string]$c) $S.Filter 'appended'
    Assert-Equal 'interrupt' (Invoke-KeyCommand $S (New-Key ([ConsoleKey]::C) ([char]0) -Ctrl)) 'Ctrl+C without char 3'
}

Add-Test 'Exit-Tui does nothing when already done' {
    $old = [Console]::Out
    $sw = New-Object IO.StringWriter
    try {
        # only a writer swap: nothing here needs a real console
        [Console]::SetOut($sw)
        Exit-Tui @{ Done = $true }
        Exit-Tui $null
    }
    finally { [Console]::SetOut($old) }
    Assert-Equal '' $sw.ToString() 'written'
}

Add-Test 'Version: shown in the help and the same in both scripts' {
    $first = Remove-Escape @(Get-HelpLines 'kontop')[0]
    Assert-True ($first.Contains("kontop $($script:KontopVersion)")) "help title <$first>"
    Assert-True ($script:KontopVersion -match '^[0-9]+\.[0-9]+\.[0-9]+$') "PowerShell version <$($script:KontopVersion)>"
    $bash = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\kontop'))
    $m = [regex]::Match($bash, '(?m)^KONTOP_VERSION="([^"]+)"')
    Assert-True $m.Success 'bash version constant'
    Assert-Equal $script:KontopVersion $m.Groups[1].Value 'same version in bash'
}

Add-Test 'Get-CommandLineAction: no arguments run, --version, anything else is an error' {
    Assert-Equal 'run' (Get-CommandLineAction @()) 'none'
    Assert-Equal 'version' (Get-CommandLineAction @('--version')) 'version'
    Assert-Equal "Error: unknown option '-x'. Usage: kontop [--version | --help]" (Get-CommandLineAction @('-x') 'kontop') 'unknown'
    Assert-True ((Get-CommandLineAction @('--version', 'more') 'kontop').StartsWith('Error: ')) 'extra argument'
}

Add-Test 'Format-Bytes uses T from 1 TiB' {
    Assert-Equal '1.0T' (Format-Bytes 1099511627776) 'one TiB'
    Assert-Equal '2.0T' (Format-Bytes (2 * 1099511627776)) 'two TiB'
    Assert-Equal '1023.9G' (Format-Bytes (1023.9 * 1073741824)) 'just under stays G'
    $u = Format-MemUsage '100GiB / 2TiB'
    Assert-Equal '100.0G / 2.0T' $u 'MEM USAGE'
    Assert-True ($u.Length -le 15) 'fits the column'
}

Add-Test 'Get-CommandLineAction: --help and -h, alone' {
    Assert-Equal 'help' (Get-CommandLineAction @('--help')) '--help'
    Assert-Equal 'help' (Get-CommandLineAction @('-h')) '-h'
    $e = Get-CommandLineAction @('--help', 'x') 'kontop'
    Assert-True ($e.StartsWith('Error: ')) 'extra argument is an error'
    Assert-True ($e.Contains('Usage: kontop [--version | --help]')) 'usage'
}

function Get-ExpectedHelp([string]$Self) {
    return @(
        "$Self $($script:KontopVersion) - interactive container monitor for docker and podman",
        '',
        "Usage: $Self [--version | --help]",
        '  --version   print the version and check for a newer release',
        '  --help, -h  show this help',
        '',
        'Environment: CONTAINER_ENGINE=docker|podman  KONTOP_SORT=name|cpu|mem  KONTOP_INFRA=show|hide',
        "Inside $Self press ? to see the keys."
    )
}

Add-Test 'Get-CommandLineHelp is the usage text with the launch name' {
    Assert-Equal ((Get-ExpectedHelp 'ptop') -join "`n") ((Get-CommandLineHelp 'ptop') -join "`n") 'ptop'
}

# Runs kontop.ps1 with one environment variable set and returns its stderr bytes.
function Get-StartupErrorBytes([string]$Name, [string]$Value) {
    $exe = [Diagnostics.Process]::GetCurrentProcess().Path
    $err = [IO.Path]::GetTempFileName()
    $out = [IO.Path]::GetTempFileName()
    $old = [Environment]::GetEnvironmentVariable($Name)
    try {
        [Environment]::SetEnvironmentVariable($Name, $Value)
        $p = Start-Process -FilePath $exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:KontopPath `
            -RedirectStandardError $err -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
        return [pscustomobject]@{ Exit = $p.ExitCode; Bytes = [IO.File]::ReadAllBytes($err) }
    }
    finally {
        [Environment]::SetEnvironmentVariable($Name, $old)
        Remove-Item $err, $out -ErrorAction SilentlyContinue
    }
}

function Get-ControlByteCount([byte[]]$Bytes) {
    return @($Bytes | Where-Object { ($_ -lt 32 -and $_ -ne 10 -and $_ -ne 13) -or $_ -eq 127 }).Count
}

Add-Test 'Startup errors carry no control characters from KONTOP_SORT or CONTAINER_ENGINE' {
    $esc = [string][char]27
    $r = Get-StartupErrorBytes 'KONTOP_SORT' ($esc + ']0;HACKED' + [char]7)
    Assert-Equal 1 $r.Exit 'KONTOP_SORT exit code'
    Assert-Equal 0 (Get-ControlByteCount $r.Bytes) 'KONTOP_SORT control bytes'
    Assert-True ([Text.Encoding]::ASCII.GetString($r.Bytes).Contains("invalid KONTOP_SORT=']0;HACKED'")) 'KONTOP_SORT text'
    $r = Get-StartupErrorBytes 'CONTAINER_ENGINE' ('nope' + $esc + '[2J')
    Assert-Equal 1 $r.Exit 'CONTAINER_ENGINE exit code'
    Assert-Equal 0 (Get-ControlByteCount $r.Bytes) 'CONTAINER_ENGINE control bytes'
}

Add-Test 'kontop.ps1 --help prints the usage and exits 0 without an engine' {
    $exe = [Diagnostics.Process]::GetCurrentProcess().Path
    $out = & $exe -NoProfile -ExecutionPolicy Bypass -File $script:KontopPath --help
    Assert-Equal 0 $LASTEXITCODE 'exit code'
    Assert-Equal ((Get-ExpectedHelp 'kontop') -join "`n") (@($out) -join "`n") 'stdout'
}

Add-Test 'Get-UpdateMessage compares versions as numbers and rejects odd tags' {
    $newer = 'A newer version is available: {0} - https://github.com/peppepace/kontop/releases/latest'
    Assert-Equal ($newer -f '1.2.0') (Get-UpdateMessage '1.1.0' 'v1.2.0') 'newer'
    Assert-Equal ($newer -f '1.10.0') (Get-UpdateMessage '1.9.0' 'v1.10.0') 'numeric, not text'
    Assert-Equal 'This is the latest version.' (Get-UpdateMessage '1.1.0' 'v1.1.0') 'same'
    Assert-Equal 'This is the latest version.' (Get-UpdateMessage '1.2.0' 'v1.1.0') 'local is newer'
    foreach ($tag in @('', 'v1.2', ('v1.2.0' + [char]27 + '[31m'), '<html>', '1.2.0')) {
        Assert-Equal 'Could not check for a newer version.' (Get-UpdateMessage '1.1.0' $tag) "tag <$tag>"
    }
}

# A local HTTP server for one request: 'drip' sends a valid answer one byte per
# second, 'huge' announces and sends 2 MB at once. Returns the URL and the runspace.
function Start-FakeReleaseServer([string]$Mode) {
    $listener = New-Object System.Net.Sockets.TcpListener ([Net.IPAddress]::Loopback), 0
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({
        param($Listener, $Mode)
        $client = $Listener.AcceptTcpClient()
        $stream = $client.GetStream()
        $buf = New-Object byte[] 4096
        [void]$stream.Read($buf, 0, $buf.Length)
        try {
            if ($Mode -eq 'ok') {
                $body = [Text.Encoding]::ASCII.GetBytes('{"tag_name":"v1.2.0"}')
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`n`r`n")
                $stream.Write($head, 0, $head.Length)
                $stream.Write($body, 0, $body.Length)
            }
            elseif ($Mode -eq 'drip') {
                $body = [Text.Encoding]::ASCII.GetBytes('{"tag_name":"v9.9.9","pad":"' + (' ' * 40) + '"}')
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`n`r`n")
                $stream.Write($head, 0, $head.Length)
                foreach ($b in $body) { $stream.WriteByte($b); $stream.Flush(); Start-Sleep -Seconds 1 }
            }
            else {
                $body = New-Object byte[] 2097152
                $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($body.Length)`r`n`r`n")
                $stream.Write($head, 0, $head.Length)
                $stream.Write($body, 0, $body.Length)
            }
        }
        catch { }
        finally { $client.Close(); $Listener.Stop() }
    }).AddArgument($listener).AddArgument($Mode)
    $handle = $ps.BeginInvoke()
    return [pscustomobject]@{ Url = "http://127.0.0.1:$port/"; Ps = $ps; Handle = $handle; Listener = $listener }
}

function Stop-FakeReleaseServer($Server) {
    try { $Server.Listener.Stop() } catch { }
    $Server.Ps.Stop()
    $Server.Ps.Dispose()
}

Add-Test 'Invoke-ReleaseRequest returns the body of a normal answer' {
    $server = Start-FakeReleaseServer 'ok'
    try { Assert-Equal '{"tag_name":"v1.2.0"}' (Invoke-ReleaseRequest $server.Url 5) 'body' }
    finally { Stop-FakeReleaseServer $server }
}

Add-Test 'Invoke-ReleaseRequest gives up within the timeout on a slow body' {
    $server = Start-FakeReleaseServer 'drip'
    try {
        $t = [Diagnostics.Stopwatch]::StartNew()
        $failed = $false
        try { [void](Invoke-ReleaseRequest $server.Url 2) }
        catch { $failed = $_.Exception -isnot [Management.Automation.CommandNotFoundException] }
        Assert-True $failed 'slow body fails'
        Assert-True ($t.Elapsed.TotalSeconds -lt 4) "within the timeout ($($t.Elapsed.TotalSeconds) s)"
    }
    finally { Stop-FakeReleaseServer $server }
}

Add-Test 'Invoke-ReleaseRequest refuses a body over 1 MB' {
    $server = Start-FakeReleaseServer 'huge'
    try {
        $failed = $false
        try { [void](Invoke-ReleaseRequest $server.Url 5) }
        catch { $failed = $_.Exception -isnot [Management.Automation.CommandNotFoundException] }
        Assert-True $failed 'huge body fails'
    }
    finally { Stop-FakeReleaseServer $server }
}

Add-Test 'Get-LatestReleaseTag returns tag_name or empty on any failure' {
    Assert-Equal 'v1.2.0' (Get-LatestReleaseTag { [pscustomobject]@{ tag_name = 'v1.2.0' } }) 'tag'
    Assert-Equal '' (Get-LatestReleaseTag { throw 'no network' }) 'failure'
    Assert-Equal '' (Get-LatestReleaseTag { [pscustomobject]@{ name = 'x' } }) 'no tag_name'
}

Add-Test 'kontop.ps1 --version prints the version and exits 0 without an engine' {
    $exe = [Diagnostics.Process]::GetCurrentProcess().Path
    # 5.1 turns a native stderr line into an error record: with Stop it would throw
    $ErrorActionPreference = 'Continue'
    $errFile = [IO.Path]::GetTempFileName()
    try {
        $out = & $exe -NoProfile -ExecutionPolicy Bypass -File $script:KontopPath --version 2> $errFile
        Assert-Equal 0 $LASTEXITCODE 'exit code'
        Assert-Equal "kontop $($script:KontopVersion)" (@($out) -join '|').Trim() 'stdout is only the version'
        $check = [IO.File]::ReadAllText($errFile)
        # no network is allowed: then the check cannot be made
        $known = $check.Contains('A newer version is available: ') -or $check.Contains('This is the latest version.') -or
            $check.Contains('Could not check for a newer version.')
        Assert-True $known "check result on stderr <$check>"
    }
    finally { Remove-Item $errFile -ErrorAction SilentlyContinue }
    $err = & $exe -NoProfile -ExecutionPolicy Bypass -File $script:KontopPath --bogus 2>&1
    Assert-Equal 2 $LASTEXITCODE 'exit code of an unknown option'
    Assert-True (([string]($err | Select-Object -First 1)).Contains("unknown option '--bogus'")) 'error text'
}

Add-Test 'Get-HelpLines lists the keys with the viewer instead of less' {
    $text = (Get-HelpLines 'kontop' | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True $text.Contains(" kontop $($script:KontopVersion) $([char]0x2014) keys") 'title'
    Assert-True $text.Contains('logs in a viewer, to scroll and search (q to go back)') 'L line'
    Assert-True $text.Contains("$([char]0x2191) $([char]0x2193)  k j") 'arrows'
    Assert-False $text.Contains('less') 'no less'
    Assert-True $text.Contains('Press any key to go back...') 'last line'
}

# ---------------- ACTIONS ----------------

function New-ActionSnapshot {
    return @(
        [pscustomobject]@{ Name = 'web'; Id = 'id1'; State = 'running'; Group = '-' }
        [pscustomobject]@{ Name = 'old'; Id = 'id2'; State = 'exited'; Group = '-' }
        [pscustomobject]@{ Name = 'frozen'; Id = 'id3'; State = 'paused'; Group = '-' }
        [pscustomobject]@{ Name = 'blog-app'; Id = 'id4'; State = 'running'; Group = 'stack:blog' }
        [pscustomobject]@{ Name = 'blog-db'; Id = 'id5'; State = 'exited'; Group = 'stack:blog' }
        [pscustomobject]@{ Name = 'shop-app'; Id = 'id6'; State = 'exited'; Group = 'stack:shop' }
        [pscustomobject]@{ Name = 'shop-db'; Id = 'id7'; State = 'exited'; Group = 'stack:shop' }
    )
}

function New-ActionRow([string]$Name) {
    $item = New-ActionSnapshot | Where-Object { $_.Name -eq $Name }
    return [pscustomobject]@{ Kind = 'container'; Key = $item.Id; Item = $item }
}

function New-GroupActionRow([string]$Project) {
    $g = $(if ($Project -ceq '-') { '-' } else { "stack:$Project" })
    return [pscustomobject]@{ Kind = 'group'; Key = "@G:$g"; Group = $g; Pods = ''; Total = 2; Active = 1 }
}

Add-Test 'Get-ActionPlan stops a running container and starts an exited one' {
    $s = New-ActionSnapshot
    $p = Get-ActionPlan 'startstop' (New-ActionRow 'web') $s
    Assert-Equal "Stop 'web'?" ($p.Prompts -join '|') 'stop prompt'
    Assert-Equal 'stop,id1' ($p.Arguments -join ',') 'stop args'
    Assert-Equal 'stop web' $p.Description 'stop description'
    $p = Get-ActionPlan 'startstop' (New-ActionRow 'old') $s
    Assert-Equal "Start 'old'?" ($p.Prompts -join '|') 'start prompt'
    Assert-Equal 'start,id2' ($p.Arguments -join ',') 'start args'
}

Add-Test 'Get-ActionPlan startstop on a group' {
    $s = New-ActionSnapshot
    $p = Get-ActionPlan 'startstop' (New-GroupActionRow 'blog') $s
    Assert-Equal "Stop stack 'blog' (1 active containers)?" ($p.Prompts -join '|') 'stop prompt'
    Assert-Equal 'stop,id4' ($p.Arguments -join ',') 'only the active ids'
    Assert-Equal 'stop stack blog' $p.Description 'description'
    $p = Get-ActionPlan 'startstop' (New-GroupActionRow 'shop') $s
    Assert-Equal "Start stack 'shop' (2 containers)?" ($p.Prompts -join '|') 'start prompt'
    Assert-Equal 'start,id6,id7' ($p.Arguments -join ',') 'the inactive ids'
    $p = Get-ActionPlan 'startstop' (New-GroupActionRow '-') $s
    Assert-Equal 'start/stop: these containers do not belong to a compose project' $p.Message 'dash group'
    $p = Get-ActionPlan 'startstop' (New-GroupActionRow 'nope') $s
    Assert-Equal 0 @($p.Prompts).Count 'empty group: nothing to ask'
    Assert-Equal '' ([string]$p.Message) 'empty group: no message'
}

Add-Test 'Get-ActionPlan restart' {
    $s = New-ActionSnapshot
    $p = Get-ActionPlan 'restart' (New-ActionRow 'web') $s
    Assert-Equal "Restart 'web'?" ($p.Prompts -join '|') 'prompt'
    Assert-Equal 'restart,id1' ($p.Arguments -join ',') 'args'
    $p = Get-ActionPlan 'restart' (New-GroupActionRow 'blog') $s
    Assert-Equal "Restart stack 'blog' (2 containers, 1 stopped)?" ($p.Prompts -join '|') 'group prompt says the stopped one'
    Assert-Equal 'restart,id4,id5' ($p.Arguments -join ',') 'group args'
    Assert-Equal 'restart stack blog' $p.Description 'group description'
    $p = Get-ActionPlan 'restart' (New-GroupActionRow '-') $s
    Assert-Equal 'restart: these containers do not belong to a compose project' $p.Message 'dash group'
    $p = Get-ActionPlan 'restart' (New-GroupActionRow 'shop') $s
    Assert-Equal "Restart stack 'shop' (2 containers, 2 stopped)?" ($p.Prompts -join '|') 'all stopped'
    Assert-Equal 'restart,id6,id7' ($p.Arguments -join ',') 'all stopped args'
    # paused and restarting are active, not stopped
    $live = @(
        [pscustomobject]@{ Name = 'live-app'; Id = 'l1'; State = 'running'; Group = 'stack:live' }
        [pscustomobject]@{ Name = 'live-cache'; Id = 'l2'; State = 'paused'; Group = 'stack:live' }
        [pscustomobject]@{ Name = 'live-job'; Id = 'l3'; State = 'restarting'; Group = 'stack:live' }
    )
    $p = Get-ActionPlan 'restart' (New-GroupActionRow 'live') $live
    Assert-Equal "Restart stack 'live' (3 containers)?" ($p.Prompts -join '|') 'no stopped: prompt unchanged'
}

Add-Test 'Get-ActionPlan pause, unpause and not running' {
    $s = New-ActionSnapshot
    $p = Get-ActionPlan 'pause' (New-ActionRow 'web') $s
    Assert-Equal "Pause 'web'?" ($p.Prompts -join '|') 'pause prompt'
    Assert-Equal 'pause,id1' ($p.Arguments -join ',') 'pause args'
    $p = Get-ActionPlan 'pause' (New-ActionRow 'frozen') $s
    Assert-Equal "Unpause 'frozen'?" ($p.Prompts -join '|') 'unpause prompt'
    Assert-Equal 'unpause,id3' ($p.Arguments -join ',') 'unpause args'
    $p = Get-ActionPlan 'pause' (New-ActionRow 'old') $s
    Assert-Equal 'pause old: the container is not running (exited)' $p.Message 'not running'
    Assert-Equal 0 @($p.Prompts).Count 'no prompt'
}

Add-Test 'Get-ActionPlan kill and remove' {
    $s = New-ActionSnapshot
    $p = Get-ActionPlan 'kill' (New-ActionRow 'web') $s
    Assert-Equal "Kill 'web'?" ($p.Prompts -join '|') 'kill prompt'
    Assert-Equal 'kill,id1' ($p.Arguments -join ',') 'kill args'
    Assert-Equal 'kill web' $p.Description 'kill description'
    $p = Get-ActionPlan 'remove' (New-ActionRow 'web') $s
    Assert-Equal 2 @($p.Prompts).Count 'active: two prompts'
    Assert-Equal "Permanently remove 'web'?" $p.Prompts[0] 'first'
    Assert-Equal "'web' is active: force removal (kill + rm)?" $p.Prompts[1] 'second'
    Assert-Equal 'rm,-f,id1' ($p.Arguments -join ',') 'forced'
    Assert-Equal 'rm -f web' $p.Description 'forced description'
    $p = Get-ActionPlan 'remove' (New-ActionRow 'old') $s
    Assert-Equal "Permanently remove 'old'?" ($p.Prompts -join '|') 'exited: one prompt'
    Assert-Equal 'rm,id2' ($p.Arguments -join ',') 'plain'
    Assert-Equal 'rm old' $p.Description 'plain description'
}

Add-Test 'Get-ActionPlan refuses a group for kill, remove and pause' {
    $s = New-ActionSnapshot
    $g = New-GroupActionRow 'blog'
    Assert-Equal 'kill: select a container, not a group' (Get-ActionPlan 'kill' $g $s).Message 'kill'
    Assert-Equal 'rm: select a container, not a group' (Get-ActionPlan 'remove' $g $s).Message 'remove'
    Assert-Equal 'pause: select a container, not a group' (Get-ActionPlan 'pause' $g $s).Message 'pause'
}

Add-Test 'Invoke-EngineAction reports ok and the reduced last error line' {
    $calls = New-Object System.Collections.Generic.List[string]
    $ok = { param([string[]]$Arguments) $calls.Add($Arguments -join ' '); [pscustomobject]@{ ExitCode = 0; Out = @(); Err = @() } }
    Assert-Equal 'stop x: ok' (Invoke-EngineAction 'stop x' @('stop', 'x') $ok) 'ok'
    Assert-Equal 'stop x' ($calls -join '|') 'arguments reach the invoker'
    $fail = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @('warn', "Error: No such container: x$([char]27)[2J") } }
    Assert-Equal "stop x: FAILED $([char]0x2014) Error: No such container: x" (Invoke-EngineAction 'stop x' @('stop', 'x') $fail) 'failed'
    $silent = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @() } }
    Assert-Equal "stop x: FAILED $([char]0x2014) unknown error" (Invoke-EngineAction 'stop x' @('stop', 'x') $silent) 'empty'
}

Add-Test 'Get-SelfName strips path and extension and keeps safe characters' {
    Assert-Equal 'PTOP' (Get-SelfName 'C:\tools\PTOP.ps1') 'path'
    Assert-Equal 'kontop' (Get-SelfName '') 'empty'
    Assert-Equal 'my-top' (Get-SelfName './my !-top.ps1') 'unsafe characters'
}

function New-TestKey([string]$Char, [ConsoleKey]$Key = [ConsoleKey]::NoName) {
    return New-Object ConsoleKeyInfo ([char]$Char[0]), $Key, $false, $false, $false
}

function New-ViewerState {
    return @{ Top = 0; Match = -1; Search = ''; Editing = $false; Edit = ''; Note = '' }
}

Add-Test 'Find-ViewerMatch searches forward and backward, case-insensitive, with wrap' {
    $lines = [string[]]@('alpha', 'Beta', 'gamma', 'beta2')
    Assert-Equal 1 (Find-ViewerMatch $lines 'beta' 0 1) 'forward from 0'
    Assert-Equal 3 (Find-ViewerMatch $lines 'beta' 1 1) 'forward from 1 skips the current line'
    Assert-Equal 1 (Find-ViewerMatch $lines 'beta' 3 1) 'forward from 3 wraps'
    Assert-Equal 3 (Find-ViewerMatch $lines 'beta' 1 -1) 'backward from 1 wraps'
    Assert-Equal 1 (Find-ViewerMatch $lines 'beta' 3 -1) 'backward from 3'
    Assert-Equal 0 (Find-ViewerMatch $lines 'alpha' -1 1) 'forward from -1 includes line 0'
    Assert-Equal -1 (Find-ViewerMatch $lines 'zzz' 0 1) 'absent'
    Assert-Equal -1 (Find-ViewerMatch $lines '' 0 1) 'empty text'
    Assert-Equal -1 (Find-ViewerMatch ([string[]]@()) 'a' 0 1) 'no lines'
}

Add-Test 'Find-ViewerMatch ignores colour sequences' {
    $e = [string][char]27
    $lines = [string[]]@("al${e}[31mpha${e}[0m", 'x')
    Assert-Equal 0 (Find-ViewerMatch $lines 'alpha' -1 1) 'text split by a colour'
    Assert-Equal -1 (Find-ViewerMatch $lines '31m' -1 1) 'sequence is not text'
}

Add-Test 'Get-VisiblePrefix cuts to visible characters and keeps sequences whole' {
    $e = [string][char]27
    Assert-Equal 'abc' (Get-VisiblePrefix 'abcdef' 3) 'plain'
    Assert-Equal 'abc' (Get-VisiblePrefix 'abc' 10) 'short line untouched'
    Assert-Equal '' (Get-VisiblePrefix 'abc' 0) 'zero width'
    $line = "${e}[31mred${e}[0m plain ${e}[1;32mgreen${e}[0m"
    $cut = Get-VisiblePrefix $line 5
    Assert-Equal "${e}[31mred${e}[0m p${e}[0m" $cut 'cut after 5 visible characters, reset appended'
    $visible = [regex]::Replace($cut, '\x1B\[[0-9;]*m', '')
    Assert-Equal 5 $visible.Length 'visible length'
    # the cut falls right after a sequence start: the sequence is whole or absent, never partial
    $cut2 = Get-VisiblePrefix "ab${e}[1;32mcd" 2
    Assert-False ($cut2 -match "${e}(?!\[[0-9;]*m)") 'no partial sequence'
    Assert-True ($cut2.EndsWith("${e}[0m")) 'reset appended when the line had colours'
    Assert-Equal 'abc' (Get-VisiblePrefix 'abc' 3) 'no colour, no reset'
    Assert-Equal "${e}[31mabc${e}[0m" (Get-VisiblePrefix "${e}[31mabc" 10) 'uncut coloured line still reset'
}

Add-Test 'Get-VisiblePrefix does not split a surrogate pair' {
    $pair = [string][char]0xD83D + [string][char]0xDE00
    Assert-Equal "a$pair" (Get-VisiblePrefix "a${pair}b" 2) 'pair counts as one character'
}

Add-Test 'Get-VisiblePrefix counts pairs and lone escapes across coloured runs' {
    $e = [string][char]27
    $pair = [string][char]0xD83D + [string][char]0xDE00
    Assert-Equal "${e}[31m${pair}${pair}${e}[0m${pair}${e}[0m" (Get-VisiblePrefix "${e}[31m${pair}${pair}${e}[0m${pair}${pair}" 3) 'pairs after a sequence'
    Assert-Equal "a${e}b" (Get-VisiblePrefix "a${e}bc" 3) 'a lone escape is one visible character'
    Assert-Equal "${e}[31ma${e}[0m${e}[0m" (Get-VisiblePrefix "${e}[31ma${e}[0mbcd" 1) 'sequence right after the cut is kept'
}

Add-Test 'Invoke-ViewerKey moves by line, page, start and end and clamps' {
    $lines = [string[]](1..50 | ForEach-Object { "line $_" })
    $v = New-ViewerState
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'j') 10)
    Assert-Equal 1 $v.Top 'j'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'k') 10)
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'k') 10)
    Assert-Equal 0 $v.Top 'clamped at the start'
    [void](Invoke-ViewerKey $v $lines (New-TestKey ' ') 10)
    Assert-Equal 10 $v.Top 'space pages down'
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]0) ([ConsoleKey]::PageUp)) 10)
    Assert-Equal 0 $v.Top 'PgUp'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'G') 10)
    Assert-Equal 40 $v.Top 'G puts the last line at the bottom'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'j') 10)
    Assert-Equal 40 $v.Top 'clamped at the end'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'g') 10)
    Assert-Equal 0 $v.Top 'g'
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]0) ([ConsoleKey]::End)) 10)
    Assert-Equal 40 $v.Top 'End'
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]0) ([ConsoleKey]::Home)) 10)
    Assert-Equal 0 $v.Top 'Home'
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]0) ([ConsoleKey]::DownArrow)) 10)
    Assert-Equal 1 $v.Top 'Down'
}

Add-Test 'Invoke-ViewerKey: q and ESC go back, ESC cancels the search prompt only' {
    $lines = [string[]]@('a', 'b')
    $v = New-ViewerState
    Assert-Equal 'back' (Invoke-ViewerKey $v $lines (New-TestKey 'q') 5) 'q'
    Assert-Equal 'back' (Invoke-ViewerKey $v $lines (New-TestKey ([string][char]27) ([ConsoleKey]::Escape)) 5) 'ESC'
    [void](Invoke-ViewerKey $v $lines (New-TestKey '/') 5)
    Assert-True $v.Editing 'prompt open'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'q') 5)
    Assert-Equal 'q' $v.Edit 'q is typed in the prompt'
    Assert-Equal '' (Invoke-ViewerKey $v $lines (New-TestKey ([string][char]27) ([ConsoleKey]::Escape)) 5) 'ESC in the prompt stays'
    Assert-False $v.Editing 'prompt closed'
}

Add-Test 'Invoke-ViewerKey searches, repeats with n and N, and reports not found' {
    $lines = [string[]](1..100 | ForEach-Object { "row $_" })
    $lines[30] = 'needle one'
    $lines[60] = 'a NEEDLE two'
    $v = New-ViewerState
    [void](Invoke-ViewerKey $v $lines (New-TestKey '/') 10)
    foreach ($c in 'need'.ToCharArray()) { [void](Invoke-ViewerKey $v $lines (New-TestKey ([string]$c)) 10) }
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]13) ([ConsoleKey]::Enter)) 10)
    Assert-Equal 30 $v.Top 'first match at the top'
    Assert-Equal 30 $v.Match 'match index'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'n') 10)
    Assert-Equal 60 $v.Top 'n'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'n') 10)
    Assert-Equal 30 $v.Top 'n wraps'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'N') 10)
    Assert-Equal 60 $v.Top 'N wraps backwards'
    [void](Invoke-ViewerKey $v $lines (New-TestKey '/') 10)
    foreach ($c in 'zzz'.ToCharArray()) { [void](Invoke-ViewerKey $v $lines (New-TestKey ([string]$c)) 10) }
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]13) ([ConsoleKey]::Enter)) 10)
    Assert-Equal 'not found' $v.Note 'note'
    Assert-Equal 60 $v.Top 'position unchanged'
}

Add-Test 'Invoke-ViewerKey: a match near the end stays visible and n does not stick' {
    $lines = [string[]](1..20 | ForEach-Object { "row $_" })
    $lines[18] = 'needle'
    $v = New-ViewerState
    [void](Invoke-ViewerKey $v $lines (New-TestKey '/') 10)
    foreach ($c in 'needle'.ToCharArray()) { [void](Invoke-ViewerKey $v $lines (New-TestKey ([string]$c)) 10) }
    [void](Invoke-ViewerKey $v $lines (New-TestKey ([string][char]13) ([ConsoleKey]::Enter)) 10)
    Assert-Equal 10 $v.Top 'clamped to the last page'
    Assert-Equal 18 $v.Match 'match index kept'
    [void](Invoke-ViewerKey $v $lines (New-TestKey 'n') 10)
    Assert-Equal 18 $v.Match 'single match found again after wrapping'
}

Add-Test 'Get-ViewerFrame leaves the last column of the status bar free' {
    $e = [string][char]27
    $lines = [string[]]@('a', 'b', 'c')
    $v = New-ViewerState
    $bar = @(Get-ViewerFrame 'web-1' $lines $v 30 4)[3]
    Assert-Equal 29 ([regex]::Replace($bar, '\x1B\[[0-9;]*[A-Za-z]', '')).Length 'width - 1 at 30 columns'
    Assert-True $bar.EndsWith("${e}[0m${e}[K") 'the rest of the row is cleared'
    $bar = @(Get-ViewerFrame ('x' * 50) $lines $v 20 4)[3]
    Assert-Equal 19 ([regex]::Replace($bar, '\x1B\[[0-9;]*[A-Za-z]', '')).Length 'long title cut to width - 1'
}

Add-Test 'Get-ViewerFrame shows name, position, searched text and not found; lines are cut' {
    $e = [string][char]27
    $lines = [string[]]@('first', ('x' * 50), "${e}[31mred${e}[0m", 'last')
    $v = New-ViewerState
    $f = @(Get-ViewerFrame 'web-1' $lines $v 20 4)
    Assert-Equal 4 $f.Count 'one entry per terminal row'
    $plain = [regex]::Replace($f[3], '\x1B\[[0-9;]*[A-Za-z]', '')
    Assert-True ($plain.Contains('web-1')) 'container name'
    Assert-True ($plain.Contains('line 3/4')) 'position is the last visible line, like less'
    $scrolled = New-ViewerState
    $scrolled.Top = 1
    Assert-True (@(Get-ViewerFrame 'web-1' $lines $scrolled 20 4)[3].Contains('line 4/4')) 'scrolled to the end'
    $body = [regex]::Replace($f[1], '\x1B\[[0-9;]*[A-Za-z]', '')
    Assert-Equal 20 $body.Length 'long line cut to the width'
    $v.Search = 'red'
    $f = @(Get-ViewerFrame 'web-1' $lines $v 40 4)
    Assert-True ($f[3].Contains('/red')) 'searched text'
    $v.Note = 'not found'
    $f = @(Get-ViewerFrame 'web-1' $lines $v 40 4)
    Assert-True ($f[3].Contains('not found')) 'not found'
    $v.Editing = $true
    $v.Edit = 'ab'
    $f = @(Get-ViewerFrame 'web-1' $lines $v 40 4)
    Assert-True ($f[3].Contains('/ab')) 'prompt text'
}

Add-Test 'Get-ViewerFrame keeps the last column of a full-width line' {
    $e = [string][char]27
    $lines = [string[]]@((('x' * 29) + 'Y'), ('x' * 40))
    $v = New-ViewerState
    $f = @(Get-ViewerFrame 'web-1' $lines $v 30 4)
    Assert-Equal ("${e}[2K" + ('x' * 29) + 'Y') $f[0] 'exactly the width: cleared first, last character kept'
    Assert-Equal ("${e}[2K" + ('x' * 30)) $f[1] 'longer than the width: cut, nothing cleared after'
    Assert-Equal "${e}[2K" $f[2] 'past the end of the text: an empty, cleared row'
}

Add-Test 'Get-ViewerFrame draws the match row in reverse video and no other row' {
    $e = [string][char]27
    $lines = [string[]]@('one', 'two needle', 'three')
    $v = New-ViewerState
    $v.Search = 'needle'
    $v.Match = 1
    $f = @(Get-ViewerFrame 'web-1' $lines $v 30 4)
    Assert-True ($f[1].StartsWith("${e}[2K${e}[7m")) 'match row: cleared first, then reverse video'
    Assert-True ($f[1].EndsWith("${e}[0m")) 'match row ends with the reset, nothing cleared after the text'
    Assert-False ($f[0].Contains("${e}[7m")) 'row above is plain'
    Assert-False ($f[2].Contains("${e}[7m")) 'row below is plain'
}

Add-Test 'Get-ViewerFrame keeps the highlight after a colour sequence inside the match row' {
    $e = [string][char]27
    $lines = [string[]]@(("a${e}[31mred${e}[0mb needle"), 'other')
    $v = New-ViewerState
    $v.Search = 'needle'
    $v.Match = 0
    $f = @(Get-ViewerFrame 'web-1' $lines $v 40 3)
    Assert-True ($f[0].Contains("a${e}[31m${e}[7mred${e}[0m${e}[7mb needle")) 'reverse video re-applied after each colour sequence'
}

Add-Test 'Get-ViewerFrame status shows the match line only while a match is set' {
    $lines = [string[]]@('one', 'two needle', 'three')
    $v = New-ViewerState
    $v.Search = 'needle'
    $v.Match = 1
    $f = @(Get-ViewerFrame 'web-1' $lines $v 60 4)
    Assert-True ($f[3].Contains('/needle: match at line 2')) 'match line is 1-based'
    $v.Match = -1
    $v.Note = 'not found'
    $f = @(Get-ViewerFrame 'web-1' $lines $v 60 4)
    Assert-False ($f[3].Contains('match at line')) 'no match line after not found'
    Assert-True ($f[3].Contains('not found')) 'note kept'
    Assert-False ($f[0].Contains([string][char]27 + '[7m')) 'no highlight without a match'
}

Add-Test 'Get-ViewerFrame position never exceeds the line count' {
    $f = @(Get-ViewerFrame 'web-1' ([string[]]@('a', 'b')) (New-ViewerState) 30 10)
    Assert-True ($f[9].Contains('line 2/2')) 'short text'
}

Add-Test 'Get-ViewerFrame with no lines shows line 0/0' {
    $f = @(Get-ViewerFrame 'web-1' ([string[]]@()) (New-ViewerState) 30 3)
    Assert-Equal 3 $f.Count 'rows'
    Assert-True ($f[2].Contains('line 0/0')) 'empty position'
}

Add-Test 'Get-ViewerSource builds the engine call, filters lines, and reports failures' {
    $e = [string][char]27
    $script:seen = @()
    $ok = { param([string[]]$Arguments) $script:seen = $Arguments; [pscustomobject]@{ ExitCode = 0; Out = @("o1${e}[31m", "o2${e}[2J"); Err = @('e1'); All = @("o1${e}[31m", 'e1', "o2${e}[2J") } }
    $s = Get-ViewerSource 'logs' 'abc' $ok
    Assert-Equal 'logs --tail 1000 abc' ($script:seen -join ' ') 'logs arguments'
    Assert-Equal '' $s.Message 'no message'
    Assert-Equal "o1${e}[31m|e1|o2[2J" ($s.Lines -join '|') 'streams in arrival order, filtered'
    [void](Get-ViewerSource 'inspect' 'abc' $ok)
    Assert-Equal 'inspect abc' ($script:seen -join ' ') 'inspect arguments'
    $fail = { param([string[]]$Arguments) [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @('Error: No such container: abc') } }
    $f = Get-ViewerSource 'logs' 'abc' $fail
    Assert-Equal 0 $f.Lines.Count 'no lines on failure'
    Assert-Equal "logs: FAILED $([char]0x2014) Error: No such container: abc" $f.Message 'failure message'
}

Add-Test 'Invoke-Engine All keeps stdout and stderr in arrival order' {
    $r = Invoke-Engine 'cmd' @('/c', 'echo o1& echo e1 1>&2& echo o2& echo e2 1>&2')
    # stdout and stderr are two pipes: their interleaving is not guaranteed, the order
    # inside each stream is
    $all = @(@($r.All) | ForEach-Object { ([string]$_).Trim() })
    Assert-Equal 4 $all.Count 'merged holds every line'
    Assert-Equal 'o1|o2' (($all | Where-Object { $_ -like 'o*' }) -join '|') 'merged keeps stdout order'
    Assert-Equal 'e1|e2' (($all | Where-Object { $_ -like 'e*' }) -join '|') 'merged keeps stderr order'
    Assert-Equal 'o1|o2' ((@($r.Out) | ForEach-Object { $_.Trim() }) -join '|') 'Out unchanged'
    Assert-Equal 'e1|e2' ((@($r.Err) | ForEach-Object { $_.Trim() }) -join '|') 'Err unchanged'
}

Add-Test 'Format-Confirmation keeps a line that fits' {
    Assert-Equal " Kill 'web'? [y/N] " (Format-Confirmation "Kill 'web'?" 80) 'fits'
    # 19 characters: they fit in 20 columns (one left free)
    Assert-Equal " Kill 'web'? [y/N] " (Format-Confirmation "Kill 'web'?" 20) 'exactly width - 1'
}

Add-Test 'Format-Confirmation does not shorten a name when that saves nothing' {
    # 'xy' -> 'x' plus the ellipsis is just as long: the end is cut instead, the name stays whole
    Assert-Equal " Kill 'xy'? [y/N]" (Format-Confirmation "Kill 'xy'?" 18) 'short name kept'
}

Add-Test 'Format-Confirmation shortens the quoted name, not the end' {
    $e = $script:Sym.Ellipsis
    $text = "Restart stack 'customer-onboarding-integration-tests-2025' (6 containers, 1 stopped)?"
    $line = Format-Confirmation $text 80
    Assert-Equal (" Restart stack 'customer-onboarding-integra" + $e + "' (6 containers, 1 stopped)? [y/N] ") $line 'shortened name'
    Assert-Equal 79 $line.Length 'one column left free'
}

Add-Test 'Format-Confirmation on a narrow window cuts the end, never wraps' {
    $e = $script:Sym.Ellipsis
    $line = Format-Confirmation "'abcdefghij' is active: force removal (kill + rm)?" 40
    Assert-Equal 39 $line.Length 'width - 1'
    Assert-True ($line.StartsWith(" 'a" + $e + "' is active")) "name shortened first <$line>"
}

# Runs Read-Confirmation with a window that changes size: Sizes[i] is the size after i waits
# for a key; the key comes at wait number KeyAt. Returns the answer, redraws and output.
# The fakes find these values by dynamic scoping: their names must not be used by Read-Confirmation.
# FakeDrawn is the size of the frame on screen when the confirmation starts (default: FakeSizes[0]).
function Invoke-ResizedConfirmation([string]$Prompt, [object[]]$FakeSizes, [int]$FakeKeyAt, [ConsoleKeyInfo]$FakeKey, [hashtable]$FakeDrawn = $null) {
    if ($null -eq $FakeDrawn) { $FakeDrawn = @{ Width = $FakeSizes[0].Width; Height = $FakeSizes[0].Height } }
    $fake = @{ Tick = 0; Redraws = 0 }
    function Get-WindowSize { return $FakeSizes[[Math]::Min($fake.Tick, $FakeSizes.Count - 1)] }
    function Read-KeyIfAvailable {
        $fake.Tick++
        if ($fake.Tick -gt 50) { throw 'the key was never read' }
        if ($fake.Tick -ge $FakeKeyAt) { return $FakeKey }
        return $null
    }
    $original = [Console]::Out
    $sw = New-Object System.IO.StringWriter
    try {
        [Console]::SetOut($sw)
        $answer = Read-Confirmation $Prompt { $fake.Redraws++ } $FakeDrawn
    }
    finally { [Console]::SetOut($original) }
    return @{ Answer = $answer; Redraws = $fake.Redraws; Out = $sw.ToString(); Drawn = $FakeDrawn }
}

Add-Test 'Read-Confirmation redraws the monitor and the prompt after a resize' {
    $e = [string][char]27
    $red = $script:BgRed + $script:FgWhite + $script:Bold
    $p = "Restart stack 'customer-onboarding-integration-tests-2025' (6 containers, 1 stopped)?"
    $big = @{ Width = 80; Height = 24 }
    $small = @{ Width = 50; Height = 20 }
    $r = Invoke-ResizedConfirmation $p @($big, $big, $small, $small) 4 (New-Key ([ConsoleKey]::Y) 'y')
    Assert-Equal 'yes' $r.Answer 'answer'
    Assert-Equal 1 $r.Redraws 'one redraw'
    Assert-True $r.Out.Contains("${e}[24;1H$red$(Format-Confirmation $p 80)") 'prompt on the old last row'
    Assert-True $r.Out.Contains("${e}[20;1H$red$(Format-Confirmation $p 50)") 'prompt again on the new last row, shortened'
    $r = Invoke-ResizedConfirmation $p @($big) 3 (New-Key ([ConsoleKey]::N) 'n')
    Assert-Equal 'no' $r.Answer 'no resize: answer'
    Assert-Equal 0 $r.Redraws 'no resize: no redraw'
    $r = Invoke-ResizedConfirmation $p @($big, $small, @{ Width = 70; Height = 22 }) 4 (New-Key ([ConsoleKey]::Y) 'y')
    Assert-Equal 2 $r.Redraws 'two resizes: two redraws'
    # the window changed after the last frame and before the key of the action
    $r = Invoke-ResizedConfirmation $p @($small) 3 (New-Key ([ConsoleKey]::N) 'n') @{ Width = 80; Height = 24 }
    Assert-Equal 1 $r.Redraws 'pending resize: drawn at the first wait'
    Assert-True $r.Out.Contains("${e}[20;1H$red$(Format-Confirmation $p 50)") 'pending resize: prompt at the new size'
    Assert-Equal '50x20' "$($r.Drawn.Width)x$($r.Drawn.Height)" 'the size on screen is updated for the next confirmation'
}

Add-Test 'Get-ConfirmationAnswer: y/Y confirm, Ctrl+C interrupts, anything else declines' {
    Assert-Equal 'yes' (Get-ConfirmationAnswer (New-Key ([ConsoleKey]::Y) 'y')) 'y'
    Assert-Equal 'yes' (Get-ConfirmationAnswer (New-Key ([ConsoleKey]::Y) 'Y' -Shift)) 'Y'
    Assert-Equal 'no' (Get-ConfirmationAnswer (New-Key ([ConsoleKey]::N) 'n')) 'n'
    Assert-Equal 'no' (Get-ConfirmationAnswer (New-Key ([ConsoleKey]::Enter) ([char]13))) 'Enter'
    Assert-Equal 'interrupt' (Get-ConfirmationAnswer (New-Key ([ConsoleKey]::C) ([char]3) -Ctrl)) 'Ctrl+C'
}

Add-Test 'Write-StatusLine writes with the window size of the moment' {
    $e = [string][char]27
    # the window as it is now: 10 columns, 4 rows
    function Get-WindowSize { return @{ Width = 10; Height = 4 } }
    $original = [Console]::Out
    $sw = New-Object System.IO.StringWriter
    try {
        [Console]::SetOut($sw)
        Write-StatusLine ' abcdefghijkl' "${e}[46m"
    }
    finally { [Console]::SetOut($original) }
    Assert-Equal "${e}[4;1H${e}[46m abcdefgh${e}[0m${e}[K" $sw.ToString() 'cut to the current width, on the current last row'
}

Add-Test 'Get-StatusLine places a coloured line on the given row and cuts it to the width minus one' {
    $e = [string][char]27
    Assert-Equal "${e}[7;1H${e}[41m abc ${e}[0m${e}[K" (Get-StatusLine ' abc ' "${e}[41m" 20 7) 'full line'
    Assert-Equal "${e}[2;1H${e}[41m abc${e}[0m${e}[K" (Get-StatusLine ' abc' "${e}[41m" 5 2) 'exactly width - 1'
    Assert-Equal "${e}[2;1H${e}[41m a${e}[0m${e}[K" (Get-StatusLine ' abcdef' "${e}[41m" 3 2) 'cut, last column free'
    Assert-Equal "${e}[2;1H${e}[41m ${e}[0m${e}[K" (Get-StatusLine ' abc' "${e}[41m" 1 2) 'one column'
}

Add-Test 'Get-EngineFailure reduces the last error line to printable ASCII' {
    $r = [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @('warn', "Error: gone$([char]27)[2J") }
    Assert-Equal "logs: FAILED $([char]0x2014) Error: gone" (Get-EngineFailure 'logs' $r) 'last line'
    $r2 = [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @() }
    Assert-Equal "logs: FAILED $([char]0x2014) unknown error" (Get-EngineFailure 'logs' $r2) 'empty'
}

# ---------------- LIVE LOGS ----------------

# Reads until Ended (or the deadline) and always stops the process.
function Read-AllProcessLines([hashtable]$Handle, [int]$TimeoutMs) {
    $all = New-Object System.Collections.Generic.List[string]
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        while (-not $Handle.Ended -and $sw.ElapsedMilliseconds -lt $TimeoutMs) {
            foreach ($l in @(Receive-ProcessLine $Handle)) { $all.Add([string]$l) }
            Start-Sleep -Milliseconds 20
        }
    }
    finally { Stop-LineProcess $Handle }
    return [string[]]$all.ToArray()
}

Add-Test 'Start-LineProcess delivers a line and then ends' {
    $h = Start-LineProcess 'cmd.exe' @('/c', 'echo', 'hello')
    $lines = @(Read-AllProcessLines $h 3000)
    Assert-Equal 1 $lines.Count 'line count'
    Assert-Equal "hello" (Protect-LogLine $lines[0]) "line"
    Assert-True $h.Ended 'Ended'
}

Add-Test 'Start-LineProcess decodes UTF-8' {
    $fixture = Join-Path $PSScriptRoot 'fixtures\utf8.txt'
    $h = Start-LineProcess 'cmd.exe' @('/c', 'type', $fixture)
    $lines = @(Read-AllProcessLines $h 3000)
    Assert-Equal 2 $lines.Count 'line count'
    Assert-Equal ('caf' + [char]0xE9) $lines[0] 'first line'
    Assert-Equal ('porta 8080' + [char]0x2192 + '80') $lines[1] 'second line'
}

Add-Test 'Start-LineProcess is not ended while the process is alive' {
    $h = Start-LineProcess 'cmd.exe' @('/c', 'ping', '-n', '30', '127.0.0.1')
    $procId = $h.Process.Id
    try {
        Start-Sleep -Milliseconds 300
        [void](Receive-ProcessLine $h)
        Assert-False $h.Ended 'Ended while running'
    }
    finally { Stop-LineProcess $h }
    Assert-True ($null -eq (Get-Process -Id $procId -ErrorAction SilentlyContinue)) 'process stopped'
}

Add-Test 'Receive-ProcessLine ends only when both streams are done and the process has exited' {
    $h = Start-LineProcess 'cmd.exe' @('/c', 'ping', '-n', '30', '127.0.0.1')
    try {
        # streams finished (as after EOF) while the process still runs
        $h.Out.Done = $true
        $h.Err.Done = $true
        [void](Receive-ProcessLine $h)
        Assert-False $h.Ended 'Ended with the process alive'
        $h.Process.Kill()
        [void]$h.Process.WaitForExit(2000)
        [void](Receive-ProcessLine $h)
        Assert-True $h.Ended 'Ended after the process exited'
    }
    finally { Stop-LineProcess $h }
}

Add-Test 'Start-LineProcess rejects arguments outside the whitelist' {
    foreach ($bad in @('a b', 'a"b', 'a;b', 'a&b', '')) {
        $threw = $false
        try { [void](Start-LineProcess 'cmd.exe' @('/c', $bad)) } catch { $threw = $true }
        Assert-True $threw "argument <$bad> accepted"
    }
}

Add-Test 'Start-LineProcess rejects a trailing newline' {
    $threw = $false
    try { [void](Start-LineProcess 'cmd.exe' @('/c', "abc`n")) } catch { $threw = $true }
    Assert-True $threw 'argument with a trailing newline accepted'
}

Add-Test 'Receive-ProcessLine splits on newline only and flushes the last line' {
    $fixture = Join-Path $PSScriptRoot 'fixtures\cr.txt'
    $h = Start-LineProcess 'cmd.exe' @('/c', 'type', $fixture)
    $lines = @(Read-AllProcessLines $h 3000)
    Assert-Equal 2 $lines.Count 'line count'
    Assert-Equal "a`rb" $lines[0] 'lone CR stays inside the line'
    Assert-Equal 'ab' (Protect-LogLine $lines[0]) 'filtered line'
    Assert-Equal 'tail' $lines[1] 'last line without newline'
}

# A busy engine must not be shown arbitrarily far in the past: polled every 100 ms
# like Show-LiveLogs, a 100000-line stream has to be delivered well within 2 s.
Add-Test 'Receive-ProcessLine keeps up with a flood of lines' {
    $file = Join-Path ([IO.Path]::GetTempPath()) ('kontop-flood-' + [Guid]::NewGuid().ToString('N') + '.txt')
    try {
        $rows = New-Object string[] 100000
        for ($i = 0; $i -lt $rows.Length; $i++) { $rows[$i] = "line $i some padding text to make it longer 0123456789" }
        [IO.File]::WriteAllLines($file, $rows)
        $h = Start-LineProcess 'cmd.exe' @('/c', 'type', $file)
        $total = 0
        $clock = [Diagnostics.Stopwatch]::StartNew()
        try {
            while ($clock.ElapsedMilliseconds -lt 2000 -and -not $h.Ended) {
                $total += @(Receive-ProcessLine $h).Count
                Start-Sleep -Milliseconds 100
            }
        }
        finally { Stop-LineProcess $h }
        Assert-True ($total -ge 10000) "only $total lines in 2 s"
    }
    finally { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
}

Add-Test 'Get-GroupMessage uses the bash label' {
    Assert-Equal 'log: select a container, not a group' (Get-GroupMessage 'log') 'log'
    Assert-Equal 'inspect: select a container, not a group' (Get-GroupMessage 'inspect') 'inspect'
}

Add-Test 'Get-ShellRefusal decides without opening a shell' {
    $ok = { param([string[]]$a) [pscustomobject]@{ ExitCode = 0 } }
    $bad = { param([string[]]$a) [pscustomobject]@{ ExitCode = 126 } }
    $item = { param([string]$state) [pscustomobject]@{ Kind = 'container'; Item = [pscustomobject]@{ Id = 'abc'; Name = 'web'; State = $state } } }
    Assert-Equal 'shell: select a container, not a group' (Get-ShellRefusal ([pscustomobject]@{ Kind = 'group' }) $ok) 'group'
    Assert-Equal 'shell web: the container is not running (exited)' (Get-ShellRefusal (& $item 'exited') $ok) 'not running'
    Assert-Equal 'shell web: no shell available in the container' (Get-ShellRefusal (& $item 'running') $bad) 'no shell'
    Assert-Equal '' (Get-ShellRefusal (& $item 'running') $ok) 'ok'
}

Add-Test 'New-ShellStartInfo keeps the engine on the console' {
    $info = New-ShellStartInfo 'docker' 'd3a8ab65da5e'
    Assert-Equal 'docker' $info.FileName 'file name'
    Assert-Equal 'exec -it d3a8ab65da5e sh -c "if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi"' $info.Arguments 'arguments'
    Assert-False $info.UseShellExecute 'UseShellExecute'
    Assert-False $info.RedirectStandardInput 'RedirectStandardInput'
    Assert-False $info.RedirectStandardOutput 'RedirectStandardOutput'
    Assert-False $info.RedirectStandardError 'RedirectStandardError'
}

Add-Test 'New-ShellStartInfo refuses an unsafe id' {
    foreach ($id in @('abc;rm', 'abc def')) {
        $threw = $false
        try { [void](New-ShellStartInfo 'docker' $id) } catch { $threw = $true }
        Assert-True $threw "unsafe id <$id> must throw"
    }
}

Add-Test 'Stop-LineProcess twice does not throw' {
    $h = Start-LineProcess 'cmd.exe' @('/c', 'echo', 'x')
    Stop-LineProcess $h
    Stop-LineProcess $h
}

# ---------------- PODS (issue #45) ----------------

# ps lines of a podman with: pod web (nginx, php, infra), pod pod_shop (shop-app and
# shop-db, label shop), blog-app with only the label, alone in no group, and a pod
# 'bare' with only its infra. Fields: ID Names State S: Image P: L: D: I:
function New-PodmanLines([bool]$WithPod = $true) {
    $t = [string][char]9
    $rows = @(
        @('n1', 'nginx', 'running', '', 'false', 'web'), @('p1', 'php', 'running', '', 'false', 'web'),
        @('w0', 'web-infra', 'running', '', 'true', 'web'), @('s1', 'shop-app', 'running', 'shop', 'false', 'pod_shop'),
        @('s2', 'shop-db', 'exited', 'shop', 'false', 'pod_shop'), @('b1', 'blog-app', 'running', 'blog', 'false', ''),
        @('a1', 'alone', 'running', '', 'false', ''), @('x0', 'bare-infra', 'running', '', 'true', 'bare'))
    foreach ($r in $rows) {
        $pod = $r[5]
        if (-not $WithPod) { $pod = '' }
        (@($r[0], $r[1], $r[2], 'S:Up 1 hour', 'img', 'P:', "L:$($r[3])", "D:$pod", "I:$($r[4])") -join $t)
    }
}

# A fake podman (rejects {{.Label}}, like podman 4.9) and a fake docker (rejects --pod,
# index .Labels and IsInfra). Log is the list of the ps calls.
function New-FakeEngine([ValidateSet('podman', 'docker')][string]$Kind, [System.Collections.Generic.List[string]]$Log) {
    if ($Kind -eq 'podman') {
        return {
            param([string[]]$Arguments)
            $a = $Arguments -join ' '
            if ($Arguments[0] -eq 'ps') {
                $Log.Add($a)
                if ($a.Contains('{{.Label ')) { return [pscustomobject]@{ ExitCode = 125; Err = [string[]]@('cannot evaluate field Label'); Out = [string[]]@() } }
                return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@(New-PodmanLines ($Arguments -contains '--pod')) }
            }
            return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@() }
        }.GetNewClosure()
    }
    return {
        param([string[]]$Arguments)
        $a = $Arguments -join ' '
        $t = [string][char]9
        if ($Arguments[0] -eq 'ps') {
            $Log.Add($a)
            if ($Arguments -contains '--pod' -or $a.Contains('IsInfra') -or $a.Contains('index .Labels')) {
                return [pscustomobject]@{ ExitCode = 125; Err = [string[]]@('unknown flag: --pod'); Out = [string[]]@() }
            }
            return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@((@('s1', 'shop-app', 'running', 'S:Up', 'img', 'P:', 'L:shop') -join $t), (@('a1', 'alone', 'running', 'S:Up', 'img', 'P:', 'L:') -join $t)) }
        }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@() }
    }.GetNewClosure()
}

function Get-RowOf([object[]]$Snapshot, [string]$Name) { return @($Snapshot | Where-Object { $_.Name -ceq $Name })[0] }
function Get-GroupKeys($View) { return (@($View.Rows | Where-Object { $_.Kind -eq 'group' } | ForEach-Object { $_.Group }) -join ',') }
function Get-GroupRow($View, [string]$Group) { return @($View.Rows | Where-Object { $_.Kind -eq 'group' -and $_.Group -ceq $Group })[0] }

Add-Test 'Update-Snapshot picks the ps variant each engine accepts' {
    $log = New-Object System.Collections.Generic.List[string]
    $shared = @{}
    Update-Snapshot 'docker' $shared (New-FakeEngine 'docker' $log) $false
    Assert-Equal 'docker' $shared.PsVariant 'docker variant'
    Assert-False $log[0].Contains('--pod') 'docker: first call without --pod'
    Assert-Equal 'stack:shop' (Get-RowOf $shared.Snapshot 'shop-app').Group 'docker group'
    Assert-Equal '-' (Get-RowOf $shared.Snapshot 'shop-app').Pod 'docker: no pod'

    $log.Clear(); $shared = @{}
    Update-Snapshot 'podman' $shared (New-FakeEngine 'podman' $log) $false
    Assert-Equal 'podman' $shared.PsVariant 'podman variant'
    Assert-True $log[0].Contains('--pod') 'podman: asked with --pod first'
    $log.Clear(); $shared = @{}
    Update-Snapshot 'mypodman-alias' $shared (New-FakeEngine 'podman' $log) $false
    Assert-Equal 'podman' $shared.PsVariant 'another name: podman variant after the docker one'
    Assert-False $log[0].Contains('--pod') 'another name: docker variant first'
}

Add-Test 'Update-Snapshot keeps no variant while ps lists nothing' {
    # podman runs a template only on the rows: with no container it accepts the docker one
    $state = @{ Empty = $true }
    $log = New-Object System.Collections.Generic.List[string]
    $podman = New-FakeEngine 'podman' $log
    $lazy = {
        param([string[]]$Arguments)
        if ($state.Empty) { return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@() } }
        return & $podman $Arguments
    }.GetNewClosure()
    $shared = @{}
    Update-Snapshot 'docker' $shared $lazy $false
    Assert-Equal '' $shared.PsVariant 'not kept on an empty list'
    $state.Empty = $false
    Update-Snapshot 'docker' $shared $lazy $false
    Assert-Equal 'podman' $shared.PsVariant 'podman at the first container'
    Assert-Equal 'pod:web' (Get-RowOf $shared.Snapshot 'nginx').Group 'rows grouped'
}

Add-Test 'Update-Snapshot does not change variant on a passing failure' {
    $shared = @{ PsVariant = 'podman' }
    # fails with --pod, would work without: a passing failure must not downgrade
    $flaky = {
        param([string[]]$Arguments)
        $t = [string][char]9
        if ($Arguments -contains '--pod') { return [pscustomobject]@{ ExitCode = 1; Err = [string[]]@('busy'); Out = [string[]]@() } }
        return [pscustomobject]@{ ExitCode = 0; Err = [string[]]@(); Out = [string[]]@((@('a1', 'alone', 'running', 'S:Up', 'img', 'P:') -join $t)) }
    }
    Update-Snapshot 'podman' $shared $flaky $false
    Assert-Equal 'podman' $shared.PsVariant 'variant kept'
}

Add-Test 'ConvertTo-Snapshot groups by project first, then by pod, and marks the infra' {
    $s = @(ConvertTo-Snapshot @(New-PodmanLines) @())
    Assert-Equal 'stack:shop|pod_shop|False' ((Get-RowOf $s 'shop-app') | ForEach-Object { "$($_.Group)|$($_.Pod)|$($_.Infra)" }) 'project wins'
    Assert-Equal 'pod:web|web|False' ((Get-RowOf $s 'nginx') | ForEach-Object { "$($_.Group)|$($_.Pod)|$($_.Infra)" }) 'pod group'
    Assert-Equal 'stack:blog|-' ((Get-RowOf $s 'blog-app') | ForEach-Object { "$($_.Group)|$($_.Pod)" }) 'label only'
    Assert-Equal '-|-' ((Get-RowOf $s 'alone') | ForEach-Object { "$($_.Group)|$($_.Pod)" }) 'no group'
    Assert-Equal 'pod:web|True' ((Get-RowOf $s 'web-infra') | ForEach-Object { "$($_.Group)|$($_.Infra)" }) 'infra flag'
    Assert-Equal 'pod:bare' (Get-RowOf $s 'bare-infra').Group 'infra alone: its pod'
}

Add-Test 'ConvertTo-Snapshot puts the infra of a project pod in the project' {
    $t = [string][char]9
    $ps = @((@('s1', 'shop-app', 'running', 'S:Up', 'img', 'P:', 'L:shop', 'D:pod_shop', 'I:false') -join $t),
        (@('s0', 'shop-infra', 'running', 'S:Up', 'img', 'P:', 'L:', 'D:pod_shop', 'I:true') -join $t))
    Assert-Equal 'stack:shop' (Get-RowOf @(ConvertTo-Snapshot $ps @()) 'shop-infra').Group 'infra in the project'
}

Add-Test 'ConvertTo-Snapshot puts the infra in the first group by name, case ignored' {
    $t = [string][char]9
    $ps = @((@('w1', 'w-app', 'running', 'S:Up', 'img', 'P:', 'L:Web', 'D:mix', 'I:false') -join $t),
        (@('a1', 'a-app', 'running', 'S:Up', 'img', 'P:', 'L:api', 'D:mix', 'I:false') -join $t),
        (@('m0', 'mix-infra', 'running', 'S:Up', 'img', 'P:', 'L:', 'D:mix', 'I:true') -join $t))
    Assert-Equal 'stack:api' (Get-RowOf @(ConvertTo-Snapshot $ps @()) 'mix-infra').Group 'first by name'
}

Add-Test 'ConvertTo-Snapshot filters the pod name' {
    $t = [string][char]9
    $esc = [string][char]27
    $ps = @((@('z1', 'zed', 'running', 'S:Up', 'img', 'P:', 'L:', "D:a b$esc[2J", 'I:false') -join $t))
    $r = Get-RowOf @(ConvertTo-Snapshot $ps @()) 'zed'
    Assert-Equal 'pod:a_b_2J|a_b_2J' "$($r.Group)|$($r.Pod)" 'safe pod name'
}

Add-Test 'Get-ViewRows: pod groups, the pod on a project row, the infra hidden or shown' {
    $s = @(ConvertTo-Snapshot @(New-PodmanLines) @())
    $v = Get-ViewRows $s '' $true $true 'name' $false
    Assert-Equal 'stack:blog,stack:shop,pod:web,-' (Get-GroupKeys $v) 'order by name, no group last'
    Assert-False ((Get-Keys $v).Contains('w0')) 'infra hidden'
    Assert-False ((Get-GroupKeys $v).Contains('pod:bare')) 'infra-only pod hidden'
    Assert-Equal '2/2|' ((Get-GroupRow $v 'pod:web') | ForEach-Object { "$($_.Active)/$($_.Total)|$($_.Pods)" }) 'pod row'
    Assert-Equal '1/2|pod pod_shop' ((Get-GroupRow $v 'stack:shop') | ForEach-Object { "$($_.Active)/$($_.Total)|$($_.Pods)" }) 'project row names its pod'
    Assert-Equal '' (Get-GroupRow $v 'stack:blog').Pods 'project without pod'
    $v = Get-ViewRows $s '' $true $true 'name' $false $true
    Assert-True ((Get-Keys $v).Contains('w0')) 'infra shown'
    Assert-Equal '3/3' ((Get-GroupRow $v 'pod:web') | ForEach-Object { "$($_.Active)/$($_.Total)" }) 'infra counted'
    Assert-True ((Get-GroupKeys $v).Contains('pod:bare')) 'infra-only pod shown'
}

Add-Test 'Get-ViewRows: same name for a project and a pod, two pods, partly in a pod' {
    $t = [string][char]9
    $line = { param($id, $n, $l, $d) (@($id, $n, 'running', 'S:Up', 'img', 'P:', "L:$l", "D:$d", 'I:false') -join $t) }
    $s = @(ConvertTo-Snapshot @((& $line 'a1' 'one' 'web' ''), (& $line 'b1' 'two' '' 'web')) @())
    Assert-Equal 'stack:web,pod:web' (Get-GroupKeys (Get-ViewRows $s '' $true $true 'name' $false)) 'two groups, stack first'
    # the container names do not decide the order
    $s = @(ConvertTo-Snapshot @((& $line 'a1' 'two' 'web' ''), (& $line 'b1' 'one' '' 'web')) @())
    Assert-Equal 'stack:web,pod:web' (Get-GroupKeys (Get-ViewRows $s '' $true $true 'name' $false)) 'stack first, whatever the names'
    # the filter matches the group name, not its kind
    Assert-Equal '' (Get-GroupKeys (Get-ViewRows $s 'sta' $true $true 'name' $false)) 'filter not on the kind'
    Assert-Equal 'stack:web,pod:web' (Get-GroupKeys (Get-ViewRows $s 'web' $true $true 'name' $false)) 'filter on the group name'
    $s = @(ConvertTo-Snapshot @((& $line 'a1' 'b-one' 'blog' 'p1'), (& $line 'a2' 'b-two' 'blog' 'p2'),
            (& $line 'c1' 'c-one' 'cms' 'pod_cms'), (& $line 'c2' 'c-two' 'cms' '')) @())
    $v = Get-ViewRows $s '' $true $true 'name' $false
    Assert-Equal '2 pods' (Get-GroupRow $v 'stack:blog').Pods 'two pods'
    Assert-Equal 'pod pod_cms' (Get-GroupRow $v 'stack:cms').Pods 'partly in a pod'
}

Add-Test 'New-Frame draws pod rows and cuts the pod name first' {
    $g = $script:Sym.Group
    $s = @(ConvertTo-Snapshot @(New-PodmanLines) @())
    $S = New-FrameState (Get-ViewRows $s '' $true $true 'name' $false)
    $text = (@(New-Frame $S 120 30) | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True ($text.Contains(" $g pod web  (2/2 active)")) 'pod row'
    Assert-True ($text.Contains(" $g shop  pod pod_shop  (1/2 active)")) 'project row with its pod'
    Assert-True ($text.Contains(" $g blog  (1/1 active)")) 'project row without pod'
    $t = [string][char]9
    $ps = @((@('a1', 'app', 'running', 'S:Up', 'img', 'P:', 'L:shop', 'D:pod_a_very_long_pod_name_for_a_narrow_window', 'I:false') -join $t))
    $S = New-FrameState (Get-ViewRows @(ConvertTo-Snapshot $ps @()) '' $true $true 'name' $false)
    $row = @(@(New-Frame $S 40 20) | ForEach-Object { Remove-Escape $_ } | Where-Object { $_.Contains(" $g shop") })[0]
    Assert-True ($row.Contains('(1/1 active)')) "count kept <$row>"
    Assert-True ($row.Contains(" $g shop  pod pod_a")) "pod cut, name kept <$row>"
}

Add-Test 'Get-ActionPlan on a pod row: pod texts, never the infra' {
    $s = @(ConvertTo-Snapshot @(New-PodmanLines) @())
    $row = [pscustomobject]@{ Kind = 'group'; Key = '@G:pod:web'; Group = 'pod:web'; Pods = ''; Total = 2; Active = 2 }
    $p = Get-ActionPlan 'restart' $row $s 'podman'
    Assert-Equal "Restart pod 'web' (2 containers)?" ($p.Prompts -join '|') 'restart prompt'
    Assert-Equal 'restart n1 p1' ($p.Arguments -join ' ') 'restart ids, no infra'
    Assert-Equal 'restart pod web' $p.Description 'description'
    $p = Get-ActionPlan 'startstop' $row $s 'podman'
    Assert-Equal "Stop pod 'web' (2 active containers)?" ($p.Prompts -join '|') 'stop prompt'
    Assert-Equal 'stop n1 p1' ($p.Arguments -join ' ') 'stop ids, no infra'
    # the infra of a project's pod is in the stack: S and r leave it out
    $t = [string][char]9
    $ps = @((@('s1', 'shop-app', 'running', 'S:Up', 'img', 'P:', 'L:shop', 'D:pod_shop', 'I:false') -join $t),
        (@('s0', 'shop-infra', 'running', 'S:Up', 'img', 'P:', 'L:', 'D:pod_shop', 'I:true') -join $t))
    $stack = [pscustomobject]@{ Kind = 'group'; Key = '@G:stack:shop'; Group = 'stack:shop'; Pods = 'pod pod_shop'; Total = 2; Active = 2 }
    Assert-Equal 'restart s1' ((Get-ActionPlan 'restart' $stack @(ConvertTo-Snapshot $ps @()) 'podman').Arguments -join ' ') 'stack ids, no infra'
    $none = [pscustomobject]@{ Kind = 'group'; Key = '@G:-'; Group = '-'; Pods = ''; Total = 1; Active = 1 }
    Assert-Equal 'restart: these containers do not belong to a compose project or a pod' (Get-ActionPlan 'restart' $none $s 'podman').Message 'podman message'
    Assert-Equal 'restart: these containers do not belong to a compose project' (Get-ActionPlan 'restart' $none $s 'docker').Message 'docker message unchanged'
}

Add-Test 'Key I shows the infra with podman only; the status line says [infra]' {
    $S = New-FrameState (Get-ViewRows @() '' $true $true 'name' $false)
    $S.PsVariant = 'docker'; $S.ShowInfra = $false; $S.NeedView = $false
    [void](Invoke-KeyCommand $S (New-CharKey 'I'))
    Assert-False $S.ShowInfra 'docker: unchanged'
    Assert-Equal 'no infra containers: they exist only in podman pods' $S.Msg 'docker message'
    $S.PsVariant = 'podman'; $S.Msg = ''
    [void](Invoke-KeyCommand $S (New-CharKey 'I'))
    Assert-True $S.ShowInfra 'podman: shown'
    Assert-True $S.NeedView 'view rebuilt'
    $text = (@(New-Frame $S 120 20) | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True ($text.Contains('[infra]')) 'status line'
    $S.ShowInfra = $false
    $text = (@(New-Frame $S 120 20) | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-False ($text.Contains('[infra]')) 'status line without infra'
    # docker with KONTOP_INFRA=show: no [infra], the screen stays as before
    $S.ShowInfra = $true; $S.PsVariant = 'docker'
    $text = (@(New-Frame $S 120 20) | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-False ($text.Contains('[infra]')) 'docker: no [infra]'
}

Add-Test 'Resolve-InfraSetting and the help mention KONTOP_INFRA' {
    Assert-False (Resolve-InfraSetting '') 'empty'
    Assert-False (Resolve-InfraSetting 'hide') 'hide'
    Assert-True (Resolve-InfraSetting 'SHOW') 'show, any case'
    $why = ''
    try { [void](Resolve-InfraSetting 'bogus') } catch { $why = $_.Exception.Message }
    Assert-Equal "Error: invalid KONTOP_INFRA='bogus' (allowed values: show, hide)." $why 'error'
    $help = (@(Get-HelpLines 'kontop') | ForEach-Object { Remove-Escape $_ }) -join "`n"
    Assert-True ($help.Contains('   I               show / hide the infra containers of podman pods')) 'key I'
    Assert-True ($help.Contains('KONTOP_INFRA=show|hide')) 'variable'
}

# ---------------- RUNNER ----------------

Add-Test 'ConvertTo-Bytes reads docker and podman units' {
    Assert-Equal 199229440 (ConvertTo-Bytes '190MiB') 'MiB'
    Assert-Equal 1610612736 (ConvertTo-Bytes '1.5GiB') 'GiB'
    Assert-Equal 1610612736 (ConvertTo-Bytes '1,5GiB') 'comma'
    Assert-Equal 512 (ConvertTo-Bytes '512B') 'B'
    Assert-Equal 800000 (ConvertTo-Bytes '800kB') 'kB'
    Assert-Equal 1200000000 (ConvertTo-Bytes '1.2GB') 'GB'
    Assert-Equal -1 (ConvertTo-Bytes 'abc') 'text'
    Assert-Equal -1 (ConvertTo-Bytes '') 'empty'
    Assert-Equal -1 (ConvertTo-Bytes '12XB') 'unknown unit'
}

Add-Test 'Format-Bytes: K and M truncated, G with one decimal' {
    Assert-Equal '0K' (Format-Bytes 0) 'zero'
    Assert-Equal '512K' (Format-Bytes 524288) 'K'
    Assert-Equal '190M' (Format-Bytes 199229440) 'M'
    Assert-Equal '1023M' (Format-Bytes (1023.9 * 1048576)) 'no 1024M'
    Assert-Equal '1.0G' (Format-Bytes 1073741824) 'one GiB'
    Assert-Equal '15.6G' (Format-Bytes 16706711552) 'host total'
}

Add-Test 'Format-MemUsage compacts both parts or keeps the text' {
    Assert-Equal '190M / 15.5G' (Format-MemUsage '190MiB / 15.53GiB') 'docker'
    Assert-Equal '-' (Format-MemUsage '-') 'dash'
    Assert-Equal 'weird' (Format-MemUsage 'weird') 'unknown kept'
    Assert-Equal '190MiB / --' (Format-MemUsage '190MiB / --') 'one part unknown kept'
}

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
