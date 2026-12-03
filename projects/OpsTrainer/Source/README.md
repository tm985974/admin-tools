# Ops Trainer

Self-training and discovery console for a new admin: the IT Ops Discovery master
list (what to learn and check in AD, SCCM, Citrix and vCenter) with your progress,
plus the read-only discovery scripts, run and compared from one portable EXE.
Built on AppTemplate.

| Tab | What it does |
|---|---|
| **Tasks** | The master list (`GEN-`, `AD-`, `CM-`, `CTX-`, `VC-` IDs). **Status**, **Last done** and **Notes** per domain; recurring tasks show when they are due again. **New task** / **Edit task** (kept in `Training\MyTasks.json`; **Delete task** brings a shipped task's text back). |
| **Questions** | What to find out, why, and who to ask. Your answers are kept per domain. |
| **Discovery** | Runs `Discover-AD/SCCM/Citrix/vCenter.ps1` for the active domain, in the background. The command window shows the call and the whole script first. **Save script as .ps1** and **Import output folder** for servers where the app cannot run. |
| **Results** | Every run, per domain and platform: a CSV in a filterable grid, text output, **Compare with previous run** (rows added / removed), **Open file**, **Delete run**. |
| **Data** | Where the data is kept, and encrypted packs: **Export pack** / **Import pack**. |
| **Environment** | One environment per domain. **Domain** (progress and answers are kept under it) and the **Discovery** page: AD domains, stale days, SCCM site code and server, Delivery Controller, vCenter servers, snapshot age. |

## Data that travels

`Config\AppOptions.json` sets `"PortableData": true` (template 1.2.1), so everything
lives in `OpsTrainerData\` beside the EXE. If that folder cannot be written, the
app uses `%LOCALAPPDATA%\OpsTrainerData` and says so.

```
OpsTrainerData\
  Training\Progress\<domain>.json    Status / Last done / Notes per task
  Training\Answers\<domain>.json     answers
  Training\MyTasks.json              your tasks and edits of shipped ones
  Discovery\<domain>\<AD|SCCM|Citrix|vCenter>\<yyyyMMdd_HHmm>\   CSVs, text output, run.log, run.json
  Scripts\  Packs\                   saved scripts, packs you made
  Settings\  Logs\  Config\          engine (environments of the Lite EXE, logs, config mirror)
```

**Packs** (`.opspack`): one file, AES-256-CBC + HMAC-SHA256 (encrypt-then-MAC), key
from the passphrase with PBKDF2 (200,000 rounds). The passphrase is typed each time
and never saved. Import shows what would change, then merges: per item the newer
`UpdatedUtc` wins; discovery runs are added when not present (never overwritten);
environments are added when missing (admin password or developer build).

## Content

`Config\Tasks.json`, `Questions.json` and `DiscoveryScripts.json` come from
`IT_Ops_Discovery_Master.xlsx` (sheets Master, Info Needed, Scripts). Keep the
columns and the ID scheme when updating them; new shipped rows show up by ID and
your progress is untouched.

The scripts are embedded in `Modules\Lite\Services_OpsScripts.psm1` (a `.ps1` under
`Modules` is not packed). They are the originals plus `-NoTranscript`, an `-OutPath`
default beside the script, and `-Credential` for vCenter.

## Rules

- Read-only: Get- / Test- / query commands only. Nothing here changes AD, SCCM,
  Citrix or vCenter.
- Windows PowerShell 5.1; no modules beyond RSAT, the CM console module, the Citrix
  SDK and PowerCLI.
- Discovery output holds account names, IPs and host names: it stays in the data
  folder and in packs you make. `OpsTrainerData\` is ignored by git.

## Engine (AppTemplate)

Building, the Dev / Lite EXEs, passwords, environments, tiers, logging, hover help
and the command window are the template's and the same in every tool: see
[`template/Source/README.md`](../../../template/Source/README.md) in the admin-tools
repository. Build with `Build-App.cmd` in the project folder: it makes
`OpsTrainerDev.exe` (developer build, never hand it out) and, with the passwords you
type, `OpsTrainerLite.exe` (the sealed build to carry from domain to domain).
