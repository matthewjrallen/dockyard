# Build and verify Dockyard

Dockyard targets macOS 15.0. Use Xcode 16 or later with a Swift 6 toolchain. The command-line build also works with suitable Command Line Tools and Python 3.

## Xcode and command line

Open Dockyard.xcodeproj, select the Dockyard scheme and My Mac, then choose **Product → Run**. Swift Package Manager resolves Sparkle 2.10.1, GhosttyKit 1.5.2 and MSDisplayLink 2.2.0. Release configuration targets arm64 and x86_64.

```sh
./scripts/build.sh universal
open .build/dockyard/Dockyard.app
./scripts/package.sh
```

Use `./scripts/build.sh native` for the host architecture. With full Xcode installed, the build script resolves Swift packages through Xcode. The Command Line Tools fallback checks pinned dependency archives before extracting them. Select a different installed SDK with DOCKYARD_MACOS_SDK. On the development Mac, Command Line Tools use SDK 26.5 because the installed SDK 27 SwiftUI state macros require a plugin absent from those tools.

## Tests

```sh
./scripts/test.sh
./scripts/test-release.sh
```

The unit suite covers JSON, process output, timeouts, cancellation, path handling, backup safeguards, WordPress validation, and update eligibility and deferral.

For a live WordPress round trip, use a disposable Mac or VM with DDEV and a separate local Docker engine. The script refuses a registry with existing projects. It creates two uniquely named test projects and removes their data after the test.

```sh
./Tests/Integration/wordpress.sh --disposable-engine
```

The fixture covers a custom database prefix, a project directory with spaces, WordPress details and icons, PHP serialisation, ACF-style metadata, GUID exclusions and preserved non-WordPress tables. It transforms a gzip backup and imports the result into a second project to verify the export came from the backup snapshot.

Verify the packaged terminal on both architectures. In a disposable project exercise every shell type, commands requiring input, ANSI colours, Ctrl+C, Vim, shell aliases, resize, find, copy and paste, multiple tabs, project switching, close confirmation and process cleanup. Check background terminal activity in Activity Monitor. Use [RELEASING.md](RELEASING.md) for updater checks.

## Icon

[scripts/draw-icon.swift](scripts/draw-icon.swift) draws two stacked containers using Lookout’s rounded tile and enamel gradients as the visual reference. Regenerate [Dockyard-Icon.png](Resources/Dockyard-Icon.png) and its ten standard and Retina sizes in [Dockyard.icns](Resources/Dockyard.icns) with `./scripts/icon.sh`. The DMG uses the same artwork for its volume icon.


## Verification on the development Mac

- The universal app and DMG were built with the command-line tools. The app launched on Apple Silicon and its first-launch window was visually inspected. The Xcode scheme was checked as a project file. Full Xcode and an Intel test Mac were unavailable.
- The unit and release-validation suites ran. DDEV 1.25.6 produced actual version, list, and describe JSON in a disposable registry using a local Docker protocol fixture. The live Docker and WordPress round trip requires a disposable engine.
- `Tests/Integration/terminal-smoke.sh` verified the bundled Ghostty PTY on Apple Silicon, including input, nonzero terminal dimensions and a path with spaces.
- `Tests/Integration/sparkle-appcast.sh` used an ephemeral key and app copy to generate and verify a signed archive and reject a corrupted copy. Use the isolated staging setup in [RELEASING.md](RELEASING.md) to verify installation and preference preservation.

## New Project Wizard checks

Run `./Tests/Integration/wizard.sh --disposable-engine` with an empty local Docker engine. The test uses a separate DDEV registry and uniquely named projects to check PHP, static sites, existing files, and WordPress under the project root and a public docroot. The temporary projects are removed after testing. The standard unit suite also exercises ZIP validation, path containment, version and capability checks, Git argument validation and preset storage.

## Environment Manager checks

Use a local Docker socket and installed DDEV for the stopped-project configuration test. Its temporary DDEV registry and project use no running project containers.

```sh
./Tests/Integration/environment.sh --configuration-only
```

The separate runtime test requires a disposable local Docker engine with no existing containers. It starts, modifies and removes a uniquely named fixture.

```sh
./Tests/Integration/environment.sh --disposable-engine
```

Use [Environment Manager](ENVIRONMENT.md) for migration recovery steps and the checks that still require a running fixture.

## Menu bar companion checks

Run `./Tests/Integration/companion.sh --disposable-engine` against an isolated local Docker socket. The fixture covers start, restart, stop, a shared sample of the running project’s containers, plain SQL and gzip exports, temporary startup and state restoration, and refusal to overwrite a backup. Set `DOCKYARD_FIXTURE_ROOT` to a writable directory shared with a disposable VM if the VM needs to mount the fixture at its original path.

With the app running against disposable projects, open and dismiss the menu bar drawer with the workspace open, closed and hidden. Detach, resize, minimise, close and reattach it. Check that search, scroll and expansion survive switching presentations and refreshing the project list. Check the count and keyboard focus as projects start and stop. Verify each external application preference across the workspace and both drawer presentations. Use a disposable project with a path containing spaces, and verify the loopback port after a fresh DDEV start. Exercise the manual connection sheet and the missing-client state. Verify that both surfaces reflect lifecycle and backup activity. Switch between the three visibility modes and open Settings and the workspace from the panel. Try each theme in Light and Dark. Verify the shortcut while another app is active, test the login item on a separate login, and check how the panel handles denied notification permission and a sleeping or disconnected Docker VM.

In Dock and Menu Bar mode, enable automatic Dock hiding in General. Close the workspace, Settings and detached drawer in different orders. Reopen the workspace and Settings from the menu bar, minimise and restore a standalone window, and reattach the drawer. Verify that the attached drawer, sheets and minimised windows leave the Dock policy steady. Relaunch with the preference saved and check both explicit visibility modes.

Measure idle memory and CPU using the installed v1.2.1 build and the candidate with their workspace windows hidden. Let each copy settle, then collect 12 samples at five-second intervals. Record the engine state and distinguish resident memory from physical footprint.

On the Apple Silicon development Mac, a side-by-side hidden launch with the local Docker engine available measured 57.9 MiB mean RSS for 1.2.1 and 100.9 MiB for 1.3.0. Both processes accumulated 0.01 seconds of CPU time over the 55-second sample span, approximately 0.018% of one core. This was one run with 12 samples per build. Resident memory varies as macOS reclaims pages and includes shared mappings.

The 1.3.0 verification passed the core suite, universal build, package checks, disposable DDEV lifecycle and backup round trip, runtime configuration and database migration, project wizard, WordPress round trip, Ghostty PTY smoke test, and Sparkle channel and signature fixture. The native checks covered the popover, project startup, Quick Backup, shared project state, shortcut recording and clearing, application visibility and Sparkle’s update result in Menu Bar Only mode.
