# SCCM App Manager

Application lifecycle, collections and devices for one or more ConfigMgr sites,
as one portable EXE (`SCCMAppManagerLite.exe`). Built on AppTemplate; it
replaces `SCCM_App_Lifecycle_Manager.ps1` v8.4.

| Tab | What it does |
|---|---|
| Overview | How the tool works |
| Software | Every application: deployments + targeted / installed / failed counts; **Create Application Update**, deploy, status, export / create from JSON, content |
| Collections | Every collection: members + deployment counts; members with install status, add devices, deploy here |
| Devices | Every device: collection + targeted-deployment counts; multi-select -> Add to collection |
| Environment | One environment per site (A30, CA1); the SCCM Site page holds the site's settings |

- **Create Application Update** (Software tab > right-click an application):
  pick the new installer (MSI / EXE / PS1 ...); its version is read from the file.
  One window shows current vs new - name, version, detection version
  (`$displayversion` line), content folder, commands, detection script - plus
  every file of the current content folder (old installer unticked, new installer
  added in its place) and every line in a wrapper script / text file that names
  the old installer, version or ProductCode (each ticked separately; ProductCode
  changes inside scripts start unticked). Create shows the exact PowerShell, then
  makes the new folder, copies, edits the new copies and creates the application
  (same SCCM folder and icon; optional supersede and content distribution). The
  old application and folder are never changed. Phase 1 handles applications with
  one Script deployment type and a detection script; requirements, dependencies
  and custom return codes are listed, not copied.
- **Detect this version or newer** (Create Application Update, on by default for
  the standard `$displayversion` script): `[version]$dv -ge [version]$displayversion`,
  exact match as fallback - a device that is already newer is not downgraded.
- **Deploy to production** (right-click the new version, after your test deployment):
  copies the previous version's deployments (test collections left out; a collection
  with a version in its name is swapped for `<name> Installed` / `<name> Not Installed`),
  or for new software asks *Available to all* / *Licensed*. Missing collections are
  created (admin): `<name> Installed` (installed-software query), `<name> Not Installed`
  (the picked "everyone" collection minus Installed), `<name> Available` (manual). Then
  the older versions' production deployments are deleted (admin). Collections are never
  changed by an update.
- **Check product collections** (right-click): the product's three collections
  (found by name), creates the missing ones without deploying anything (admin), and
  lists its per-version collections that can be deleted once nothing uses them.
- **Multi-site:** pick the environment (site) on the Environment tab. *Export to
  JSON* saves `<AppBaseName>_<SITE>.json` in the JSON folder; *Create from JSON*
  creates applications from such files; *Copy JSON to environment* re-points a
  JSON to another site (repository, content, icon, command paths) after a review.
- **Admin password** adds the destructive actions (remove members, delete
  deployments / applications / collections / device records, retire, new /
  rename collection, clear PXE). User password: everything else.
- **Requirements:** reading uses CIM (DCOM) to the SMS Provider. Update, create,
  deploy, export and content actions need the ConfigMgr console (its PowerShell module
  is loaded on first use).
- **Logs:** `<data root>\Logs\Session.log`, `<environment>.log` (every change
  made in SCCM), `perf.csv` (timings), `Robocopy\`.

The rest of this file is the template's guide (builds, sealing, updates).

## Engine (AppTemplate)

Building, the Dev / Lite EXEs, passwords, environments, tiers, logging, hover help
and the command window are the template's and the same in every tool: see
[`template/Source/README.md`](../../../template/Source/README.md) in the admin-tools
repository. Build with `Build-App.cmd` in the project folder: it makes
`SCCMAppManagerDev.exe` (developer build, never hand it out) and, with the passwords you
type, `SCCMAppManagerLite.exe` (the sealed build to hand out).
