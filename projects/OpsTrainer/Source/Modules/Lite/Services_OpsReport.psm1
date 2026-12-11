# Services_OpsReport.psm1   (LITE TIER)
#
# Turns the latest discovery run of a technology into ONE readable page (RTF):
# a bold title per section with what it is and why it matters, then the data -
# listed in full, or as counts / breakdowns for the big categories (users,
# computers, devices, machines). Config\ReportSections.json decides which.
# Every page says where the data came from: DISCOVERED (when, which computer)
# or ENTERED MANUALLY (your notes), and what changed since the previous run.
#
#   New-OpsPlatformReport -App -Code AD|CM|CTX|VC [-EnvKey]   -> RTF text
#   Get-OpsCsvRows -Path                                      -> rows ('None found' = none)

$script:OpsCatalog = $null

function Get-OpsReportCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Platform)
    if (-not $script:OpsCatalog) {
        $script:OpsCatalog = @{}
        try { $j = Read-OpsJson -Path (Join-Path ([string]$App.BuiltInDir) 'ReportSections.json'); foreach ($p in 'AD', 'SCCM', 'Citrix', 'vCenter') { $script:OpsCatalog[$p] = @($j.$p) } } catch { }
    }
    return @($script:OpsCatalog[$Platform])
}

function Get-OpsCsvRows {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    $rows = @(Import-Csv -LiteralPath $Path)
    if ($rows.Count -eq 1 -and $rows[0].PSObject.Properties['Result'] -and [string]$rows[0].Result -eq 'None found') { return @() }
    return $rows
}

function Find-OpsCatalogEntry {
    [CmdletBinding()]
    param($Catalog, [string]$Name)
    for ($i = 0; $i -lt @($Catalog).Count; $i++) { if ($Name -like [string]$Catalog[$i].File) { return [pscustomobject]@{ Entry = $Catalog[$i]; Order = $i } } }
    return [pscustomobject]@{ Entry = $null; Order = 9999 }
}

function Format-OpsCell {
    param($Value, [int]$Max = 60)
    $t = ([string]$Value -replace '\s+', ' ').Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max - 3) + '...' }
    return $t
}

function Get-OpsTableLines {
    # Rows -> aligned text lines (header, rule, rows).
    [CmdletBinding()]
    param([object[]]$Rows, [string[]]$Columns, [int]$MaxWidth = 42)
    $w = @{}
    foreach ($c in $Columns) { $w[$c] = [Math]::Min($MaxWidth, $c.Length) }
    $cells = foreach ($r in $Rows) {
        $line = @{}
        foreach ($c in $Columns) { $v = Format-OpsCell $r.$c $MaxWidth; $line[$c] = $v; if ($v.Length -gt $w[$c]) { $w[$c] = $v.Length } }
        $line
    }
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add((($Columns | ForEach-Object { $_.PadRight($w[$_]) }) -join '   ').TrimEnd())
    $out.Add((($Columns | ForEach-Object { '-' * $w[$_] }) -join '   '))
    foreach ($l in @($cells)) { $out.Add((($Columns | ForEach-Object { ([string]$l[$_]).PadRight($w[$_]) }) -join '   ').TrimEnd()) }
    return $out.ToArray()
}

function Add-OpsReportRows {
    # Few columns: an aligned table. Many columns: one short card per row.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Doc, [object[]]$Rows, [int]$Cap = 3000)
    if (-not $Rows.Count) { return }
    $cols = @($Rows[0].PSObject.Properties | ForEach-Object { $_.Name })
    $show = @($Rows | Select-Object -First $Cap)
    if ($cols.Count -le 5) { $doc.Mono((Get-OpsTableLines -Rows $show -Columns $cols)) }
    else {
        foreach ($r in $show) {
            $title = Format-OpsCell $r.($cols[0]) 90
            $bits = foreach ($c in $cols[1..($cols.Count - 1)]) { $v = Format-OpsCell $r.$c 70; if ($v -ne '') { "${c}: $v" } }
            $doc.Card($(if ($title) { $title } else { '(no name)' }), (@($bits) -join '   |   '))
        }
    }
    if ($Rows.Count -gt $Cap) { $doc.Note("... and $($Rows.Count - $Cap) more rows - the full list is in the file (Open folder).", 2) }
}

function Add-OpsReportSummary {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Doc, [object[]]$Rows, $Entry)
    $n = $Rows.Count
    $doc.Label('Total', ('{0:N0}' -f $n))
    foreach ($w in @($Entry.CountWhere)) {
        if (-not $w) { continue }
        $c = @($Rows | Where-Object { [string]$_.($w.Column) -eq [string]$w.Equals }).Count
        $doc.Label('Of these', ('{0:N0} {1}' -f $c, [string]$w.Label))
    }
    foreach ($g in @($Entry.GroupBy)) {
        if (-not $g) { continue }
        $groups = @($Rows | Group-Object -Property $g | Sort-Object -Property Count -Descending)
        $lines = @(foreach ($x in ($groups | Select-Object -First 15)) { '{0,8:N0}   {1}' -f $x.Count, $(if ([string]$x.Name) { [string]$x.Name } else { '(blank)' }) })
        if ($groups.Count -gt 15) { $lines += ('{0,8:N0}   ({1} other values)' -f (@($groups | Select-Object -Skip 15 | Measure-Object -Property Count -Sum).Sum), ($groups.Count - 15)) }
        $doc.H3("By $g")
        $doc.Mono($lines)
    }
    $max = 0; if ($Entry.PSObject.Properties['ListIfAtMost']) { $max = [int]$Entry.ListIfAtMost }
    if ($max -gt 0 -and $n -le $max) { $doc.H3('The list'); Add-OpsReportRows -Doc $doc -Rows $Rows }
    elseif ($max -gt 0) { $doc.Note("Too many to list here ($n) - the full list is in the file (Open folder).", 2) }
}

function Get-OpsFileChange {
    # Rows added / removed compared with the same file in an earlier run. $null when not comparable.
    [CmdletBinding()]
    param([string]$File, [string]$Previous)
    if (-not $Previous -or -not (Test-Path -LiteralPath $Previous)) { return $null }
    $new = @(Get-Content -LiteralPath $File -Encoding UTF8 | Select-Object -Skip 1)
    $old = @(Get-Content -LiteralPath $Previous -Encoding UTF8 | Select-Object -Skip 1)
    $os = New-Object 'System.Collections.Generic.HashSet[string]'; foreach ($l in $old) { [void]$os.Add($l) }
    $ns = New-Object 'System.Collections.Generic.HashSet[string]'; foreach ($l in $new) { [void]$ns.Add($l) }
    return [pscustomobject]@{ Added = @($new | Where-Object { -not $os.Contains($_) }).Count; Removed = @($old | Where-Object { -not $ns.Contains($_) }).Count }
}

function Get-OpsFolderLabel {
    param([string]$Platform, [string]$Folder)
    switch ($Platform) { 'AD' { "Domain: $Folder" } 'SCCM' { "Site: $Folder" } 'vCenter' { "vCenter: $Folder" } default { $Folder } }
}

function New-OpsPlatformReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Code, [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    [void](Get-OpsGlossary -App $App)
    $tech = Get-OpsTech -Code $Code
    $doc = New-OpsRtf -Accent (Get-OpsAccent $Code)
    $doc.H1("$($tech.Tab)  -  $EnvKey")

    $run = Get-OpsLatestRun -App $App -Platform $tech.Platform -EnvKey $EnvKey
    if ($run) {
        $i = $run.Info
        $when = Format-OpsLocalTime $(if ($i) { [string]$i.StartedUtc } else { '' })
        if (-not $when) { $when = $run.Name }
        if ($i -and [string]$i.Computer -eq '(imported)') { $doc.Note("DISCOVERED  -  made on another computer, imported $when", 5) }
        else { $doc.Note("DISCOVERED  -  $when on $(if ($i) { $i.Computer } else { '?' }) by $(if ($i) { $i.Script } else { 'the discovery script' })", 5) }
        if ($i -and [string]$i.Result -and [string]$i.Result -ne 'Completed' -and [string]$i.Result -notlike 'Imported*') { $doc.Note("Result: $($i.Result)", 6) }
        if ($run.Previous) { $doc.Note("Changes are compared with the previous run ($($run.Previous.Name)). $($run.Count) run(s) kept.", 2) }
    }

    $notes = @(Get-OpsNotes -App $App -Code $Code -EnvKey $EnvKey)
    if ($notes.Count) {
        $doc.H2('My notes')
        $doc.Note('ENTERED MANUALLY', 6)
        foreach ($n in $notes) { $doc.H3((Format-OpsLocalTime ([string]$n.CreatedUtc))); $doc.P([string]$n.Text) }
    }

    if (-not $run) {
        $doc.H2('Nothing discovered yet')
        $doc.P('Fill in the settings above, check the readiness line, then press Run discovery. The results appear here as one readable page. You can also add notes of your own at any time.')
        return $doc.Text()
    }

    $log = Join-Path $run.Path 'run.log'
    if (Test-Path -LiteralPath $log) {
        $bad = @(Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_ -match '^(ERROR|WARNING):' } | Select-Object -First 30)
        if ($bad.Count) {
            $doc.H2('Problems during the run')
            $doc.Muted('These parts could not be collected (missing tools or rights on the computer that ran it). The rest of the page is still good.')
            $doc.Mono(@($bad | ForEach-Object { Format-OpsCell $_ 160 }))
        }
    }

    $catalog = Get-OpsReportCatalog -App $App -Platform $tech.Platform
    $files = @(Get-ChildItem -LiteralPath $run.Path -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.csv', '.txt' -and $_.Name -notlike 'transcript_*' })
    $html = @(Get-ChildItem -LiteralPath $run.Path -Recurse -File -Filter *.html -ErrorAction SilentlyContinue)
    $byDir = $files | Group-Object -Property { $_.DirectoryName.Substring($run.Path.Length).TrimStart('\') } | Sort-Object -Property @{ Expression = { $_.Name -ne '' } }, Name
    foreach ($grp in $byDir) {
        if ($grp.Name) { $doc.H1((Get-OpsFolderLabel $tech.Platform $grp.Name)) }
        $ordered = $grp.Group | ForEach-Object { $f = $_; $c = Find-OpsCatalogEntry -Catalog $catalog -Name $f.BaseName; [pscustomobject]@{ File = $f; Entry = $c.Entry; Order = $c.Order } } | Sort-Object -Property Order, @{ Expression = { $_.File.Name } }
        foreach ($x in $ordered) {
            $f = $x.File; $e = $x.Entry
            $title = $(if ($e) { [string]$e.Title } else { ($f.BaseName -replace '_', ' ') })
            $doc.H2($title)
            if ($e -and $e.What) { $doc.Muted("What it is: $($e.What)") }
            if ($e -and $e.Why) { $doc.Muted("Why it matters: $($e.Why)") }
            if ($run.Previous -and $f.Extension -eq '.csv') {
                $ch = Get-OpsFileChange -File $f.FullName -Previous (Join-Path $run.Previous.Path $f.FullName.Substring($run.Path.Length).TrimStart('\'))
                if ($ch -and ($ch.Added + $ch.Removed) -gt 0) { $doc.Note("Changed since the previous run: $($ch.Added) row(s) added, $($ch.Removed) removed", 6) }
                elseif ($ch) { $doc.Note('Same as the previous run', 2) }
            }
            try {
                if ($f.Extension -eq '.txt') {
                    $lines = @(Get-Content -LiteralPath $f.FullName -ErrorAction Stop | Where-Object { $_.Trim() -ne '' })
                    if (-not $lines.Count) { $doc.P('Empty - nothing was reported (for the dcdiag check that means healthy).') }
                    else {
                        $doc.Mono(@($lines | Select-Object -First 300 | ForEach-Object { Format-OpsCell $_ 170 }))
                        if ($lines.Count -gt 300) { $doc.Note("... $($lines.Count - 300) more lines in the file.", 2) }
                    }
                    continue
                }
                $rows = @(Get-OpsCsvRows -Path $f.FullName)
                if (-not $rows.Count) { $doc.P('Nothing found.'); continue }
                if ($e -and [string]$e.Mode -eq 'Summary') { Add-OpsReportSummary -Doc $doc -Rows $rows -Entry $e }
                else { Add-OpsReportRows -Doc $doc -Rows $rows }
            }
            catch { $doc.Note("Could not read $($f.Name): $($_.Exception.Message)", 7) }
        }
    }
    if ($html.Count) {
        $doc.H2('Reports to open in the browser')
        foreach ($h in $html) { $doc.Bullet("$($h.Name) - open it with Open folder.") }
    }
    return $doc.Text()
}
