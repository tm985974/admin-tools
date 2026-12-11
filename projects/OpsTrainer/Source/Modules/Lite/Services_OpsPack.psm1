# Services_OpsPack.psm1   (LITE TIER)
#
# Packs: one encrypted file that carries Ops Trainer's data between copies
# (domain to domain, computer to computer). Discovery output holds account
# names, IPs and host names, so a pack is always encrypted with a passphrase
# typed each time - it is never stored.
#
# File (.opspack):
#   "OPSPACK1" (8 bytes) | KDF id (1: 1 = PBKDF2-HMAC-SHA1, 2 = PBKDF2-HMAC-SHA256)
#   | iterations (4, little endian) | salt (16) | IV (16) | AES-256-CBC ciphertext
#   | HMAC-SHA256 (32) over everything before it   (encrypt-then-MAC)
# The key material (64 bytes = AES key + HMAC key) comes from the passphrase.
# Inside: a zip with manifest.json, Training\..., Discovery\..., Environments.json.
#
#   Export-OpsPack -App -Path -Passphrase [-Include Training,Discovery,Environments] [-EnvKey]
#   Read-OpsPack   -Path -Passphrase                -> @{ Manifest; Entries (name -> bytes) }
#   Get-OpsPackPreview -App -Pack                   -> what an import would add / update
#   Import-OpsPack -App -Path -Passphrase           -> summary text
# Merge rules: progress, answers and your tasks - the newer UpdatedUtc wins, per
# item; discovery runs - copied when that run folder is not here yet (never
# overwritten); environments - added when missing (developer build or admin).

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:PackMagic = [System.Text.Encoding]::ASCII.GetBytes('OPSPACK1')
$script:PackIterations = 200000

function Get-OpsPackKeys {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Passphrase, [Parameter(Mandatory)] [byte[]]$Salt, [int]$Iterations, [int]$Kdf)
    $kdfObj = $null
    if ($Kdf -eq 2) {
        $kdfObj = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($Passphrase, $Salt, $Iterations, [System.Security.Cryptography.HashAlgorithmName]::SHA256)
    } else {
        $kdfObj = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($Passphrase, $Salt, $Iterations)
    }
    try { $bytes = $kdfObj.GetBytes(64) } finally { $kdfObj.Dispose() }
    return @{ Aes = [byte[]]$bytes[0..31]; Mac = [byte[]]$bytes[32..63] }
}

function Get-OpsPackBestKdf {
    # SHA-256 when this .NET has it (4.7.2+), else SHA-1 (still fine for PBKDF2).
    try {
        $t = New-Object System.Security.Cryptography.Rfc2898DeriveBytes('x', (New-Object byte[] 16), 1, [System.Security.Cryptography.HashAlgorithmName]::SHA256)
        $t.Dispose(); return 2
    } catch { return 1 }
}

function Protect-OpsPackBytes {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [byte[]]$Data, [Parameter(Mandatory)] [string]$Passphrase)
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $salt = New-Object byte[] 16; $rng.GetBytes($salt)
    $kdf = Get-OpsPackBestKdf
    $keys = Get-OpsPackKeys -Passphrase $Passphrase -Salt $salt -Iterations $script:PackIterations -Kdf $kdf
    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.KeySize = 256; $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'; $aes.Key = $keys.Aes; $aes.GenerateIV()
    try { $enc = $aes.CreateEncryptor(); $cipher = $enc.TransformFinalBlock($Data, 0, $Data.Length); $iv = $aes.IV }
    finally { $aes.Dispose(); $rng.Dispose() }

    $ms = New-Object System.IO.MemoryStream
    $ms.Write($script:PackMagic, 0, 8)
    $ms.WriteByte([byte]$kdf)
    $it = [System.BitConverter]::GetBytes([int]$script:PackIterations)
    if (-not [System.BitConverter]::IsLittleEndian) { [array]::Reverse($it) }
    $ms.Write($it, 0, 4)
    $ms.Write($salt, 0, 16)
    $ms.Write($iv, 0, 16)
    $ms.Write($cipher, 0, $cipher.Length)
    $body = $ms.ToArray()
    $hmac = New-Object System.Security.Cryptography.HMACSHA256(, $keys.Mac)
    try { $tag = $hmac.ComputeHash($body) } finally { $hmac.Dispose() }
    $ms.Write($tag, 0, 32)
    return $ms.ToArray()
}

function Unprotect-OpsPackBytes {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [byte[]]$Data, [Parameter(Mandatory)] [string]$Passphrase)
    $head = 8 + 1 + 4 + 16 + 16
    if ($Data.Length -lt $head + 16 + 32) { throw 'This is not an Ops Trainer pack (too short).' }
    for ($i = 0; $i -lt 8; $i++) { if ($Data[$i] -ne $script:PackMagic[$i]) { throw 'This is not an Ops Trainer pack (unknown format).' } }
    $kdf = [int]$Data[8]
    $it = [byte[]]$Data[9..12]
    if (-not [System.BitConverter]::IsLittleEndian) { [array]::Reverse($it) }
    $iterations = [System.BitConverter]::ToInt32($it, 0)
    if ($iterations -lt 1000 -or $iterations -gt 10000000) { throw 'This pack is damaged (bad header).' }
    $salt = [byte[]]$Data[13..28]
    $iv = [byte[]]$Data[29..44]
    $bodyLen = $Data.Length - 32
    $keys = Get-OpsPackKeys -Passphrase $Passphrase -Salt $salt -Iterations $iterations -Kdf $kdf
    $hmac = New-Object System.Security.Cryptography.HMACSHA256(, $keys.Mac)
    try { $tag = $hmac.ComputeHash($Data, 0, $bodyLen) } finally { $hmac.Dispose() }
    $diff = 0
    for ($i = 0; $i -lt 32; $i++) { $diff = $diff -bor ($tag[$i] -bxor $Data[$bodyLen + $i]) }   # constant time
    if ($diff -ne 0) { throw 'Wrong passphrase, or the pack is damaged.' }
    $aes = [System.Security.Cryptography.Aes]::Create()
    $aes.KeySize = 256; $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'; $aes.Key = $keys.Aes; $aes.IV = $iv
    try { $dec = $aes.CreateDecryptor(); return ,$dec.TransformFinalBlock($Data, $head, $bodyLen - $head) }
    finally { $aes.Dispose() }
}

# ---- what goes in -------------------------------------------------------------------

function Get-OpsPackFiles {
    # The files a pack carries: @{ '<entry name>' = '<full path>' }
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string[]]$Include = @('Training', 'Discovery'), [string]$EnvKey = '')
    $files = [ordered]@{}
    $root = Get-OpsDataRoot -App $App
    foreach ($part in @('Training', 'Discovery')) {
        if ($Include -notcontains $part) { continue }
        $dir = Join-Path $root $part
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue)) {
            $rel = $f.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
            if ($rel -like '*.tmp') { continue }
            if ($EnvKey) {
                # one domain only: its progress / answers / discovery, plus your tasks (not per domain)
                $seg = $rel.Split('/')
                $ok = ($rel -ieq 'Training/MyTasks.json') -or
                      ($seg.Count -ge 3 -and $seg[0] -eq 'Training' -and [System.IO.Path]::GetFileNameWithoutExtension($seg[2]) -ieq $EnvKey) -or
                      ($seg.Count -ge 2 -and $seg[0] -eq 'Discovery' -and $seg[1] -ieq $EnvKey)
                if (-not $ok) { continue }
            }
            $files[$rel] = $f.FullName
        }
    }
    return $files
}

function Get-OpsPackEnvironments {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '')
    $store = Read-AppEnvironmentStore -App $App
    $list = New-Object System.Collections.ArrayList
    foreach ($r in $store.Environments) {
        if ($EnvKey) {
            $k = Get-OpsSafeName $(if ([string]$r['Domain']) { [string]$r['Domain'] } else { [string]$r['Name'] })
            if ($k -ine $EnvKey) { continue }
        }
        [void]$list.Add($r)
    }
    return , $list
}

function Export-OpsPack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $App,
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [string]$Passphrase,
        [string[]]$Include = @('Training', 'Discovery', 'Environments'),
        [string]$EnvKey = ''
    )
    if ($Passphrase.Length -lt 8) { throw 'The passphrase must be at least 8 characters.' }
    $files = Get-OpsPackFiles -App $App -Include $Include -EnvKey $EnvKey
    $envs = $null
    if ($Include -contains 'Environments') { $envs = Get-OpsPackEnvironments -App $App -EnvKey $EnvKey }
    $manifest = [ordered]@{
        Format = 'OpsPack'; FormatVersion = 1; App = 'Ops Trainer'; AppVersion = [string]$App.Version
        CreatedUtc = (Get-OpsUtcNow); Computer = $env:COMPUTERNAME
        Include = @($Include); Environment = $(if ($EnvKey) { $EnvKey } else { '(all)' })
        Files = $files.Count; Environments = $(if ($envs) { $envs.Count } else { 0 })
    }
    $zipMs = New-Object System.IO.MemoryStream
    $za = New-Object System.IO.Compression.ZipArchive($zipMs, [System.IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        $add = {
            param([string]$Name, [byte[]]$Bytes)
            $e = $za.CreateEntry($Name, [System.IO.Compression.CompressionLevel]::Optimal)
            $s = $e.Open(); try { $s.Write($Bytes, 0, $Bytes.Length) } finally { $s.Dispose() }
        }
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        & $add 'manifest.json' ($utf8.GetBytes((ConvertTo-Json -InputObject $manifest -Depth 5)))
        if ($envs) { & $add 'Environments.json' ($utf8.GetBytes((ConvertTo-Json -InputObject ([ordered]@{ Environments = @($envs) }) -Depth 8))) }
        foreach ($k in $files.Keys) { & $add $k ([System.IO.File]::ReadAllBytes($files[$k])) }
    }
    finally { $za.Dispose() }
    $enc = Protect-OpsPackBytes -Data $zipMs.ToArray() -Passphrase $Passphrase
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    [System.IO.File]::WriteAllBytes($Path, $enc)
    if ($App) { $App.Log('INFO', 'Pack', "Exported $($files.Count) file(s) to $Path ($([math]::Round($enc.Length / 1KB)) KB)") }
    return [pscustomobject]$manifest
}

function Read-OpsPack {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] [string]$Passphrase)
    $zip = Unprotect-OpsPackBytes -Data ([System.IO.File]::ReadAllBytes($Path)) -Passphrase $Passphrase
    $entries = @{}
    $ms = New-Object System.IO.MemoryStream(, $zip)
    $za = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Read)
    try {
        foreach ($e in $za.Entries) {
            if (-not $e.Name) { continue }
            $name = $e.FullName.Replace('\', '/')
            if ($name.Contains('..') -or $name.StartsWith('/') -or $name -match '^[A-Za-z]:') { continue }   # never outside the data folder
            $s = $e.Open(); $buf = New-Object System.IO.MemoryStream
            try { $s.CopyTo($buf) } finally { $s.Dispose() }
            $entries[$name] = $buf.ToArray()
        }
    }
    finally { $za.Dispose() }
    if (-not $entries.ContainsKey('manifest.json')) { throw 'The pack has no manifest - not an Ops Trainer pack.' }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $manifest = $utf8.GetString($entries['manifest.json']) | ConvertFrom-Json
    return [pscustomobject]@{ Manifest = $manifest; Entries = $entries }
}

function ConvertFrom-OpsPackJson {
    [CmdletBinding()]
    param([byte[]]$Bytes)
    $t = (New-Object System.Text.UTF8Encoding($false)).GetString($Bytes)
    if ($t.Length -gt 0 -and $t[0] -eq [char]0xFEFF) { $t = $t.Substring(1) }
    return ($t | ConvertFrom-Json)
}

function Get-OpsPackPlan {
    # What an import would do, without doing it.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] $Pack)
    $root = Get-OpsDataRoot -App $App
    $plan = [ordered]@{ ItemsNewer = 0; ItemsKept = 0; ItemFiles = @(); RunsNew = @(); RunsHere = 0; EnvNew = @(); EnvHere = 0 }
    $runs = @{}
    foreach ($name in $Pack.Entries.Keys) {
        $seg = $name.Split('/')
        if ($seg[0] -eq 'Training' -and $name -like '*.json') {
            $local = Read-OpsItems -Path (Join-Path $root ($name.Replace('/', '\')))
            $j = ConvertFrom-OpsPackJson $Pack.Entries[$name]
            foreach ($i in @($j.Items)) {
                if (-not $i.ID) { continue }
                $mine = $local[[string]$i.ID]
                if (-not $mine -or [string]$i.UpdatedUtc -gt [string]$mine.UpdatedUtc) { $plan.ItemsNewer++ } else { $plan.ItemsKept++ }
            }
            $plan.ItemFiles += $name
        }
        elseif ($seg[0] -eq 'Discovery' -and $seg.Count -ge 5) {
            $runKey = ($seg[0..3] -join '/')
            if (-not $runs.ContainsKey($runKey)) { $runs[$runKey] = Test-Path -LiteralPath (Join-Path $root ($runKey.Replace('/', '\'))) }
        }
    }
    foreach ($k in ($runs.Keys | Sort-Object)) { if ($runs[$k]) { $plan.RunsHere++ } else { $plan.RunsNew += $k } }
    if ($Pack.Entries.ContainsKey('Environments.json')) {
        $have = @((Read-AppEnvironmentStore -App $App).Environments | ForEach-Object { [string]$_['Name'] })
        foreach ($e in @((ConvertFrom-OpsPackJson $Pack.Entries['Environments.json']).Environments)) {
            if ($have -contains [string]$e.Name) { $plan.EnvHere++ } else { $plan.EnvNew += [string]$e.Name }
        }
    }
    return [pscustomobject]$plan
}

function Format-OpsPackPlan {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Pack, [Parameter(Mandatory)] $Plan, [bool]$CanAddEnvironments = $true)
    $m = $Pack.Manifest
    $lines = @(
        "Pack from $($m.Computer), Ops Trainer $($m.AppVersion), made $($m.CreatedUtc) (UTC); environment: $($m.Environment)."
        ''
        "Progress, answers, your tasks: $($Plan.ItemsNewer) item(s) newer in the pack (taken), $($Plan.ItemsKept) the same or newer here (kept)."
        "Discovery runs: $(@($Plan.RunsNew).Count) new (copied), $($Plan.RunsHere) already here (left alone)."
    )
    if (@($Plan.EnvNew).Count -or $Plan.EnvHere) {
        $what = $(if ($CanAddEnvironments) { 'added' } else { 'NOT added - needs the admin password or the developer build' })
        $lines += "Environments: $(@($Plan.EnvNew).Count) new ($what), $($Plan.EnvHere) already here (left alone)."
    }
    foreach ($r in @($Plan.RunsNew | Select-Object -First 12)) { $lines += '  + ' + $r }
    if (@($Plan.RunsNew).Count -gt 12) { $lines += "  ... and $(@($Plan.RunsNew).Count - 12) more" }
    return ($lines -join "`r`n")
}

function Import-OpsPack {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] [string]$Passphrase)
    $pack = Read-OpsPack -Path $Path -Passphrase $Passphrase
    $root = Get-OpsDataRoot -App $App
    $taken = 0; $kept = 0; $runsCopied = 0; $files = 0; $envAdded = 0
    $runsSeen = @{}
    foreach ($name in ($pack.Entries.Keys | Sort-Object)) {
        $seg = $name.Split('/')
        $dest = Join-Path $root ($name.Replace('/', '\'))
        if ($seg[0] -eq 'Training' -and $name -like '*.json') {
            $local = $(if ($seg.Count -ge 2 -and $seg[1] -eq 'Answers') { Get-OpsAnswers -App $App -EnvKey ([System.IO.Path]::GetFileNameWithoutExtension($name)) } else { Read-OpsItems -Path $dest })
            $j = ConvertFrom-OpsPackJson $pack.Entries[$name]
            if ($seg.Count -ge 2 -and $seg[1] -eq 'Answers' -and -not ($j.PSObject.Properties['Version'] -and [int]$j.Version -ge 2)) {
                # a pack from Ops Trainer 1.0: answers to the old combined questions -> the first split question
                $old = (Read-OpsJson -Path (Join-Path ([string]$App.BuiltInDir) 'Questions.json')).OldIds
                $j = [pscustomobject]@{ Environment = $j.Environment; Items = @(foreach ($i in @($j.Items)) {
                    if ($old -and $i.ID -and $old.PSObject.Properties[[string]$i.ID] -and ([string]$i.Answer).Trim()) {
                        [pscustomobject]@{ ID = [string]$old.([string]$i.ID); Answer = [string]$i.Answer; Source = 'Manual'; Evidence = "Old combined question $($i.ID)"; Suggested = ''; UpdatedUtc = [string]$i.UpdatedUtc }
                    } }) }
            }
            $changed = $false
            foreach ($i in @($j.Items)) {
                if (-not $i.ID) { continue }
                $id = [string]$i.ID
                if (-not $local.ContainsKey($id) -or [string]$i.UpdatedUtc -gt [string]$local[$id].UpdatedUtc) { $local[$id] = $i; $taken++; $changed = $true } else { $kept++ }
            }
            $envName = ''; if ($j.PSObject.Properties['Environment']) { $envName = [string]$j.Environment }
            if ($changed) { Write-OpsItems -Path $dest -Map $local -Environment $envName }
        }
        elseif ($seg[0] -eq 'Discovery' -and $seg.Count -ge 5) {
            $runKey = ($seg[0..3] -join '/')
            if (-not $runsSeen.ContainsKey($runKey)) {
                $runsSeen[$runKey] = -not (Test-Path -LiteralPath (Join-Path $root ($runKey.Replace('/', '\'))))
                if ($runsSeen[$runKey]) { $runsCopied++ }
            }
            if ($runsSeen[$runKey]) {
                $d = Split-Path -Parent $dest
                if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
                [System.IO.File]::WriteAllBytes($dest, $pack.Entries[$name]); $files++
            }
        }
    }
    if ($pack.Entries.ContainsKey('Environments.json') -and $App.CanEditDefaults) {
        $have = @((Read-AppEnvironmentStore -App $App).Environments | ForEach-Object { [string]$_['Name'] })
        $add = @(foreach ($e in @((ConvertFrom-OpsPackJson $pack.Entries['Environments.json']).Environments)) {
            if (-not $e.Name -or $have -contains [string]$e.Name) { continue }
            $rec = [ordered]@{}
            foreach ($p in $e.PSObject.Properties) { $rec[$p.Name] = $p.Value }
            $rec['IsDefault'] = $false
            $rec
        })
        for ($i = 0; $i -lt $add.Count; $i++) {
            # the host reloads the environment list once, after the last one
            [void](Save-AppEnvironmentRecord -App $App -Record $add[$i] -NoReload:($i -lt $add.Count - 1))
            $envAdded++
        }
    }
    $msg = "Imported: $taken item(s) taken, $kept kept, $runsCopied discovery run(s) copied ($files file(s)), $envAdded environment(s) added."
    if ($App) { $App.Log('INFO', 'Pack', "$msg From $Path") }
    return $msg
}
