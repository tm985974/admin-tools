# Services_OpsGlossary.psm1   (LITE TIER)
#
# Hover help for technical terms. Config\Glossary.json lists each term with
# what it stands for, what it is and why it matters. Any text box / rich text
# box registered with Register-OpsGlossaryHover shows that as a tooltip when
# the mouse rests on a term; grid cells get it as their cell tooltip.
#
#   Get-OpsGlossary -App                  -> @{ Entries; Index (lower-case word -> entry); Rx (2 regexes) }
#   Find-OpsGlossaryTerms -Text           -> matches: @{ Index; Length; Entry }  (longest wins, no overlaps)
#   Format-OpsGlossaryTip -Entry          -> @{ Title; Text }
#   Get-OpsGlossaryTipText -Text          -> one tooltip text for every term in a short text (grid cells)
#   Register-OpsGlossaryHover -Control -App

$script:OpsGloss = $null

function Get-OpsGlossary {
    [CmdletBinding()]
    param($App)
    if ($script:OpsGloss) { return $script:OpsGloss }
    $entries = @()
    try { if ($App) { $j = Read-OpsJson -Path (Join-Path ([string]$App.BuiltInDir) 'Glossary.json'); if ($j) { $entries = @($j.Terms | Where-Object { $_.Term }) } } } catch { }
    $index = @{}
    $exact = New-Object System.Collections.Generic.List[string]     # acronyms: case-sensitive (DR is not "dr")
    $loose = New-Object System.Collections.Generic.List[string]     # words: any case
    foreach ($e in $entries) {
        foreach ($w in @([string]$e.Term) + @($e.Also | ForEach-Object { [string]$_ })) {
            if (-not $w) { continue }
            $k = $w.ToLowerInvariant()
            if (-not $index.ContainsKey($k)) { $index[$k] = $e }
            $pat = ([regex]::Escape($w)) -replace '\\ ', '\s+'
            if ($w -cmatch '^[A-Z0-9][A-Z0-9-]{1,6}$') { $exact.Add($pat) } else { $loose.Add($pat) }
        }
    }
    $mk = {
        param($list, $opt)
        if ($list.Count -eq 0) { return $null }
        $alt = (@($list) | Sort-Object -Property Length -Descending) -join '|'
        return New-Object System.Text.RegularExpressions.Regex("(?<![A-Za-z0-9_])(?:$alt)(?:s|es)?(?![A-Za-z0-9_])", $opt)
    }
    $rx = @(
        (& $mk $exact ([System.Text.RegularExpressions.RegexOptions]::Compiled)),
        (& $mk $loose ([System.Text.RegularExpressions.RegexOptions]::Compiled -bor [System.Text.RegularExpressions.RegexOptions]::IgnoreCase))
    ) | Where-Object { $_ }
    $script:OpsGloss = @{ Entries = $entries; Index = $index; Rx = @($rx) }
    return $script:OpsGloss
}

function Resolve-OpsGlossaryWord {
    # The entry for a matched word (also its plural).
    [CmdletBinding()]
    param([string]$Word)
    $g = $script:OpsGloss
    if (-not $g) { return $null }
    $k = ($Word -replace '\s+', ' ').ToLowerInvariant()
    if ($g.Index.ContainsKey($k)) { return $g.Index[$k] }
    if ($k.EndsWith('es') -and $g.Index.ContainsKey($k.Substring(0, $k.Length - 2))) { return $g.Index[$k.Substring(0, $k.Length - 2)] }
    if ($k.EndsWith('s') -and $g.Index.ContainsKey($k.Substring(0, $k.Length - 1))) { return $g.Index[$k.Substring(0, $k.Length - 1)] }
    return $null
}

function Find-OpsGlossaryTerms {
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Text)
    $g = $script:OpsGloss
    if (-not $g -or -not $Text) { return @() }
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($rx in $g.Rx) {
        foreach ($m in $rx.Matches($Text)) {
            $e = Resolve-OpsGlossaryWord $m.Value
            if ($e) { $all.Add([pscustomobject]@{ Index = $m.Index; Length = $m.Length; Entry = $e }) }
        }
    }
    $out = New-Object System.Collections.Generic.List[object]
    $end = -1
    foreach ($m in ($all | Sort-Object -Property @{ Expression = 'Index' }, @{ Expression = 'Length'; Descending = $true })) {
        if ($m.Index -lt $end) { continue }
        $out.Add($m); $end = $m.Index + $m.Length
    }
    return $out.ToArray()
}

function Format-OpsGlossaryTip {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Entry)
    $title = [string]$Entry.Term
    if ($Entry.StandsFor -and [string]$Entry.StandsFor -ne $title) { $title += '  =  ' + [string]$Entry.StandsFor }
    $t = [string]$Entry.What
    if ($Entry.Why) { $t += "`r`n`r`nWhy it matters: " + [string]$Entry.Why }
    return @{ Title = $title; Text = $t }
}

function Get-OpsGlossaryTipText {
    # One tooltip for every term in a short text (a grid cell). '' when none.
    [CmdletBinding()]
    param([AllowEmptyString()] [string]$Text, [int]$Max = 3)
    $seen = @{}; $parts = @()
    foreach ($m in (Find-OpsGlossaryTerms -Text $Text)) {
        $k = [string]$m.Entry.Term
        if ($seen.ContainsKey($k)) { continue }
        $seen[$k] = $true
        $tip = Format-OpsGlossaryTip -Entry $m.Entry
        $parts += ($tip.Title + "`r`n" + $tip.Text)
        if ($parts.Count -ge $Max) { break }
    }
    return ($parts -join "`r`n`r`n")
}

function Register-OpsGlossaryHover {
    # Shows the glossary tooltip when the mouse rests on a term in a TextBox / RichTextBox.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [System.Windows.Forms.TextBoxBase]$Control, $App)
    [void](Get-OpsGlossary -App $App)
    if (-not $script:OpsGlossTip) {
        $script:OpsGlossTip = New-Object System.Windows.Forms.ToolTip
        $script:OpsGlossTip.AutoPopDelay = 30000; $script:OpsGlossTip.InitialDelay = 300; $script:OpsGlossTip.ReshowDelay = 100
        $script:OpsGlossTip.ToolTipIcon = 'Info'
    }
    $tip = $script:OpsGlossTip
    $st = @{ Text = $null; Key = '' }
    $find = ${function:Find-OpsGlossaryTerms}
    $fmt = ${function:Format-OpsGlossaryTip}
    $Control.Add_TextChanged({ $st.Text = $null }.GetNewClosure())
    $Control.Add_MouseLeave({ if ($st.Key) { $st.Key = ''; $tip.Hide($Control) } }.GetNewClosure())
    $Control.Add_MouseMove({
        param($s, $e)
        try {
            if ($null -eq $st.Text) { $st.Text = [string]$Control.Text }
            $text = $st.Text
            $hit = $null
            if ($text.Length -gt 0) {
                $idx = $Control.GetCharIndexFromPosition($e.Location)
                $p = $Control.GetPositionFromCharIndex($idx)
                if ([Math]::Abs($p.X - $e.X) -lt 24 -and [Math]::Abs($p.Y - $e.Y) -lt 24 -and $idx -lt $text.Length) {
                    $ls = $text.LastIndexOf("`n", [Math]::Max(0, $idx - 1)); if ($idx -eq 0) { $ls = -1 }
                    $ls = $ls + 1
                    $le = $text.IndexOf("`n", $idx); if ($le -lt 0) { $le = $text.Length }
                    if ($le -gt $ls) {
                        $line = $text.Substring($ls, $le - $ls)
                        foreach ($m in (& $find -Text $line)) {
                            if ($idx - $ls -ge $m.Index -and $idx - $ls -lt $m.Index + $m.Length) { $hit = $m; break }
                        }
                    }
                }
            }
            if (-not $hit) { if ($st.Key) { $st.Key = ''; $tip.Hide($Control) }; return }
            $key = [string]$hit.Entry.Term
            if ($key -eq $st.Key) { return }
            $st.Key = $key
            $t = & $fmt -Entry $hit.Entry
            $tip.ToolTipTitle = $t.Title
            $tip.Show($t.Text, $Control, $e.X + 14, $e.Y + 20, 30000)
        } catch { }
    }.GetNewClosure())
}
