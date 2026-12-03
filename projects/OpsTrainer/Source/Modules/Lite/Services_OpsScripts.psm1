# Services_OpsScripts.psm1   (LITE TIER)
#
# The four READ-ONLY discovery scripts (IT-Ops-Discovery\scripts), embedded as
# text because a .ps1 under Modules is not packed into the EXE. They are the
# originals with three small changes for running inside Ops Trainer:
#   - [switch]$NoTranscript: the app records the output in run.log itself
#     (Start-Transcript does not work in a background runspace). Run on their own
#     (Discovery > Save script as .ps1) they still write a transcript.
#   - -OutPath defaults to a Discovery folder beside the saved script instead of
#     the Desktop, so output stays with the tool.
#   - Discover-vCenter.ps1 takes -Credential (the app asks in its own dialog);
#     without it, it still asks with Get-Credential.
# Rules (IT-Ops-Discovery CLAUDE.md): read-only Get-/Test-/query commands only;
# Windows PowerShell 5.1; no modules beyond RSAT, the CM console module, the
# Citrix SDK and PowerCLI.
#
#   Get-OpsDiscoveryScript -Platform AD|SCCM|Citrix|vCenter  -> the script text
#   Get-OpsDiscoveryScriptName -Platform ...                 -> e.g. Discover-AD.ps1

$script:OpsScripts = @{}
$script:OpsScriptNames = @{}

$script:OpsScriptNames['AD'] = 'Discover-AD.ps1'
$script:OpsScripts['AD'] = @'
<#
.SYNOPSIS
  READ-ONLY Active Directory discovery. Exports CSV/TXT/HTML inventory for one or more domains.
.DESCRIPTION
  (Ops Trainer copy: -NoTranscript when the app runs it; -OutPath defaults beside this script.)
  Makes NO changes. Run from a domain-joined admin workstation/jump box with RSAT
  (ActiveDirectory, GroupPolicy, DnsServer modules). Run as an account that can read both domains.
.EXAMPLE
  .\Discover-AD.ps1 -Domains corp.contoso.com,dmz.contoso.local -OutPath C:\Discovery\AD
#>
param(
    [string[]]$Domains = @((Get-ADDomain).DNSRoot),
    [string]$OutPath = (Join-Path $PSScriptRoot 'Discovery\AD'),
    [int]$StaleDays = 90,
    [switch]$NoTranscript
)

$ErrorActionPreference = 'Continue'
Import-Module ActiveDirectory -ErrorAction Stop
$haveGP  = [bool](Get-Module -ListAvailable GroupPolicy)
$haveDNS = [bool](Get-Module -ListAvailable DnsServer)
New-Item -ItemType Directory -Path $OutPath -Force | Out-Null
if (-not $NoTranscript) { Start-Transcript -Path (Join-Path $OutPath "transcript_$(Get-Date -f yyyyMMdd_HHmm).txt") | Out-Null }

function Save($obj, $name) {
    $file  = Join-Path $script:dOut "$name.csv"
    $items = @($obj | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) {
        # Query returned nothing (e.g. no FGPPs, no trusts) - write a placeholder so the gap is visible
        [pscustomobject]@{ Result = 'None found'; Collected = (Get-Date) } | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
        Write-Host "  -> $name.csv (none found)" -ForegroundColor DarkYellow
        return
    }
    $items | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
    Write-Host "  -> $name.csv ($($items.Count) rows)" -ForegroundColor DarkGray
}
function Section($t) { Write-Host "`n== $t ==" -ForegroundColor Cyan }

# ---------- FOREST (once) ----------
$forest = Get-ADForest -Server $Domains[0]
$script:dOut = $OutPath
Section "Forest: $($forest.Name)"
Save ([pscustomobject]@{
    ForestName         = $forest.Name
    ForestMode         = $forest.ForestMode
    RootDomain         = $forest.RootDomain
    Domains            = $forest.Domains -join ';'
    SchemaMaster       = $forest.SchemaMaster
    DomainNamingMaster = $forest.DomainNamingMaster
    GlobalCatalogs     = $forest.GlobalCatalogs -join ';'
    Sites              = $forest.Sites -join ';'
    UPNSuffixes        = $forest.UPNSuffixes -join ';'
}) "Forest"

# Schema version, tombstone lifetime, recycle bin
$configNC = (Get-ADRootDSE -Server $Domains[0]).configurationNamingContext
$schemaNC = (Get-ADRootDSE -Server $Domains[0]).schemaNamingContext
$schemaVer = (Get-ADObject $schemaNC -Properties objectVersion -Server $Domains[0]).objectVersion
$tsl = (Get-ADObject "CN=Directory Service,CN=Windows NT,CN=Services,$configNC" -Properties tombstoneLifetime -Server $Domains[0]).tombstoneLifetime
$rb  = Get-ADOptionalFeature -Filter "Name -eq 'Recycle Bin Feature'" -Server $Domains[0]
Save ([pscustomobject]@{
    SchemaObjectVersion   = $schemaVer   # 88=2019/2022, 91=2025
    TombstoneLifetimeDays = $(if ($tsl) { $tsl } else { '60 (default/not set)' })
    RecycleBinEnabled     = [bool]$rb.EnabledScopes
    WindowsLAPSSchema     = [bool](Get-ADObject -SearchBase $schemaNC -LDAPFilter "(lDAPDisplayName=msLAPS-Password)" -Server $Domains[0])
    LegacyLAPSSchema      = [bool](Get-ADObject -SearchBase $schemaNC -LDAPFilter "(lDAPDisplayName=ms-Mcs-AdmPwd)" -Server $Domains[0])
}) "Forest_Features"

# Sites, subnets, site links
Save (Get-ADReplicationSite -Filter * -Server $Domains[0] | Select Name, Description) "Sites"
Save (Get-ADReplicationSubnet -Filter * -Server $Domains[0] -Properties Site, Location |
      Select Name, @{n='Site';e={($_.Site -split ',')[0] -replace 'CN='}}, Location) "Subnets"
Save (Get-ADReplicationSiteLink -Filter * -Server $Domains[0] |
      Select Name, Cost, ReplicationFrequencyInMinutes, @{n='Sites';e={($_.SitesIncluded | % { ($_ -split ',')[0] -replace 'CN=' }) -join ';'}}) "SiteLinks"

# AD CS (Enterprise CAs published in AD)
Save (Get-ADObject -SearchBase "CN=Enrollment Services,CN=Public Key Services,CN=Services,$configNC" -Filter * -Properties dNSHostName, certificateTemplates -Server $Domains[0] |
      Where-Object ObjectClass -eq 'pKIEnrollmentService' |
      Select Name, dNSHostName, @{n='TemplateCount';e={$_.certificateTemplates.Count}}) "PKI_EnterpriseCAs"

# Forest-wide replication summary
Section "Replication"
repadmin /replsummary  | Out-File (Join-Path $OutPath "repadmin_replsummary.txt")
repadmin /showrepl * /csv | Out-File (Join-Path $OutPath "repadmin_showrepl.csv")
repadmin /showbackup *  | Out-File (Join-Path $OutPath "repadmin_showbackup.txt")

# ---------- PER DOMAIN ----------
foreach ($d in $Domains) {
    Section "Domain: $d"
    $script:dOut = Join-Path $OutPath $d
    New-Item -ItemType Directory -Path $script:dOut -Force | Out-Null
    $dom = Get-ADDomain -Server $d
    $pdc = $dom.PDCEmulator

    Save ([pscustomobject]@{
        DNSRoot = $dom.DNSRoot; NetBIOS = $dom.NetBIOSName; DomainMode = $dom.DomainMode
        PDCEmulator = $dom.PDCEmulator; RIDMaster = $dom.RIDMaster; InfrastructureMaster = $dom.InfrastructureMaster
        DomainSID = $dom.DomainSID; UsersContainer = $dom.UsersContainer; ComputersContainer = $dom.ComputersContainer
    }) "Domain"

    # Domain controllers
    Save (Get-ADDomainController -Filter * -Server $d |
          Select HostName, IPv4Address, Site, OperatingSystem, OperatingSystemVersion, IsGlobalCatalog, IsReadOnly,
                 @{n='FSMO';e={$_.OperationMasterRoles -join ';'}}) "DomainControllers"

    # Trusts
    Save (Get-ADTrust -Filter * -Server $d |
          Select Name, Direction, TrustType, ForestTransitive, SelectiveAuthentication, SIDFilteringQuarantined, IntraForest, Created, Modified) "Trusts"

    # Password policies
    Save (Get-ADDefaultDomainPasswordPolicy -Server $d) "PasswordPolicy_Default"
    Save (Get-ADFineGrainedPasswordPolicy -Filter * -Server $d |
          Select Name, Precedence, MinPasswordLength, MaxPasswordAge, LockoutThreshold, @{n='AppliesTo';e={$_.AppliesTo -join ';'}}) "PasswordPolicy_FGPP"

    # krbtgt
    Save (Get-ADUser krbtgt -Server $d -Properties PasswordLastSet | Select Name, PasswordLastSet) "krbtgt"

    # Privileged groups (recursive)
    $priv = 'Domain Admins','Enterprise Admins','Schema Admins','Administrators','Account Operators',
            'Server Operators','Backup Operators','Print Operators','DnsAdmins','Group Policy Creator Owners','Protected Users'
    $privOut = foreach ($g in $priv) {
        try {
            Get-ADGroupMember -Identity $g -Recursive -Server $d -ErrorAction Stop |
                Select @{n='Group';e={$g}}, Name, SamAccountName, objectClass, distinguishedName
        } catch { [pscustomobject]@{Group=$g; Name='(not found / not in this domain)'} }
    }
    Save $privOut "PrivilegedGroupMembers"

    # OU structure + GPO links + blocked inheritance
    Save (Get-ADOrganizationalUnit -Filter * -Server $d -Properties Description, gPLink, gPOptions, ProtectedFromAccidentalDeletion |
          Select DistinguishedName, Description, ProtectedFromAccidentalDeletion,
                 @{n='LinkedGPOCount';e={([regex]::Matches([string]$_.gPLink,'LDAP://')).Count}},
                 @{n='BlockInheritance';e={$_.gPOptions -eq 1}}) "OUs"

    # Object counts
    $cutoff = (Get-Date).AddDays(-$StaleDays)
    $users = Get-ADUser -Filter * -Server $d -Properties Enabled, LastLogonTimestamp, PasswordNeverExpires, PasswordLastSet, ServicePrincipalName, AdminCount, Description
    $comps = Get-ADComputer -Filter * -Server $d -Properties Enabled, LastLogonTimestamp, OperatingSystem, OperatingSystemVersion, IPv4Address, Description
    Save ([pscustomobject]@{
        Users = $users.Count; UsersEnabled = ($users | ? Enabled).Count
        Computers = $comps.Count; ComputersEnabled = ($comps | ? Enabled).Count
        Groups = (Get-ADGroup -Filter * -Server $d).Count
        OUs = (Get-ADOrganizationalUnit -Filter * -Server $d).Count
    }) "ObjectCounts"

    # Stale / risky accounts
    Save ($users | ? { $_.Enabled -and $_.LastLogonTimestamp -and [DateTime]::FromFileTime($_.LastLogonTimestamp) -lt $cutoff } |
          Select SamAccountName, Name, @{n='LastLogon';e={[DateTime]::FromFileTime($_.LastLogonTimestamp)}}, Description) "Users_Stale_${StaleDays}d"
    Save ($users | ? { $_.Enabled -and $_.PasswordNeverExpires } | Select SamAccountName, Name, PasswordLastSet, Description) "Users_PwdNeverExpires"
    Save ($users | ? { $_.ServicePrincipalName } |
          Select SamAccountName, Name, Enabled, PasswordLastSet, @{n='SPNs';e={$_.ServicePrincipalName -join ';'}}, Description) "Users_WithSPN_ServiceAccts"
    Save ($users | ? { $_.AdminCount -eq 1 } | Select SamAccountName, Name, Enabled, PasswordLastSet) "Users_AdminCount1"
    try { Save (Get-ADServiceAccount -Filter * -Server $d -Properties PrincipalsAllowedToRetrieveManagedPassword |
          Select Name, Enabled, ObjectClass, @{n='AllowedHosts';e={$_.PrincipalsAllowedToRetrieveManagedPassword -join ';'}}) "gMSA_MSA" } catch {}

    Save ($comps | ? { $_.Enabled -and $_.LastLogonTimestamp -and [DateTime]::FromFileTime($_.LastLogonTimestamp) -lt $cutoff } |
          Select Name, OperatingSystem, @{n='LastLogon';e={[DateTime]::FromFileTime($_.LastLogonTimestamp)}}) "Computers_Stale_${StaleDays}d"
    Save ($comps | Group-Object OperatingSystem | Sort Count -Desc | Select Count, Name) "Computers_ByOS"
    Save ($comps | ? { $_.OperatingSystem -like '*Server*' } | Select Name, OperatingSystem, OperatingSystemVersion, IPv4Address, Enabled, Description,
          @{n='LastLogon';e={ if ($_.LastLogonTimestamp) { [DateTime]::FromFileTime($_.LastLogonTimestamp) } }}) "Servers"

    # Hybrid identity hints (Entra Connect)
    Save ($users | ? { $_.SamAccountName -like 'MSOL_*' -or $_.SamAccountName -like 'Sync_*' -or $_.SamAccountName -like 'AAD_*' } |
          Select SamAccountName, Description, Enabled) "EntraConnect_Accounts"

    # GPOs
    if ($haveGP) {
        Import-Module GroupPolicy
        $gpos = Get-GPO -All -Domain $d -Server $pdc
        Save ($gpos | Select DisplayName, Id, GpoStatus, CreationTime, ModificationTime, WmiFilter) "GPOs"
        try {
            Get-GPOReport -All -ReportType Html -Domain $d -Server $pdc -Path (Join-Path $script:dOut "GPOReport_All.html")
            [xml]$x = Get-GPOReport -All -ReportType Xml -Domain $d -Server $pdc
            Save ($x.report.GPO | ? { -not $_.LinksTo } | Select Name, @{n='Modified';e={$_.ModifiedTime}}) "GPOs_Unlinked"
        } catch { Write-Warning "GPO report failed: $_" }
    }

    # DNS (queried on PDC)
    if ($haveDNS) {
        try {
            Save (Get-DnsServerZone -ComputerName $pdc | Select ZoneName, ZoneType, IsDsIntegrated, ReplicationScope, IsReverseLookupZone, DynamicUpdate) "DNS_Zones"
            Save (Get-DnsServerForwarder -ComputerName $pdc | Select @{n='Forwarders';e={$_.IPAddress -join ';'}}, UseRootHint, Timeout) "DNS_Forwarders"
            Save (Get-DnsServerScavenging -ComputerName $pdc) "DNS_Scavenging"
        } catch { Write-Warning "DNS query failed (needs DNS admin rights / RSAT DNS): $_" }
    }

    # DHCP authorized servers (forest-wide object, harmless to repeat)
    try { Save (Get-ADObject -SearchBase "CN=NetServices,CN=Services,$configNC" -Filter "objectClass -eq 'dHCPClass'" -Server $d | Select Name) "DHCP_AuthorizedServers" } catch {}

    # Health on each DC (quiet = errors only)
    Section "dcdiag / time / SYSVOL for $d"
    dcdiag /s:$pdc /e /q | Out-File (Join-Path $script:dOut "dcdiag_errors_only.txt")
    w32tm /query /computer:$pdc /configuration | Out-File (Join-Path $script:dOut "PDC_time_config.txt")
    w32tm /monitor /domain:$d | Out-File (Join-Path $script:dOut "time_monitor.txt")
    if (Get-Command dfsrmig -ErrorAction SilentlyContinue) {
        dfsrmig /getglobalstate | Out-File (Join-Path $script:dOut "SYSVOL_dfsrmig_state.txt")
    } else {
        # dfsrmig.exe is only on domain controllers (not in RSAT): read the same global state from AD (read-only)
        try {
            $gs = Get-ADObject -Identity "CN=DFSR-GlobalSettings,CN=System,$($dom.DistinguishedName)" -Properties 'msDFSR-Flags' -Server $d -ErrorAction Stop
            $f = $gs.'msDFSR-Flags'
            $state = switch ($f) {
                $null   { 'msDFSR-Flags not set - migration never started (SYSVOL on FRS), unless the domain was created on DFSR; confirm with dfsrmig /getglobalstate on a DC' }
                0       { '0 = Start (SYSVOL still replicated by FRS)' }
                16      { '1 = Prepared' }
                32      { '2 = Redirected' }
                48      { '3 = Eliminated (SYSVOL replicated by DFSR)' }
                default { "msDFSR-Flags = $f (unexpected value)" }
            }
            "SYSVOL migration global state for $d (read from AD: msDFSR-Flags on $($gs.DistinguishedName); dfsrmig.exe is not on this computer):`r`n$state" |
                Out-File (Join-Path $script:dOut "SYSVOL_dfsrmig_state.txt")
        } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] {
            "SYSVOL migration global state for ${d}: no DFSR-GlobalSettings object in AD - migration never started (SYSVOL replicated by FRS). Confirm with dfsrmig /getglobalstate on a DC." |
                Out-File (Join-Path $script:dOut "SYSVOL_dfsrmig_state.txt")
        } catch { Write-Warning "SYSVOL state: dfsrmig.exe is not on this computer (it is on DCs) and AD could not be read: $_" }
    }
    netdom query fsmo /domain:$d | Out-File (Join-Path $script:dOut "fsmo.txt")
}

if (-not $NoTranscript) { Stop-Transcript | Out-Null }
Write-Host "`nDone. Output: $OutPath" -ForegroundColor Green
Write-Host "Review before sharing: files contain account names. Redact as your security policy requires." -ForegroundColor Yellow
'@

$script:OpsScriptNames['SCCM'] = 'Discover-SCCM.ps1'
$script:OpsScripts['SCCM'] = @'
<#
.SYNOPSIS
  READ-ONLY Configuration Manager (SCCM/MECM) discovery. Exports CSV inventory.
.DESCRIPTION
  (Ops Trainer copy: -NoTranscript when the app runs it; -OutPath defaults beside this script.)
  Makes NO changes. Run on a machine with the CM console installed, as a user with at least
  Read-Only Analyst rights. Repeat for each site/hierarchy (e.g. one per domain if separate).
.EXAMPLE
  .\Discover-SCCM.ps1 -SiteCode P01 -SiteServer cm01.corp.contoso.com -OutPath C:\Discovery\SCCM
#>
param(
    [Parameter(Mandatory)][string]$SiteCode,
    [Parameter(Mandatory)][string]$SiteServer,
    [string]$OutPath = (Join-Path $PSScriptRoot 'Discovery\SCCM'),
    [switch]$NoTranscript
)
$ErrorActionPreference = 'Continue'
$OutPath = Join-Path $OutPath $SiteCode
New-Item -ItemType Directory -Path $OutPath -Force | Out-Null
if (-not $NoTranscript) { Start-Transcript -Path (Join-Path $OutPath "transcript_$(Get-Date -f yyyyMMdd_HHmm).txt") | Out-Null }

if (-not $env:SMS_ADMIN_UI_PATH) { throw "CM console not found on this machine (SMS_ADMIN_UI_PATH not set)." }
Import-Module (Join-Path $env:SMS_ADMIN_UI_PATH '..\ConfigurationManager.psd1')
if (-not (Get-PSDrive -Name $SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
    New-PSDrive -Name $SiteCode -PSProvider CMSite -Root $SiteServer | Out-Null
}
$here = Get-Location
Set-Location "$($SiteCode):"

function Save($obj, $name) {
    $file  = Join-Path $OutPath "$name.csv"
    $items = @($obj | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) {
        # Query returned nothing (e.g. no FGPPs, no trusts) - write a placeholder so the gap is visible
        [pscustomobject]@{ Result = 'None found'; Collected = (Get-Date) } | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
        Write-Host "  -> $name.csv (none found)" -ForegroundColor DarkYellow
        return
    }
    $items | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
    Write-Host "  -> $name.csv ($($items.Count) rows)" -ForegroundColor DarkGray
}
function Try-Save([scriptblock]$sb, $name) { try { Save (& $sb) $name } catch { Write-Warning "$name failed: $_" } }

Write-Host "== Hierarchy & site systems ==" -ForegroundColor Cyan
Try-Save { Get-CMSite | Select SiteCode, SiteName, Type, Version, BuildNumber, ServerName, ReportingSiteCode, Status } "Sites"
Try-Save { Get-CMSiteSystemServer | Select NetworkOSPath, SiteCode, @{n='Server';e={$_.NetworkOSPath -replace '\\\\'}} } "SiteSystemServers"
Try-Save { Get-CMSiteRole | Select @{n='Server';e={$_.NetworkOSPath -replace '\\\\'}}, RoleName, SiteCode } "SiteRoles"
Try-Save { Get-CMSiteMaintenanceTask -SiteCode $SiteCode | Select TaskName, Enabled, DaysOfWeek, BeginTime, LatestBeginTime, DeleteOlderThan } "SiteMaintenanceTasks"
Try-Save { Get-CMSiteDefinition -SiteCode $SiteCode | Select SiteCode, SiteServerName, SQLServerName, SQLDatabaseName, InstallDirectory } "SiteDefinition_SQL"

Write-Host "== Discovery, boundaries, AD forests ==" -ForegroundColor Cyan
Try-Save { Get-CMDiscoveryMethod | Select ItemName, @{n='Enabled';e={ ($_.Props | ? PropertyName -match 'Enable' | Select -First 1).Value }} } "DiscoveryMethods"
Try-Save { Get-CMActiveDirectoryForest | Select ForestFQDN, Description, EnableDiscovery, PublishingStatus } "ADForests"
Try-Save { Get-CMBoundary | Select DisplayName, BoundaryType, Value, GroupCount } "Boundaries"
Try-Save { Get-CMBoundaryGroup | Select Name, Description, MemberCount, SiteSystemCount, DefaultSiteCode } "BoundaryGroups"

Write-Host "== Accounts, admins, client settings ==" -ForegroundColor Cyan
Try-Save { Get-CMAccount | Select UserName, AccountUsage, SiteCode } "CMAccounts_NAA_Push_etc"
Try-Save { Get-CMAdministrativeUser | Select LogonName, AccountType, @{n='Roles';e={$_.RoleNames -join ';'}}, @{n='Scopes';e={$_.CategoryNames -join ';'}} } "AdminUsers_RBAC"
Try-Save { Get-CMClientSetting | Select Name, Type, Priority, Enabled } "ClientSettings"
Try-Save { Get-CMClientPushInstallation -SiteCode $SiteCode | Select * } "ClientPush"

Write-Host "== Collections & maintenance windows ==" -ForegroundColor Cyan
$colls = Get-CMCollection
Save ($colls | Select Name, CollectionID, CollectionType, MemberCount, LimitToCollectionName,
      @{n='RefreshType';e={ switch ($_.RefreshType) {1{'Manual'} 2{'Scheduled'} 4{'Incremental'} 6{'Scheduled+Incremental'} default{$_.RefreshType} } }}) "Collections"
$mw = foreach ($c in ($colls | ? ServiceWindowsCount -gt 0)) {
    Get-CMMaintenanceWindow -CollectionId $c.CollectionID | Select @{n='Collection';e={$c.Name}}, Name, Description, IsEnabled, ServiceWindowType, Duration, StartTime, RecurrenceType
}
Save $mw "MaintenanceWindows"

Write-Host "== Software updates ==" -ForegroundColor Cyan
Try-Save { Get-CMSoftwareUpdatePoint | Select @{n='Server';e={$_.NetworkOSPath -replace '\\\\'}}, SiteCode } "SoftwareUpdatePoints"
Try-Save { Get-CMSoftwareUpdateAutoDeploymentRule -Fast | Select Name, Description, AutoDeploymentEnabled, LastRunTime, LastErrorCode, CollectionName, Schedule } "ADRs"
Try-Save { Get-CMSoftwareUpdateGroup | Select LocalizedDisplayName, NumberOfUpdates, IsDeployed, IsExpired, IsSuperseded, DateCreated } "SoftwareUpdateGroups"
Try-Save { Get-CMSoftwareUpdateDeploymentPackage | Select Name, PackageID, PkgSourcePath, PackageSize, SourceDate } "SUP_DeploymentPackages"

Write-Host "== Content / DPs ==" -ForegroundColor Cyan
Try-Save { Get-CMDistributionPoint | Select @{n='Server';e={$_.NetworkOSPath -replace '\\\\'}}, SiteCode } "DistributionPoints"
Try-Save { Get-CMDistributionPointInfo | Select Name, SiteCode, IsPXE, IsPullDP, IsPeerDP, Description, Drive } "DistributionPointInfo"
Try-Save { Get-CMDistributionPointGroup | Select Name, Description, MemberCount, ContentCount } "DPGroups"

Write-Host "== Apps, packages, OSD ==" -ForegroundColor Cyan
Try-Save { Get-CMApplication -Fast | Select LocalizedDisplayName, SoftwareVersion, Manufacturer, IsDeployed, NumberOfDeployments, IsExpired, DateCreated } "Applications"
Try-Save { Get-CMPackage -Fast | Select Name, PackageID, Version, PkgSourcePath, SourceDate } "Packages"
Try-Save { Get-CMTaskSequence -Fast | Select Name, PackageID, Description, BootImageID, LastRefreshTime } "TaskSequences"
Try-Save { Get-CMBootImage | Select Name, PackageID, ImageOSVersion, Architecture, PkgSourcePath, SourceDate } "BootImages"
Try-Save { Get-CMOperatingSystemImage | Select Name, PackageID, ImageOSVersion, PkgSourcePath, SourceDate } "OSImages"
Try-Save { Get-CMDeployment | Select SoftwareName, CollectionName, FeatureType, DeploymentIntent, DeploymentTime, NumberTargeted, NumberSuccess, NumberErrors } "Deployments"

Write-Host "== Clients & health ==" -ForegroundColor Cyan
Try-Save { Get-CMDevice -Fast -CollectionName 'All Systems' | Select Name, IsClient, IsActive, ClientVersion, ADSiteName, LastActiveTime, DeviceOS, Domain } "Devices_AllSystems"
Try-Save { Get-CMDevice -Fast -CollectionName 'All Systems' | Group-Object ClientVersion | Select Count, Name } "ClientVersions"
Try-Save { Get-CMSiteStatusMessage -ViewingPeriod (Get-Date).AddDays(-1) -Severity Error -ErrorAction Stop | Select -First 500 Time, Component, MachineName, MessageID, SiteCode } "StatusMessages_Errors_24h"
Try-Save { Get-CMSiteComponent -SiteCode $SiteCode | Select ComponentName, SiteCode, @{n='Server';e={$_.ItemName}} } "SiteComponents"

Write-Host "== Cloud / co-management ==" -ForegroundColor Cyan
Try-Save { Get-CMCloudManagementGateway | Select Name, ServiceCName, State, CertificateExpirationDate } "CloudManagementGateway"
Try-Save { Get-CMCoManagementPolicy | Select Name, Description } "CoManagement"

Set-Location $here
# Site server disk/log quick look (read-only WMI)
try {
    Get-CimInstance Win32_LogicalDisk -ComputerName $SiteServer -Filter "DriveType=3" |
        Select DeviceID, @{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}}, @{n='FreeGB';e={[math]::Round($_.FreeSpace/1GB,1)}} |
        Export-Csv (Join-Path $OutPath "SiteServer_Disks.csv") -NoTypeInformation
} catch { Write-Warning "Disk query failed: $_" }

if (-not $NoTranscript) { Stop-Transcript | Out-Null }
Write-Host "`nDone. Output: $OutPath" -ForegroundColor Green
Write-Host "Key logs on site server for troubleshooting: <CM install>\Logs (smsexec, sitecomp, distmgr, wsyncmgr, ruleengine, smsbkup, hman, colleval)." -ForegroundColor Yellow
'@

$script:OpsScriptNames['Citrix'] = 'Discover-Citrix.ps1'
$script:OpsScripts['Citrix'] = @'
<#
.SYNOPSIS
  READ-ONLY Citrix Virtual Apps and Desktops (CVAD) site discovery. Exports CSV inventory.
.DESCRIPTION
  (Ops Trainer copy: -NoTranscript when the app runs it; -OutPath defaults beside this script.)
  Makes NO changes. Run ON a Delivery Controller (or a machine with the Citrix PowerShell SDK /
  Studio installed) as a Citrix read-only administrator. Run once per site.
  StoreFront section only runs if executed on a StoreFront server (or use -StoreFrontOnly there).
.EXAMPLE
  .\Discover-Citrix.ps1 -AdminAddress ddc01.corp.contoso.com -OutPath C:\Discovery\Citrix
#>
param(
    [string]$AdminAddress = $env:COMPUTERNAME,
    [string]$OutPath = (Join-Path $PSScriptRoot 'Discovery\Citrix'),
    [switch]$StoreFrontOnly,
    [switch]$NoTranscript
)
$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Path $OutPath -Force | Out-Null
if (-not $NoTranscript) { Start-Transcript -Path (Join-Path $OutPath "transcript_$(Get-Date -f yyyyMMdd_HHmm).txt") | Out-Null }

function Save($obj, $name) {
    $file  = Join-Path $OutPath "$name.csv"
    $items = @($obj | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) {
        # Query returned nothing (e.g. no FGPPs, no trusts) - write a placeholder so the gap is visible
        [pscustomobject]@{ Result = 'None found'; Collected = (Get-Date) } | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
        Write-Host "  -> $name.csv (none found)" -ForegroundColor DarkYellow
        return
    }
    $items | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
    Write-Host "  -> $name.csv ($($items.Count) rows)" -ForegroundColor DarkGray
}
function Try-Save([scriptblock]$sb, $name) { try { Save (& $sb) $name } catch { Write-Warning "$name failed: $_" } }

if (-not $StoreFrontOnly) {
    # Load SDK: newer releases ship modules, older ones snap-ins
    try { Add-PSSnapin Citrix* -ErrorAction Stop } catch { Get-Module -ListAvailable Citrix* | Import-Module -ErrorAction SilentlyContinue }
    if (-not (Get-Command Get-BrokerSite -ErrorAction SilentlyContinue)) { throw "Citrix Broker SDK not found. Run on a Delivery Controller." }
    $p = @{ AdminAddress = $AdminAddress }

    Write-Host "== Site ==" -ForegroundColor Cyan
    Try-Save { Get-BrokerSite @p | Select Name, LicenseServerName, LicenseServerPort, LicenseEdition, LicenseModel, LicensedSessionsActive, PeakConcurrentLicenseUsers, LocalHostCacheEnabled, ConnectionLeasingEnabled, BaseOU } "Site"
    Try-Save { Get-BrokerController @p | Select DNSName, State, ControllerVersion, OSType, LastActivityTime, DesktopsRegistered } "Controllers"
    Try-Save { Get-BrokerDBConnection @p | % { [pscustomobject]@{ Service='Broker'; ConnectionString=($_ -replace 'Password=[^;]+','Password=***') } } } "SiteDB_Connection"
    Try-Save { Get-BrokerServiceStatus @p | Select @{n='Status';e={$_.ServiceStatus}} } "BrokerServiceStatus"
    Try-Save { Get-AdminAdministrator @p | Select Name, Enabled, @{n='Rights';e={($_.Rights | % { "$($_.RoleName)@$($_.ScopeName)" }) -join ';'}} } "Administrators"

    Write-Host "== Hosting & provisioning ==" -ForegroundColor Cyan
    Try-Save { Get-BrokerHypervisorConnection @p | Select Name, State, IsReady, HypHypervisorConnectionUid, MaxAbsoluteActiveActions, MaxAbsolutePvdPowerActions } "HostingConnections"
    Try-Save { Get-ChildItem XDHyp:\Connections | Select HypervisorConnectionName, ConnectionType, @{n='Address';e={$_.HypervisorAddress -join ';'}}, UserName, MaintenanceMode, Persistent } "HostingConnections_Detail"
    Try-Save { Get-ChildItem XDHyp:\HostingUnits | Select HostingUnitName, @{n='Connection';e={$_.HypervisorConnection.HypervisorConnectionName}}, RootPath, @{n='Storage';e={($_.Storage.StoragePath) -join ';'}}, @{n='Networks';e={($_.NetworkPath) -join ';'}} } "HostingUnits_Resources"
    Try-Save { Get-ProvScheme @p | Select ProvisioningSchemeName, MasterImageVM, MasterImageVMDate, CpuCount, MemoryMB, CleanOnBoot, UseWriteBackCache, IdentityPoolName, HostingUnitName } "MCS_ProvisioningSchemes"

    Write-Host "== Catalogs, delivery groups, apps ==" -ForegroundColor Cyan
    Try-Save { Get-BrokerCatalog @p -MaxRecordCount 10000 | Select Name, AllocationType, ProvisioningType, SessionSupport, PersistUserChanges, MinimumFunctionalLevel, UsedCount, AvailableCount, UnassignedCount, ZoneName, Description } "MachineCatalogs"
    Try-Save { Get-BrokerDesktopGroup @p -MaxRecordCount 10000 | Select Name, DeliveryType, DesktopKind, SessionSupport, Enabled, InMaintenanceMode, TotalDesktops, DesktopsAvailable, DesktopsInUse, DesktopsUnregistered, Sessions, MinimumFunctionalLevel, AutomaticPowerOnForAssigned, ShutdownDesktopsAfterUse } "DeliveryGroups"
    Try-Save { Get-BrokerApplication @p -MaxRecordCount 10000 | Select PublishedName, ApplicationName, Enabled, CommandLineExecutable, CommandLineArguments, WorkingDirectory, @{n='DeliveryGroups';e={($_.AllAssociatedDesktopGroupUUIDs).Count}}, @{n='Users';e={$_.AssociatedUserNames -join ';'}} } "PublishedApps"
    Try-Save { Get-BrokerAccessPolicyRule @p | Select Name, Enabled, AllowedConnections, @{n='DeliveryGroup';e={$_.DesktopGroupName}}, @{n='IncludedUsers';e={$_.IncludedUsers.Name -join ';'}}, AllowedProtocols } "AccessPolicyRules"
    Try-Save { Get-BrokerEntitlementPolicyRule @p | Select Name, Enabled, DesktopGroupUid, PublishedName, @{n='IncludedUsers';e={$_.IncludedUsers.Name -join ';'}} } "EntitlementRules"
    Try-Save { Get-BrokerRebootScheduleV2 @p | Select Name, DesktopGroupName, Enabled, Frequency, Day, StartTime, RebootDuration, WarningDuration } "RebootSchedules"
    Try-Save { Get-ConfigZone @p | Select Name, Description, IsPrimary } "Zones"

    Write-Host "== Machines & sessions (health snapshot) ==" -ForegroundColor Cyan
    $machines = Get-BrokerMachine @p -MaxRecordCount 100000
    Save ($machines | Select MachineName, CatalogName, DesktopGroupName, RegistrationState, PowerState, InMaintenanceMode, AgentVersion, OSType, SessionCount, LastDeregistrationReason, LastRegistrationTime, HostingServerName, IPAddress, FaultState) "Machines"
    Save ($machines | Group-Object AgentVersion | Select Count, Name) "VDA_Versions"
    Save ($machines | ? { $_.RegistrationState -ne 'Registered' -and $_.PowerState -eq 'On' } | Select MachineName, DesktopGroupName, RegistrationState, LastDeregistrationReason, LastDeregistrationTime) "Machines_Unregistered_PoweredOn"
    Save ($machines | ? InMaintenanceMode | Select MachineName, DesktopGroupName, CatalogName) "Machines_InMaintenance"
    Try-Save { Get-BrokerSession @p -MaxRecordCount 100000 | Group-Object DesktopGroupName | Select Count, Name } "Sessions_ByDeliveryGroup"

    Write-Host "== Logging ==" -ForegroundColor Cyan
    Try-Save { Get-LogHighLevelOperation @p -MaxRecordCount 500 -SortBy '-StartTime' | ? { $_.StartTime -ge (Get-Date).AddDays(-30) } | Select StartTime, User, Text, IsSuccessful, Source } "ConfigLog_Last30Days"
}

# ---------- StoreFront (only if this is a StoreFront server) ----------
$sfMod = "C:\Program Files\Citrix\Receiver StoreFront\PowerShellSDK\Modules\Citrix.StoreFront"
if (Test-Path $sfMod) {
    Write-Host "== StoreFront ==" -ForegroundColor Cyan
    Import-Module Citrix.StoreFront -ErrorAction SilentlyContinue
    Try-Save { Get-STFDeployment | Select SiteId, HostBaseUrl } "SF_Deployment"
    Try-Save { Get-STFServerGroup | Select HostBaseUrl, @{n='Servers';e={$_.ClusterMembers.Hostname -join ';'}} } "SF_ServerGroup"
    Try-Save { Get-STFStoreService | Select Name, VirtualPath, FriendlyName, @{n='Farms';e={($_.FarmsConfiguration.Farms | % { "$($_.FarmName):$($_.Servers -join ',')" }) -join ' | '}} } "SF_Stores"
    Try-Save { Get-STFWebReceiverService | Select Name, VirtualPath } "SF_ReceiverForWeb"
    Try-Save { Get-STFRoamingGateway | Select Name, GatewayUrl, LogonType, CallbackUrl, Version } "SF_Gateways"
}

# Local certificates (useful on DDC/StoreFront: XML/TLS bindings)
Try-Save { Get-ChildItem Cert:\LocalMachine\My | Select Subject, FriendlyName, NotAfter, Thumbprint, @{n='DaysLeft';e={($_.NotAfter - (Get-Date)).Days}} } "LocalCerts_$env:COMPUTERNAME"

if (-not $NoTranscript) { Stop-Transcript | Out-Null }
Write-Host "`nDone. Output: $OutPath" -ForegroundColor Green
Write-Host "Also collect manually: NetScaler/Gateway ('show ns version', 'show ha node', 'show ssl certKey', 'show vpn vserver'), License Server expiry, PVS (if used), WEM/FSLogix config." -ForegroundColor Yellow
'@

$script:OpsScriptNames['vCenter'] = 'Discover-vCenter.ps1'
$script:OpsScripts['vCenter'] = @'
<#
.SYNOPSIS
  READ-ONLY vCenter / ESXi discovery using VMware PowerCLI. Exports CSV inventory.
.DESCRIPTION
  (Ops Trainer copy: -NoTranscript when the app runs it; -OutPath defaults beside this script.)
  Makes NO changes. Requires PowerCLI (Install-Module VCF.PowerCLI or VMware.PowerCLI from an
  approved repo). Use a read-only vCenter role. Run once per vCenter.
.EXAMPLE
  .\Discover-vCenter.ps1 -vCenter vcsa01.corp.contoso.com -OutPath C:\Discovery\vCenter
#>
param(
    [Parameter(Mandatory)][string[]]$vCenter,
    [string]$OutPath = (Join-Path $PSScriptRoot 'Discovery\vCenter'),
    [int]$SnapshotAgeDays = 3,
    [pscredential]$Credential,
    [switch]$NoTranscript
)
$ErrorActionPreference = 'Continue'
Import-Module VMware.VimAutomation.Core -ErrorAction Stop
Set-PowerCLIConfiguration -Scope Session -InvalidCertificateAction Warn -Confirm:$false | Out-Null

function Save($obj, $name) {
    $file  = Join-Path $script:vOut "$name.csv"
    $items = @($obj | Where-Object { $null -ne $_ })
    if ($items.Count -eq 0) {
        # Query returned nothing (e.g. no FGPPs, no trusts) - write a placeholder so the gap is visible
        [pscustomobject]@{ Result = 'None found'; Collected = (Get-Date) } | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
        Write-Host "  -> $name.csv (none found)" -ForegroundColor DarkYellow
        return
    }
    $items | Export-Csv -Path $file -NoTypeInformation -Encoding UTF8
    Write-Host "  -> $name.csv ($($items.Count) rows)" -ForegroundColor DarkGray
}
function Try-Save([scriptblock]$sb, $name) { try { Save (& $sb) $name } catch { Write-Warning "$name failed: $_" } }

$cred = if ($Credential) { $Credential } else { Get-Credential -Message "vCenter read-only account" }
foreach ($vc in $vCenter) {
    $script:vOut = Join-Path $OutPath $vc
    New-Item -ItemType Directory -Path $script:vOut -Force | Out-Null
    if (-not $NoTranscript) { Start-Transcript -Path (Join-Path $script:vOut "transcript_$(Get-Date -f yyyyMMdd_HHmm).txt") | Out-Null }
    $srv = Connect-VIServer -Server $vc -Credential $cred -ErrorAction Stop
    $si  = Get-View ServiceInstance -Server $srv

    Write-Host "== vCenter $vc ==" -ForegroundColor Cyan
    Save ([pscustomobject]@{
        Name = $srv.Name; Version = $srv.Version; Build = $srv.Build
        ProductLine = $si.Content.About.ProductLineId; FullName = $si.Content.About.FullName
        InstanceUuid = $si.Content.About.InstanceUuid
    }) "vCenter"

    # Licensing
    $lm = Get-View $si.Content.LicenseManager
    Save ($lm.Licenses | Select Name, EditionKey, Total, Used, CostUnit,
          @{n='Expiration';e={ ($_.Properties | ? Key -eq 'expirationDate').Value }},
          @{n='KeyLast5';e={ $_.LicenseKey.Substring($_.LicenseKey.Length-5) }}) "Licenses"

    # Topology
    Try-Save { Get-Datacenter | Select Name } "Datacenters"
    Try-Save { Get-Cluster | Select Name, @{n='Datacenter';e={(Get-Datacenter -Cluster $_).Name}}, HAEnabled, HAAdmissionControlEnabled, HAFailoverLevel, DrsEnabled, DrsAutomationLevel, EVCMode, VsanEnabled,
               @{n='Hosts';e={($_ | Get-VMHost).Count}}, @{n='VMs';e={($_ | Get-VM).Count}} } "Clusters"

    $hosts = Get-VMHost
    Save ($hosts | Select Name, @{n='Cluster';e={$_.Parent.Name}}, ConnectionState, PowerState, Version, Build, Manufacturer, Model,
          @{n='Serial';e={ (Get-View $_.Id -Property Hardware.SystemInfo).Hardware.SystemInfo.SerialNumber }},
          ProcessorType, NumCpu, @{n='MemGB';e={[math]::Round($_.MemoryTotalGB,0)}}, MaxEVCMode,
          @{n='CpuUsePct';e={[math]::Round($_.CpuUsageMhz/$_.CpuTotalMhz*100,0)}},
          @{n='MemUsePct';e={[math]::Round($_.MemoryUsageGB/$_.MemoryTotalGB*100,0)}},
          @{n='BIOS';e={(Get-View $_.Id -Property Hardware.BiosInfo).Hardware.BiosInfo.BiosVersion}}) "Hosts"
    Try-Save { $hosts | % { $h=$_; Get-VMHostNtpServer -VMHost $h | % { [pscustomobject]@{Host=$h.Name; NTP=$_} } } } "Hosts_NTP"
    Try-Save { $hosts | % { $n = Get-VMHostNetwork -VMHost $_; [pscustomobject]@{Host=$_.Name; DNS=($n.DnsAddress -join ';'); Domain=$n.DomainName; Gateway=$n.VMKernelGateway} } } "Hosts_DNS"
    Try-Save { $hosts | Get-VMHostService | ? { $_.Key -in 'TSM-SSH','TSM','ntpd' } | Select VMHost, Key, Running, Policy } "Hosts_Services_SSH_NTP"
    Try-Save { $hosts | Get-VMHostNetworkAdapter -VMKernel | Select VMHost, Name, IP, SubnetMask, PortGroupName, ManagementTrafficEnabled, VMotionEnabled, VsanTrafficEnabled, FaultToleranceLoggingEnabled } "Hosts_VMkernel"
    Try-Save { $hosts | Get-VMHostHba -Type FibreChannel,IScsi -ErrorAction SilentlyContinue | Select VMHost, Device, Type, Model, Status } "Hosts_HBAs"

    # Networking
    Try-Save { Get-VirtualSwitch -Standard | Select VMHost, Name, Mtu, @{n='Uplinks';e={$_.Nic -join ';'}} } "vSwitch_Standard"
    Try-Save { Get-VDSwitch | Select Name, Version, Mtu, NumUplinkPorts, @{n='Hosts';e={($_ | Get-VMHost).Count}} } "vSwitch_Distributed"
    Try-Save { Get-VirtualPortGroup | Select Name, VLanId, @{n='Switch';e={$_.VirtualSwitchName}}, @{n='VDS_VLAN';e={$_.ExtensionData.Config.DefaultPortConfig.Vlan.VlanId}} } "PortGroups"

    # Storage
    Try-Save { Get-Datastore | Select Name, Type, @{n='CapacityGB';e={[math]::Round($_.CapacityGB)}}, @{n='FreeGB';e={[math]::Round($_.FreeSpaceGB)}},
               @{n='FreePct';e={[math]::Round($_.FreeSpaceGB/$_.CapacityGB*100,1)}}, State,
               @{n='Hosts';e={($_.ExtensionData.Host).Count}}, @{n='FileSystemVersion';e={$_.FileSystemVersion}} } "Datastores"
    Try-Save { Get-DatastoreCluster | Select Name, SdrsAutomationLevel, CapacityGB, FreeSpaceGB } "DatastoreClusters"

    # VMs
    $vms = Get-VM
    Save ($vms | Select Name, PowerState, @{n='GuestOS';e={$_.Guest.OSFullName}}, NumCpu, MemoryGB,
          @{n='ProvisionedGB';e={[math]::Round($_.ProvisionedSpaceGB)}}, @{n='UsedGB';e={[math]::Round($_.UsedSpaceGB)}},
          @{n='Host';e={$_.VMHost.Name}}, @{n='Cluster';e={$_.VMHost.Parent.Name}}, @{n='Folder';e={$_.Folder.Name}},
          HardwareVersion, @{n='ToolsStatus';e={$_.ExtensionData.Guest.ToolsVersionStatus2}},
          @{n='IP';e={$_.Guest.IPAddress -join ';'}}, @{n='Datastores';e={($_.DatastoreIdList | % { (Get-View $_ -Property Name).Name }) -join ';'}}, Notes) "VMs"
    Save (Get-Template | Select Name, @{n='Folder';e={$_.Folder.Name}}) "Templates"
    Try-Save { Get-ContentLibrary -ErrorAction Stop | Select Name, Type, @{n='Datastore';e={$_.Datastore.Name}} } "ContentLibraries"
    Save ($vms | Get-Snapshot | Select @{n='VM';e={$_.VM.Name}}, Name, Description, Created, @{n='SizeGB';e={[math]::Round($_.SizeGB,1)}},
          @{n='AgeDays';e={((Get-Date)-$_.Created).Days}} | Sort AgeDays -Desc) "Snapshots"
    Save ($vms | ? { $_.ExtensionData.Runtime.ConsolidationNeeded } | Select Name) "VMs_NeedConsolidation"

    # Health: alarms, permissions, roles
    $alarms = foreach ($e in @(Get-View -ViewType Datacenter -Property Name,TriggeredAlarmState) + @(Get-View -ViewType HostSystem -Property Name,TriggeredAlarmState) + @(Get-View -ViewType VirtualMachine -Property Name,TriggeredAlarmState)) {
        foreach ($t in $e.TriggeredAlarmState) {
            [pscustomobject]@{ Entity=$e.Name; Alarm=(Get-View $t.Alarm -Property Info.Name).Info.Name; Status=$t.OverallStatus; Time=$t.Time; Acknowledged=$t.Acknowledged }
        }
    }
    Save $alarms "Alarms_Triggered"
    Try-Save { Get-AlarmDefinition | ? Enabled | Select Name, @{n='Entity';e={$_.Entity.Name}}, @{n='HasEmailAction';e={[bool]($_ | Get-AlarmAction -ActionType SendEmail -ErrorAction SilentlyContinue)}} } "AlarmDefinitions_Enabled"
    Try-Save { Get-VIPermission | Select Principal, Role, @{n='Entity';e={$_.Entity.Name}}, Propagate, IsGroup } "Permissions"
    Try-Save { Get-VIRole | ? { -not $_.IsSystem } | Select Name, @{n='PrivilegeCount';e={$_.PrivilegeList.Count}} } "Roles_Custom"
    Try-Save { Get-VIEvent -Start (Get-Date).AddDays(-7) -MaxSamples 5000 | ? { $_ -is [VMware.Vim.AlarmStatusChangedEvent] -or $_.GetType().Name -match 'Error|Failed|Disconnected' } |
               Select CreatedTime, @{n='Type';e={$_.GetType().Name}}, FullFormattedMessage -First 1000 } "Events_Problems_7d"

    Disconnect-VIServer -Server $srv -Confirm:$false
    if (-not $NoTranscript) { Stop-Transcript | Out-Null }
}
Write-Host "`nDone. Output: $OutPath" -ForegroundColor Green
Write-Host "Also check manually in VAMI (https://<vcsa>:5480): Health, Backup schedule, Update, Time sync, Certificates expiry." -ForegroundColor Yellow
'@


function Get-OpsDiscoveryScript {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [ValidateSet('AD', 'SCCM', 'Citrix', 'vCenter')] [string]$Platform)
    return [string]$script:OpsScripts[$Platform]
}

function Get-OpsDiscoveryScriptName {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [ValidateSet('AD', 'SCCM', 'Citrix', 'vCenter')] [string]$Platform)
    return [string]$script:OpsScriptNames[$Platform]
}
