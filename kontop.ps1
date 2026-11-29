#
# kontop.ps1 - interactive container monitor, htop style, for docker and podman.
# PowerShell port of kontop (Windows PowerShell 5.1 and PowerShell 7).
#
# Copyright (c) 2026 Giuseppe Pace - MIT License (see LICENSE).
# Written with the assistance of Claude (Anthropic).
#
# This file must stay pure ASCII: Windows PowerShell 5.1 reads scripts without
# a BOM as ANSI, so non-ASCII symbols are built from code points below.

$script:Sym = @{
    Up       = [string][char]0x25B2
    Down     = [string][char]0x25BC
    Group    = [string][char]0x25BE
    Arrow    = [string][char]0x2192
    Dash     = [string][char]0x2014
    Ellipsis = [string][char]0x2026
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

# The compose project label ends up in a column: only a safe alphabet is kept.
function ConvertTo-SafeProject([string]$Label) {
    $p = $Label -replace '[^A-Za-z0-9_.-]', '_'
    if ($p -eq '') { return '-' }
    return $p
}

# Keeps only U+0020-U+007E (for text such as engine error messages).
function ConvertTo-PrintableAscii([string]$Text) {
    return $Text -replace '[^\x20-\x7E]', ''
}

# Filter for log lines shown live. Only colours (ESC[...m) are kept; every other
# ESC, the C0 controls (tab kept), DEL and the C1 controls are removed (CWE-150).
# One pass, no replacement text: a removal can never compose a new sequence, and
# the time stays linear on a crafted line (CWE-407). Must not read $script: variables.
function Protect-LogLine([string]$Line) {
    return [regex]::Replace($Line, '(\x1B\[[0-9;]*m)|[\x00-\x08\x0B-\x1F\x7F-\x9F]', '$1')
}

function Start-Kontop {
    return 0
}

if ($MyInvocation.InvocationName -ne '.') { exit (Start-Kontop) }
