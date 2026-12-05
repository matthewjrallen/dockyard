# New Project Wizard implementation

- Discover installed DDEV capabilities and build validated plans.
- Prepare sources in a private staging directory or verify an existing directory.
- Reuse the process runner, project identity checks, database import and WordPress operations.
- Add a native wizard, presets and completion actions.
- Test with isolated sources and prepare the 1.1.0 prerelease.

## Verification

- Disposable DDEV 1.25.6 confirmed PHP, static HTML, existing files, WordPress at the project root, and WordPress with a public document root. The fixture used project paths containing spaces.
- The unit suite checks archive symlinks, file collisions, document-root containment, duplicate project names, Git input, capability parsing, preset storage, and update deferral.
- The 1.0.0 installed app lacks Sparkle configuration. This update can be published for manual installation as a prerelease.
- The live two-project WordPress regression passed with MariaDB 10.11. It verified that the transformed gzip export preserved serialised values, GUIDs and unchanged tables, and that the source database stayed unchanged.
