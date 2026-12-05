# Roadmap

## Current limitations

- Existing SQL export processing is unavailable. It requires a disposable WordPress environment with restricted credentials that cannot access project databases.
- Direct TCP and SSH Docker contexts are rejected. Dockyard works with local Unix-socket contexts.
- WordPress operations require the standard local DDEV MariaDB or MySQL db database. Custom database and persistent cache drop-ins are blocked.
- Transformed exports reject views, triggers, routines, events and unsupported identifiers when detected. Use native unmodified exports for those schemas.
- WP-CLI reports replacement rows per column and Dockyard aggregates by table. Concurrent editing outside Dockyard can change data during export or between previews.
- The Environment Manager shows DDEV’s processed configuration. The workspace table supplies a quick summary for stopped projects.
- Pinned Ghostty’s foreground PID API is unavailable. With close confirmation enabled, Dockyard prompts before closing any live tab.
- Website icons use local files. For a stopped WordPress project, the configured Site Icon is available through locally rendered HTML when present. Live WordPress metadata is available while the project runs.
- GitHub Pages serves the signed Stable and Pre-release appcast. Current GitHub pre-releases require manual installation and leave the appcast unchanged.
- Menu bar CPU and memory figures cover DDEV containers and shared DDEV services. The dashboard shows the Docker engine’s allocated memory separately.
- Time-based shutdown measures observed running duration. It requires authorised notifications and skips any project with an open Dockyard terminal session. Use an exclusion for projects you want to keep running.

## New Project Wizard compatibility

- DDEV 1.25 has a conservative PHP and database compatibility list. Other releases use their own defaults while project types and flags come from CLI help.
- ZIP sources use their existing folder structure and reject symbolic links, unsafe paths, encrypted archives and ZIP64. Select an appropriate document root for archives with a wrapper directory.
- Existing WordPress settings are preserved. Apply project-specific DDEV database configuration in your editor before migrating a site that uses external credentials.
- Recovery preserves partial project files. Dockyard can retry preparation after a clean abort. Once configuration or installation has started, inspect the project and continue from its workspace tools.
- The 1.0.0 preview shipped without a Sparkle feed or public key and requires a manual upgrade. A prerelease asset alone cannot add update configuration to that installed app.

## Release order

- 1.2.0 — Environment Manager.
- 1.2.1 — Project quick actions, local website icons, appearance themes and the Pre-release update channel.
- 1.3.0 — Menu Bar Companion.
- 1.4 — WordPress Toolkit.
- 1.5 — Migration & Deployment.
- 1.6 — Database Toolkit.
- 1.7 — Automated Backups.
- 1.8 — Project Workspace.
- 1.9 — DDEV Services & Add-ons.
- 2.0 — Complete Development Workspace.

See [Environment Manager](ENVIRONMENT.md) for compatibility, database recovery and release verification.
