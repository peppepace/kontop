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
    $v = ($Text.TrimEnd('%') -replace ',', '.') -replace '[^0-9.]', ''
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

function Start-Kontop {
    return 0
}

if ($MyInvocation.InvocationName -ne '.') { exit (Start-Kontop) }
