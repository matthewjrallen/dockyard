# Dockyard development

Keep Dockyard native to macOS. Reuse the existing project, operation, terminal and update services. Use a disposable Docker engine for integration tests that start, modify or delete DDEV projects.

## Release policy

Whenever a requested Dockyard application update has been completed and successfully tested, prepare the appropriate version, update the changelog, commit and push the changes to GitHub, publish a signed GitHub pre-release using the existing release infrastructure, update the GitHub Pages Sparkle appcast, and verify the published update. Do not wait for separate publication instructions. Never automatically promote a pre-release to stable. Do not publish if required tests, signing or release verification fail.

Follow [RELEASING.md](RELEASING.md). Push a new semantic version tag once the release commit has passed validation on the appropriate branch and is on `main`. The tag starts publication. Keep the existing bundle identifier, signing identity, Sparkle key and appcast URL. Use a new version and build for changes to a published binary.
