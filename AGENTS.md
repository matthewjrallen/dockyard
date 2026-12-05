# Dockyard development

Keep Dockyard native to macOS. Reuse the existing project, operation, terminal and update services. Use a disposable Docker engine for integration tests that start, modify or delete DDEV projects.

## Release policy

Whenever a Dockyard update has passed validation, commit and push it to GitHub and tag the release commit on main. Publish a GitHub pre-release with a universal DMG, ZIP, checksums and an EdDSA signature. Publish the signed Sparkle appcast and verify that the Pre-release channel can see the update. Use ad hoc code signing. Keep the release marked as a pre-release unless explicitly approved otherwise.

Follow [RELEASING.md](RELEASING.md). Use the original Sparkle key from the release Mac and preserve the bundle identifier and appcast URL. Use a new version and build for changes to a published binary. Preserve existing release assets and tags.
