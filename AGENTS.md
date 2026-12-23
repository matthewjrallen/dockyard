# Dockyard — Agent instructions

Native SwiftUI DDEV workspace manager and menu bar companion for macOS 15+, using local DDEV/Docker, WP-CLI and Ghostty PTY. Preserve the existing project, operation, terminal and update services.

## Agent workflow

- Read this file, applicable nested instructions, README, roadmap and relevant architecture/build/release documentation before editing. Inspect the implementation rather than guessing paths or APIs.
- Keep changes scoped to the requested issue or milestone. Preserve user edits; never silently stash, reset, discard or overwrite unrelated work.
- Start from the latest origin/main in a separate task branch or worktree. Reuse existing task branches where appropriate. Use `release/<version>` for planned version updates, `hotfix/<version>` for hotfix releases, and `feature/<name>`, `fix/<name>` or `docs/<name>` otherwise. Avoid overlapping worktrees and coordinate concurrent agents.
- Review the diff, run relevant checks, update documentation and changelog as appropriate, and commit only task-related changes. Push the branch and open a PR to main with a summary, tests, limitations and relevant issue links. Leave it open for Matthew to review and merge unless explicitly instructed otherwise. Never push directly to main, bypass protection, force-push or rewrite published history. If blocked, report the blocker.
- Keep native macOS UI conventions, keyboard navigation, accessibility, responsive layout and light/dark appearance. Prefer existing services, Apple frameworks and pinned dependencies; avoid unrelated rewrites or new dependencies. Preserve settings, data and bundle identity. Do not add telemetry, mandatory accounts or change licensing without approval.
- Use isolated fixtures and temporary directories for tests. Do not report unperformed checks as passed. Report the branch, PR URL, tests actually run and remaining manual checks.

## Release gate

- Documentation-only and non-versioned work must not bump versions, tag builds or publish releases. For requested version updates, inspect existing versions, milestones and tags; keep marketing version, increasing build number, tag, assets and update metadata consistent.
- Before merge, build/test and stage local artifacts only. Publish only from the reviewed release commit on main after the PR is merged and validation succeeds, following the project-specific release policy below. Older instructions to commit directly to main are superseded by this PR-first gate. Report any conflicting release automation; do not bypass the gate.
- Preserve published tags/assets, bundle ID, signing identity, public key and feed URL. Never expose private keys, credentials or signing secrets, generate replacement keys for existing installations, or claim signing/notarisation that did not occur. If credentials, toolchain or hardware are unavailable, report the blocker rather than invent results.
- For Sparkle releases, sign the exact final ZIP and feed using the established tooling; verify archive signature, version/build, checksum, download URL and deployed HTTPS feed. Keep previous entries intact. Distinguish ad hoc macOS signing from Sparkle signing and Apple notarisation.

## Project-specific requirements

- Read [README.md](README.md), [ARCHITECTURE.md](ARCHITECTURE.md), [BUILD.md](BUILD.md), [ENVIRONMENT.md](ENVIRONMENT.md), [ROADMAP.md](ROADMAP.md) and [RELEASING.md](RELEASING.md). Respect configured executable paths, DDEV registry, Docker context, project identity and capabilities.
- Never use real user projects or databases for destructive testing. Use a disposable Docker engine and separate DDEV registry for integration tests; do not stop unrelated containers or delete existing files.
- Require confirmation for imports and local database writes; require a fresh preview and successful backup for WordPress replacement. Use WP-CLI serialisation-aware search/replace; preserve table scope, handle errors and prevent silent overwrites. Export via private staging and atomic non-overwriting moves. Restore temporary project startup state when required.
- Keep workspace and menu bar operations consistent; preserve live terminals when hidden, project protection and notifications/automatic shutdown opt-in. Quitting Dockyard must not stop DDEV projects. Test presentation modes, themes and smaller window sizes.
- Use `./scripts/test.sh`, `./scripts/test-release.sh`, `./scripts/build.sh universal` and `./scripts/package.sh` as applicable. Follow BUILD.md for disposable WordPress, wizard, environment, companion, terminal and Sparkle integration tests. Respect SDK/CLT fallback and pinned packages.

## Dockyard release policy

- Completed, validated version updates ship as GitHub pre-releases and signed Sparkle Pre-release updates by default after the PR gate. Direct stable publication requires explicit approval and the documented stable publication workflow. Update Config/Release.xcconfig and changelog. Verify Build Dockyard CI on the merged commit; tag only that commit.
- Follow RELEASING.md for `./scripts/release.sh VERSION --publish` from the release Mac or protected production workflow. Preserve ad hoc signing, universal DMG, ZIP, checksums and EdDSA signature, original dockyard Keychain key and https://matthewallen.me/dockyard/appcast.xml (gh-pages).
- The pre-release Sparkle channel is beta; stable entries have no channel element. Stable promotion requires explicit approval and the documented promotion workflow. Report release blockers rather than bypassing checks.
