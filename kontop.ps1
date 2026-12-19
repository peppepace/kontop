#
# kontop.ps1 - interactive container monitor, htop style, for docker and podman.
# PowerShell port of kontop (Windows PowerShell 5.1 and PowerShell 7).
#
# Copyright (c) 2026 Giuseppe Pace - MIT License (see LICENSE).
# Written with the assistance of Claude (Anthropic).
#
# This file must stay pure ASCII: Windows PowerShell 5.1 reads scripts without
# a BOM as ANSI, so non-ASCII symbols are built from code points below.

# Same version as the bash script (checked by .github/check-version.sh in CI).
$script:KontopVersion = '1.4.0'

$script:Sym = @{
    Up       = [string][char]0x25B2
    Down     = [string][char]0x25BC
    Group    = [string][char]0x25BE
    Arrow    = [string][char]0x2192
    Dash     = [string][char]0x2014
    Ellipsis = [string][char]0x2026
    KeyUp    = [string][char]0x2191
    KeyDown  = [string][char]0x2193
}

# ---------------- UTILITIES ----------------

# "12,34%" -> 12.34; any non-numeric value (e.g. "-") -> 0.
function ConvertTo-Number([string]$Text) {
    $v = ($Text -replace ',', '.') -replace '[^0-9.]', ''
    $n = 0.0
    $ok = [double]::TryParse($v, [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$n)
    # "." or "1.2.3" do not parse: treated like any other non-numeric value
    if (-not $ok) { return [double]0 }
    return $n
}

# "190MiB" (docker, base 1024) or "1.2GB" (podman, base 1000) -> bytes; -1 if not readable.
# Runs in the refresher runspace: no $script: variables.
function ConvertTo-Bytes([string]$Text) {
    $m = [regex]::Match($Text, '^\s*([0-9]+(?:[.,][0-9]+)?)\s*([A-Za-z]+)\s*$')
    if (-not $m.Success) { return [double]-1 }
    # case-sensitive: 'mb' (millibit) is not 'MB'
    switch -CaseSensitive ($m.Groups[2].Value) {
        'B' { $mult = 1 }
        'KiB' { $mult = 1024 }
        'MiB' { $mult = 1048576 }
        'GiB' { $mult = 1073741824 }
        'TiB' { $mult = 1099511627776 }
        { $_ -ceq 'kB' -or $_ -ceq 'KB' } { $mult = 1000 }
        'MB' { $mult = 1000000 }
        'GB' { $mult = 1000000000 }
        'TB' { $mult = 1000000000000 }
        default { return [double]-1 }
    }
    $n = [double]::Parse($m.Groups[1].Value.Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
    return [Math]::Round($n * $mult)
}

# htop style: K and M truncated (never "1024M"), G and T with one decimal.
function Format-Bytes([double]$Bytes) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($Bytes -lt 1048576) { return ([Math]::Floor($Bytes / 1024)).ToString($inv) + 'K' }
    if ($Bytes -lt 1073741824) { return ([Math]::Floor($Bytes / 1048576)).ToString($inv) + 'M' }
    if ($Bytes -lt 1099511627776) { return ($Bytes / 1073741824).ToString('0.0', $inv) + 'G' }
    return ($Bytes / 1099511627776).ToString('0.0', $inv) + 'T'
}

# "190MiB / 15.53GiB" -> "190M / 15.5G"; any other text is returned unchanged.
function Format-MemUsage([string]$Text) {
    $slash = $Text.IndexOf('/')
    if ($slash -lt 0) { return $Text }
    $used = ConvertTo-Bytes $Text.Substring(0, $slash)
    $limit = ConvertTo-Bytes $Text.Substring($slash + 1)
    if ($used -lt 0 -or $limit -lt 0) { return $Text }
    return (Format-Bytes $used) + ' / ' + (Format-Bytes $limit)
}

# Truncates or pads Text to exactly Width characters.
function Format-Fit([string]$Text, [int]$Width, [ValidateSet('l', 'r')][string]$Align) {
    if ($Text.Length -gt $Width) { $Text = $Text.Substring(0, $Width) }
    if ($Align -eq 'r') { return $Text.PadLeft($Width) }
    return $Text.PadRight($Width)
}

# ---------------- ENGINE FIELDS ----------------
# These parsers also run in the refresher runspace: they must not read $script: variables.

# Normalises the state to a single lowercase word. It covers both the docker
# values ("running", "exited", ...) and the podman variants ("stopped", or a
# Status-like string such as "Up 5 minutes").
function Get-NormalizedState([string]$State) {
    $s = ($State -split ' ', 2)[0]
    if ($s -eq '') { return '-' }
    switch -Regex ($s) {
        '^(up|running)$' { return 'running' }
        '^(stopped|exited)$' { return 'exited' }
        '^(configured|initialized|created)$' { return 'created' }
        '^paused$' { return 'paused' }
        '^restarting$' { return 'restarting' }
        '^removing$' { return 'removing' }
        '^stopping$' { return 'stopping' }
        '^dead$' { return 'dead' }
    }
    return $s
}

function Test-ActiveState([string]$State) {
    return ($State -ceq 'running' -or $State -ceq 'restarting' -or $State -ceq 'paused' -or $State -ceq 'stopping')
}

# Health from the Status string of 'ps' (docker: "(health: starting)", podman:
# "(starting)"). Only meaningful for running containers.
function Get-HealthStatus([string]$State, [string]$Status) {
    if ($State -cne 'running') { return '-' }
    if ($Status.Contains('(healthy)')) { return 'healthy' }
    if ($Status.Contains('(unhealthy)')) { return 'unhealthy' }
    if ($Status.Contains('(health: starting)') -or $Status.Contains('(starting)')) { return 'starting' }
    return '-'
}

# "Exited (137) 6 days ago" -> 137; -1 when there is no code in 0-255.
function Get-ExitCode([string]$Status) {
    $m = [regex]::Match($Status, '^Exited \(([0-9]{1,3})\)')
    if (-not $m.Success) { return -1 }
    $n = [int]$m.Groups[1].Value
    if ($n -gt 255) { return -1 }
    return $n
}

# Text of the STATE column: why an exited container stopped. The state itself is not changed.
function Get-StateText([string]$State, [int]$ExitCode, [bool]$OomKilled) {
    if ($State -cne 'exited' -or $ExitCode -lt 0) { return $State }
    if ($ExitCode -eq 137 -and $OomKilled) { return 'oom-killed' }
    return "exited $ExitCode"
}

# Exit code 137 is a SIGKILL: out of memory, or docker kill / a stop that timed out. Only
# inspect tells them apart, so it is asked once per stopped container, for all the new
# ones in one call; a container that is no longer stopped with 137 leaves the cache.
# Runs in the refresher runspace: no $script: variables.
function Update-OomCache([hashtable]$Cache, [string[]]$PsLines, [scriptblock]$Invoker) {
    $tab = [char]9
    $killed = New-Object System.Collections.Generic.List[string]
    foreach ($raw in $PsLines) {
        $f = (Remove-ControlChar $raw).Split($tab, 7)
        $id = Get-SplitField $f 0
        if ($id -eq '') { continue }
        $status = Get-SplitField $f 3
        if ($status.StartsWith('S:', [StringComparison]::Ordinal)) { $status = $status.Substring(2) }
        if ((Get-NormalizedState (Get-SplitField $f 2)) -ceq 'exited' -and (Get-ExitCode $status) -eq 137) { $killed.Add($id) }
    }
    foreach ($id in @($Cache.Keys)) { if (-not $killed.Contains([string]$id)) { $Cache.Remove($id) } }
    $new = @($killed | Where-Object { -not $Cache.ContainsKey($_) })
    if ($new.Count -eq 0) { return }
    try { $r = & $Invoker ([string[]](@('inspect', '--format', '{{.State.OOMKilled}}') + $new)) }
    catch { return }
    # a failed call (container removed meanwhile) caches nothing: it is asked again next round
    if ($r.ExitCode -ne 0 -or @($r.Out).Count -ne $new.Count) { return }
    for ($i = 0; $i -lt $new.Count; $i++) { $Cache[$new[$i]] = ([string]@($r.Out)[$i]).Trim() -ceq 'true' }
}

# "Up 5 minutes (healthy)" -> "5m", "Up About an hour" -> "1h"; '-' when not up.
function Format-Uptime([string]$Status) {
    if (-not $Status.StartsWith('Up ', [StringComparison]::Ordinal)) { return '-' }
    $s = $Status.Substring(3)
    $cut = $s.IndexOf(' (', [StringComparison]::Ordinal)
    if ($cut -ge 0) { $s = $s.Substring(0, $cut) }
    switch -CaseSensitive ($s) {
        'Less than a second' { return '<1s' }
        'About a minute' { return '1m' }
        'About an hour' { return '1h' }
    }
    $n = $s
    $u = $s
    $space = $s.IndexOf(' ', [StringComparison]::Ordinal)
    if ($space -ge 0) {
        $n = $s.Substring(0, $space)
        $u = $s.Substring($space + 1)
    }
    if ($n -match '^[0-9]+$') {
        if ($u.StartsWith('second', [StringComparison]::Ordinal)) { return "${n}s" }
        if ($u.StartsWith('minute', [StringComparison]::Ordinal)) { return "${n}m" }
        if ($u.StartsWith('hour', [StringComparison]::Ordinal)) { return "${n}h" }
        if ($u.StartsWith('day', [StringComparison]::Ordinal)) { return "${n}d" }
        if ($u.StartsWith('week', [StringComparison]::Ordinal)) { return "${n}w" }
        if ($u.StartsWith('month', [StringComparison]::Ordinal)) { return "${n}mo" }
        if ($u.StartsWith('year', [StringComparison]::Ordinal)) { return "${n}y" }
    }
    $r = $s.Replace(' ', '')
    if ($r -eq '') { return '-' }
    return $r
}

# Short image name, no digest and no registry/path:
# "quay.io/keycloak/keycloak:26.6.3" -> "keycloak:26.6.3".
function Format-Image([string]$Image) {
    $i = $Image
    if ($i.StartsWith('sha256:', [StringComparison]::Ordinal)) {
        $i = $i.Substring(7)
        if ($i.Length -gt 12) { $i = $i.Substring(0, 12) }
    }
    else {
        $at = $i.LastIndexOf('@')
        if ($at -ge 0) { $i = $i.Substring(0, $at) }
        $i = $i.Substring($i.LastIndexOf('/') + 1)
    }
    if ($i -eq '') { return '-' }
    return $i
}

# Reduces the Ports field of 'ps' to the ports published on the host, compact:
# "0.0.0.0:8443->8443/tcp, :::8443->8443/tcp, 9000/tcp" -> "8443".
# Address omitted when it means "all interfaces"; "->port" only if the container
# port differs; "/proto" only if not tcp; no duplicates (IPv4 and IPv6).
function Format-Ports([string]$Ports) {
    if ($Ports -eq '') { return '-' }
    # built locally: this runs in the refresher runspace, which has no script-scope $Sym
    $arrow = [string][char]0x2192
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($raw in $Ports.Split(',')) {
        $e = $raw.Replace(' ', '')
        $sep = $e.IndexOf('->', [StringComparison]::Ordinal)
        if ($sep -lt 0) { continue }
        $hostPart = $e.Substring(0, $sep)
        $cont = $e.Substring($e.LastIndexOf('->', [StringComparison]::Ordinal) + 2)
        $proto = 'tcp'
        $cport = $cont
        $slash = $cont.IndexOf('/')
        if ($slash -ge 0) {
            $cport = $cont.Substring(0, $slash)
            $proto = $cont.Substring($cont.LastIndexOf('/') + 1)
        }
        $hport = $hostPart
        $hip = ''
        $colon = $hostPart.LastIndexOf(':')
        if ($colon -ge 0) {
            $hport = $hostPart.Substring($colon + 1)
            $hip = $hostPart.Substring(0, $colon)
        }
        if ($hip -in @('0.0.0.0', '::', '[::]', ':')) { $hip = '' }
        $label = $hport
        if ($hip -ne '') { $label = "${hip}:${hport}" }
        if ($hport -cne $cport) { $label += "$arrow$cport" }
        if ($proto -cne 'tcp') { $label += "/$proto" }
        if (-not $out.Contains($label)) { $out.Add($label) }
    }
    if ($out.Count -eq 0) { return '-' }
    return ($out -join ',')
}

# ---------------- SANITIZATION ----------------
# Engine output is untrusted: terminal escape sequences must never reach the screen.

# Removes C0 (except tab and newline), DEL and C1 control characters.
function Remove-ControlChar([string]$Text) {
    return $Text -replace '[\x00-\x08\x0B-\x1F\x7F-\x9F]', ''
}

# A compose project or pod name ends up in a column: only a safe alphabet is kept.
function ConvertTo-SafeName([string]$Label) {
    $p = $Label -replace '[^A-Za-z0-9_.-]', '_'
    if ($p -eq '') { return '-' }
    return $p
}

# The group of a container from its safe project and pod names: the compose project
# first, then the pod ('stack:shop', 'pod:web', or '-'). The colon is outside the
# names' alphabet, so a project and a pod with the same name stay apart.
function ConvertTo-GroupKey([string]$Project, [string]$Pod) {
    if ($Project -cne '-') { return "stack:$Project" }
    if ($Pod -cne '-') { return "pod:$Pod" }
    return '-'
}

# Keeps only U+0020-U+007E (for text such as engine error messages).
function ConvertTo-PrintableAscii([string]$Text) {
    return $Text -replace '[^\x20-\x7E]', ''
}

# Last non-empty line of the engine's stderr as printable ASCII, '' if there is none.
# A record can hold several lines. Escape sequences (CSI such as ESC[0m, OSC ending in
# BEL or ESC\) are removed whole first, so a line made only of them counts as empty
# instead of leaving residue such as "[0m". Runs in the refresher runspace: no $script: variables.
function Get-LastErrorLine([string[]]$Lines) {
    $last = ''
    foreach ($record in @($Lines)) {
        foreach ($line in ([string]$record -split '\r?\n')) {
            $plain = [regex]::Replace($line, '\x1B\[[0-9;?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(\x07|\x1B\\)', '')
            $text = ConvertTo-PrintableAscii $plain
            if ($text -ne '') { $last = $text }
        }
    }
    return $last
}

# Path of the engine program itself: an alias or function with the same name (e.g. from
# the user's profile) must not run in some places and the real program in others.
function Resolve-EnginePath([string]$Engine) {
    return (Get-Command -Name $Engine -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
}

# Filter for log lines shown live. Only colours (ESC[...m) are kept; every other
# ESC, the C0 controls (tab kept), DEL and the C1 controls are removed (CWE-150).
# One pass, no replacement text: a removal can never compose a new sequence, and
# the time stays linear on a crafted line (CWE-407). Must not read $script: variables.
function Protect-LogLine([string]$Line) {
    return [regex]::Replace($Line, '(\x1B\[[0-9;]*m)|[\x00-\x08\x0B-\x1F\x7F-\x9F]', '$1')
}

# ---------------- ENGINE ----------------
# Everything in this section runs in the refresher runspace: no $script: variables.

# 'ps -a' is the primary source (it includes stopped containers); 'stats' gives
# the metrics of running containers only, joined by ID. Separators are real TABs,
# so they do not depend on how the engine reads "\t". Fields that may be empty
# carry a prefix (S: P: L: D: I:) so a split can never shift the columns.
# The engines read the compose label differently and each rejects the other's
# template (docker 29, podman 4.9):
#   docker  ps -a          {{.Label ...}}
#   podman  ps -a --pod    {{index .Labels ...}}, the pod name ({{.PodName}}, empty
#                          without --pod) and {{.IsInfra}}
#   base    ps -a          no label: no groups
# The label uses the Go raw string (backticks): a double quote in an argument
# is mangled differently by Windows PowerShell 5.1 and 7 when calling a native command.
function Get-PsCommand([ValidateSet('docker', 'podman', 'base')][string]$Variant) {
    $tab = [string][char]9
    $f = '{{.ID}}' + $tab + '{{.Names}}' + $tab + '{{.State}}' + $tab + 'S:{{.Status}}' + $tab + '{{.Image}}' + $tab + 'P:{{.Ports}}'
    $a = @('ps', '-a')
    if ($Variant -eq 'docker') { $f += $tab + 'L:{{.Label `com.docker.compose.project`}}' }
    if ($Variant -eq 'podman') {
        $a += '--pod'
        $f += $tab + 'L:{{index .Labels `com.docker.compose.project`}}' + $tab + 'D:{{.PodName}}' + $tab + 'I:{{.IsInfra}}'
    }
    return [string[]]($a + @('--format', $f))
}

# The order the ps variants are tried in. An engine named podman is asked the podman
# variant first, so that a podman that also took {{.Label}} keeps its pods; the name
# only sets the order, the engine has the last word ('docker' may well be podman).
function Get-PsVariantOrder([string]$Engine) {
    $leaf = ($Engine -split '[\\/]')[-1]
    if ($leaf -like 'podman*') { return [string[]]@('podman', 'docker', 'base') }
    return [string[]]@('docker', 'podman', 'base')
}

# The PID field is .PIDS in podman and .PIDs in docker: an unknown field makes the whole command fail.
function Get-StatsFormat([string]$PidsField) {
    $tab = [string][char]9
    return '{{.ID}}' + $tab + '{{.CPUPerc}}' + $tab + '{{.MemPerc}}' + $tab + '{{.MemUsage}}' + $tab + '{{.' + $PidsField + '}}' + $tab + '{{.NetIO}}' + $tab + '{{.BlockIO}}'
}

# Runs the engine and collects stdout, stderr (as text) and the exit code, without printing anything.
function Invoke-Engine([string]$Engine, [string[]]$Arguments) {
    foreach ($a in $Arguments) {
        if ($a.Contains('"')) { throw "Engine argument contains a double quote: $a" }
    }
    # Windows PowerShell 5.1 turns stderr lines into ErrorRecords: with the caller's
    # 'Stop' preference the first one would abort the call.
    $ErrorActionPreference = 'Continue'
    # a stale value must not be read if the call fails to set one; the global is the refresher's own in its runspace
    $global:LASTEXITCODE = 0
    $items = @(& $Engine @Arguments 2>&1)
    $code = $LASTEXITCODE
    $out = New-Object System.Collections.Generic.List[string]
    $err = New-Object System.Collections.Generic.List[string]
    $all = New-Object System.Collections.Generic.List[string]
    foreach ($item in $items) {
        $text = [string]$item
        if ($item -is [System.Management.Automation.ErrorRecord]) { $err.Add($item.ToString()); $text = $item.ToString() }
        else { $out.Add($text) }
        $all.Add($text)
    }
    # All keeps both streams in the order they arrived, like 2>&1 in a shell
    return [pscustomobject]@{ ExitCode = [int]$code; Out = $out.ToArray(); Err = $err.ToArray(); All = $all.ToArray() }
}

# ---------------- SNAPSHOT ----------------

function Get-SplitField([string[]]$Fields, [int]$Index) {
    if ($Index -lt $Fields.Length) { return $Fields[$Index] }
    return ''
}

function Get-OrDash([string]$Text) {
    if ($Text -eq '') { return '-' }
    return $Text
}

# Joins the 'ps' lines with the latest 'stats' lines by container ID: one row per container.
# Emits the rows as a pipeline stream: callers wrap the call in @() to get an array.
function ConvertTo-Snapshot([string[]]$PsLines, [string[]]$StatsLines, [hashtable]$Oom = @{}) {
    $tab = [char]9
    # first line wins, like the first match in the bash version
    $stats = @{}
    foreach ($line in $StatsLines) {
        $f = (Remove-ControlChar $line).Split($tab, 7)
        if ($f[0] -ne '' -and -not $stats.ContainsKey($f[0])) { $stats[$f[0]] = $f }
    }
    # The infra container of a pod has no compose label: it goes to the group of the
    # other containers of its pod (the first by name if they are in more than one),
    # and to the pod's own group only if the pod holds nothing else.
    $podGroup = @{}
    foreach ($raw in $PsLines) {
        $f = (Remove-ControlChar $raw).Split($tab, 9)
        $pod = Get-SplitField $f 7
        if ($pod.StartsWith('D:', [StringComparison]::Ordinal)) { $pod = $pod.Substring(2) }
        if ($pod -eq '' -or (Get-SplitField $f 8) -ceq 'I:true') { continue }
        $pod = ConvertTo-SafeName $pod
        $project = Get-SplitField $f 6
        if ($project.StartsWith('L:', [StringComparison]::Ordinal)) { $project = $project.Substring(2) }
        $g = ConvertTo-GroupKey (ConvertTo-SafeName $project) $pod
        if (-not $podGroup.ContainsKey($pod)) { $podGroup[$pod] = $g; continue }
        # the first by name, as the groups are sorted: case ignored, then ordinal
        $a = $g.Substring($g.IndexOf(':') + 1)
        $b = $podGroup[$pod].Substring($podGroup[$pod].IndexOf(':') + 1)
        $c = Compare-Name $a $b
        if ($c -eq 0) { $c = [string]::CompareOrdinal($a, $b) }
        if ($c -lt 0) { $podGroup[$pod] = $g }
    }
    foreach ($raw in $PsLines) {
        # nothing from the engine may carry control characters to the screen (CWE-150)
        $f = (Remove-ControlChar $raw).Split($tab, 9)
        $id = Get-SplitField $f 0
        $name = Get-SplitField $f 1
        if ($id -eq '' -or $name -eq '') { continue }
        $status = Get-SplitField $f 3
        if ($status.StartsWith('S:', [StringComparison]::Ordinal)) { $status = $status.Substring(2) }
        $ports = Get-SplitField $f 5
        if ($ports.StartsWith('P:', [StringComparison]::Ordinal)) { $ports = $ports.Substring(2) }
        $project = Get-SplitField $f 6
        if ($project.StartsWith('L:', [StringComparison]::Ordinal)) { $project = $project.Substring(2) }
        $project = ConvertTo-SafeName $project
        $pod = Get-SplitField $f 7
        if ($pod.StartsWith('D:', [StringComparison]::Ordinal)) { $pod = $pod.Substring(2) }
        $pod = ConvertTo-SafeName $pod
        $infra = (Get-SplitField $f 8) -ceq 'I:true'
        $group = ConvertTo-GroupKey $project $pod
        if ($infra -and $podGroup.ContainsKey($pod)) { $group = $podGroup[$pod] }
        $state = Get-NormalizedState (Get-SplitField $f 2)
        $active = Test-ActiveState $state
        $uptime = '-'
        if ($active) { $uptime = Format-Uptime $status }
        # right after a stop the stats still hold the last sampling: metrics only if active
        $m = @('', '', '', '', '', '')
        if ($active -and $stats.ContainsKey($id)) {
            $s = $stats[$id]
            for ($i = 0; $i -lt 6; $i++) { $m[$i] = Get-SplitField $s ($i + 1) }
        }
        $memUsage = Get-OrDash $m[2]
        $memUsed = [double]0
        $slash = $memUsage.IndexOf('/')
        if ($slash -gt 0) { $memUsed = [Math]::Max([double]0, (ConvertTo-Bytes $memUsage.Substring(0, $slash))) }
        $exitCode = -1
        if ($state -ceq 'exited') { $exitCode = Get-ExitCode $status }
        [pscustomobject]@{
            Name     = $name
            Id       = $id
            State    = $state
            ExitCode = $exitCode
            StateText = Get-StateText $state $exitCode ($Oom[$id] -eq $true)
            Health   = Get-HealthStatus $state $status
            Cpu      = Get-OrDash $m[0]
            Mem      = Get-OrDash $m[1]
            MemUsage = Format-MemUsage $memUsage
            MemUsed  = $memUsed
            Pids     = Get-OrDash $m[3]
            Net      = Get-OrDash $m[4]
            Block    = Get-OrDash $m[5]
            Ports    = Format-Ports $ports
            Image    = Format-Image (Get-SplitField $f 4)
            Uptime   = $uptime
            Group    = $group
            Pod      = $pod
            Infra    = $infra
        }
    }
}

# One round of the refresher. The format fallbacks (no label, other PID field name)
# are remembered in $Shared for the following rounds. The snapshot is assigned
# once, so the UI never sees a half-built one.
function Update-Snapshot([string]$Engine, [hashtable]$Shared, [scriptblock]$Invoker, [bool]$WithStats) {
    try {
        if (-not $Shared.ContainsKey('PsVariant')) { $Shared.PsVariant = '' }
        if (-not $Shared.ContainsKey('PidsField')) { $Shared.PidsField = 'PIDS' }
        if (-not $Shared.ContainsKey('StatsLines')) { $Shared.StatsLines = @() }
        if (-not $Shared.ContainsKey('Oom')) { $Shared.Oom = @{} }

        if ($Shared.PsVariant) {
            # the variant was accepted once: a failure now is the engine's, not the template's
            $r = & $Invoker (Get-PsCommand $Shared.PsVariant)
        }
        else {
            # podman runs a template only on the rows: with no container it accepts the
            # docker one too, so the variant is kept only once ps lists something
            foreach ($v in (Get-PsVariantOrder $Engine)) {
                $r = & $Invoker (Get-PsCommand $v)
                if ($r.ExitCode -eq 0) {
                    if (@($r.Out | Where-Object { $_ }).Count -gt 0) { $Shared.PsVariant = $v }
                    break
                }
            }
        }
        $psLines = @()
        $psError = ''
        if ($r.ExitCode -eq 0) { $psLines = @($r.Out) }
        else {
            # like bash the snapshot is published empty, but the failure stays visible
            $detail = Get-LastErrorLine $r.Err
            if ($detail -eq '') { $detail = 'unknown error' }
            $psError = "$Engine ps failed: $detail"
        }

        if ($WithStats) {
            $statsArgs = [string[]]@('stats', '--no-stream', '--format', (Get-StatsFormat $Shared.PidsField))
            $r = & $Invoker $statsArgs
            if ($r.ExitCode -ne 0) {
                $other = 'PIDS'
                if ($Shared.PidsField -ceq 'PIDS') { $other = 'PIDs' }
                $statsArgs = [string[]]@('stats', '--no-stream', '--format', (Get-StatsFormat $other))
                $r = & $Invoker $statsArgs
                if ($r.ExitCode -eq 0) { $Shared.PidsField = $other }
            }
            if ($r.ExitCode -eq 0) { $Shared.StatsLines = @($r.Out) }
            else { $Shared.StatsLines = @() }
        }

        Update-OomCache $Shared.Oom $psLines $Invoker
        $Shared.Snapshot = @(ConvertTo-Snapshot $psLines @($Shared.StatsLines) $Shared.Oom)
        $Shared.Version = 1 + [int]$Shared.Version
        $Shared.Error = $psError
    }
    catch {
        $Shared.Error = ConvertTo-PrintableAscii $_.Exception.Message
    }
}

# ---------------- REFRESHER ----------------
# The refresher runs in its own runspace and talks to the UI only through a
# synchronized hashtable ('Shared') and an event ('Wake', instead of SIGUSR1).

# Body of the refresher runspace. Like bash, it starts with a snapshot without
# stats, so the list shows up at once and the metrics shortly after; a wake asks
# for that again right away (e.g. after an action), with the previous metrics.
function Invoke-RefresherLoop([string]$Engine, [string]$EnginePath, [hashtable]$Shared, [Threading.AutoResetEvent]$Wake, [int]$IntervalMs) {
    $ErrorActionPreference = 'Stop'
    # created here, not passed in: a scriptblock stays bound to the runspace that created it
    $invoker = { param([string[]]$Arguments) Invoke-Engine $EnginePath $Arguments }
    $force = $true
    while (-not $Shared.Stop) {
        try {
            if ($force) {
                $force = $false
                Update-Snapshot $Engine $Shared $invoker $false
            }
            if (-not $Shared.Stop) { Update-Snapshot $Engine $Shared $invoker $true }
        }
        catch {
            # nobody would see the runspace die: the failure goes to the status line and the loop goes on
            $Shared.Error = ConvertTo-PrintableAscii $_.Exception.Message
        }
        $woken = $Wake.WaitOne($IntervalMs)
        if ($woken -and -not $Shared.Stop) { $force = $true }
    }
}

# The functions the refresher runspace needs: the loop and everything it calls.
$script:RefresherFunctions = @(
    'Invoke-RefresherLoop', 'Update-Snapshot', 'Invoke-Engine', 'Get-PsCommand', 'Get-PsVariantOrder', 'Get-StatsFormat',
    'ConvertTo-Snapshot', 'Get-SplitField', 'Get-OrDash', 'Get-NormalizedState', 'Test-ActiveState',
    'Get-HealthStatus', 'Format-Uptime', 'Format-Image', 'Format-Ports', 'Remove-ControlChar',
    'ConvertTo-SafeName', 'ConvertTo-GroupKey', 'ConvertTo-PrintableAscii', 'Get-LastErrorLine', 'ConvertTo-Bytes',
    'Get-ExitCode', 'Get-StateText', 'Update-OomCache', 'Compare-Name',
    'Format-Bytes', 'Format-MemUsage'
)

# The runspace gets the function definitions as text, so no script file is
# loaded there (and the execution policy does not apply).
# Engine is the name (messages, PID field), EnginePath the program that is run.
# IntervalMs is the pause between rounds (1 s like bash; the tests change it).
function Start-Refresher([string]$Engine, [string]$EnginePath, [int]$IntervalMs = 1000) {
    $iss = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($name in $script:RefresherFunctions) {
        $cmd = Get-Command -Name $name -CommandType Function -ErrorAction SilentlyContinue
        if ($null -eq $cmd) { throw "Error: refresher function not found: $name" }
        $iss.Commands.Add((New-Object Management.Automation.Runspaces.SessionStateFunctionEntry -ArgumentList $name, $cmd.Definition))
    }
    $pidsField = 'PIDS'
    if ($Engine -like '*docker*') { $pidsField = 'PIDs' }
    $shared = [hashtable]::Synchronized(@{
            Snapshot   = @()
            Error      = ''
            Stop       = $false
            PsVariant  = ''
            PidsField  = $pidsField
            StatsLines = @()
            Oom        = @{}
            Version    = 0
        })
    $wake = New-Object Threading.AutoResetEvent -ArgumentList $false
    $runspace = $null
    $ps = $null
    try {
        $runspace = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($iss)
        $runspace.Open()
        $ps = [PowerShell]::Create()
        $ps.Runspace = $runspace
        [void]$ps.AddCommand('Invoke-RefresherLoop').AddParameter('Engine', $Engine).AddParameter('EnginePath', $EnginePath).AddParameter('Shared', $shared).AddParameter('Wake', $wake).AddParameter('IntervalMs', $IntervalMs)
        $handle = $ps.BeginInvoke()
    }
    catch {
        # nothing half-started may survive a failed start
        if ($null -ne $ps) { $ps.Dispose() }
        if ($null -ne $runspace) { $runspace.Dispose() }
        $wake.Dispose()
        throw
    }
    return @{
        Shared     = $shared
        Wake       = $wake
        PowerShell = $ps
        Runspace   = $runspace
        Handle     = $handle
        Disposed   = $false
    }
}

function Request-Refresh([hashtable]$Refresher) {
    if ($null -eq $Refresher -or $Refresher.Disposed) { return }
    [void]$Refresher.Wake.Set()
}

# Called on every exit path, also after a failure: it must never throw.
function Stop-Refresher([hashtable]$Refresher) {
    if ($null -eq $Refresher -or $Refresher.Disposed) { return }
    $Refresher.Disposed = $true
    try {
        $Refresher.Shared.Stop = $true
        [void]$Refresher.Wake.Set()
        # a round in progress (an engine call) is left to finish, up to 3 s
        if ($Refresher.Handle.AsyncWaitHandle.WaitOne(3000)) { [void]$Refresher.PowerShell.EndInvoke($Refresher.Handle) }
        else { $Refresher.PowerShell.Stop() }
    }
    catch { }
    try { $Refresher.PowerShell.Dispose() } catch { }
    try { $Refresher.Runspace.Dispose() } catch { }
    try { $Refresher.Wake.Dispose() } catch { }
}

# ---------------- VIEW MODEL ----------------

# Ordinal and case-insensitive: the order must not change with the culture.
function Compare-Name([string]$A, [string]$B) {
    return [string]::Compare($A, $B, [StringComparison]::OrdinalIgnoreCase)
}

# Filtered, grouped and sorted rows plus totals and column widths.
# The infra containers of podman pods are left out unless ShowInfra.
function Get-ViewRows([object[]]$Snapshot, [string]$Filter, [bool]$ShowAll, [bool]$Group,
                      [ValidateSet('name', 'cpu', 'mem')][string]$Sort, [bool]$SortRev, [bool]$ShowInfra = $false) {
    # case-sensitive like Get-GroupIds: projects differing only by case are separate groups
    $groupTotal = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
    $groupActive = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
    # the pods of each group, for the project row
    $groupPods = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $totalCpu = [double]0
    $totalMem = [double]0
    $totalMemUsed = [double]0
    $nTotal = 0
    $kept = New-Object System.Collections.Generic.List[object]
    $maxName = 0
    $maxPorts = 0
    $maxImage = 0

    foreach ($r in @($Snapshot)) {
        if ($null -eq $r -or [string]::IsNullOrEmpty($r.Name)) { continue }
        if ($r.Infra -and -not $ShowInfra) { continue }
        $nTotal++
        $totalCpu += ConvertTo-Number $r.Cpu
        $totalMem += ConvertTo-Number $r.Mem
        $totalMemUsed += [double]$r.MemUsed
        $proj = [string]$r.Group
        if (-not $groupTotal.ContainsKey($proj)) {
            $groupTotal[$proj] = 0; $groupActive[$proj] = 0
            $groupPods[$proj] = New-Object System.Collections.Generic.List[string]
        }
        $groupTotal[$proj] = 1 + $groupTotal[$proj]
        $pod = [string]$r.Pod
        if ($pod -and $pod -cne '-' -and -not $groupPods[$proj].Contains($pod)) { $groupPods[$proj].Add($pod) }
        $active = Test-ActiveState $r.State
        if ($active) { $groupActive[$proj] = 1 + $groupActive[$proj] }
        elseif (-not $ShowAll) { continue }
        if ($Filter) {
            $inName = $r.Name.IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -ge 0
            $inProj = $proj.Substring($proj.IndexOf(':') + 1).IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -ge 0
            if (-not ($inName -or $inProj)) { continue }
        }
        if ($r.Name.Length -gt $maxName) { $maxName = $r.Name.Length }
        if ($r.Ports.Length -gt $maxPorts) { $maxPorts = $r.Ports.Length }
        if ($r.Image.Length -gt $maxImage) { $maxImage = $r.Image.Length }
        $metric = [double]0
        if ($Sort -eq 'cpu') { $metric = ConvertTo-Number $r.Cpu }
        # used bytes, not MEM%: MEM% is relative to each container's own limit
        elseif ($Sort -eq 'mem') { $metric = [double]$r.MemUsed }
        $kept.Add([pscustomobject]@{ Item = $r; Metric = $metric })
    }

    if ($Group) { $maxName += 2 }
    $nameWidth = [Math]::Min(40, [Math]::Max(12, $maxName))
    $portsWidth = [Math]::Min(36, [Math]::Max(5, $maxPorts))
    $imageWidth = [Math]::Min(28, [Math]::Max(5, $maxImage))

    # Total order (the Id breaks the last ties), so the unstable List.Sort is deterministic.
    # No GetNewClosure: it would only see global functions, breaking `.\kontop.ps1`.
    $cmp = {
        param($X, $Y)
        if ($Group) {
            $px = $X.Item.Group; $py = $Y.Item.Group
            if ($px -cne $py) {
                if ($px -ceq '-') { return 1 }
                if ($py -ceq '-') { return -1 }
                # by name, then a stack before a pod with the same name
                $c = Compare-Name $px.Substring($px.IndexOf(':') + 1) $py.Substring($py.IndexOf(':') + 1)
                # Compare-Name ignores case: names differing only by case still need a fixed order
                if ($c -eq 0) { $c = [string]::CompareOrdinal($px.Substring($px.IndexOf(':') + 1), $py.Substring($py.IndexOf(':') + 1)) }
                if ($c -eq 0) { $c = -[string]::CompareOrdinal($px, $py) }
                return $c
            }
        }
        if ($Sort -eq 'name') {
            $c = Compare-Name $X.Item.Name $Y.Item.Name
            if ($SortRev) { $c = -$c }
        }
        else {
            $c = $Y.Metric.CompareTo($X.Metric)
            if ($SortRev) { $c = -$c }
            if ($c -eq 0) { $c = Compare-Name $X.Item.Name $Y.Item.Name }
        }
        if ($c -ne 0) { return $c }
        return [string]::CompareOrdinal($X.Item.Id, $Y.Item.Id)
    }
    $kept.Sort([Comparison[object]]$cmp)

    $rows = New-Object System.Collections.Generic.List[object]
    $prev = $null
    foreach ($k in $kept) {
        $proj = [string]$k.Item.Group
        if ($Group -and $proj -cne $prev) {
            # a project names the pod of its containers: 'pod NAME' or 'N pods'
            $pods = ''
            if ($proj.StartsWith('stack:', [StringComparison]::Ordinal)) {
                $list = $groupPods[$proj]
                if ($list.Count -eq 1) { $pods = "pod $($list[0])" }
                elseif ($list.Count -gt 1) { $pods = "$($list.Count) pods" }
            }
            $rows.Add([pscustomobject]@{
                Kind = 'group'; Key = "@G:$proj"; Group = $proj; Pods = $pods
                Total = [int]$groupTotal[$proj]; Active = [int]$groupActive[$proj]
            })
            $prev = $proj
        }
        $rows.Add([pscustomobject]@{ Kind = 'container'; Key = [string]$k.Item.Id; Item = $k.Item })
    }

    return [pscustomobject]@{
        Rows = $rows.ToArray(); NTotal = $nTotal; NShown = $kept.Count
        TotalCpu = $totalCpu; TotalMem = $totalMem; TotalMemUsed = $totalMemUsed
        NameWidth = $nameWidth; PortsWidth = $portsWidth; ImageWidth = $imageWidth
    }
}

# The selection follows the key, not the position.
function Select-ViewRow([string[]]$Keys, [string]$CurKey, [int]$Selected) {
    # With no rows the key is kept, so the container is selected again when the rows come back.
    if ($null -eq $Keys -or $Keys.Count -eq 0) { return [pscustomobject]@{ Selected = 0; CurKey = $CurKey } }
    $list = @($Keys)
    if ($CurKey) {
        for ($i = 0; $i -lt $list.Count; $i++) {
            if ($list[$i] -ceq $CurKey) { return [pscustomobject]@{ Selected = $i; CurKey = $CurKey } }
        }
    }
    $sel = [Math]::Max(0, [Math]::Min($Selected, $list.Count - 1))
    return [pscustomobject]@{ Selected = $sel; CurKey = $list[$sel] }
}

# Ids of a group's containers from the full snapshot: filter and 'active only' do not apply.
# The infra container of a pod is never included: podman runs it with the pod.
# Returns a plain array ($null when empty): callers wrap it in @().
function Get-GroupIds([object[]]$Snapshot, [string]$Group,
                      [ValidateSet('active', 'inactive', 'all')][string]$Which) {
    $ids = New-Object System.Collections.Generic.List[string]
    foreach ($r in @($Snapshot)) {
        if ($null -eq $r -or $r.Group -cne $Group -or $r.Infra) { continue }
        $active = Test-ActiveState $r.State
        if ($Which -eq 'active' -and -not $active) { continue }
        if ($Which -eq 'inactive' -and $active) { continue }
        $ids.Add([string]$r.Id)
    }
    return $ids.ToArray()
}

# ---------------- RENDERING ----------------

$script:Esc = [string][char]27
$script:Reset = $script:Esc + '[0m'
$script:Bold = $script:Esc + '[1m'
$script:Dim = $script:Esc + '[2m'
$script:FgBlack = $script:Esc + '[30m'
$script:FgRed = $script:Esc + '[31m'
$script:FgGreen = $script:Esc + '[32m'
$script:FgYellow = $script:Esc + '[33m'
$script:FgWhite = $script:Esc + '[97m'
$script:BgGreen = $script:Esc + '[42m'
$script:BgCyan = $script:Esc + '[46m'
$script:BgRed = $script:Esc + '[41m'
$script:ClrEol = $script:Esc + '[K'
$script:ClrLine = $script:Esc + '[2K'
# Autowrap off (a too-long line is clipped) and synchronized output (mode 2026).
$script:FrameBegin = $script:Esc + '[?2026h' + $script:Esc + '[?7l'
$script:FrameEnd = $script:Esc + '[?7h' + $script:Esc + '[?2026l'

# Columns in priority order; the first MinCols are always shown, the others only if they fit.
$script:ColHdr = @('NAME', 'STATE', 'HEALTH', 'CPU%', 'MEM%', 'MEM USAGE', 'PORTS', 'UPTIME', 'PIDS', 'IMAGE', 'NET I/O', 'BLOCK I/O')
$script:ColW = @(18, 10, 9, 7, 7, 15, 12, 7, 5, 16, 18, 18)
$script:ColAln = @('l', 'l', 'l', 'r', 'r', 'l', 'l', 'r', 'r', 'l', 'l', 'l')
$script:ColKey = @('name', 'state', 'health', 'cpu', 'mem', 'memu', 'ports', 'uptime', 'pids', 'image', 'net', 'blk')
$script:MinCols = 5
$script:MsgTtlSeconds = 5

# Footer entries in priority order: key, label. Narrow terminals show only the first ones that fit.
# I is shown only with podman: the other engines have no infra containers.
$script:FootItems = @('?', 'Help', 'q', 'Quit', '/', 'Filter', 'l', 'Log', 's', 'Shell', 'S', 'Start/Stop',
    'r', 'Restart', 'x', 'Kill', 'd', 'Del', 'p', 'Pause', 'i', 'Inspect', 'L', 'LogView',
    't', 'Groups', 'I', 'Infra', 'a', 'Stopped', 'c', 'CPU', 'm', 'MEM', 'n', 'Name')

# htop-style bar: LABEL[||||||||          12.3%], or LABEL[||||   2.3G/15.6G 12.3%] with a detail.
function Format-Meter([string]$Label, [double]$Percent, [int]$Width, [string]$Detail = '') {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $pf = $Percent.ToString('0.0', $inv)
    if ($pf -notmatch '^[0-9]+\.[0-9]$') { $pf = '0.0' }
    $p = [int][Math]::Min([double]100, [Math]::Floor([double]::Parse($pf, $inv)))
    $pctLabel = $pf + '%'
    if ($Detail) { $pctLabel = $Detail + ' ' + $pctLabel }
    $field = [Math]::Max(1, $Width - $pctLabel.Length - 1)
    $filled = [Math]::Min($field, [int][Math]::Floor($field * $p / 100))
    $color = $script:FgGreen
    if ($p -ge 80) { $color = $script:FgRed }
    elseif ($p -ge 50) { $color = $script:FgYellow }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append($script:Bold).Append($Label).Append($script:Reset)
    [void]$sb.Append($script:Dim).Append('[').Append($script:Reset)
    [void]$sb.Append($color).Append('|' * $filled).Append($script:Reset)
    [void]$sb.Append(' ' * ($field - $filled)).Append(' ')
    [void]$sb.Append($script:Bold).Append($pctLabel).Append($script:Reset)
    [void]$sb.Append($script:Dim).Append(']').Append($script:Reset)
    return $sb.ToString()
}

# At most $Width - 1 columns wide (the last column stays free). While the filter is typed it
# shows the input field.
function Format-Footer([int]$Width, [bool]$FilterEdit, [string]$Filter, [string]$PsVariant = '') {
    $sb = New-Object System.Text.StringBuilder
    if ($FilterEdit) {
        $need = [Math]::Max(1, $Width - 39)
        if ($Filter.Length -gt $need) { $Filter = $Filter.Substring(0, $need) }
        [void]$sb.Append($script:Bold).Append(' Filter: ').Append($script:Reset).Append($Filter)
        [void]$sb.Append($script:BgCyan).Append(' ').Append($script:Reset)
        [void]$sb.Append('  ').Append($script:Dim).Append('Enter: apply   ESC: cancel').Append($script:Reset)
        return $sb.ToString()
    }
    $used = 0
    for ($i = 0; $i -lt $script:FootItems.Count; $i += 2) {
        $k = $script:FootItems[$i]
        $l = $script:FootItems[$i + 1]
        if ($k -ceq 'I' -and $PsVariant -ne 'podman') { continue }
        $need = $k.Length + $l.Length + 3
        if ($used + $need -gt $Width - 1) { break }
        [void]$sb.Append($script:Bold).Append($script:FgWhite).Append($k).Append($script:Reset)
        [void]$sb.Append($script:BgCyan).Append($script:FgBlack).Append(' ').Append($l).Append(' ').Append($script:Reset).Append(' ')
        $used += $need
    }
    return $sb.ToString()
}

function Get-LoadColor([string]$Text) {
    $m = [regex]::Match($Text, '^[0-9]*')
    $hv = 0
    if ($m.Length -gt 0 -and $m.Length -lt 9) { $hv = [int]$m.Value }
    if ($hv -ge 80) { return $script:FgRed }
    if ($hv -ge 50) { return $script:FgYellow }
    return $script:FgGreen
}

function Get-CellColor([string]$Key, [string]$Value, [object]$Item) {
    switch ($Key) {
        { $_ -eq 'cpu' -or $_ -eq 'mem' } { return (Get-LoadColor $Value) }
        'state' {
            switch ($Item.State) {
                'running' { return $script:FgGreen }
                { $_ -in @('restarting', 'created', 'stopping') } { return $script:FgYellow }
                'paused' { return $script:Dim }
                # a clean exit is not an error
                'exited' { if ($Item.ExitCode -eq 0) { return $script:Dim }; return $script:FgRed }
                'dead' { return $script:FgRed }
            }
            return ''
        }
        'health' {
            switch ($Item.Health) {
                'healthy' { return $script:FgGreen }
                'unhealthy' { return $script:FgRed }
                'starting' { return $script:FgYellow }
            }
            return $script:Dim
        }
        'ports' {
            # Ports of a stopped container are configured, not open.
            if ($Item.Ports -eq '-' -or $Item.State -ne 'running') { return $script:Dim }
            return $script:FgYellow
        }
        { $_ -in @('memu', 'pids', 'net', 'blk', 'image', 'uptime') } { return $script:Dim }
    }
    return ''
}

function Get-ItemValue([object]$Item, [string]$Key) {
    switch ($Key) {
        'name' { return [string]$Item.Name }
        'state' {
            if ($Item.StateText) { return [string]$Item.StateText }
            return [string]$Item.State
        }
        'health' { return [string]$Item.Health }
        'cpu' { return [string]$Item.Cpu }
        'mem' { return [string]$Item.Mem }
        'ports' { return [string]$Item.Ports }
        'uptime' { return [string]$Item.Uptime }
        'memu' { return [string]$Item.MemUsage }
        'pids' { return [string]$Item.Pids }
        'image' { return [string]$Item.Image }
        'net' { return [string]$Item.Net }
        'blk' { return [string]$Item.Block }
    }
    return ''
}

# Line followed by clear-to-EOL unless its Visible columns are exactly the window Width. With
# autowrap off, after a character in the last column the clear would erase it; the characters
# of a wider line all land on the last column, and the clear empties it.
function Add-ClearToEnd([string]$Line, [int]$Visible, [int]$Width) {
    if ($Visible -ne $Width) { return $Line + $script:ClrEol }
    return $Line
}

# One string per screen row. Lines exactly as wide as the window carry no clear-to-EOL
# (Add-ClearToEnd): the frame is at least 40 columns wide, the window may be narrower. Updates
# $S.Offset to keep the selection in the window.
function New-Frame([hashtable]$S, [int]$Width, [int]$Height, [datetime]$Now = [datetime]::Now) {
    $cols = [Math]::Max(40, $Width)
    $visible = [Math]::Max(1, $Height - 5)
    # PgUp and PgDn move by what is on screen
    $S.PageRows = $visible
    $view = $S.View
    $rows = @($view.Rows)
    $count = $rows.Count

    $selected = [int]$S.Selected
    $offset = [int]$S.Offset
    if ($count -gt 0) {
        $selected = [Math]::Max(0, [Math]::Min($selected, $count - 1))
        if ($selected -lt $offset) { $offset = $selected }
        if ($selected -gt $offset + $visible - 1) { $offset = $selected - $visible + 1 }
        $offset = [Math]::Max(0, $offset)
    }
    else { $offset = 0 }
    $S.Offset = $offset

    $lines = New-Object System.Collections.Generic.List[string]

    $meterW = [Math]::Max(1, $cols - 6)
    $cores = [Math]::Max(1, [double]$S.Cores)
    $lines.Add((Format-Meter 'CPU ' ([double]$view.TotalCpu / $cores) $meterW))
    if ([double]$S.MemTotal -gt 0) {
        $memPct = [Math]::Min([double]100, 100 * [double]$view.TotalMemUsed / [double]$S.MemTotal)
        $memDetail = (Format-Bytes ([double]$view.TotalMemUsed)) + '/' + (Format-Bytes ([double]$S.MemTotal))
        $lines.Add((Format-Meter 'MEM ' $memPct $meterW $memDetail))
    }
    else {
        # without the total, the sum of the per-container MEM% as before
        $lines.Add((Format-Meter 'MEM ' ([Math]::Min([double]$view.TotalMem, 100)) $meterW))
    }

    # Ascending for name, descending for the metrics; reversing swaps them.
    $ascending = ($S.Sort -eq 'name') -ne [bool]$S.SortRev
    $arrow = $script:Sym.Down
    if ($ascending) { $arrow = $script:Sym.Up }

    $showMsg = $S.Msg -and (($Now - [datetime]$S.MsgTime).TotalSeconds -lt $script:MsgTtlSeconds)
    if ($showMsg) {
        $text = ' ' + [string]$S.Msg
        if ($text.Length -gt $cols - 1) { $text = $text.Substring(0, $cols - 1) }
        $lines.Add((Add-ClearToEnd ($script:FgYellow + $script:Bold + $text + $script:Reset) $text.Length $Width))
    }
    else {
        $S.Msg = ''
        $sortLabel = 'NAME'
        if ($S.Sort -eq 'cpu') { $sortLabel = 'CPU' }
        elseif ($S.Sort -eq 'mem') { $sortLabel = 'MEM' }
        $shown = [string]$view.NShown
        if ($view.NShown -ne $view.NTotal) { $shown = "$($view.NShown)/$($view.NTotal)" }
        $status = " $($S.Engine)   Containers: $shown   Sort: $sortLabel $arrow   Cores: $($S.Cores)"
        if ($S.Filter) { $status += "   Filter: $($S.Filter)" }
        if (-not $S.ShowAll) { $status += '   [active only]' }
        if ($S.Group) { $status += '   [groups]' }
        if ($S.ShowInfra -and $S.PsVariant -ceq 'podman') { $status += '   [infra]' }
        if ($status.Length -gt $cols - 1) { $status = $status.Substring(0, $cols - 1) }
        $lines.Add((Add-ClearToEnd ($script:Dim + $status + $script:Reset) $status.Length $Width))
    }

    $widths = @($script:ColW)
    $widths[0] = $view.NameWidth
    $widths[6] = $view.PortsWidth
    $widths[9] = $view.ImageWidth
    $show = 0
    $used = 1
    for ($c = 0; $c -lt $widths.Count; $c++) {
        $need = $widths[$c] + 1
        if ($c -lt $script:MinCols -or $used + $need -le $cols) { $show = $c + 1; $used += $need }
        else { break }
    }

    $hdr = New-Object System.Text.StringBuilder
    [void]$hdr.Append(' ')
    $vis = 1
    # the arrow goes on the column that decides the order: memory is sorted by MEM USAGE
    $sortCol = $S.Sort
    if ($sortCol -eq 'mem') { $sortCol = 'memu' }
    for ($c = 0; $c -lt $show; $c++) {
        if ($script:ColKey[$c] -eq $sortCol) {
            $cell = Format-Fit ($script:ColHdr[$c] + $arrow) $widths[$c] $script:ColAln[$c]
            [void]$hdr.Append($script:BgCyan).Append($cell).Append($script:BgGreen)
        }
        else { [void]$hdr.Append((Format-Fit $script:ColHdr[$c] $widths[$c] $script:ColAln[$c])) }
        $vis += $widths[$c]
        if ($c -lt $show - 1) { [void]$hdr.Append(' '); $vis++ }
    }
    if ($cols -gt $vis) { [void]$hdr.Append(' ' * ($cols - $vis)) }
    # no bold on black: Windows Terminal shows bold black as grey, unreadable on green
    $lines.Add($script:BgGreen + $script:FgBlack + $hdr.ToString() + $script:Reset)

    for ($i = 0; $i -lt $visible; $i++) {
        $idx = $offset + $i
        if ($idx -ge $count) { $lines.Add($script:ClrEol); continue }
        $row = $rows[$idx]
        $isSel = ($idx -eq $selected)

        if ($row.Kind -eq 'group') {
            $gname = [string]$row.Group
            if ($gname -eq '-') { $gname = '(no project)' }
            elseif ($gname.StartsWith('pod:', [StringComparison]::Ordinal)) { $gname = 'pod ' + $gname.Substring(4) }
            else { $gname = $gname.Substring($gname.IndexOf(':') + 1) }
            # on a narrow window the pod is cut first, then the name: the count stays
            $ell = $script:Sym.Ellipsis
            $gpre = " $($script:Sym.Group) "
            $gsuf = "  ($($row.Active)/$($row.Total) active)"
            $gtext = $gname
            $gpod = [string]$row.Pods
            if ($gpod) {
                $avail = $cols - $gpre.Length - $gsuf.Length - $gname.Length - 2
                if ($avail -ge $gpod.Length) { $gtext += "  $gpod" }
                elseif ($avail -gt $ell.Length + 4) { $gtext += '  ' + $gpod.Substring(0, $avail - $ell.Length) + $ell }
            }
            $avail = $cols - $gpre.Length - $gsuf.Length
            if ($gtext.Length -gt $avail -and $avail -gt $ell.Length) { $gtext = $gtext.Substring(0, $avail - $ell.Length) + $ell }
            $cell = Format-Fit ($gpre + $gtext + $gsuf) $cols 'l'
            if ($isSel) { $lines.Add($script:BgCyan + $script:FgBlack + $cell + $script:Reset) }
            else { $lines.Add($script:Bold + $cell + $script:Reset) }
            continue
        }

        $item = $row.Item
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append(' ')
        for ($c = 0; $c -lt $show; $c++) {
            $key = $script:ColKey[$c]
            $val = Get-ItemValue $item $key
            if ($key -eq 'name' -and $S.Group) { $val = '  ' + $val }
            $cell = Format-Fit $val $widths[$c] $script:ColAln[$c]
            if ($isSel) { [void]$sb.Append($cell) }
            else {
                $col = Get-CellColor $key $val $item
                if ($col) { [void]$sb.Append($col).Append($cell).Append($script:Reset) }
                else { [void]$sb.Append($cell) }
            }
            if ($c -lt $show - 1) { [void]$sb.Append(' ') }
        }
        if ($isSel) {
            $lines.Add($script:BgCyan + $script:FgBlack + (Format-Fit $sb.ToString() $cols 'l') + $script:Reset)
        }
        else { $lines.Add((Add-ClearToEnd $sb.ToString() $vis $Width)) }
    }

    $footer = Format-Footer $cols ([bool]$S.FilterEdit) ([string]$S.Filter) ([string]$S.PsVariant)
    $lines.Add((Add-ClearToEnd $footer $script:ColourRegex.Replace($footer, '').Length $Width))
    return $lines.ToArray()
}

# Draws the monitor: writes the lines that differ from Previous and returns the lines on screen.
function Write-Monitor([hashtable]$S, [int]$Width, [int]$Height, [string[]]$Previous, [datetime]$Now) {
    $lines = @(New-Frame $S $Width $Height $Now)
    # the frame has a minimum height; more lines than the window would scroll it
    if ($lines.Count -gt $Height) { $lines = @($lines[0..($Height - 1)]) }
    $out = Get-FrameDiff $lines $Previous
    if ($out) { [Console]::Out.Write($out) }
    return , ([string[]]$lines)
}

# Only the lines that differ from the previous frame, each placed with an absolute sequence.
function Get-FrameDiff([string[]]$Lines, [string[]]$Previous) {
    $sb = New-Object System.Text.StringBuilder
    $prev = @($Previous)
    for ($y = 0; $y -lt $Lines.Count; $y++) {
        if ($y -lt $prev.Count -and $Lines[$y] -ceq $prev[$y]) { continue }
        [void]$sb.Append($script:Esc).Append('[').Append($y + 1).Append(';1H').Append($Lines[$y])
    }
    if ($sb.Length -eq 0) { return '' }
    return $script:FrameBegin + $sb.ToString() + $script:FrameEnd
}

# ---------------- STARTUP CONFIGURATION ----------------

# Initial sort key from KONTOP_SORT (empty means name).
function Resolve-SortSetting([string]$Value) {
    if ($Value -eq '') { return 'name' }
    foreach ($key in @('name', 'cpu', 'mem')) {
        if ($Value -ieq $key) { return $key }
    }
    throw "Error: invalid KONTOP_SORT='$Value' (allowed values: name, cpu, mem)."
}

# Infra containers of podman pods at startup, from KONTOP_INFRA (empty means hide).
function Resolve-InfraSetting([string]$Value) {
    if ($Value -eq '' -or $Value -ieq 'hide') { return $false }
    if ($Value -ieq 'show') { return $true }
    throw "Error: invalid KONTOP_INFRA='$Value' (allowed values: show, hide)."
}

# Name the script was launched with, without path or extension, reduced to safe characters.
# 'run', 'version', 'help', or the error text for anything else on the command line.
function Get-CommandLineAction([string[]]$Arguments, [string]$Self = 'kontop') {
    $list = @($Arguments)
    if ($list.Count -eq 0) { return 'run' }
    if ($list.Count -eq 1 -and $list[0] -ceq '--version') { return 'version' }
    if ($list.Count -eq 1 -and ($list[0] -ceq '--help' -or $list[0] -ceq '-h')) { return 'help' }
    $bad = $list[0]
    if ($list[0] -ceq '--version' -or $list[0] -ceq '--help' -or $list[0] -ceq '-h') { $bad = $list[1] }
    return "Error: unknown option '$(ConvertTo-PrintableAscii ([string]$bad))'. Usage: $Self [--version | --help]"
}

# Lines printed by --help. The keys are in the help screen (?), not repeated here.
function Get-CommandLineHelp([string]$Self) {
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

$script:ReleasesApi = 'https://api.github.com/repos/peppepace/kontop/releases/latest'
$script:ReleasesPage = 'https://github.com/peppepace/kontop/releases/latest'

# One line about the latest release. LatestTag is '' when it could not be read.
# Only a tag like v1.2.0 is accepted, and only the rebuilt number is printed:
# nothing from the response reaches the terminal as is.
function Get-UpdateMessage([string]$Current, [string]$LatestTag) {
    $could = 'Could not check for a newer version.'
    $m = [regex]::Match($LatestTag, '^v([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})\z')
    $c = [regex]::Match($Current, '^([0-9]{1,9})\.([0-9]{1,9})\.([0-9]{1,9})\z')
    if (-not $m.Success -or -not $c.Success) { return $could }
    $latest = New-Object Version ([int]$m.Groups[1].Value), ([int]$m.Groups[2].Value), ([int]$m.Groups[3].Value)
    $mine = New-Object Version ([int]$c.Groups[1].Value), ([int]$c.Groups[2].Value), ([int]$c.Groups[3].Value)
    if ($latest -gt $mine) { return "A newer version is available: $latest - $($script:ReleasesPage)" }
    return 'This is the latest version.'
}

# Body of a GET, or an exception. HttpClient, not Invoke-RestMethod: its timeout covers
# the whole request, body included (-TimeoutSec does not limit a slow body), and the
# body is capped at 1 MB.
function Invoke-ReleaseRequest([string]$Url, [int]$TimeoutSec = 5) {
    Add-Type -AssemblyName System.Net.Http
    # Windows PowerShell 5.1 does not offer TLS 1.2 by default, and GitHub requires it
    $saved = [Net.ServicePointManager]::SecurityProtocol
    $client = New-Object System.Net.Http.HttpClient
    try {
        [Net.ServicePointManager]::SecurityProtocol = $saved -bor [Net.SecurityProtocolType]::Tls12
        $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
        $client.MaxResponseContentBufferSize = 1048576
        # GitHub refuses API requests without a User-Agent
        $client.DefaultRequestHeaders.UserAgent.ParseAdd('kontop')
        return $client.GetStringAsync($Url).GetAwaiter().GetResult()
    }
    finally {
        $client.Dispose()
        [Net.ServicePointManager]::SecurityProtocol = $saved
    }
}

# tag_name of the latest GitHub release, '' on any failure (no network, timeout, rate
# limit, odd answer). Fetch replaces the real call in the tests.
function Get-LatestReleaseTag([scriptblock]$Fetch = $null) {
    if ($null -eq $Fetch) { $Fetch = { Invoke-ReleaseRequest $script:ReleasesApi 5 | ConvertFrom-Json } }
    try {
        $release = & $Fetch
        if ($null -eq $release -or $null -eq $release.PSObject.Properties['tag_name']) { return '' }
        return [string]$release.tag_name
    }
    catch { return '' }
}

function Get-SelfName([string]$ScriptName) {
    $self = ($ScriptName -replace '^.*[\\/]', '') -replace '(?i)\.ps1$', ''
    $self = $self -replace '[^A-Za-z0-9_-]', ''
    if ($self -eq '') { $self = 'kontop' }
    return $self
}

# $Installed is the list of engines found in PATH (the caller builds it with Get-Command).
function Select-Engine([string]$Requested, [string]$ScriptName, [string[]]$Installed) {
    $found = @($Installed | Where-Object { $_ })
    if ($Requested -ne '') {
        foreach ($e in $found) {
            if ($e -ieq $Requested) { return $Requested }
        }
        throw "Error: '$Requested' not found in PATH."
    }
    # A launch name starting with 'p' (e.g. a copy called ptop) prefers podman.
    $self = Get-SelfName $ScriptName
    if ($self.StartsWith('p', [StringComparison]::OrdinalIgnoreCase)) { $preference = @('podman', 'docker') }
    else { $preference = @('docker', 'podman') }
    foreach ($p in $preference) {
        foreach ($e in $found) {
            if ($e -ieq $p) { return $p }
        }
    }
    throw "Error: neither 'podman' nor 'docker' found in PATH."
}

# CPU count and memory in bytes as the engine sees them: with Docker Desktop or podman
# machine the containers run in a VM that differs from the host. Both fields come from
# one info call (each call takes about a second); podman names them differently.
# A field that is not a positive integer falls back: host processors, memory 0.
function Get-EngineInfo([scriptblock]$Invoker) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $cores = 0
    $memTotal = [double]0
    foreach ($format in @('{{.NCPU}} {{.MemTotal}}', '{{.Host.CPUs}} {{.Host.MemTotal}}')) {
        if ($cores -gt 0 -and $memTotal -gt 0) { break }
        $r = & $Invoker @('info', '--format', $format)
        if ($r.ExitCode -ne 0 -or @($r.Out).Count -eq 0) { continue }
        $parts = @(([string]$r.Out[0]).Trim() -split '\s+')
        if ($cores -eq 0 -and $parts[0] -match '^[1-9][0-9]{0,5}$') { $cores = [int]::Parse($parts[0], $inv) }
        if ($memTotal -eq 0 -and $parts.Count -gt 1 -and $parts[1] -match '^[1-9][0-9]*$') {
            $memTotal = [double]::Parse($parts[1], $inv)
        }
    }
    if ($cores -eq 0) { $cores = [Environment]::ProcessorCount }
    return [pscustomobject]@{ Cores = $cores; MemTotal = $memTotal }
}

# The engine must answer BEFORE entering the interface: otherwise only an empty
# list would show up, with no clue why. Returns '' when ready, else the error text.
function Test-EngineReady([string]$Engine, [scriptblock]$Invoker) {
    $r = & $Invoker @('ps', '-q')
    if ($r.ExitCode -eq 0) { return '' }
    return "Error: '$Engine ps' is not responding: $(Get-LastErrorLine $r.Err)"
}

# ---------------- TERMINAL ----------------

# Saves what it changes, so Exit-Tui can put the console back as it was.
function Enter-Tui {
    $saved = @{ Done = $false; OutputEncoding = $null; InputEncoding = $null; TreatControlCAsInput = $null; CursorVisible = $null }
    try { $saved.OutputEncoding = [Console]::OutputEncoding } catch { }
    try { $saved.InputEncoding = [Console]::InputEncoding } catch { }
    try { $saved.TreatControlCAsInput = [Console]::TreatControlCAsInput } catch { }
    try { $saved.CursorVisible = [Console]::CursorVisible } catch { }
    try {
        # before the refresher starts: native output is decoded with this encoding
        $utf8 = New-Object Text.UTF8Encoding $false
        [Console]::OutputEncoding = $utf8
        [Console]::InputEncoding = $utf8
        # Ctrl+C becomes a key, so the loop can exit cleanly with 130
        [Console]::TreatControlCAsInput = $true
        [Console]::Out.Write($script:Esc + '[?1049h' + $script:Esc + '[?25l')
    }
    catch {
        Exit-Tui $saved
        throw
    }
    return $saved
}

# Every step is tried on its own: one failed restore must not block the others.
function Exit-Tui([hashtable]$Saved) {
    if ($null -eq $Saved -or $Saved.Done) { return }
    $Saved.Done = $true
    try { [Console]::Out.Write($script:Esc + '[?7h' + $script:Esc + '[?2026l' + $script:Esc + '[?25h' + $script:Esc + '[?1049l') } catch { }
    if ($null -ne $Saved.OutputEncoding) { try { [Console]::OutputEncoding = $Saved.OutputEncoding } catch { } }
    if ($null -ne $Saved.InputEncoding) { try { [Console]::InputEncoding = $Saved.InputEncoding } catch { } }
    if ($null -ne $Saved.TreatControlCAsInput) { try { [Console]::TreatControlCAsInput = $Saved.TreatControlCAsInput } catch { } }
    if ($null -ne $Saved.CursorVisible) { try { [Console]::CursorVisible = $Saved.CursorVisible } catch { } }
}

# ---------------- KEYS ----------------

function Test-InterruptKey([ConsoleKeyInfo]$Key) {
    if ($Key.KeyChar -eq [char]3) { return $true }
    # AltGr arrives as Ctrl+Alt: AltGr+C types a character on some layouts (Polish U+0107)
    $ctrl = [bool]($Key.Modifiers -band [ConsoleModifiers]::Control)
    $alt = [bool]($Key.Modifiers -band [ConsoleModifiers]::Alt)
    return ($Key.Key -eq [ConsoleKey]::C -and $ctrl -and -not $alt)
}

# Waits until a key is available or the time is over (the loops redraw or refresh meanwhile).
function Wait-KeyOrTimeout([int]$Milliseconds) {
    $tick = [Diagnostics.Stopwatch]::StartNew()
    while (-not [Console]::KeyAvailable -and $tick.ElapsedMilliseconds -lt $Milliseconds) { Start-Sleep -Milliseconds 10 }
}

# Rows of the list on screen, saved by New-Frame; 10 before the first frame.
function Get-PageRows([hashtable]$S) {
    if ([int]$S.PageRows -gt 0) { return [int]$S.PageRows }
    return 10
}

# Like bash move_to: clamped to the rows, and the selection key follows.
function Set-Selection([hashtable]$S, [int]$Index) {
    $rows = @($S.View.Rows)
    if ($rows.Count -eq 0) {
        # the key is kept, like Select-ViewRow, so the container is selected again when the rows come back
        $S.Selected = 0
        return
    }
    $S.Selected = [Math]::Max(0, [Math]::Min($Index, $rows.Count - 1))
    $S.CurKey = [string]$rows[$S.Selected].Key
}

# A different key changes the sort key, the same key reverses the direction.
function Set-Sort([hashtable]$S, [string]$Sort) {
    if ($S.Sort -ceq $Sort) { $S.SortRev = -not $S.SortRev }
    else {
        $S.Sort = $Sort
        $S.SortRev = $false
    }
    $S.NeedView = $true
}

# Applies a key to the state. Returns '' or the command the main loop must run.
# Key I: shows or hides the infra containers. Only podman has them (PsVariant comes
# from the refresher).
function Switch-Infra([hashtable]$S) {
    if ($S.PsVariant -cne 'podman') {
        $S.Msg = 'no infra containers: they exist only in podman pods'
        $S.MsgTime = [datetime]::Now
        return
    }
    $S.ShowInfra = -not $S.ShowInfra
    $S.NeedView = $true
}

function Invoke-KeyCommand([hashtable]$S, [ConsoleKeyInfo]$Key) {
    if (Test-InterruptKey $Key) { return 'interrupt' }

    # Navigation and ESC work in every mode, like the escape sequences in bash.
    switch ($Key.Key) {
        ([ConsoleKey]::UpArrow) { Set-Selection $S ($S.Selected - 1); return '' }
        ([ConsoleKey]::DownArrow) { Set-Selection $S ($S.Selected + 1); return '' }
        ([ConsoleKey]::PageUp) { Set-Selection $S ($S.Selected - (Get-PageRows $S)); return '' }
        ([ConsoleKey]::PageDown) { Set-Selection $S ($S.Selected + (Get-PageRows $S)); return '' }
        ([ConsoleKey]::Home) { Set-Selection $S 0; return '' }
        ([ConsoleKey]::End) { Set-Selection $S (@($S.View.Rows).Count - 1); return '' }
        ([ConsoleKey]::Escape) {
            if ($S.FilterEdit -or $S.Filter) {
                $S.Filter = ''
                $S.FilterEdit = $false
                $S.NeedView = $true
            }
            return ''
        }
    }

    $c = $Key.KeyChar
    if ($S.FilterEdit) {
        if ($Key.Key -eq [ConsoleKey]::Enter) { $S.FilterEdit = $false }
        elseif ($Key.Key -eq [ConsoleKey]::Backspace -or $c -eq [char]8 -or $c -eq [char]127) {
            if ($S.Filter.Length -gt 0) { $S.Filter = $S.Filter.Substring(0, $S.Filter.Length - 1) }
            $S.NeedView = $true
        }
        # a lone surrogate would leave half a character in the filter
        elseif ($c -ne [char]0 -and -not [char]::IsControl($c) -and -not [char]::IsSurrogate($c)) {
            if ($S.Filter.Length -lt 40) { $S.Filter += [string]$c }
            $S.NeedView = $true
        }
        return ''
    }

    switch -CaseSensitive ([string]$c) {
        'q' { return 'quit' }
        'j' { Set-Selection $S ($S.Selected + 1); return '' }
        'k' { Set-Selection $S ($S.Selected - 1); return '' }
        'g' { Set-Selection $S 0; return '' }
        'G' { Set-Selection $S (@($S.View.Rows).Count - 1); return '' }
        'c' { Set-Sort $S 'cpu'; return '' }
        'm' { Set-Sort $S 'mem'; return '' }
        'n' { Set-Sort $S 'name'; return '' }
        '/' { $S.FilterEdit = $true; return '' }
        'a' { $S.ShowAll = -not $S.ShowAll; $S.NeedView = $true; return '' }
        't' { $S.Group = -not $S.Group; $S.NeedView = $true; return '' }
        'I' { Switch-Infra $S; return '' }
        '?' { return 'help' }
        'h' { return 'help' }
        'l' { return 'logs' }
        'L' { return 'logview' }
        's' { return 'shell' }
        'i' { return 'inspect' }
        'S' { return 'startstop' }
        'p' { return 'pause' }
        'x' { return 'kill' }
        'd' { return 'remove' }
        'r' { return 'restart' }
    }
    return ''
}

# ---------------- HELP ----------------

function Get-HelpLines([string]$Self) {
    $b = $script:Bold
    $r = $script:Reset
    $d = $script:Dim
    return @(
        "$b $Self $($script:KontopVersion) $($script:Sym.Dash) keys$r"
        ''
        "$b Navigation$r"
        "   $($script:Sym.KeyUp) $($script:Sym.KeyDown)  k j        previous / next row"
        '   PgUp PgDn       page                  g G  Home End   top / bottom of the list'
        ''
        "$b View$r"
        '   c  m  n         sort by CPU / memory used / name; the same key again reverses the order'
        '   /               filter on name, project or pod (Enter applies, ESC cancels or clears)'
        '   a               show / hide stopped containers'
        '   t               group by compose project or pod'
        '   I               show / hide the infra containers of podman pods'
        ''
        "$b Container$r"
        '   l               live logs (q or ESC to go back)'
        '   L               logs in a viewer, to scroll and search (q to go back)'
        '   s               shell in the container    i   inspect'
        '   S               start / stop              p   pause / unpause'
        '   r               restart                   x   kill'
        '   d               remove (forced if active)'
        ''
        "$b Group (group row, with groups on)$r"
        '   S               start / stop all the containers of the group'
        '   r               restart all the containers of the group'
        ''
        '   ? h             this help                 q   quit'
        ''
        "$d Initial sort key: KONTOP_SORT=name|cpu|mem variable$r"
        "$d Infra containers at startup: KONTOP_INFRA=show|hide variable$r"
        ''
        "$d Press any key to go back...$r"
    )
}

# Returns the key that closed the help: a Ctrl+C there still quits.
function Show-Help([string]$Self) {
    $text = $script:Esc + '[2J' + $script:Esc + '[H' + ((Get-HelpLines $Self) -join "`r`n") + "`r`n"
    [Console]::Out.Write($text)
    return [Console]::ReadKey($true)
}

# ---------------- ACTIONS ----------------

# Status message when action $Label (bash labels: kill, rm, pause, log, inspect, shell)
# is asked on a group row; one place for every caller, like bash sel_container.
function Get-GroupMessage([string]$Label) {
    return "${Label}: select a container, not a group"
}

# What an action on the selected row would do, without doing it: either a Message
# (not applicable, or nothing to do when empty) or the Prompts to confirm, then
# Description + Arguments for the engine. Texts are those of the bash version.
# PsVariant: pods exist only with podman, so the '-' group message names them only there.
function Get-ActionPlan([ValidateSet('startstop', 'restart', 'pause', 'kill', 'remove')][string]$Action,
                        [object]$Row, [object[]]$Snapshot, [string]$PsVariant = '') {
    $plan = [pscustomobject]@{ Message = ''; Prompts = [string[]]@(); Description = ''; Arguments = [string[]]@() }
    if ($Row.Kind -eq 'group') {
        $project = [string]$Row.Group
        if ($Action -eq 'startstop' -or $Action -eq 'restart') {
            $label = 'start/stop'
            if ($Action -eq 'restart') { $label = 'restart' }
            if ($project -ceq '-') {
                $plan.Message = "${label}: these containers do not belong to a compose project"
                if ($PsVariant -ceq 'podman') { $plan.Message += ' or a pod' }
                return $plan
            }
            # 'stack' or 'pod', and the name, for the messages
            $kind = $project.Substring(0, $project.IndexOf(':'))
            $gname = $project.Substring($project.IndexOf(':') + 1)
            $verb = $Action
            $ids = @()
            if ($Action -eq 'restart') {
                $ids = @(Get-GroupIds $Snapshot $project 'all')
            }
            else {
                $ids = @(Get-GroupIds $Snapshot $project 'active')
                $verb = 'stop'
                if ($ids.Count -eq 0) {
                    $ids = @(Get-GroupIds $Snapshot $project 'inactive')
                    $verb = 'start'
                }
            }
            if ($ids.Count -eq 0) { return $plan }
            $what = "$($verb.Substring(0, 1).ToUpperInvariant())$($verb.Substring(1)) $kind '$gname'"
            if ($verb -eq 'stop') { $what += " ($($ids.Count) active containers)?" }
            elseif ($verb -eq 'restart') {
                # restart includes the stopped containers, like docker compose restart: say how many
                $stopped = @(Get-GroupIds $Snapshot $project 'inactive').Count
                if ($stopped -gt 0) { $what += " ($($ids.Count) containers, $stopped stopped)?" }
                else { $what += " ($($ids.Count) containers)?" }
            }
            else { $what += " ($($ids.Count) containers)?" }
            $plan.Prompts = [string[]]@($what)
            $plan.Description = "$verb $kind $gname"
            $plan.Arguments = [string[]]@(@($verb) + $ids)
            return $plan
        }
        $names = @{ kill = 'kill'; remove = 'rm'; pause = 'pause' }
        $plan.Message = Get-GroupMessage $names[$Action]
        return $plan
    }

    $name = [string]$Row.Item.Name
    $id = [string]$Row.Item.Id
    $state = [string]$Row.Item.State
    switch ($Action) {
        'startstop' {
            $verb = 'start'
            if (Test-ActiveState $state) { $verb = 'stop' }
            $plan.Prompts = [string[]]@("$($verb.Substring(0, 1).ToUpperInvariant())$($verb.Substring(1)) '$name'?")
            $plan.Description = "$verb $name"
            $plan.Arguments = [string[]]@($verb, $id)
        }
        'restart' {
            $plan.Prompts = [string[]]@("Restart '$name'?")
            $plan.Description = "restart $name"
            $plan.Arguments = [string[]]@('restart', $id)
        }
        'kill' {
            $plan.Prompts = [string[]]@("Kill '$name'?")
            $plan.Description = "kill $name"
            $plan.Arguments = [string[]]@('kill', $id)
        }
        'pause' {
            if ($state -ceq 'paused') {
                $plan.Prompts = [string[]]@("Unpause '$name'?")
                $plan.Description = "unpause $name"
                $plan.Arguments = [string[]]@('unpause', $id)
            }
            elseif ($state -ceq 'running') {
                $plan.Prompts = [string[]]@("Pause '$name'?")
                $plan.Description = "pause $name"
                $plan.Arguments = [string[]]@('pause', $id)
            }
            else { $plan.Message = "pause ${name}: the container is not running ($state)" }
        }
        'remove' {
            # 'rm' fails on an active container: a second confirmation precedes the forced removal
            if (Test-ActiveState $state) {
                $plan.Prompts = [string[]]@("Permanently remove '$name'?", "'$name' is active: force removal (kill + rm)?")
                $plan.Description = "rm -f $name"
                $plan.Arguments = [string[]]@('rm', '-f', $id)
            }
            else {
                $plan.Prompts = [string[]]@("Permanently remove '$name'?")
                $plan.Description = "rm $name"
                $plan.Arguments = [string[]]@('rm', $id)
            }
        }
    }
    return $plan
}

# Runs one engine command and returns the status message. The engine text is reduced
# to printable ASCII before it reaches the status line (CWE-150).
# Invoker: { param([string[]]$Arguments) } returning ExitCode / Err like Invoke-Engine.
function Invoke-EngineAction([string]$Description, [string[]]$Arguments, [scriptblock]$Invoker) {
    try { $r = & $Invoker $Arguments }
    catch { $r = [pscustomobject]@{ ExitCode = 1; Err = @([string]$_.Exception.Message) } }
    if ($r.ExitCode -eq 0) { return "${Description}: ok" }
    return Get-EngineFailure $Description $r
}

# "<description>: FAILED - <last error line>", reduced to printable ASCII (CWE-150).
function Get-EngineFailure([string]$Description, [object]$Result) {
    $text = Get-LastErrorLine $Result.Err
    if ($text -eq '') { $text = 'unknown error' }
    return "${Description}: FAILED $($script:Sym.Dash) $text"
}

# A coloured line on the last row of the window, in at most Width - 1 columns: the last
# column stays free, so the line never wraps and the screen does not scroll.
function Get-StatusLine([string]$Text, [string]$Colour, [int]$Width, [int]$Height) {
    $max = [Math]::Max(1, $Width - 1)
    if ($Text.Length -gt $max) { $Text = $Text.Substring(0, $max) }
    return $script:Esc + "[$Height;1H" + $Colour + $Text + $script:Reset + $script:ClrEol
}

# The window as it is now: a line written after waiting for a key uses the size of that moment.
function Get-WindowSize {
    return @{ Width = [Console]::WindowWidth; Height = [Math]::Max(1, [Console]::WindowHeight) }
}

function Write-StatusLine([string]$Text, [string]$Colour) {
    $size = Get-WindowSize
    [Console]::Out.Write((Get-StatusLine $Text $Colour $size.Width $size.Height))
}

# Only y / Y confirms; Ctrl+C quits the monitor like in bash (trap 'exit 130' INT).
# Returns 'yes', 'no' or 'interrupt'.
function Get-ConfirmationAnswer([ConsoleKeyInfo]$Key) {
    if (Test-InterruptKey $Key) { return 'interrupt' }
    if ($Key.KeyChar -ceq 'y' -or $Key.KeyChar -ceq 'Y') { return 'yes' }
    return 'no'
}

# The confirmation line " <prompt> [y/N] " in at most Width - 1 columns: the last column
# stays free, so the line never wraps. When it does not fit, the quoted name is shortened,
# since the counts and [y/N] are what the answer needs; on a very narrow window the end is cut.
function Format-Confirmation([string]$Prompt, [int]$Width) {
    $max = [Math]::Max(1, $Width - 1)
    $line = " $Prompt [y/N] "
    if ($line.Length -le $max) { return $line }
    $open = $line.IndexOf("'")
    $close = -1
    if ($open -ge 0) { $close = $line.IndexOf("'", $open + 1) }
    if ($close -gt $open + 2) {
        $name = $line.Substring($open + 1, $close - $open - 1)
        $keep = [Math]::Max(1, $name.Length - ($line.Length - $max) - 1)
        # only when it saves room: 'xy' -> 'x' plus the ellipsis is just as long
        if ($keep + 1 -lt $name.Length) {
            $line = $line.Substring(0, $open + 1) + $name.Substring(0, $keep) + $script:Sym.Ellipsis + $line.Substring($close)
        }
    }
    if ($line.Length -gt $max) { $line = $line.Substring(0, $max) }
    return $line
}

# A key if one comes within 100 ms, otherwise $null.
function Read-KeyIfAvailable {
    Wait-KeyOrTimeout 100
    if ([Console]::KeyAvailable) { return [Console]::ReadKey($true) }
    return $null
}

# Red line on the last row. While it waits for the key, a window that differs from Drawn
# (Width, Height of the frame on screen) gets the monitor drawn again by Redraw and the line
# written again at the new size; Drawn is updated, for a second confirmation of the same
# action. A resize that came just before the key of the action is drawn at the first wait.
function Read-Confirmation([string]$Prompt, [scriptblock]$Redraw, [hashtable]$Drawn) {
    $colour = $script:BgRed + $script:FgWhite + $script:Bold
    Write-StatusLine (Format-Confirmation $Prompt (Get-WindowSize).Width) $colour
    while ($true) {
        $key = Read-KeyIfAvailable
        if ($null -ne $key) { return Get-ConfirmationAnswer $key }
        $now = Get-WindowSize
        if ($now.Width -ne $Drawn.Width -or $now.Height -ne $Drawn.Height) {
            $Drawn.Width = $now.Width
            $Drawn.Height = $now.Height
            & $Redraw
            Write-StatusLine (Format-Confirmation $Prompt $now.Width) $colour
        }
    }
}

# ---------------- SHELL ----------------

# Why a shell cannot be opened on $Row (status message), or '' when it can.
# Invoker: { param([string[]]$Arguments) } returning ExitCode like Invoke-Engine.
function Get-ShellRefusal([object]$Row, [scriptblock]$Invoker) {
    if ($Row.Kind -eq 'group') { return Get-GroupMessage 'shell' }
    $name = [string]$Row.Item.Name
    $state = [string]$Row.Item.State
    if ($state -cne 'running') { return "shell ${name}: the container is not running ($state)" }
    # minimal (distroless) images have no shell
    try { $r = & $Invoker @('exec', [string]$Row.Item.Id, 'sh', '-c', 'exit 0') }
    catch { $r = [pscustomobject]@{ ExitCode = 1 } }
    if ($r.ExitCode -ne 0) { return "shell ${name}: no shell available in the container" }
    return ''
}

# Not "& engine ...": inside a function whose output is captured (exit (Start-Kontop)),
# & connects the engine to a pipe instead of the console, so the shell never shows up.
function New-ShellStartInfo([string]$EnginePath, [string]$Id) {
    if ($Id -cnotmatch $script:SafeArgumentPattern) { throw "Error: unsafe argument for the engine: $Id" }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $EnginePath
    $info.Arguments = 'exec -it ' + $Id + ' sh -c "if command -v bash >/dev/null 2>&1; then exec bash; else exec sh; fi"'
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $false
    $info.RedirectStandardOutput = $false
    $info.RedirectStandardError = $false
    $info.CreateNoWindow = $false
    return $info
}

# bash if present, otherwise sh; chosen inside the container with one exec, so leaving
# with a non-zero code does not open a second shell. The console stays attached to the
# engine (no redirection), like bash: the screen is cleared and the shell runs in place.
function Enter-ContainerShell([string]$EnginePath, [object]$Row, [hashtable]$S) {
    $message = Get-ShellRefusal $Row { param([string[]]$Arguments) Invoke-Engine $EnginePath $Arguments }
    if ($message) {
        $S.Msg = $message
        $S.MsgTime = [datetime]::Now
        return
    }
    try {
        [Console]::TreatControlCAsInput = $false
        [Console]::Out.Write($script:Esc + '[2J' + $script:Esc + '[H' + $script:Esc + '[?25h')
        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = New-ShellStartInfo $EnginePath ([string]$Row.Item.Id)
        try {
            [void]$proc.Start()
            $proc.WaitForExit()
        }
        finally { $proc.Dispose() }
    }
    finally {
        [Console]::TreatControlCAsInput = $true
        [Console]::Out.Write($script:Esc + '[?25l')
    }
}

# ---------------- TEXT VIEWER ----------------
# Built-in pager for L (logs) and i (inspect), instead of less. The text stays in memory.

$script:ColourSequence = '\x1B\[[0-9;]*m'
$script:ColourRegex = New-Object System.Text.RegularExpressions.Regex $script:ColourSequence, 'Compiled'
$script:SurrogateRegex = New-Object System.Text.RegularExpressions.Regex '[\uD800-\uDFFF]', 'Compiled'

# First line that contains Text (case-insensitive), starting after From in the given
# direction and wrapping around; -1 if there is none. Colour sequences are not text.
function Find-ViewerMatch([string[]]$Lines, [string]$Text, [int]$From, [ValidateSet(1, -1)][int]$Direction) {
    $count = $Lines.Count
    if ($count -eq 0 -or $Text -eq '') { return -1 }
    for ($i = 1; $i -le $count; $i++) {
        $index = ($From + $Direction * $i) % $count
        if ($index -lt 0) { $index += $count }
        $plain = [regex]::Replace($Lines[$index], $script:ColourSequence, '')
        if ($plain.IndexOf($Text, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $index }
    }
    return -1
}

# Cuts a line to Width visible characters. Colour sequences take no width and are
# never cut in half; a line with colours ends with a reset, so a colour left open
# does not leak into the next row. Runs of text are copied whole: a per-character
# loop is slow on PowerShell 7.
function Get-VisiblePrefix([string]$Line, [int]$Width) {
    $sb = New-Object System.Text.StringBuilder
    $visible = 0
    $pos = 0
    $hasColour = $false
    # function calls are costly in PowerShell: the common case (no surrogate pair) stays inline
    $hasPair = $script:SurrogateRegex.IsMatch($Line)
    $found = $script:ColourRegex.Matches($Line)
    $count = $found.Count
    for ($k = 0; $k -le $count; $k++) {
        $end = $Line.Length
        $m = $null
        if ($k -lt $count) { $m = $found[$k]; $end = $m.Index }
        $len = $end - $pos
        if ($len -gt 0) {
            $room = $Width - $visible
            if ($room -le 0) { break }
            if ($hasPair) {
                $take = Get-RunLength $Line $pos $len $room
                $chars = $take.Chars
                $visible += $take.Visible
            }
            else {
                $chars = [Math]::Min($len, $room)
                $visible += $chars
            }
            [void]$sb.Append($Line.Substring($pos, $chars))
            if ($chars -lt $len) { break }
        }
        if ($m) {
            [void]$sb.Append($m.Value)
            $hasColour = $true
            $pos = $end + $m.Length
        }
    }
    if ($hasColour) { [void]$sb.Append($script:Reset) }
    return $sb.ToString()
}

# How much of Line[Start .. Start+Count) fits in Room visible characters; a surrogate
# pair is one character and is never split.
function Get-RunLength([string]$Line, [int]$Start, [int]$Count, [int]$Room) {
    if ($Room -le 0) { return @{ Chars = 0; Visible = 0 } }
    $take = [Math]::Min($Count, $Room)
    $pair = $script:SurrogateRegex.Match($Line, $Start)
    if (-not $pair.Success -or $pair.Index -ge $Start + $take) {
        return @{ Chars = $take; Visible = $take }
    }
    $i = $Start
    $end = $Start + $Count
    $visible = 0
    while ($i -lt $end -and $visible -lt $Room) {
        $step = 1
        if ([char]::IsHighSurrogate($Line[$i]) -and $i + 1 -lt $end -and [char]::IsLowSurrogate($Line[$i + 1])) { $step = 2 }
        $i += $step
        $visible++
    }
    return @{ Chars = $i - $Start; Visible = $visible }
}

function Move-ViewerMatch([hashtable]$V, [string[]]$Lines, [int]$From, [int]$Direction, [int]$Body) {
    $found = Find-ViewerMatch $Lines $V.Search $From $Direction
    if ($found -lt 0) {
        $V.Match = -1
        $V.Note = 'not found'
        return
    }
    $V.Match = $found
    $V.Top = [Math]::Min($found, [Math]::Max(0, $Lines.Count - $Body))
}

# Applies a key to the viewer state V (Top, Match, Search, Editing, Edit, Note).
# Body = rows available for text. Returns 'back' or ''.
function Invoke-ViewerKey([hashtable]$V, [string[]]$Lines, [ConsoleKeyInfo]$Key, [int]$Body) {
    $maxTop = [Math]::Max(0, $Lines.Count - $Body)
    $page = [Math]::Max(1, $Body)
    $c = $Key.KeyChar
    $V.Note = ''

    if ($V.Editing) {
        if ($Key.Key -eq [ConsoleKey]::Escape) { $V.Editing = $false }
        elseif ($Key.Key -eq [ConsoleKey]::Enter) {
            $V.Editing = $false
            if ($V.Edit -ne '') {
                $V.Search = $V.Edit
                # from the line before the top, so a match on the top line counts
                Move-ViewerMatch $V $Lines ($V.Top - 1) 1 $Body
            }
        }
        elseif ($Key.Key -eq [ConsoleKey]::Backspace -or $c -eq [char]8 -or $c -eq [char]127) {
            if ($V.Edit.Length -gt 0) { $V.Edit = $V.Edit.Substring(0, $V.Edit.Length - 1) }
        }
        elseif ($c -ne [char]0 -and -not [char]::IsControl($c) -and -not [char]::IsSurrogate($c)) {
            if ($V.Edit.Length -lt 40) { $V.Edit += [string]$c }
        }
        return ''
    }

    switch ($Key.Key) {
        ([ConsoleKey]::Escape) { return 'back' }
        ([ConsoleKey]::UpArrow) { $V.Top = [Math]::Max(0, $V.Top - 1); return '' }
        ([ConsoleKey]::DownArrow) { $V.Top = [Math]::Min($maxTop, $V.Top + 1); return '' }
        ([ConsoleKey]::PageUp) { $V.Top = [Math]::Max(0, $V.Top - $page); return '' }
        ([ConsoleKey]::PageDown) { $V.Top = [Math]::Min($maxTop, $V.Top + $page); return '' }
        ([ConsoleKey]::Home) { $V.Top = 0; return '' }
        ([ConsoleKey]::End) { $V.Top = $maxTop; return '' }
    }
    switch -CaseSensitive ([string]$c) {
        'q' { return 'back' }
        'j' { $V.Top = [Math]::Min($maxTop, $V.Top + 1) }
        'k' { $V.Top = [Math]::Max(0, $V.Top - 1) }
        ' ' { $V.Top = [Math]::Min($maxTop, $V.Top + $page) }
        'g' { $V.Top = 0 }
        'G' { $V.Top = $maxTop }
        '/' {
            $V.Editing = $true
            $V.Edit = ''
        }
        'n' { Step-ViewerMatch $V $Lines 1 $Body }
        'N' { Step-ViewerMatch $V $Lines -1 $Body }
    }
    return ''
}

# n / N: from the match on screen; if the user scrolled away, from the top.
function Step-ViewerMatch([hashtable]$V, [string[]]$Lines, [int]$Direction, [int]$Body) {
    if ($V.Search -eq '') { return }
    $from = $V.Top
    if ($Direction -eq 1) { $from = $V.Top - 1 }
    if ($V.Match -ge $V.Top -and $V.Match -lt $V.Top + $Body) { $from = $V.Match }
    Move-ViewerMatch $V $Lines $from $Direction $Body
}

# One entry per terminal row: the text rows, then the status line.
function Get-ViewerFrame([string]$Title, [string[]]$Lines, [hashtable]$V, [int]$Width, [int]$Height) {
    $body = [Math]::Max(0, $Height - 1)
    $rows = New-Object System.Collections.Generic.List[string]
    for ($y = 0; $y -lt $body; $y++) {
        $index = $V.Top + $y
        $text = ''
        if ($index -lt $Lines.Count) { $text = Get-VisiblePrefix $Lines[$index] $Width }
        if ($index -eq $V.Match -and $V.Search) {
            # a colour reset inside the line would end the reverse video, so it is applied again
            $reverse = $script:Esc + '[7m'
            $text = $reverse + $script:ColourRegex.Replace($text, '$&' + $reverse) + $script:Reset
        }
        # cleared before the text: with autowrap off, a clear after a character in the
        # last column would erase that character
        $rows.Add($script:ClrLine + $text)
    }
    if ($Height -lt 1) { return $rows.ToArray() }
    # like less: the last line on screen
    $position = [Math]::Min($Lines.Count, $V.Top + $body)
    $status = " $Title  line $position/$($Lines.Count)"
    if ($V.Editing) { $status = " /$($V.Edit)" }
    elseif ($V.Note) { $status += "  /$($V.Search): $($V.Note)" }
    elseif ($V.Search -and $V.Match -ge 0) { $status += "  /$($V.Search): match at line $($V.Match + 1)" }
    elseif ($V.Search) { $status += "  /$($V.Search)" }
    # the last column stays free, as on every line written on the last row; ClrEol clears it
    $rows.Add($script:Esc + '[7m' + (Format-Fit $status ([Math]::Max(1, $Width - 1)) 'l') + $script:Reset + $script:ClrEol)
    return $rows.ToArray()
}

# Runs until q / ESC / Ctrl+C. The caller invalidates its own previous frame afterwards.
function Show-TextViewer([string]$Title, [string[]]$Lines, [bool]$StartAtEnd) {
    # a TAB would move the cursor by an unknown number of columns
    $text = [string[]]@($Lines -replace "`t", '    ')
    $V = @{ Top = 0; Match = -1; Search = ''; Editing = $false; Edit = ''; Note = '' }
    $prev = @()
    $lastW = -1
    $lastH = -1
    $dirty = $true
    $first = $true
    while ($true) {
        $size = Get-WindowSize
        $w = $size.Width
        $h = $size.Height
        $body = [Math]::Max(0, $h - 1)
        if ($first) {
            if ($StartAtEnd) { $V.Top = [Math]::Max(0, $text.Count - $body) }
            $first = $false
        }
        if ($w -ne $lastW -or $h -ne $lastH) {
            $prev = @()
            $lastW = $w
            $lastH = $h
            $dirty = $true
        }
        # a resize can leave Top past the new maximum
        $V.Top = [Math]::Min($V.Top, [Math]::Max(0, $text.Count - $body))
        if ($dirty) {
            $frame = @(Get-ViewerFrame $Title $text $V $w $h)
            $out = Get-FrameDiff $frame $prev
            if ($out) { [Console]::Out.Write($out) }
            $prev = $frame
            $dirty = $false
        }
        Wait-KeyOrTimeout 100
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            # Ctrl+C goes back to the monitor, it does not quit
            if (Test-InterruptKey $key) { return }
            if ((Invoke-ViewerKey $V $text $key $body) -eq 'back') { return }
            $dirty = $true
        }
    }
}

# Logs: both streams in arrival order, like the bash `2>&1`; inspect: the same. Returns
# the lines, or a failure message.
function Get-ViewerSource([string]$Kind, [string]$Id, [scriptblock]$Invoker) {
    $arguments = [string[]]@('inspect', $Id)
    $description = 'inspect'
    if ($Kind -eq 'logs') {
        $arguments = [string[]]@('logs', '--tail', '1000', $Id)
        $description = 'logs'
    }
    try { $r = & $Invoker $arguments }
    catch { $r = [pscustomobject]@{ ExitCode = 1; Out = @(); Err = @([string]$_.Exception.Message); All = @([string]$_.Exception.Message) } }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($l in @($r.All)) { $lines.Add((Protect-LogLine ([string]$l))) }
    if ($r.ExitCode -ne 0 -and @($r.Out).Count -eq 0) {
        return [pscustomobject]@{ Lines = [string[]]@(); Message = (Get-EngineFailure $description $r) }
    }
    return [pscustomobject]@{ Lines = $lines.ToArray(); Message = '' }
}

# ---------------- LIVE LOGS ----------------

# Child process with stdout and stderr read in blocks, without threads or events:
# one ReadAsync() stays pending per stream and Receive-ProcessLine polls it. Lines
# are split here, on "\n" only, so a lone "\r" stays in the line (Protect-LogLine
# removes it). Arguments are joined with a space, so none may contain anything that
# would need quoting; the file name is set separately and may contain spaces.
function New-LineStream([IO.Stream]$Stream) {
    $buffer = New-Object byte[] 65536
    return @{
        Stream = $Stream
        Buffer = $buffer
        Decoder = (New-Object System.Text.UTF8Encoding($false)).GetDecoder()
        Partial = New-Object System.Text.StringBuilder
        Text = New-Object System.Text.StringBuilder
        Chars = New-Object char[] ($buffer.Length + 16)
        Task = $Stream.ReadAsync($buffer, 0, $buffer.Length)
        Done = $false
    }
}

# \z, not $: "$" would also accept a trailing newline
$script:SafeArgumentPattern = '^[A-Za-z0-9_.:/\\=-]+\z'

function Start-LineProcess([string]$FileName, [string[]]$Arguments) {
    foreach ($a in $Arguments) {
        if ($a -cnotmatch $script:SafeArgumentPattern) { throw "Error: unsafe argument for the engine: $a" }
    }
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $FileName
    $info.Arguments = ($Arguments -join ' ')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = $true
    $info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $info.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $info
    [void]$proc.Start()
    # nothing is ever sent: the child sees an immediate end of input, like bash "< /dev/null"
    $proc.StandardInput.Close()
    return @{
        Process = $proc
        Out = (New-LineStream $proc.StandardOutput.BaseStream)
        Err = (New-LineStream $proc.StandardError.BaseStream)
        Ended = $false
    }
}

# Completed lines since the last call (stdout, then stderr). When nothing is ready
# it waits briefly for either stream, so a busy engine is not capped at one buffer
# per call; the time and line caps keep the key check responsive.
# A stream is finished when its read returns 0; Ended also needs the process gone.
function Receive-ProcessLine([hashtable]$Handle) {
    $lines = New-Object System.Collections.Generic.List[string]
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $progress = $true
    while ($progress -and $clock.ElapsedMilliseconds -lt 50 -and $lines.Count -lt 20000) {
        $progress = $false
        foreach ($name in @('Out', 'Err')) {
            $s = $Handle[$name]
            if ($s.Done -or -not $s.Task.IsCompleted) { continue }
            $progress = $true
            $count = 0
            try { $count = [int]$s.Task.Result } catch { $count = 0 }
            if ($count -le 0) {
                # end of stream: a last line without a newline is still a line
                if ($s.Partial.Length -gt 0) { $lines.Add($s.Partial.ToString()); [void]$s.Partial.Clear() }
                $s.Done = $true
                continue
            }
            $decoded = $s.Decoder.GetChars($s.Buffer, 0, $count, $s.Chars, 0)
            # method calls only: cmdlets such as New-Object cost more than the whole split
            $parts = $s.Text.Clear().Append($s.Chars, 0, $decoded).ToString().Split([char]10)
            $last = $parts.Length - 1
            if ($last -eq 0) { [void]$s.Partial.Append($parts[0]) }
            else {
                $lines.Add($s.Partial.ToString() + $parts[0])
                [void]$s.Partial.Clear()
                if ($last -gt 1) { $lines.AddRange([string[]]$parts[1..($last - 1)]) }
                [void]$s.Partial.Append($parts[$last])
            }
            try { $s.Task = $s.Stream.ReadAsync($s.Buffer, 0, $s.Buffer.Length) }
            catch { $s.Done = $true }
        }
        if (-not $progress) {
            $pending = New-Object System.Collections.Generic.List[System.Threading.Tasks.Task]
            foreach ($name in @('Out', 'Err')) { if (-not $Handle[$name].Done) { $pending.Add($Handle[$name].Task) } }
            if ($pending.Count -gt 0) {
                $index = -1
                # a pipe read can finish on another thread at any time: poll with a short timeout
                try { $index = [System.Threading.Tasks.Task]::WaitAny($pending.ToArray(), 5) } catch { $index = 0 }
                if ($index -ge 0) { $progress = $true }
            }
        }
    }
    if ($Handle.Out.Done -and $Handle.Err.Done -and $Handle.Process.HasExited) { $Handle.Ended = $true }
    return [string[]]$lines.ToArray()
}

# Idempotent and never throws; nothing is left running.
function Stop-LineProcess([hashtable]$Handle) {
    $proc = $Handle.Process
    if ($null -eq $proc) { return }
    try {
        if (-not $proc.HasExited) {
            # it can exit between the check and the kill
            try { $proc.Kill() } catch { }
        }
        [void]$proc.WaitForExit(2000)
    }
    catch { }
    try { $proc.Dispose() } catch { }
    $Handle.Process = $null
}

# Live follow (bash action_logs): q or ESC goes back, Ctrl+C too. The caller
# invalidates its previous frame afterwards.
function Show-LiveLogs([string]$EnginePath, [object]$Row) {
    $item = $Row.Item
    $rule = '-' * 60
    $w = [Console]::Out
    $w.Write($script:Esc + '[2J' + $script:Esc + '[H')
    $w.Write($script:Bold + (Protect-LogLine "Logs of $($item.Name) ($($item.Id)) $($script:Sym.Dash) live follow") + $script:Reset + "`r`n")
    $w.Write($script:Dim + 'q or ESC: back to the monitor   (L from the monitor: logs in a viewer, to scroll and search)' + $script:Reset + "`r`n")
    $w.Write($rule + "`r`n")
    $handle = Start-LineProcess $EnginePath ([string[]]@('logs', '-f', '--tail', '200', [string]$item.Id))
    try {
        while ($true) {
            $text = New-Object System.Text.StringBuilder
            foreach ($l in @(Receive-ProcessLine $handle)) { [void]$text.Append((Protect-LogLine $l)).Append("`r`n") }
            if ($text.Length -gt 0) { $w.Write($text.ToString()) }
            if ($handle.Ended) {
                # container stopped or removed: wait for a key
                $w.Write("`r`n" + $rule + "`r`n" + $script:Dim + 'Stream ended. Press any key to go back...' + $script:Reset)
                [void][Console]::ReadKey($true)
                return
            }
            Wait-KeyOrTimeout 100
            while ([Console]::KeyAvailable) {
                $key = [Console]::ReadKey($true)
                if (Test-InterruptKey $key) { return }
                if ($key.Key -eq [ConsoleKey]::Escape -or $key.KeyChar -ceq 'q') { return }
            }
        }
    }
    finally { Stop-LineProcess $handle }
}

# ---------------- MAIN ----------------

function Start-Kontop {
    # fail fast: a non-terminating error must not leave the loop half-working
    $ErrorActionPreference = 'Stop'
    try {
        $sort = Resolve-SortSetting ([string]$env:KONTOP_SORT)
        $showInfra = Resolve-InfraSetting ([string]$env:KONTOP_INFRA)
        $names = @('docker', 'podman')
        if ($env:CONTAINER_ENGINE) { $names += [string]$env:CONTAINER_ENGINE }
        # Application only: the refresher runspace would not see aliases or functions
        $installed = @($names | Where-Object { $null -ne (Get-Command -Name $_ -CommandType Application -ErrorAction SilentlyContinue) })
        $engine = Select-Engine ([string]$env:CONTAINER_ENGINE) $PSCommandPath ([string[]]$installed)
        # every engine call uses this path: the name is only for what the user reads
        $enginePath = Resolve-EnginePath $engine
    }
    catch {
        # KONTOP_SORT, KONTOP_INFRA and CONTAINER_ENGINE are outside text: nothing reaches the console unfiltered
        [Console]::Error.WriteLine((ConvertTo-PrintableAscii $_.Exception.Message))
        return 1
    }
    # the engine name is shown (status line, errors): filtered once, here
    $engineLabel = ConvertTo-PrintableAscii $engine
    if ([Console]::IsOutputRedirected -or [Console]::IsInputRedirected) {
        [Console]::Error.WriteLine('Error: an interactive terminal is required.')
        return 1
    }
    $invoker = { param([string[]]$Arguments) Invoke-Engine $enginePath $Arguments }
    $notReady = Test-EngineReady $engineLabel $invoker
    if ($notReady) {
        [Console]::Error.WriteLine($notReady)
        return 1
    }
    $engineInfo = Get-EngineInfo $invoker

    $S = @{
        Engine = $engineLabel; Self = (Get-SelfName $PSCommandPath); Cores = $engineInfo.Cores; MemTotal = $engineInfo.MemTotal
        View = $null; Selected = 0; Offset = 0; CurKey = ''
        Sort = $sort; SortRev = $false; Filter = ''; FilterEdit = $false
        ShowAll = $false; Group = $true; Msg = ''; MsgTime = [datetime]::MinValue; NeedView = $true
        ShowInfra = $showInfra; PsVariant = ''
    }
    $code = 0
    $failure = $null
    $saved = $null
    $refresher = $null
    try {
        $saved = Enter-Tui
        $refresher = Start-Refresher $engineLabel $enginePath
        $shared = $refresher.Shared
        # at most ~1 s, so the list is already filled at the first draw
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while ($shared.Version -eq 0 -and $wait.ElapsedMilliseconds -lt 1000) { Start-Sleep -Milliseconds 20 }

        $prev = @()
        $lastVersion = -1
        $lastError = ''
        $lastW = -1
        $lastH = -1
        $redraw = $true
        # during a confirmation: the monitor at the new size, with the data already on screen
        $redrawMonitor = {
            $size = Get-WindowSize
            [void](Write-Monitor $S $size.Width $size.Height @() ([datetime]::Now))
        }
        :main while ($true) {
            $now = [datetime]::Now
            # Version first: a snapshot read after it is at least that new
            $version = [int]$shared.Version
            # a failed round does not bump Version, so the error is read every time
            $err = [string]$shared.Error
            if ($err -and $err -cne $lastError) {
                $S.Msg = $err
                $S.MsgTime = $now
                $redraw = $true
            }
            $lastError = $err
            $size = Get-WindowSize
            $w = $size.Width
            $h = $size.Height
            if ($w -ne $lastW -or $h -ne $lastH) {
                # after a resize everything is rewritten
                $prev = @()
                $lastW = $w
                $lastH = $h
                $redraw = $true
            }
            if ($S.Msg -and ($now - $S.MsgTime).TotalSeconds -ge $script:MsgTtlSeconds) { $redraw = $true }
            if ($version -ne $lastVersion -or $S.NeedView) {
                $S.PsVariant = [string]$shared.PsVariant
                $S.View = Get-ViewRows @($shared.Snapshot) $S.Filter $S.ShowAll $S.Group $S.Sort $S.SortRev $S.ShowInfra
                $keys = [string[]]@($S.View.Rows | ForEach-Object { [string]$_.Key })
                $sel = Select-ViewRow $keys $S.CurKey $S.Selected
                $S.Selected = $sel.Selected
                $S.CurKey = $sel.CurKey
                $S.NeedView = $false
                $lastVersion = $version
                $redraw = $true
            }
            if ($redraw) {
                $prev = Write-Monitor $S $w $h $prev $now
                $redraw = $false
            }

            # up to 100 ms for a key, then every queued key before the next draw (keys held down)
            Wait-KeyOrTimeout 100
            while ([Console]::KeyAvailable) {
                $cmd = Invoke-KeyCommand $S ([Console]::ReadKey($true))
                $redraw = $true
                switch ($cmd) {
                    '' { }
                    'quit' { $code = 0; break main }
                    'interrupt' { $code = 130; break main }
                    'help' {
                        $k = Show-Help $S.Self
                        if (Test-InterruptKey $k) { $code = 130; break main }
                        # the help used the screen: every line is rewritten
                        $prev = @()
                    }
                    { $_ -in 'startstop', 'restart', 'pause', 'kill', 'remove' } {
                        $rows = @($S.View.Rows)
                        if ($rows.Count -eq 0) { break }
                        $plan = Get-ActionPlan $cmd $rows[$S.Selected] @($shared.Snapshot) ([string]$shared.PsVariant)
                        if ($plan.Message) {
                            $S.Msg = $plan.Message
                            $S.MsgTime = [datetime]::Now
                            break
                        }
                        $confirmed = $plan.Prompts.Count -gt 0
                        # the size of the frame on screen, kept up to date by the confirmations
                        $drawn = @{ Width = $lastW; Height = $lastH }
                        foreach ($q in $plan.Prompts) {
                            $answer = Read-Confirmation $q $redrawMonitor $drawn
                            if ($answer -eq 'interrupt') { $code = 130; break main }
                            if ($answer -ne 'yes') { $confirmed = $false; break }
                        }
                        if ($confirmed) {
                            Write-StatusLine " $($plan.Description): in progress$($script:Sym.Ellipsis) " ($script:BgCyan + $script:FgBlack)
                            $S.Msg = Invoke-EngineAction $plan.Description $plan.Arguments $invoker
                            $S.MsgTime = [datetime]::Now
                            # the refresher bumps Version, which re-reads the view; no extra fast-refresh state is needed
                            Request-Refresh $refresher
                        }
                        # the prompt or the progress line used the last row
                        $prev = @()
                    }
                    { $_ -in 'logview', 'inspect' } {
                        $rows = @($S.View.Rows)
                        if ($rows.Count -eq 0) { break }
                        $label = 'inspect'
                        $kind = 'inspect'
                        if ($cmd -eq 'logview') { $label = 'log'; $kind = 'logs' }
                        if ($rows[$S.Selected].Kind -eq 'group') {
                            $S.Msg = Get-GroupMessage $label
                            $S.MsgTime = [datetime]::Now
                            break
                        }
                        $item = $rows[$S.Selected].Item
                        Write-StatusLine " ${kind}: loading$($script:Sym.Ellipsis) " ($script:BgCyan + $script:FgBlack)
                        $source = Get-ViewerSource $kind ([string]$item.Id) $invoker
                        if ($source.Message) {
                            $S.Msg = $source.Message
                            $S.MsgTime = [datetime]::Now
                        }
                        else { Show-TextViewer ([string]$item.Name) $source.Lines ($cmd -eq 'logview') }
                        # the viewer used the whole screen
                        $prev = @()
                    }
                    'logs' {
                        $rows = @($S.View.Rows)
                        if ($rows.Count -eq 0) { break }
                        if ($rows[$S.Selected].Kind -eq 'group') {
                            $S.Msg = Get-GroupMessage 'log'
                            $S.MsgTime = [datetime]::Now
                            break
                        }
                        try { Show-LiveLogs $enginePath $rows[$S.Selected] }
                        catch {
                            $S.Msg = Get-EngineFailure 'logs' ([pscustomobject]@{ Err = @($_.Exception.Message) })
                            $S.MsgTime = [datetime]::Now
                        }
                        # the log screen used the whole screen
                        $prev = @()
                    }
                    'shell' {
                        $rows = @($S.View.Rows)
                        if ($rows.Count -eq 0) { break }
                        try { Enter-ContainerShell $enginePath $rows[$S.Selected] $S }
                        catch {
                            $S.Msg = Get-EngineFailure 'shell' ([pscustomobject]@{ Err = @($_.Exception.Message) })
                            $S.MsgTime = [datetime]::Now
                        }
                        # the shell used the whole screen
                        $prev = @()
                    }
                }
                # The screen was used (help, viewer, logs, shell, a prompt or the progress
                # line): the monitor is drawn before the next queued key, which stays in the
                # console buffer. Outside the switch, break leaves the while.
                if ($prev.Count -eq 0) { break }
            }
        }
    }
    catch { $failure = $_ }
    finally {
        # terminal first, like bash: stopping the refresher can wait for an engine round (1-2 s)
        Exit-Tui $saved
        Stop-Refresher $refresher
    }
    if ($null -ne $failure) {
        # written after the restore, so it lands on the normal screen
        $text = ConvertTo-PrintableAscii $failure.Exception.Message
        if (-not $text.StartsWith('Error: ', [StringComparison]::Ordinal)) { $text = 'Error: ' + $text }
        [Console]::Error.WriteLine($text)
        return 1
    }
    return $code
}

if ($MyInvocation.InvocationName -ne '.') {
    $self = Get-SelfName $PSCommandPath
    $action = Get-CommandLineAction $args $self
    if ($action -eq 'version') {
        [Console]::Out.WriteLine("$self $($script:KontopVersion)")
        # on stderr: a script reading the version still gets only the version
        [Console]::Error.WriteLine((Get-UpdateMessage $script:KontopVersion (Get-LatestReleaseTag)))
        exit 0
    }
    if ($action -eq 'help') {
        foreach ($line in (Get-CommandLineHelp $self)) { [Console]::Out.WriteLine($line) }
        exit 0
    }
    if ($action -ne 'run') {
        [Console]::Error.WriteLine($action)
        exit 2
    }
    exit (Start-Kontop)
}
