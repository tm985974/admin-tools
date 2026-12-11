# Ops Trainer

Self-training and discovery console for a new admin: the IT Ops Discovery master
list (what to learn and check in AD, SCCM, Citrix and vCenter) with your progress,
plus the read-only discovery scripts, run and compared from one portable EXE.
Built on AppTemplate.

| Tab | What it does |
|---|---|
| **Start here** | Where you are in each technology for the active domain, and what to do next. |
| **Active Directory**, **SCCM**, **Citrix**, **vSphere** | One tab per technology, each with the same sub tabs: **Tasks** (the master list for that area: Status, Last done, your notes, when it is due again), **Questions** (one question per ID, answered by discovery where possible, or by you; **Compare domains**), **Discovery** (its settings, a readiness line, **Run discovery**, notes, and the readable report). |
| **General** | Cross-platform tasks and questions, and the **Glossary**. |
| **Data** | Where the data is kept, and encrypted packs: **Export pack** / **Import pack**. |
| **Settings** | One environment per domain: the **Domain** field decides where progress, answers, notes and discovery are filed. |

Technical terms (about 150, `Config\Glossary.json`) are underlined in every readable
page: rest the mouse on one for what it stands for, what it is and why it matters.

The **report** is one page per technology: a bold title per section, what it is and why
it matters, then the data - counts and breakdowns for the big categories (users,
computers, devices, VDA machines), full lists for apps, packages, VMs and hosts
(`Config\ReportSections.json`). It says **DISCOVERED** (when, which computer) or
**ENTERED MANUALLY** (your notes), shows problems from the run log and what changed
since the previous run.

## Data that travels

Everything lives in the `Settings\` folder beside the EXE (template 1.3), like every
tool in the repo. Copy the EXE together with that folder and all your data comes
along. If the folder cannot be written, the app runs on its built-in settings and
says so.

```
Settings\
  Environments.json, ...             settings (built into the EXEs at the next build)
  Training\Progress\<domain>.json    Status / Last done / Notes per task
  Training\Answers\<domain>.json     answers (Source: Discovered | Manual, Evidence)
  Training\Settings\<domain>.json    discovery settings (site code, vCenters ...)
  Training\Notes\<domain>.json       your journal notes per technology
  Training\MyTasks.json              your tasks and edits of shipped ones
  Discovery\<domain>\<AD|SCCM|Citrix|vCenter>\<yyyyMMdd_HHmm>\   CSVs, text output, run.log, run.json
  Scripts\  Packs\  Logs\  Built-in\
```

Sub folders are never built into an EXE (discovery output holds account names and
IPs); they travel by copying the folder or with packs.

**Packs** (`.opspack`): one file, AES-256-CBC + HMAC-SHA256 (encrypt-then-MAC), key
from the passphrase with PBKDF2 (200,000 rounds). The passphrase is typed each time
and never saved. Import shows what would change, then merges: per item the newer
`UpdatedUtc` wins; discovery runs are added when not present (never overwritten);
environments are added when missing (admin password or developer build).

## Content

`Config\Tasks.json` and `DiscoveryScripts.json` come from
`IT_Ops_Discovery_Master.xlsx` (sheets Master and Scripts). Keep the columns and the
ID scheme when updating them; new shipped rows show up by ID and your progress is
untouched. `Questions.json` is the "Info Needed" sheet split into one question per ID
(81), each with an answer type and, where discovery can answer it, the rule
(`Modules\Lite\Services_OpsAnswers.psm1`); `OldIds` maps the 1.0 IDs.

The scripts are embedded in `Modules\Lite\Services_OpsScripts.psm1` (a `.ps1` under
`Modules` is not packed). They are the originals plus `-NoTranscript`, an `-OutPath`
default beside the script, and `-Credential` for vCenter.

## Rules

- Read-only: Get- / Test- / query commands only. Nothing here changes AD, SCCM,
  Citrix or vCenter.
- Windows PowerShell 5.1; no modules beyond RSAT, the CM console module, the Citrix
  SDK and PowerCLI.
- Discovery output holds account names, IPs and host names: it stays in the data
  folder and in packs you make. `Settings\` is ignored by git.

## Engine (AppTemplate)

Building, the Dev / Lite EXEs, passwords, environments, tiers, logging, hover help
and the command window are the template's and the same in every tool: see
[`template/Source/README.md`](../../../template/Source/README.md) in the admin-tools
repository. Build with `Build-App.cmd` in the project folder: it makes
`OpsTrainerDev.exe` (developer build, never hand it out) and, with the passwords you
type, `OpsTrainerLite.exe` (the sealed build to carry from domain to domain).
