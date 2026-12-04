# Roadmap

## Current limitations

- Existing SQL export processing is unavailable. It requires a disposable WordPress environment with restricted credentials that cannot access project databases.
- Direct TCP and SSH Docker contexts are rejected. Dockyard works with local Unix-socket contexts.
- WordPress operations require the standard local DDEV MariaDB or MySQL db database. Custom database and persistent cache drop-ins are blocked.
- Transformed exports reject views, triggers, routines, events and unsupported identifiers when detected. Use native unmodified exports for those schemas.
- WP-CLI reports replacement rows per column and Dockyard aggregates by table. Concurrent editing outside Dockyard can change data during export or between previews.
- Table summaries support standard scalar YAML overrides. Project details supply the effective values reported by DDEV.
- Pinned Ghostty’s foreground PID API is unavailable. With close confirmation enabled, Dockyard prompts before closing any live tab.
- GitHub Pages, release signing, the repository licence and public update testing remain release setup steps.

## New Project Wizard compatibility

- DDEV 1.25 has a conservative PHP and database compatibility list. Other releases use their own defaults while project types and flags come from CLI help.
- ZIP sources use their existing folder structure and reject symbolic links, unsafe paths, encrypted archives and ZIP64. Select an appropriate document root for archives with a wrapper directory.
- Existing WordPress settings are preserved. Apply project-specific DDEV database configuration in your editor before migrating a site that uses external credentials.
- Recovery preserves partial project files. Dockyard can retry preparation after a clean abort. Once configuration or installation has started, inspect the project and continue from its workspace tools.
- The 1.0.0 preview shipped without a Sparkle feed or public key and requires a manual upgrade. A prerelease asset alone cannot add update configuration to that installed app.

## Later releases

- Scheduled backups, retention policies, cloud storage destinations and database snapshots.
- Graphical reconfiguration of existing DDEV projects, PHP switching and Xdebug controls.
- TablePlus, menu bar launch and global shortcuts.
- Deployment profiles, production-ready website packages and an optional beta update channel.
