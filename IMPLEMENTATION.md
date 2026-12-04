# Implementation checklist

- [x] Inspect the repository and consult official integration sources.
- [x] Create the native app, original icon, shared Xcode scheme and command-line build.
- [x] Implement dependency detection, discovery, lifecycle, project details and integrations.
- [x] Implement database transfers, backup management, and WordPress preview, export and local replacement.
- [x] Keep isolated SQL-file processing unavailable pending reliable sandboxing.
- [x] Add Docker monitoring, configuration, activity, Settings and menu commands.
- [x] Integrate libghostty terminal surfaces and PTYs.
- [x] Add Sparkle eligibility and installation deferral.
- [x] Implement packaging, CI definitions and release documentation.
- [x] Run unit and release-validation tests and check DDEV 1.25.6 JSON with a disposable registry and Docker protocol fixture.
- [x] Build and locally launch the universal app, package the DMG and verify release checksums.
- [x] Verify the Apple Silicon Ghostty PTY and generate, verify and tamper-test a Sparkle archive using an ephemeral key.
- [ ] Run the live disposable WordPress test against two DDEV projects.
- [ ] Run full terminal testing on Apple Silicon and Intel with the DMG build.
- [ ] Verify update installation and error handling with an isolated staging appcast.
- [ ] Select the repository licence and configure the public release.
