# PSScriptAnalyzer settings for kontop.ps1, used by the CI:
#   Invoke-ScriptAnalyzer -Path kontop.ps1 -Settings .github/PSScriptAnalyzerSettings.psd1
# Any warning, error or syntax error (ParseError) fails the CI. The rules below
# are style rules that do not fit an interactive console tool.
@{
    Severity     = @('Error', 'Warning', 'ParseError')
    ExcludeRules = @(
        # The empty catch blocks are deliberate: they wrap console settings that
        # are saved and put back, a process that may have ended already, and
        # disposals. A failure there leaves nothing to do or to report.
        'PSAvoidUsingEmptyCatchBlock',
        # Triggered by verbs such as Set- and Stop- in the function names, but
        # -WhatIf and -Confirm have no meaning inside an interactive monitor.
        'PSUseShouldProcessForStateChangingFunctions',
        # Plural nouns such as ConvertTo-Bytes and Get-ViewRows name what the
        # functions handle or return; renaming them would change the names the
        # tests use, for nothing.
        'PSUseSingularNouns',
        # Positional parameters are the style of the whole file (information only).
        'PSAvoidUsingPositionalParameters'
    )
}
