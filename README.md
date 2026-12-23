# Dockyard

<img src="Resources/Dockyard-Icon.png" alt="Dockyard stacked-container application icon" width="96">

**DDEV for macOS**
Your local development, under control.

Dockyard is a native SwiftUI workspace for existing DDEV projects on macOS 15 and later. It uses your local DDEV and Docker installations and the WP-CLI bundled in DDEV’s web container. Its built-in terminal uses libghostty’s PTY backend.

Dockyard 1.3.3 adds a detachable menu bar drawer, a stacked-container icon and optional automatic Dock hiding. The Environment Manager works with existing DDEV projects. Review configuration edits, switch PHP, control Xdebug, reuse environment presets, open the database in an installed client, and run project diagnostics. [Environment Manager guide](ENVIRONMENT.md)

## Open Dockyard

1. Install and start a supported [Docker provider](https://docs.ddev.com/en/stable/users/install/docker-installation/), then [install DDEV](https://docs.ddev.com/en/stable/users/install/ddev-installation/).
2. Download the DMG from the [latest stable Dockyard release](https://github.com/matthewjrallen/dockyard/releases/latest), open it and drag Dockyard to Applications. For a source build, follow [BUILD.md](BUILD.md).
3. Open Dockyard. Use **File → Open DDEV Project** to open an existing configured folder or **Settings → Integrations** to choose executable paths.

## Create a DDEV project

Use **File → New Project** or Command + N. Choose a project type and website source, check the environment, and review the changes before creating the project. Existing folders with DDEV configuration can be opened with their original settings. Configure reusable presets and defaults in **Settings → Project Creation**.

The wizard can install a new WordPress site, reuse existing website files, or import a trusted SQL backup. For WordPress imports, use **Preview WordPress URL Migration** after creation to inspect a serialisation-aware WP-CLI dry run. Keep administrator credentials before closing the wizard if you need them later.

## Workspace

- Search, sort, filter and favourite projects. Double-click a project to open details.
- Start, stop and restart projects. Open the project folder in your chosen editor or use **Open Website** in the project header. Additional actions include Mailpit, Finder, a configured editor and an external terminal.
- View configuration, including override files and raw YAML, and read service logs.
- Export SQL or Gzip SQL, manage backups and import trusted dumps. The default destination is the project’s backups folder.
- Inspect WordPress, preview replacements, export transformed SQL or back up and modify the local database.
- In a running WordPress project, right-click a backup and choose **Search & Replace and Export…**. Dockyard reads the selected backup in a temporary database and saves a separate SQL or Gzip SQL file. Use a trusted backup for a single WordPress installation.
- Monitor the local Docker engine and actual DDEV container usage. Open Activity Log for recent Dockyard commands.
- Open the project terminal with the terminal button or Control + backtick. Project sessions remain active while hidden.

## Menu bar companion

<a href="Tests/Verification/menu-bar-drawer.jpg"><img src="Tests/Verification/menu-bar-drawer.jpg" alt="Dockyard’s attached menu bar drawer in Tidal Light" width="320"></a>
<a href="Tests/Verification/detached-drawer.jpg"><img src="Tests/Verification/detached-drawer.jpg" alt="The detached Dockyard companion in Amethyst Dark" width="410"></a>

Click the Dockyard mark and running count in the menu bar to open the companion. Search and sort projects, collapse a section, or expand a project for its quick actions. The project menu also opens exports, logs, Finder and the integrated terminal. **Docker Resources** expands to show aggregate usage and a link to the workspace dashboard.

Use **Detach Drawer** to move the companion to a resizable window. **Reattach to Menu Bar** returns it to the menu bar. Closing the detached window returns the companion to its attached mode. Dockyard restores the detached frame and keeps your search, expanded projects and scroll position as you switch between presentations.

Use **Quick Backup** for the saved destination, filename, compression and database. **Export Database As** opens the export sheet. Dockyard asks before temporarily starting a stopped project for Quick Backup. Use **Actions → Back Up All Projects** to select multiple projects and opt into temporary startup. Quitting Dockyard leaves running DDEV projects and Docker containers running.

**Settings → External Applications** lets you select a Code Editor and Database Client independently. The editor opens the project root. The database action verifies the project and resolves its current published port. For clients that accept a database URL, Dockyard opens the selected application with those fields. Use **Database Connection Details** for manual setup and **Copy Password** if the client prompts for it.

**Settings → Menu Bar** controls the status item format, project sorting, refresh intervals, notifications, global keyboard shortcut and launch at login. Choose Dock and Menu Bar, Menu Bar Only or Dock Only. The global shortcut starts unassigned. Time-based reminders and automatic shutdown start disabled. Timing begins when Dockyard observes a running project. Automatic shutdown requires a delivered warning and skips projects with open Dockyard terminal sessions or protected operations.

In **Settings → General**, enable **Hide Dock icon when no windows are open** to keep Dockyard in the menu bar after closing the workspace, Settings and any detached drawer. The Dock icon returns when a standalone window opens. The setting applies in **Dock and Menu Bar** mode, and minimised windows count as open.

## Appearance and updates

Use **Settings → Appearance** to choose a colour theme and Light, Dark or Match System. Dockyard looks for the configured WordPress Site Icon first, followed by an Apple Touch Icon or favicon in the active theme. It also discovers local site icons for other projects. Control individual project icons from the project context menu.

Dockyard receives signed updates through Sparkle. **Stable** is the default in **Settings → Updates → Update Channel**. Select **Pre-release** to also receive preview builds. [Latest stable release](https://github.com/matthewjrallen/dockyard/releases/latest) · [Release process](RELEASING.md)

## Database behaviour

[Search & Replace layout at the default and smallest workspace sizes](Tests/Verification/search-replace-dialog.jpg)

Imports require confirmation. Dockyard verifies the local DDEV project and database container. When the pre-import backup option is enabled, a backup failure cancels the import. A failed DDEV import can leave the target partially imported. Keep the backup until the restored site has been verified and import trusted SQL dumps only.

Exports stage files privately and use an atomic move that refuses to overwrite an existing file. The WordPress workflow uses WP-CLI’s serialisation-aware export and checks the generated schema and data. Local replacement requires a fresh preview and a successful backup. Review the selected table scope on multisite projects.

## Troubleshooting

- **DDEV or Docker unavailable** — check Settings → Integrations and verify that the local Docker engine is running. Dockyard supports Unix-socket contexts.
- **Project folder moved** — open the configured folder. Dockyard checks the project’s name and directory before changing its state.
- **WordPress unavailable** — check that WordPress runs inside the project and uses the standard local DDEV database. Custom database and persistent cache drop-ins are outside the supported integration.
- **Export name exists** — supply a new name and ensure the destination has space for staging.
- **Updates unavailable**. Early previews require one manual installation of a Sparkle-configured build. See [RELEASING.md](RELEASING.md) for feed and signature checks.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the implementation, [ROADMAP.md](ROADMAP.md) for limitations and [LICENSE](LICENSE) for the outstanding repository licence decision.
