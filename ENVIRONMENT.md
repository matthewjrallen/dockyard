# Environment Manager

Open a DDEV project and select **Configuration**. Change the settings in the draft, then use **Review Changes** to inspect the previous and proposed values. Select **Apply Changes** to save for the next start, or choose **Apply and Restart** for a running project. Dockyard preserves a stopped project’s state. The Overview shows configured versions and actual running versions separately.

DDEV’s installed capabilities control the available fields and choices. PHP’s DDEV default is identified when available. Older choices can be shown from Settings. Composer checks use the project’s lock file when possible and leave package files untouched. Review project-specific PHP extensions and custom images before switching versions.

Dockyard keeps graphical changes in `.ddev/config.zz-dockyard.yaml`. Existing configuration, comments, project files, global settings and custom Compose files stay in place. The source information beneath each field lists matching configuration files. A later project override can make a field read-only. Use the reset control beside a Dockyard override to inherit the underlying value. The read-only YAML viewer includes search and shortcuts to the preferred editor and VS Code. The editor requires a DDEV release with `utility configyaml --full-yaml` and parseable configuration. Complex YAML that the safe parser cannot inspect, including aliases, requires the external editor.

Use **Configuration History** to review a previous Dockyard change and restore its override through a new draft. This changes project settings only. Database contents are recovered from an SQL backup. The shared **Project Creation** settings manage reusable presets, including their names, copies and defaults. An environment preset saved from a project includes reusable runtime settings and excludes paths, hostnames and connection credentials.

## Xdebug and database applications

Use the Overview’s **Runtime Xdebug** control on a running project. Configuration separately controls Xdebug on startup. If using VS Code with a PHP Debug extension, Dockyard can create an Xdebug launch configuration. Existing launch files remain available for inspection and editing.

Select a preferred installed database client under **Settings → External Applications**. Dockyard resolves the selected project’s current port after starting it if requested. TablePro, TablePlus and Sequel Ace can receive connection URLs for supported engines. DBeaver, Querious and clients that cannot accept the URL use **Database Connection Details** for manual setup. **First available (DDEV)** keeps the installed DDEV integration as the default.

## Database Migration

The wizard currently offers MariaDB 10.11 to 11.4 or 11.8, MariaDB 11.4 to 11.8, and MySQL 8.0 to 8.4 when the installed DDEV reports the target as supported. PostgreSQL and cross-engine conversions require a separate migration. The automated path requires the standard running DDEV MySQL or MariaDB volume and the single `db` schema. Projects with additional schemas, custom database images or server/Compose configuration, shared database volumes, routines, events, triggers, views or unsupported identifiers require manual planning.

1. Start the project, open **Database Migration**, select a target and review the identified volume, database and estimated disk space. Pause external writers and review the terminal notice.
2. Confirm the project name. Dockyard exports the original database to SQL gzip, verifies its integrity and saves copies of the project configuration outside the project. Backup or configuration validation failure aborts before volume removal.
3. Dockyard stops the selected project, rechecks its configuration and volume identity, and uses the exact-volume DDEV command. It writes a separate database override, starts the replacement, loads the export and verifies engine and table row counts. On supported WordPress projects it also verifies the local database connection.
4. Keep the protected backup and check representative application data, logins and queries yourself. Row counts alone cannot prove SQL compatibility or application behaviour.

### Recover from an interrupted migration

The migration error reports the failed step and the backup folder under `~/Library/Application Support/Dockyard/Environment/Migrations`. Leave that folder intact. If the backup step failed, correct the reported issue and confirm that the original volume remains present before retrying.

After replacement has started, first stop writers and check the current project, volume and engine using the DDEV database tools. If the target is running and contains new changes, export those separately before recovery. Use the backed-up project configuration to determine the previous engine and version. The previous Dockyard database override, if present in the backup, must be restored with the other original database settings. An incompatible replacement volume needs separate, explicit replacement of the exact project volume after checking its backup. Start the previous engine, import the verified original SQL export and check representative data and application connectivity. Recovery depends on the state of the volume and the retained backups. [DDEV database types and migration](https://docs.ddev.com/en/stable/users/extend/database-types/) · [DDEV database management](https://docs.ddev.com/en/stable/users/usage/database-management/)

## Diagnostics and verification

Run diagnostics from the project’s **Diagnostics** tab. Filesystem walks, local network probes and WordPress integrity checks are opt-in. Configuration, health and Composer results are point-in-time observations. Read the suggested actions and make changes through the relevant project controls.

`Tests/Integration/environment.sh --configuration-only` verifies settings and preservation on a stopped fixture with an isolated DDEV registry. The `--disposable-engine` mode also starts and restarts a fixture, toggles Xdebug, checks that a backup failure blocks migration, and tests an upgrade with representative rows. Run that mode on a disposable local Docker engine with no pre-existing containers. See [Releasing](RELEASING.md) for notarisation, Sparkle installation and publication requirements.
