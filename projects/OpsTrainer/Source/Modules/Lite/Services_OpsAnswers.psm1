# Services_OpsAnswers.psm1   (LITE TIER)
#
# Answers questions from the latest discovery runs. A question with "Auto" in
# Config\Questions.json has a rule here that reads the run's CSVs and returns
# the answer plus where it came from. Your own answers always win: a question
# you answered by hand keeps your answer; what discovery found is kept beside
# it as "Suggested" so you can see when the two disagree.
#
#   Update-OpsAutoAnswers -App [-EnvKey]  -> how many answers were filled / refreshed

function Get-OpsRunCsv {
    # Rows of <Name>.csv anywhere in a run folder (all sub folders). For AD the
    # domain's own folder wins when the run covered several domains.
    [CmdletBinding()]
    param($Run, [Parameter(Mandatory)] [string]$Name, [string]$Prefer = '')
    if (-not $Run) { return @() }
    $files = @(Get-ChildItem -LiteralPath $Run.Path -Recurse -File -Filter "$Name.csv" -ErrorAction SilentlyContinue)
    if ($Prefer) { $mine = @($files | Where-Object { $_.Directory.Name -ieq $Prefer }); if ($mine.Count) { $files = $mine } }
    $rows = foreach ($f in $files) { Get-OpsCsvRows -Path $f.FullName }
    return @($rows)
}

function New-OpsAuto {
    param([string]$Answer, [string]$File, $Run, [string]$Detail = '')
    if (-not $Answer) { return $null }
    $when = Format-OpsLocalTime $(if ($Run.Info) { [string]$Run.Info.StartedUtc } else { '' })
    $ev = "$File.csv, $($Run.Platform) discovery $when"
    if ($Detail) { $ev = "$Detail  ($ev)" }
    return [pscustomobject]@{ Answer = $Answer; Evidence = $ev }
}

function Get-OpsYes {
    param([bool]$Yes)
    if ($Yes) { return 'Yes' }
    return 'No'
}

function Invoke-OpsAutoRule {
    # One rule -> @{ Answer; Evidence } or $null (nothing to go on).
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Rule, [Parameter(Mandatory)] [hashtable]$Runs, [string]$EnvKey = '')
    $ad = $Runs['AD']; $cm = $Runs['SCCM']; $ctx = $Runs['Citrix']; $vc = $Runs['vCenter']
    $csv = { param($run, $name) Get-OpsRunCsv -Run $run -Name $name -Prefer $EnvKey }
    switch ($Rule) {
        'forest' {
            if (-not $ad) { return $null }
            $f = @(& $csv $ad 'Forest'); if (-not $f.Count) { return $null }
            $doms = @(([string]$f[0].Domains) -split ';' | Where-Object { $_ })
            $tr = @(& $csv $ad 'Trusts' | Where-Object { [string]$_.IntraForest -ne 'True' })
            $detail = "forest $($f[0].Name): $($doms -join ', ')" + $(if ($tr.Count) { "; trusts to $(@($tr | ForEach-Object { $_.Name }) -join ', ')" } else { '; no external trusts' })
            $a = $(if ($doms.Count -gt 1) { 'Same forest' } elseif ($tr.Count) { 'Separate forests (with a trust)' } else { 'Only one domain' })
            return (New-OpsAuto $a 'Forest' $ad $detail)
        }
        'protectedUsers' {
            if (-not $ad) { return $null }
            $m = @(& $csv $ad 'PrivilegedGroupMembers' | Where-Object { $_.Group -eq 'Protected Users' -and [string]$_.Name -notlike '(not found*' })
            return (New-OpsAuto (Get-OpsYes ($m.Count -gt 0)) 'PrivilegedGroupMembers' $ad "$($m.Count) member(s) in Protected Users")
        }
        'dnsAd' {
            if (-not $ad) { return $null }
            $z = @(& $csv $ad 'DNS_Zones'); if (-not $z.Count) { return $null }
            $i = @($z | Where-Object { [string]$_.IsDsIntegrated -eq 'True' })
            return (New-OpsAuto (Get-OpsYes ($i.Count -gt 0)) 'DNS_Zones' $ad "$($i.Count) of $($z.Count) zones are AD-integrated")
        }
        'dhcp' {
            if (-not $ad) { return $null }
            $d = @(& $csv $ad 'DHCP_AuthorizedServers' | ForEach-Object { $_.Name } | Where-Object { $_ } | Sort-Object -Unique)
            return (New-OpsAuto $(if ($d.Count) { $d -join ', ' } else { 'None authorized in AD' }) 'DHCP_AuthorizedServers' $ad)
        }
        'pki' {
            if (-not $ad) { return $null }
            $c = @(& $csv $ad 'PKI_EnterpriseCAs')
            return (New-OpsAuto (Get-OpsYes ($c.Count -gt 0)) 'PKI_EnterpriseCAs' $ad $(if ($c.Count) { 'CA: ' + (@($c | ForEach-Object { "$($_.Name) on $($_.dNSHostName)" }) -join ', ') } else { 'no enterprise CA published in AD' }))
        }
        'entra' {
            if (-not $ad) { return $null }
            $a = @(& $csv $ad 'EntraConnect_Accounts')
            return (New-OpsAuto (Get-OpsYes ($a.Count -gt 0)) 'EntraConnect_Accounts' $ad $(if ($a.Count) { 'sync accounts: ' + (@($a | ForEach-Object { $_.SamAccountName }) -join ', ') } else { 'no MSOL_ / Sync_ / AAD_ accounts' }))
        }
        'krbtgt' {
            if (-not $ad) { return $null }
            $k = @(& $csv $ad 'krbtgt'); if (-not $k.Count) { return $null }
            $d = [datetime]::MinValue
            if (-not [datetime]::TryParse([string]$k[0].PasswordLastSet, [ref]$d)) { return (New-OpsAuto ([string]$k[0].PasswordLastSet) 'krbtgt' $ad) }
            $age = [int]((Get-Date) - $d).TotalDays
            return (New-OpsAuto $d.ToString('yyyy-MM-dd') 'krbtgt' $ad "$age days ago")
        }
        'recycleBin' {
            if (-not $ad) { return $null }
            $f = @(& $csv $ad 'Forest_Features'); if (-not $f.Count) { return $null }
            return (New-OpsAuto (Get-OpsYes ([string]$f[0].RecycleBinEnabled -eq 'True')) 'Forest_Features' $ad)
        }
        'laps' {
            if (-not $ad) { return $null }
            $f = @(& $csv $ad 'Forest_Features'); if (-not $f.Count) { return $null }
            $w = [string]$f[0].WindowsLAPSSchema -eq 'True'; $l = [string]$f[0].LegacyLAPSSchema -eq 'True'
            $a = $(if ($w -and $l) { 'Both' } elseif ($w) { 'Windows LAPS' } elseif ($l) { 'Legacy LAPS' } else { 'No' })
            return (New-OpsAuto $a 'Forest_Features' $ad 'the schema shows it is available - check the GPOs to confirm it is switched on')
        }
        'forestMode' {
            if (-not $ad) { return $null }
            $f = @(& $csv $ad 'Forest'); if (-not $f.Count) { return $null }
            return (New-OpsAuto ([string]$f[0].ForestMode) 'Forest' $ad)
        }
        'dcs' {
            if (-not $ad) { return $null }
            $d = @(& $csv $ad 'DomainControllers'); if (-not $d.Count) { return $null }
            $sites = @($d | ForEach-Object { $_.Site } | Sort-Object -Unique)
            return (New-OpsAuto "$($d.Count) DC(s) in $($sites.Count) site(s)" 'DomainControllers' $ad ($sites -join ', '))
        }
        'siteDomain' {
            if (-not $cm) { return $null }
            $s = @(& $csv $cm 'Sites' | Where-Object { $_.ServerName }); if (-not $s.Count) { return $null }
            $doms = @($s | ForEach-Object { ([string]$_.ServerName) -replace '^[^.]+\.', '' } | Sort-Object -Unique)
            return (New-OpsAuto ($doms -join ', ') 'Sites' $cm ("site server(s): " + (@($s | ForEach-Object { $_.ServerName }) -join ', ')))
        }
        'cmForests' {
            if (-not $cm) { return $null }
            $f = @(& $csv $cm 'ADForests' | ForEach-Object { $_.ForestFQDN } | Where-Object { $_ })
            return (New-OpsAuto $(if ($f.Count) { $f -join ', ' } else { 'None configured' }) 'ADForests' $cm)
        }
        'adrs' {
            if (-not $cm) { return $null }
            $a = @(& $csv $cm 'ADRs')
            return (New-OpsAuto (Get-OpsYes ($a.Count -gt 0)) 'ADRs' $cm "$($a.Count) rule(s)")
        }
        'comanagement' { if (-not $cm) { return $null }; $c = @(& $csv $cm 'CoManagement'); return (New-OpsAuto (Get-OpsYes ($c.Count -gt 0)) 'CoManagement' $cm) }
        'cmg' { if (-not $cm) { return $null }; $c = @(& $csv $cm 'CloudManagementGateway'); return (New-OpsAuto (Get-OpsYes ($c.Count -gt 0)) 'CloudManagementGateway' $cm $(if ($c.Count) { (@($c | ForEach-Object { $_.Name }) -join ', ') })) }
        'sql' {
            if (-not $cm) { return $null }
            $s = @(& $csv $cm 'SiteDefinition_SQL'); if (-not $s.Count) { return $null }
            return (New-OpsAuto ([string]$s[0].SQLServerName) 'SiteDefinition_SQL' $cm "database $($s[0].SQLDatabaseName)")
        }
        'cmVersion' {
            if (-not $cm) { return $null }
            $s = @(& $csv $cm 'Sites'); if (-not $s.Count) { return $null }
            return (New-OpsAuto ((@($s | ForEach-Object { "$($_.SiteCode) $($_.Version) (build $($_.BuildNumber))" })) -join ', ') 'Sites' $cm)
        }
        'contentShare' {
            if (-not $cm) { return $null }
            $p = @(& $csv $cm 'Packages' | ForEach-Object { [string]$_.PkgSourcePath } | Where-Object { $_ -match '^\\\\[^\\]+\\[^\\]+' } | ForEach-Object { ([regex]::Match($_, '^\\\\[^\\]+\\[^\\]+')).Value })
            if (-not $p.Count) { return $null }
            $top = $p | Group-Object | Sort-Object -Property Count -Descending | Select-Object -First 1
            return (New-OpsAuto $top.Name 'Packages' $cm "used by $($top.Count) package(s)")
        }
        'ctxVersion' {
            if (-not $ctx) { return $null }
            $c = @(& $csv $ctx 'Controllers'); if (-not $c.Count) { return $null }
            return (New-OpsAuto ((@($c | ForEach-Object { $_.ControllerVersion } | Sort-Object -Unique)) -join ', ') 'Controllers' $ctx ("controllers: " + (@($c | ForEach-Object { $_.DNSName }) -join ', ')))
        }
        'ctxLicense' {
            if (-not $ctx) { return $null }
            $s = @(& $csv $ctx 'Site'); if (-not $s.Count) { return $null }
            return (New-OpsAuto "$($s[0].LicenseServerName):$($s[0].LicenseServerPort)" 'Site' $ctx "edition $($s[0].LicenseEdition), model $($s[0].LicenseModel)")
        }
        'lhc' { if (-not $ctx) { return $null }; $s = @(& $csv $ctx 'Site'); if (-not $s.Count) { return $null }; return (New-OpsAuto (Get-OpsYes ([string]$s[0].LocalHostCacheEnabled -eq 'True')) 'Site' $ctx) }
        'provisioning' {
            if (-not $ctx) { return $null }
            $t = @(& $csv $ctx 'MachineCatalogs' | ForEach-Object { [string]$_.ProvisioningType } | Where-Object { $_ } | Sort-Object -Unique)
            if (-not $t.Count) { return $null }
            $map = @{ 'MCS' = 'MCS'; 'PVS' = 'PVS'; 'Manual' = 'Manual / physical' }
            $a = $(if ($t.Count -gt 1) { 'Mixed' } elseif ($map.ContainsKey($t[0])) { $map[$t[0]] } else { $t[0] })
            return (New-OpsAuto $a 'MachineCatalogs' $ctx ("catalog types: " + ($t -join ', ')))
        }
        'hypervisor' {
            if (-not $ctx) { return $null }
            $h = @(& $csv $ctx 'HostingConnections_Detail' | ForEach-Object { "$($_.ConnectionType) ($($_.Address))" } | Sort-Object -Unique)
            if (-not $h.Count) { return $null }
            return (New-OpsAuto ($h -join ', ') 'HostingConnections_Detail' $ctx)
        }
        'vcCount' { if (-not $vc) { return $null }; $v = @(& $csv $vc 'vCenter'); if (-not $v.Count) { return $null }; return (New-OpsAuto ([string]$v.Count) 'vCenter' $vc ((@($v | ForEach-Object { $_.Name })) -join ', ')) }
        'clusters' { if (-not $vc) { return $null }; $c = @(& $csv $vc 'Clusters'); return (New-OpsAuto ([string]$c.Count) 'Clusters' $vc ((@($c | ForEach-Object { $_.Name })) -join ', ')) }
        'licenses' {
            if (-not $vc) { return $null }
            $l = @(& $csv $vc 'Licenses'); if (-not $l.Count) { return $null }
            return (New-OpsAuto ((@($l | ForEach-Object { "$($_.Name) ($($_.Used) of $($_.Total) $($_.CostUnit))" })) -join '; ') 'Licenses' $vc)
        }
        'licenseExpiry' {
            if (-not $vc) { return $null }
            $d = @(& $csv $vc 'Licenses' | ForEach-Object { $x = [datetime]::MinValue; if ([datetime]::TryParse([string]$_.Expiration, [ref]$x)) { $x } } | Sort-Object)
            if (-not $d.Count) { return $null }
            return (New-OpsAuto $d[0].ToString('yyyy-MM-dd') 'Licenses' $vc 'the earliest expiry')
        }
        'hostHardware' {
            if (-not $vc) { return $null }
            $h = @(& $csv $vc 'Hosts'); if (-not $h.Count) { return $null }
            $g = @($h | Group-Object -Property { "$($_.Manufacturer) $($_.Model)" } | Sort-Object -Property Count -Descending | ForEach-Object { "$($_.Count) x $($_.Name)" })
            return (New-OpsAuto ($g -join ', ') 'Hosts' $vc)
        }
        'vcVersion' { if (-not $vc) { return $null }; $v = @(& $csv $vc 'vCenter'); if (-not $v.Count) { return $null }; return (New-OpsAuto ((@($v | ForEach-Object { "$($_.Version) build $($_.Build)" } | Sort-Object -Unique)) -join ', ') 'vCenter' $vc) }
        'vsan' { if (-not $vc) { return $null }; $c = @(& $csv $vc 'Clusters'); if (-not $c.Count) { return $null }; return (New-OpsAuto (Get-OpsYes (@($c | Where-Object { [string]$_.VsanEnabled -eq 'True' }).Count -gt 0)) 'Clusters' $vc) }
    }
    return $null
}

function Update-OpsAutoAnswers {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    $runs = @{}
    foreach ($p in 'AD', 'SCCM', 'Citrix', 'vCenter') { $runs[$p] = Get-OpsLatestRun -App $App -Platform $p -EnvKey $EnvKey }
    $answers = Get-OpsAnswers -App $App -EnvKey $EnvKey
    $filled = 0
    foreach ($q in (Get-OpsQuestions -App $App)) {
        if (-not $q.Auto) { continue }
        $r = $null
        try { $r = Invoke-OpsAutoRule -Rule ([string]$q.Auto) -Runs $runs -EnvKey $EnvKey } catch { $App.Log('WARN', 'Answers', "rule $($q.Auto): $($_.Exception.Message)") }
        if (-not $r) { continue }
        $cur = $answers[[string]$q.ID]
        if ($cur -and [string]$cur.Source -eq 'Manual' -and ([string]$cur.Answer).Trim()) {
            if ([string]$cur.Suggested -ne $r.Answer) { Save-OpsAnswer -App $App -Id $q.ID -Answer $cur.Answer -Source Manual -Evidence ([string]$cur.Evidence) -Suggested ($r.Answer + '   [' + $r.Evidence + ']') -EnvKey $EnvKey }
            continue
        }
        if ($cur -and [string]$cur.Answer -eq $r.Answer -and [string]$cur.Evidence -eq $r.Evidence) { continue }
        Save-OpsAnswer -App $App -Id $q.ID -Answer $r.Answer -Source Discovered -Evidence $r.Evidence -EnvKey $EnvKey
        $filled++
    }
    return $filled
}
