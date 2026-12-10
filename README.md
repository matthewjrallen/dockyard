# Dockyard

**DDEV for macOS**
Your local development, under control.

Dockyard is a native SwiftUI workspace for existing DDEV projects on macOS 15 and later. It uses your local DDEV and Docker installations and the WP-CLI bundled in DDEV’s web container. Its built-in terminal uses libghostty’s PTY backend.

Dockyard 1.3 adds a native menu bar companion. The Environment Manager works with existing DDEV projects. Review configuration edits, switch PHP, control Xdebug, reuse environment presets, open the database in an installed client, and run project diagnostics. [Environment Manager guide](ENVIRONMENT.md)

## Open Dockyard

1. Install and start a supported [Docker provider](https://docs.ddev.com/en/stable/users/install/docker-installation/), then [install DDEV](https://docs.ddev.com/en/stable/users/install/ddev-installation/).
2. Open the Dockyard DMG and drag Dockyard to Applications. For a source build, follow [BUILD.md](BUILD.md).
3. Open Dockyard. Use **File → Open DDEV Project** to open an existing configured folder or **Settings → Integrations** to choose executable paths.

## Create a DDEV project

Use **File → New Project** or Command + N. Choose a project type and website source, check the environment, and review the changes before creating the project. Existing folders with DDEV configuration can be opened with their original settings. Configure reusable presets and defaults in **Settings → Project Creation**.

The wizard can install a new WordPress site, reuse existing website files, or import a trusted SQL backup. For WordPress imports, use **Preview WordPress URL Migration** after creation to inspect a serialisation-aware WP-CLI dry run. Keep administrator credentials before closing the wizard if you need them later.

## Workspace

- Search, sort, filter and favourite projects. Double-click a project to open details.
- Start, stop and restart projects. Use **Open in VS Code** and **Open Website** in the project header. Additional actions include Mailpit, Finder, a configured editor and an external terminal.
- View configuration, including override files and raw YAML, and read service logs.
- Export SQL or Gzip SQL, manage backups and import trusted dumps. The default destination is the project’s backups folder.
- Inspect WordPress, preview replacements, export transformed SQL or back up and modify the local database.
- In a running WordPress project, right-click a backup and choose **Search & Replace and Export…**. Dockyard reads the selected backup in a temporary database and saves a separate SQL or Gzip SQL file. Use a trusted backup for a single WordPress installation.
- Monitor the local Docker engine and actual DDEV container usage. Open Activity Log for recent Dockyard commands.
- Open the project terminal with the terminal button or Control + backtick. Project sessions remain active while hidden.

## Menu bar companion

Click the Dockyard icon in the macOS menu bar to see favourites, running and stopped projects. Start a stopped project with its play button. Select a row for quick actions or open its actions menu for exports, logs, Finder and the integrated terminal. Open the Docker resource overview to see the full workspace dashboard.

Use **Quick Backup** for the saved destination, filename, compression and database. **Export Database As** opens the export sheet. Dockyard asks before temporarily starting a stopped project for Quick Backup. Use **Actions → Back Up All Projects** to select multiple projects and opt into temporary startup. Quitting Dockyard leaves running DDEV projects and Docker containers running.

**Settings → Menu Bar** controls the status item format, project sorting, refresh intervals, notifications, global keyboard shortcut and launch at login. Choose Dock and Menu Bar, Menu Bar Only or Dock Only. The global shortcut starts unassigned. Time-based reminders and automatic shutdown start disabled. Timing begins when Dockyard observes a running project. Automatic shutdown requires a delivered warning and skips projects with open Dockyard terminal sessions or protected operations.

## Appearance and updates

Use **Settings → Appearance** to choose a colour theme and Light, Dark or Match System. Dockyard looks for the configured WordPress Site Icon first, followed by an Apple Touch Icon or favicon in the active theme. It also discovers local site icons for other projects. Control individual project icons from the project context menu.

Use **Settings → Updates → Update Channel** to opt into Pre-release. Stable is the default. Starting with 1.3.1, Dockyard offers signed Sparkle updates in the Pre-release channel. GitHub Releases also provides a DMG for manual installation. [GitHub Releases](https://github.com/matthewjrallen/dockyard/releases) · [Release process](RELEASING.md)

## Database behaviour

Imports require confirmation. Dockyard verifies the local DDEV project and database container. When the pre-import backup option is enabled, a backup failure cancels the import. A failed DDEV import can leave the target partially imported. Keep the backup until the restored site has been verified and import trusted SQL dumps only.

Exports stage files privately and use an atomic move that refuses to overwrite an existing file. The WordPress workflow uses WP-CLI’s serialisation-aware export and checks the generated schema and data. Local replacement requires a fresh preview and a successful backup. Review the selected table scope on multisite projects.

## Troubleshooting

- **DDEV or Docker unavailable** — check Settings → Integrations and verify that the local Docker engine is running. Dockyard supports Unix-socket contexts.
- **Project folder moved** — open the configured folder. Dockyard checks the project’s name and directory before changing its state.
- **WordPress unavailable** — check that WordPress runs inside the project and uses the standard local DDEV database. Custom database and persistent cache drop-ins are outside the supported integration.
- **Export name exists** — supply a new name and ensure the destination has space for staging.
- **Updates unavailable**. Early previews require one manual installation of a Sparkle-configured build. See [RELEASING.md](RELEASING.md) for feed and signature checks.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the implementation, [ROADMAP.md](ROADMAP.md) for limitations and [LICENSE](LICENSE) for the outstanding repository licence decision.
