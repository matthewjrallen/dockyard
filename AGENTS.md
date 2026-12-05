# Dockyard development

Keep Dockyard native to macOS. Reuse the existing project, operation, terminal and update services. Use a disposable Docker engine for integration tests that start, modify or delete DDEV projects.

## Release policy

Whenever a Dockyard update has passed validation, commit and push it to GitHub and tag the release commit on main. The tag starts the GitHub Releases workflow. Publish a manual-download pre-release without Apple Developer ID or notarisation. Keep the release marked as a pre-release unless explicitly approved otherwise.

Follow [RELEASING.md](RELEASING.md). Keep the bundle identifier, existing Sparkle key and appcast URL. Manual-download releases do not update the Sparkle appcast. Use a new version and build for changes to a published binary.
