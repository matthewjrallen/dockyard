# Changelog

## 1.3.3

Dockyard’s first stable public release is available on both Sparkle update channels.

- **WordPress Search & Replace.** The database backup dialog now fits smaller workspace windows. The form scrolls while its actions stay visible. ([#51](https://github.com/matthewjrallen/dockyard/issues/51))
- **Icon and menu bar companion.** A stacked-container icon pairs with a refreshed menu bar mark. Detach the drawer into a resizable window and reattach it with your place preserved. The drawer also has larger project cards, collapsible sections and a shared action toolbar. Set your preferred editor and database client in External Applications. ([#54](https://github.com/matthewjrallen/dockyard/issues/54))
- **Automatic Dock visibility.** In Dock and Menu Bar mode, you can hide the Dock icon when the last standalone window closes. Opening the workspace, Settings or the detached drawer brings it back. Minimised windows count as open. ([#52](https://github.com/matthewjrallen/dockyard/issues/52))

## 1.3.2

- Keep WordPress site details visible if the plugin or theme list fails to load.
- Use the configured WordPress Site Icon when available, then look for an Apple Touch Icon or favicon in the active theme.
- Preview WordPress search and replace from a database backup and save a separate SQL or Gzip SQL export.
- Add spacing around the recent and in-progress operations in the menu bar companion.

## 1.3.1

- Offer Dockyard updates through the Sparkle Pre-release channel using the existing update key. The GitHub pre-release also includes a universal DMG for manual installation.

## 1.3.0

- Keep Dockyard in the macOS menu bar when the workspace is closed. Search, filter and favourite DDEV projects, start or stop them, and open websites, VS Code and database clients from the companion.
- View Docker availability, running project counts and DDEV CPU and memory usage. The workspace and companion share resource samples, project state, icons and Activity Log.
- Quick Backup uses saved database, compression and destination preferences. Batch exports can temporarily start selected stopped projects and then restore them to their previous state.
- Configure Dock and menu bar visibility, launch at login, global keyboard access, notifications and optional time-based shutdown in Menu Bar settings.
- Restore Xdebug command compatibility with DDEV 1.25.6. Ignore DDEV’s inactive example files when checking a database migration’s configuration.
- Open Settings or check the selected Sparkle channel directly from the companion. This release is distributed as a manual-download pre-release.

## 1.2.1

- Open a project root in Visual Studio Code or open its verified DDEV website directly from project details. Dockyard can start stopped projects before opening the site.
- Identify projects by their local Apple Touch Icon, WordPress Site Icon or favicon, with cached thumbnails and optional managed custom images.
- Choose Cinder, Fern, Tidal, Amethyst, Carbon or System in Appearance settings. Match macOS appearance or choose Light or Dark independently.
- Select Stable or Pre-release in Updates for signed Sparkle feeds. GitHub releases are available as manual downloads.

## 1.2.0

- Edit existing DDEV projects with native General, PHP, Web Server, Database, Node.js and Advanced configuration controls.
- Review drafts, restart the selected project on request, recover previous Dockyard settings and reuse New Project Wizard presets on existing projects.
- View runtime PHP and Xdebug status, toggle Xdebug, configure VS Code debugging and open the local database in supported DDEV clients.
- Run project diagnostics with optional file, network and WordPress integrity checks.
- Prepare selected MySQL and MariaDB upgrades with a verified SQL export, protected configuration backup and exact project volume confirmation.

## 1.1.0

- Create DDEV projects with the native New Project Wizard. Start with an empty folder, existing files, a reviewed ZIP archive or a Git clone.
- Configure PHP, Node.js, web server, database, document root, hostnames and Xdebug, with reusable presets.
- Set up WordPress, optionally install Bedrock or Laravel through Composer, and import SQL backups through the existing database tools.
- Review optional WordPress URL migrations in the existing WP-CLI dry-run workflow.
- Track creation and recovery through progress and activity logging. Project creation holds a critical-operation lease.

## 1.0.0

- Native macOS workspace for registered DDEV projects, with lifecycle controls, project details, logs, and Finder, browser, editor, and Terminal integration.
- Database import, SQL and Gzip export, and project backup management with explicit destructive-action confirmation.
- WordPress utilities and WP-CLI search and replace, including an export-only workflow.
- Docker resource dashboard, local activity history, and project-scoped Ghostty terminal sessions.
- Universal app and DMG packaging, plus Sparkle 2 update and GitHub Releases tooling.
