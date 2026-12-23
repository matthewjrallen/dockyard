# Architecture

Dockyard has a SwiftUI/AppKit application and a separately testable DockyardCore package. The app owns presentation, Settings, file pickers, and OS integration. Core services accept an async CommandRunning implementation so tests can use fixture responses or exercise actual local utilities.

The Foundation Process runner passes separate arguments and drains stdout and stderr independently. Output capture is bounded and large payloads stay file-backed. Read commands have timeouts and support cancellation. State-changing commands run to completion so Dockyard can report the result.

Docker commands inspect the context locally, then pin the verified Unix socket. DDEV verifies a project’s name and root before lifecycle operations. Database services also match the database container’s labels to that project. A project-scoped critical-operation lease covers lifecycle, database and backup activity. The application quit delegate and Sparkle’s relaunch deferral consult the same state.

Project discovery uses JSON from DDEV. List rows supplement missing versions from common YAML keys and project overrides. DDEV’s describe output supplies effective configuration for a selected project. The app leaves YAML editing to the user’s editor.

WordPress commands use the WP-CLI bundled with the verified web container. Dockyard resolves the document root from the project and container metadata, checks the local database setup before WordPress loads, and constrains SQL during read-only operations. The export workflow transfers a staged SQL file, combines verified unchanged table dumps when requested, checks table definitions and data, and publishes the result. It does not run the dump to verify importability.

libghostty owns each genuine PTY and native AppKit surface. Hidden sessions stay mounted with rendering paused. Terminal output and history are not stored by Dockyard. Graphical operations use the command service independently.

Settings, favourites and URL presets are stored with UserDefaults. AppKit tracks the window frame. The local activity log in Application Support records bounded redacted summaries. SQL transfers and replacement inputs are excluded from persisted command output.

## Menu bar companion

An AppKit status item opens an anchored transient popover. The same SwiftUI drawer can be detached to an AppKit window with an autosaved frame and reattached from its toolbar. The drawer controller keeps search, filter, expansion and scroll state across presentations. The companion and workspace share a WorkspaceModel, project icon cache, critical-operation coordinator, terminal sessions, Activity Log and Sparkle updater. A native Settings window hosts the existing Settings view. Dockyard changes its activation policy for the selected visibility mode and when a menu-bar-only drawer is detached.

Automatic Dock visibility uses the workspace and Settings window close notifications and the detached drawer delegate. It counts open standalone windows independently of the visibility signals used for resource sampling.

The monitoring coordinator schedules project discovery and shares one Docker sample between the workspace dashboard, visible drawer and resource figures in the menu bar. The fastest active consumer controls the sampling interval. Hiding the drawer or collapsing its resource overview removes the corresponding polling demand. Chart history is recorded only when the dashboard requests it. The coordinator suspends polling during sleep and rechecks the configured engine after wake.

Menu bar preferences use UserDefaults. ServiceManagement handles launch at login. A native event hot key registers only the chosen combination. UserNotifications uses the same activity events as the Activity Log. Docker connection notifications fire on transitions. Time-based shutdown records observed running time in memory, checks the warning is present in Notification Centre and consults the operation coordinator and terminal sessions before stopping a project.

The workspace and both drawer presentations use the same external application preferences. Dockyard resolves an explicitly selected editor by bundle identity and sends the project folder through Launch Services. Database launchers use a verified DDEV project and current loopback endpoint. Supported URL handlers receive the connection fields without a password. The manual connection sheet is available for other clients and copies a password only on explicit request.

## Project creation

The wizard builds a validated plan and reads type and flag capabilities from the installed DDEV CLI. ZIP and Git projects prepare their files in a private sibling staging folder, then publish the project directory atomically. ZIP members are streamed separately to destinations checked by Dockyard. Explicit adoption is required before using an existing DDEV configuration. The project name and root remain leased throughout configuration, installation and import.

WordPress installation supplies the administrator password through anonymous input to WP-CLI. The password is excluded from command arguments, live output and reusable presets. Database migration reuses the existing backup, import, preview and search-and-replace flows.

## References

- [DDEV command reference](https://docs.ddev.com/en/stable/users/usage/commands/)
- [DDEV project description source](https://github.com/ddev/ddev/blob/main/pkg/ddevapp/ddevapp.go)
- [Docker contexts](https://docs.docker.com/engine/manage-resources/contexts/)
- [Docker container statistics](https://docs.docker.com/reference/cli/docker/container/stats/)
- [WP-CLI search and replace](https://developer.wordpress.org/cli/commands/search-replace/)
- [Sparkle updater delegate](https://sparkle-project.org/documentation/api-reference/Protocols/SPUUpdaterDelegate.html)
- [GhosttyKit 1.5.2](https://github.com/Lakr233/libghostty-spm/tree/1.5.2)

## Environment Manager

- DDEV's processed configuration is the effective configuration source. Dockyard checks the installed CLI flags and uses the macOS YAML parser for project and global configuration provenance. The parser runs in safe mode through the command runner. Runtime facts come from verified web and database containers.
- Drafts belong to the selected project. Apply writes an atomically replaced `.ddev/config.zz-dockyard.yaml` containing only Dockyard settings. Original YAML and arbitrary overrides retain their bytes. The editor compares local and global snapshots before applying and checks DDEV's resulting effective values. It restores its own file after validation failure when the file still matches its attempted write.
- Configuration history lives under Dockyard Application Support. It records field-level changes and keeps owner-only copies of earlier Dockyard overrides. Restoration goes through the same review, capability and stale-configuration checks.
- Database migration has a separate override and workflow. It verifies the exact volume mount and schema, exports and tests a gzip backup, and validates the selected replacement with DDEV's volume-specific command. The credential-sensitive command wrapper keeps raw configuration, SQL and connection passwords out of Activity Log.
- Writes, migrations, Xdebug changes and client startup reuse `CriticalOperations` through the workspace model. This prevents same-project conflicts and defers Sparkle installation. Optional diagnostics use bounded read-only checks and reuse the WordPress local database guards.
