# Architecture

Dockyard has a SwiftUI/AppKit application and a separately testable DockyardCore package. The app owns presentation, Settings, file pickers, and OS integration. Core services accept an async CommandRunning implementation so tests can use fixture responses or exercise actual local utilities.

The Foundation Process runner passes separate arguments and drains stdout and stderr independently. Output capture is bounded and large payloads stay file-backed. Read commands have timeouts and support cancellation. State-changing commands run to completion so Dockyard can report the result.

Docker commands inspect the context locally, then pin the verified Unix socket. DDEV verifies a project’s name and root before lifecycle operations. Database services also match the database container’s labels to that project. A project-scoped critical-operation lease covers lifecycle, database and backup activity. The application quit delegate and Sparkle’s relaunch deferral consult the same state.

Workspace polling uses JSON from DDEV. List rows supplement missing versions from common YAML keys and project overrides. DDEV’s describe output supplies effective configuration for a selected project. The app leaves YAML editing to the user’s editor.

WordPress commands use the WP-CLI bundled with the verified web container. Dockyard resolves the document root from the project and container metadata, checks the local database setup before WordPress loads, and constrains SQL during read-only operations. The export workflow transfers a staged SQL file, combines verified unchanged table dumps when requested, checks table definitions and data, and publishes the result. It does not run the dump to verify importability.

libghostty owns each genuine PTY and native AppKit surface. Hidden sessions stay mounted with rendering paused. Terminal output and history are not stored by Dockyard. Graphical operations use the command service independently.

Settings, favourites and URL presets are stored with UserDefaults. AppKit tracks the window frame. The local activity log in Application Support records bounded redacted summaries. SQL transfers and replacement inputs are excluded from persisted command output.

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
