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

## Later releases

- Scheduled backups, retention policies, cloud storage destinations and database snapshots.
- Project and WordPress creation wizards, graphical DDEV configuration, PHP switching and Xdebug controls.
- TablePlus, menu bar launch and global shortcuts.
- Deployment profiles, production-ready website packages and an optional beta update channel.
