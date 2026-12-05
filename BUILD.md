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

The fixture covers a custom database prefix, a docroot with spaces, PHP serialisation, ACF-style metadata, GUID exclusions, preserved non-WordPress tables, gzip export and import into a second project.

Verify the packaged terminal on both architectures. In a disposable project exercise every shell type, commands requiring input, ANSI colours, Ctrl+C, Vim, shell aliases, resize, find, copy and paste, multiple tabs, project switching, close confirmation and process cleanup. Check background terminal activity in Activity Monitor. Use [RELEASING.md](RELEASING.md) for updater checks.

## Icon

The original image was produced with the built-in ImageGen tool and is saved as [Dockyard-Icon.png](Resources/Dockyard-Icon.png). The ten standard and Retina sizes are bundled in [Dockyard.icns](Resources/Dockyard.icns). Regenerate them with `./scripts/icon.sh`.

> Design one original macOS application icon for Dockyard, a native DDEV workspace manager. Square canvas, transparent outside a contemporary macOS rounded-square tile. Deep midnight-blue enamel tile with one clean, instantly readable geometric silhouette: a silver and sea-glass teal dockside gantry lifting a small amber ribbed shipping container above two subtle water lines. Tactile restrained dimensional lighting, sharp graphic edges, centered composition, strong contrast and a simplified silhouette that survives 16-point rendering. No text, letters, watermark, whale, Docker logo, DDEV logo, mockup, or scene outside the tile. Production app-icon asset only.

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
