# Release Dockyard

## First release setup

1. Decide the repository licence and confirm which GitHub repository hosts Dockyard.
2. Create a gh-pages branch containing Config/empty-appcast.xml at its root as appcast.xml and an empty .nojekyll file. Configure Settings → Pages to deploy from the root of that branch. Confirm the initial feed loads over HTTPS. [GitHub Pages configuration](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)
3. Run `./scripts/configure-updates.sh OWNER/REPOSITORY HTTPS_APPCAST_URL` on the release Mac with an unlocked Keychain. The script uses Sparkle’s official generate_keys tool and the dockyard Keychain account. It writes the feed and public key to the ignored Config/Release.local.env. For staging, use a separate DOCKYARD_SPARKLE_ACCOUNT. [Sparkle setup](https://sparkle-project.org/documentation/)
4. Back up the key with `.deps/sparkle/bin/generate_keys --account dockyard -x /secure/export/location`. Store the exported private key in encrypted release-team storage. Remove the transient export after confirming recovery. To recover on another Mac, import with `generate_keys --account dockyard -f /secure/export/location` and check the public key with `-p`. Keep the bundle identifier and stable feed unchanged across releases.
5. For Apple signing and notarisation, create a Developer ID Application certificate and store a notarytool Keychain profile. Set DOCKYARD_SIGN_IDENTITY and DOCKYARD_NOTARY_PROFILE in the local configuration. Sparkle’s EdDSA authenticates the archive while Developer ID and notarisation establish macOS trust. Gatekeeper may block an ad-hoc or unnotarised download. [Apple notarisation guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)
6. Complete the isolated updater test matrix below before publishing the stable feed.

## Prepare or publish 1.0.0

```sh
./scripts/release.sh 1.0.0 --dry-run
./scripts/release.sh 1.0.0
./scripts/release.sh 1.0.0 --publish
```

Each preparation or publish run creates a fresh version directory. Move the previous local output aside before publishing. For publication, use a clean committed checkout and authenticate gh. The script refuses to overwrite a release, tag or local version directory. Local preparation without release settings produces an ad-hoc DMG and a ZIP with no Sparkle signature or appcast.

Publishing runs the tests, builds both architectures, packages the DMG and ZIP, generates the Sparkle enclosure and verifies the signature against the embedded public key. It reads prior entries from the Pages branch. It creates a version-tagged draft, publishes it, downloads and compares every public asset, then updates the Pages branch using the previous file SHA. The script checks the public feed after deployment. Failed asset verification leaves the previous appcast in place. Inspect a partial release in GitHub before recovery.

The release assets are Dockyard-VERSION.dmg, Dockyard-VERSION.zip and Dockyard-VERSION-checksums.txt. Release notes come from CHANGELOG.md or a file supplied with --notes.

## Publish future updates

Add the new stable notes and choose a higher version and integer build number.

```sh
./scripts/release.sh 1.0.1 --build 2 --dry-run
./scripts/release.sh 1.0.1 --build 2 --publish
```

Set DOCKYARD_PREVIOUS_APPCAST to a current local feed copy for signed preparation. Publishing reads GitHub directly. Keep prior assets accessible. For a manual publication, preserve the same ordering by signing and verifying first, publishing the release and verifying asset URLs, then deploying the verified appcast. [Sparkle appcast publishing](https://sparkle-project.org/documentation/publishing/)

## GitHub Actions

The Publish Dockyard workflow uses the production environment. Configure environment protection and the following variables or secrets.

| Name | Kind | Purpose |
| --- | --- | --- |
| DOCKYARD_FEED_URL | Variable | Stable HTTPS Pages appcast URL |
| DOCKYARD_PUBLIC_KEY | Variable | Base64 Sparkle public key |
| DOCKYARD_RELEASE_TOKEN | Secret | Repo-scoped token with Contents write access that can trigger branch-based Pages builds |
| DOCKYARD_SPARKLE_PRIVATE_KEY | Secret | Exported Sparkle key, passed to the signing tool through stdin |
| DOCKYARD_SIGN_IDENTITY | Optional variable | Developer ID Application signing identity |
| DOCKYARD_DEVELOPER_P12 | Optional secret | Base64 password-protected PKCS#12 certificate and private key |
| DOCKYARD_P12_PASSWORD | Optional secret | PKCS#12 password |
| DOCKYARD_NOTARY_KEY_P8 | Optional secret | Base64 App Store Connect notarisation API key |
| DOCKYARD_NOTARY_KEY_ID | Optional secret | App Store Connect key ID |
| DOCKYARD_NOTARY_ISSUER | Optional secret | App Store Connect issuer ID |

## Verify Sparkle in an isolated app

Use a separate appcast, separate key, and an isolated macOS account or staging bundle identifier. Install the lower build in a disposable location and use a higher signed build for updates. Verify manual and scheduled checks, no update, availability, release notes, download, verification, install and relaunch. Repeat with a missing archive, a corrupt archive, a bad signature, an unavailable appcast and a network failure.

Run a long operation against a disposable project and request installation while the operation is active. Check that installation waits, application settings survive, and running DDEV containers stay up. Repeat with an active terminal session and check confirmation before termination. Test the DMG on both architectures.

## Manual prereleases

Prepare the marketing and build version with the existing release script. Upload the DMG, ZIP and checksums as a GitHub prerelease with a distinct preview tag, such as v1.1.0-preview.1. Keep prerelease assets out of the stable appcast. The 1.0.0 preview build shipped without a feed URL or EdDSA public key and requires manual installation of its next version. Automatic updates from later installations depend on the feed and matching signing key configured in those builds.
