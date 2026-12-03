# Services_OpsData.psm1   (LITE TIER)
#
# Where Ops Trainer keeps everything, and the task / question / progress data.
#
# All data lives in the app's local folder ($App.LocalAppData). With
# Config\AppOptions.json { "PortableData": true } that is OpsTrainerData beside
# the EXE, so copying the EXE folder takes the data along; packs (Data tab) move
# it between copies.
#
#   <Data>\Config\Tasks.json, Questions.json, DiscoveryScripts.json
#                                   shipped content (written by the engine on start)
#   <Data>\Training\MyTasks.json    your own tasks, and your edits of shipped ones
#   <Data>\Training\Progress\<domain>.json   Status / Last done / Notes per task
#   <Data>\Training\Answers\<domain>.json    answers to the questions
#   <Data>\Discovery\<domain>\<Platform>\<yyyyMMdd_HHmm>\   discovery output
#
# <domain> = Get-AppEnvironmentKey: the environment's Domain, else its name.
# Every item carries UpdatedUtc so an imported pack can keep the newest copy.

$script:OpsAreas = [ordered]@{
    'GEN' = 'General / Cross-platform'
    'AD'  = 'Active Directory'
    'CM'  = 'SCCM / MECM'
    'CTX' = 'Citrix'
    'VC'  = 'vCenter / vSphere'
}
$script:OpsFrequencies = @('1-Discovery', '2-Daily', '3-Weekly', '4-Monthly', '5-Quarterly', '6-Yearly')
$script:OpsStatuses = @('Not started', 'Learning', 'Done', 'N/A')

function Get-OpsAreas { return $script:OpsAreas }
function Get-OpsFrequencies { return $script:OpsFrequencies }
function Get-OpsStatuses { return $script:OpsStatuses }

function Get-OpsAreaPrefix {
    [CmdletBinding()]
    param([string]$Area)
    foreach ($k in $script:OpsAreas.Keys) { if ($script:OpsAreas[$k] -eq $Area) { return $k } }
    return 'GEN'
}

# ---- paths and files ----------------------------------------------------------

function Get-OpsDataRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    return [string]$App.LocalAppData
}

function Get-OpsSafeName {
    [CmdletBinding()]
    param([string]$Name)
    $n = [string]$Name
    foreach ($c in [System.IO.Path]::GetInvalidFileNameChars()) { $n = $n.Replace([string]$c, '_') }
    $n = $n.Trim().Trim('.')
    if (-not $n) { $n = 'Default' }
    return $n
}

function Get-OpsEnvKey {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    return (Get-OpsSafeName (Get-AppEnvironmentKey -App $App))
}

function Get-OpsPath {
    # Get-OpsPath -App $App Training Progress  ->  <Data>\Training\Progress
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(ValueFromRemainingArguments)] [string[]]$Parts)
    $p = Get-OpsDataRoot -App $App
    foreach ($x in @($Parts)) { if ($x) { $p = Join-Path $p $x } }
    return $p
}

function Read-OpsJson {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if (-not $text.Trim()) { return $null }
    return ($text | ConvertFrom-Json)
}

function Write-OpsJson {
    # Writes UTF-8 (no BOM) through a temp file, so a crash never leaves half a file.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] $Object)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
    $json = ConvertTo-Json -InputObject $Object -Depth 8
    $tmp = $Path + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    if (-not (Test-Path -LiteralPath $Path)) { [System.IO.File]::Move($tmp, $Path); return }
    try { [System.IO.File]::Replace($tmp, $Path, $null) }
    catch { [System.IO.File]::Copy($tmp, $Path, $true); [System.IO.File]::Delete($tmp) }   # e.g. a FAT32 USB stick
}

function Get-OpsUtcNow { return [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ') }

# Items files: { "Environment": "...", "Items": [ { "ID": "...", ..., "UpdatedUtc": "..." } ] }
function Read-OpsItems {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)
    $map = @{}
    $j = $null
    try { $j = Read-OpsJson -Path $Path } catch { throw "Cannot read $Path - $($_.Exception.Message)" }
    if ($j -and $j.PSObject.Properties['Items']) {
        foreach ($i in @($j.Items)) { if ($i -and $i.ID) { $map[[string]$i.ID] = $i } }
    }
    return $map
}

function Write-OpsItems {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path, [Parameter(Mandatory)] [hashtable]$Map, [string]$Environment = '')
    $items = @($Map.Keys | Sort-Object | ForEach-Object { $Map[$_] })
    Write-OpsJson -Path $Path -Object ([ordered]@{ Environment = $Environment; Items = $items })
}

# ---- tasks --------------------------------------------------------------------

function Get-OpsShippedTasks {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    $j = Read-OpsJson -Path (Get-OpsPath -App $App 'Config' 'Tasks.json')
    if (-not $j) { return @() }
    return @($j.Tasks)
}

function Get-OpsTaskList {
    # Shipped tasks, then your edits (same ID) and your own tasks. Source = Shipped | Edited | Mine.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    $order = New-Object System.Collections.ArrayList
    $byId = @{}
    foreach ($t in (Get-OpsShippedTasks -App $App)) {
        if (-not $t.ID) { continue }
        $byId[[string]$t.ID] = [pscustomobject]@{
            ID = [string]$t.ID; Area = [string]$t.Area; Frequency = [string]$t.Frequency; Task = [string]$t.Task
            Why = [string]$t.Why; How = [string]$t.How; Comments = [string]$t.Comments; Source = 'Shipped'
        }
        [void]$order.Add([string]$t.ID)
    }
    $mine = Read-OpsItems -Path (Get-OpsPath -App $App 'Training' 'MyTasks.json')
    foreach ($id in ($mine.Keys | Sort-Object)) {
        $m = $mine[$id]
        if ($m.PSObject.Properties['Deleted'] -and $m.Deleted) { continue }
        $src = $(if ($byId.ContainsKey($id)) { 'Edited' } else { 'Mine' })
        if (-not $byId.ContainsKey($id)) { [void]$order.Add($id) }
        $byId[$id] = [pscustomobject]@{
            ID = $id; Area = [string]$m.Area; Frequency = [string]$m.Frequency; Task = [string]$m.Task
            Why = [string]$m.Why; How = [string]$m.How; Comments = [string]$m.Comments; Source = $src
        }
    }
    return @(foreach ($id in $order) { $byId[$id] })
}

function New-OpsTaskId {
    # Next free ID in the area's series: AD-41, CTX-30 ... (keeps the GEN-/AD-/CM-/CTX-/VC- scheme)
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Prefix)
    $max = 0
    $ids = @((Get-OpsTaskList -App $App) | ForEach-Object { $_.ID }) + @((Read-OpsItems -Path (Get-OpsPath -App $App 'Training' 'MyTasks.json')).Keys)
    foreach ($id in $ids) {
        if ([string]$id -match ('^' + [regex]::Escape($Prefix) + '-(\d+)$')) { $n = [int]$Matches[1]; if ($n -gt $max) { $max = $n } }
    }
    return ('{0}-{1:00}' -f $Prefix, ($max + 1))
}

function Save-OpsMyTask {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] $Task)
    $path = Get-OpsPath -App $App 'Training' 'MyTasks.json'
    $map = Read-OpsItems -Path $path
    $map[[string]$Task.ID] = [pscustomobject][ordered]@{
        ID = [string]$Task.ID; Area = [string]$Task.Area; Frequency = [string]$Task.Frequency; Task = [string]$Task.Task
        Why = [string]$Task.Why; How = [string]$Task.How; Comments = [string]$Task.Comments; Deleted = $false; UpdatedUtc = (Get-OpsUtcNow)
    }
    Write-OpsItems -Path $path -Map $map
}

function Remove-OpsMyTask {
    # Your own task: marked deleted (so an older pack does not bring it back).
    # An edited shipped task: the edit is dropped and the shipped text returns.
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Id)
    $path = Get-OpsPath -App $App 'Training' 'MyTasks.json'
    $map = Read-OpsItems -Path $path
    $shipped = @((Get-OpsShippedTasks -App $App) | Where-Object { [string]$_.ID -eq $Id }).Count -gt 0
    if ($shipped) { $map[$Id] = [pscustomobject][ordered]@{ ID = $Id; Deleted = $true; Reverted = $true; UpdatedUtc = (Get-OpsUtcNow) } }
    else { $map[$Id] = [pscustomobject][ordered]@{ ID = $Id; Deleted = $true; UpdatedUtc = (Get-OpsUtcNow) } }
    Write-OpsItems -Path $path -Map $map
}

# ---- progress (per domain) ------------------------------------------------------

function Get-OpsProgressPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    return (Get-OpsPath -App $App 'Training' 'Progress' ($EnvKey + '.json'))
}

function Get-OpsProgress {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '')
    return (Read-OpsItems -Path (Get-OpsProgressPath -App $App -EnvKey $EnvKey))
}

function Save-OpsProgressItem {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $App,
        [Parameter(Mandatory)] [string]$Id,
        [string]$Status = 'Not started',
        [string]$LastDone = '',
        [AllowEmptyString()] [string]$Notes = '',
        [string]$EnvKey = ''
    )
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    $path = Get-OpsProgressPath -App $App -EnvKey $EnvKey
    $map = Read-OpsItems -Path $path
    $map[$Id] = [pscustomobject][ordered]@{ ID = $Id; Status = $Status; LastDone = $LastDone; Notes = $Notes; UpdatedUtc = (Get-OpsUtcNow) }
    Write-OpsItems -Path $path -Map $map -Environment $EnvKey
}

function Get-OpsFrequencyDays {
    [CmdletBinding()]
    param([string]$Frequency)
    switch -Wildcard ($Frequency) {
        '*Daily'     { return 1 }
        '*Weekly'    { return 7 }
        '*Monthly'   { return 31 }
        '*Quarterly' { return 92 }
        '*Yearly'    { return 366 }
        default      { return 0 }   # Discovery: once
    }
}

function Get-OpsDueText {
    # '' (nothing due), 'Due' (never done), 'Overdue 12d', 'Next 2026-12-31'
    [CmdletBinding()]
    param([string]$Frequency, [string]$Status, [string]$LastDone)
    if ($Status -eq 'N/A') { return '' }
    $days = Get-OpsFrequencyDays $Frequency
    if ($days -eq 0) { return $(if ($Status -eq 'Done') { '' } else { 'To learn' }) }
    $d = [datetime]::MinValue
    if (-not $LastDone -or -not [datetime]::TryParse($LastDone, [ref]$d)) { return 'Due' }
    $next = $d.Date.AddDays($days)
    $late = ((Get-Date).Date - $next).Days
    if ($late -gt 0) { return "Overdue ${late}d" }
    if ($late -eq 0) { return 'Due today' }
    return 'Next ' + $next.ToString('yyyy-MM-dd')
}

# ---- questions and answers (per domain) ------------------------------------------

function Get-OpsQuestions {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    $j = Read-OpsJson -Path (Get-OpsPath -App $App 'Config' 'Questions.json')
    if (-not $j) { return @() }
    return @($j.Questions | Where-Object { $_.ID })
}

function Get-OpsAnswersPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    return (Get-OpsPath -App $App 'Training' 'Answers' ($EnvKey + '.json'))
}

function Get-OpsAnswers {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [string]$EnvKey = '')
    return (Read-OpsItems -Path (Get-OpsAnswersPath -App $App -EnvKey $EnvKey))
}

function Save-OpsAnswer {
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App, [Parameter(Mandatory)] [string]$Id, [AllowEmptyString()] [string]$Answer = '', [string]$EnvKey = '')
    if (-not $EnvKey) { $EnvKey = Get-OpsEnvKey -App $App }
    $path = Get-OpsAnswersPath -App $App -EnvKey $EnvKey
    $map = Read-OpsItems -Path $path
    $map[$Id] = [pscustomobject][ordered]@{ ID = $Id; Answer = $Answer; UpdatedUtc = (Get-OpsUtcNow) }
    Write-OpsItems -Path $path -Map $map -Environment $EnvKey
}

# ---- shared UI bits -------------------------------------------------------------

function New-OpsGrid {
    # A read-only, themed DataGridView (the template's grid look).
    [CmdletBinding()]
    param([Parameter(Mandatory)] $App)
    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Dock = 'Fill'
    $grid.ReadOnly = $true; $grid.AllowUserToAddRows = $false; $grid.AllowUserToDeleteRows = $false
    $grid.AllowUserToResizeRows = $false; $grid.RowHeadersVisible = $false; $grid.MultiSelect = $false
    $grid.SelectionMode = 'FullRowSelect'; $grid.AutoSizeColumnsMode = 'Fill'
    $grid.BackgroundColor = $App.Theme.Surface; $grid.BorderStyle = 'FixedSingle'; $grid.GridColor = $App.Theme.Border
    $grid.EnableHeadersVisualStyles = $false
    $grid.ColumnHeadersDefaultCellStyle.BackColor = $App.Theme.Header
    $grid.ColumnHeadersDefaultCellStyle.ForeColor = $App.Theme.Title
    $grid.DefaultCellStyle.SelectionBackColor = $App.Theme.Select
    $grid.DefaultCellStyle.SelectionForeColor = $App.Theme.Text
    $grid.AlternatingRowsDefaultCellStyle.BackColor = $App.Theme.AltRow
    return $grid
}

function New-OpsLabel {
    [CmdletBinding()]
    param([string]$Text = '', [int]$X = 0, [int]$Y = 0, [switch]$Muted, $App)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point($X, $Y)
    if ($Muted -and $App) { $l.ForeColor = $App.Theme.Muted }
    return $l
}

function New-OpsTextBox {
    [CmdletBinding()]
    param([switch]$Multi, [switch]$ReadOnly, $App)
    $t = New-Object System.Windows.Forms.TextBox
    if ($Multi) { $t.Multiline = $true; $t.ScrollBars = 'Vertical'; $t.WordWrap = $true; $t.AcceptsReturn = $true }
    if ($ReadOnly) { $t.ReadOnly = $true; if ($App) { $t.BackColor = $App.Theme.Panel } }
    return $t
}

function Show-OpsMessage {
    # Information only (OK) - never a confirmation; those go through Confirm-AppCommand.
    [CmdletBinding()]
    param([string]$Text, [string]$Title = 'Ops Trainer', [ValidateSet('Information', 'Warning', 'Error')] [string]$Icon = 'Information')
    [void][System.Windows.Forms.MessageBox]::Show($Text, $Title, 'OK', $Icon)
}
