# Release Dockyard

## GitHub downloads

Dockyard publishes a universal DMG, ZIP and checksums as a GitHub pre-release. The app is ad hoc signed and distributed without Apple notarisation. Install manually from GitHub Releases. macOS may ask you to approve the app in Privacy & Security on first launch.

Update the marketing version and build in `Config/Release.xcconfig`, update the changelog, and push the tested release commit to main. Push a semantic version tag such as `v1.2.2`. **Publish Dockyard Download** builds the tagged commit and publishes the release after checking its tests, package and checksums. You can also dispatch it manually from main, supplying an existing tag. The workflow uses GitHub's built-in token.

Dockyard 1.3.0 uses this manual-download workflow. Use the existing Sparkle channel fixture to verify channel selection and install deferral while preparing a manual release. GitHub-only releases are not added to the Sparkle appcast. The following section applies only to the separate, manually dispatched signed Sparkle workflow.

## Update channels

Dockyard uses Sparkle 2.10.1, the bundle identifier `io.github.matthewjrallen.dockyard` and the public EdDSA key in [Config/Info.plist](Config/Info.plist). GitHub Pages serves the [signed appcast](https://matthewallen.me/dockyard/appcast.xml) from the root of `gh-pages`. GitHub Releases hosts the DMG, Sparkle ZIP, checksums and detached Sparkle archive signature.

Stable is the default and receives entries with no channel element. Pre-release also receives entries marked `beta`. Sparkle always includes the default channel and selects an eligible build according to its version, macOS requirements and signature validation. Selecting Stable keeps the installed build and makes subsequent checks eligible for newer stable builds.

The older Dockyard previews that lack a configured feed require one manual installation. The 1.2.0 release configuration already uses Sparkle 2.10.1 and explicitly selects the default channel. Sparkle 2 ignores unmatched channel tags, so the existing URL can serve both channels. [Sparkle channel documentation](https://sparkle-project.org/documentation/publishing/#update-channels)

## Publish a completed application update

1. Run the relevant checks in [BUILD.md](BUILD.md). Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in [Config/Release.xcconfig](Config/Release.xcconfig), the changelog and any affected documentation. Both the version and build must increase across Stable and Pre-release. The 1.2.0 preview used build 3.
2. Commit the tested update and push it through the normal GitHub branch or pull request workflow. Confirm the verification workflow passed and the release commit is on `main`.
3. Create and push the new semantic tag for that commit. An explicit Actions dispatch starts signed publication.

```sh
git tag v1.2.1 <verified-main-commit>
git push origin refs/tags/v1.2.1
```

**Publish Signed Sparkle Update** checks out the pushed tag, runs the unit, release validation, Sparkle and terminal checks, builds a universal app, signs with Developer ID and notarises the app and DMG. It generates the ZIP signature and signed appcast with Sparkle’s official tools. The job verifies the ZIP against the pinned key, validates both architectures and notarisation, and uploads the assets to a GitHub pre-release draft. It compares the draft assets against the signed originals before publishing the release as a pre-release. It fetches and verifies every public asset before writing to `gh-pages`. The final step verifies that Pages serves those exact signed appcast bytes.

For a dry run, use `./scripts/release.sh 1.2.1 --build 4 --dry-run`. Omitting the action prepares signed assets in `dist/Dockyard-1.2.1`. Use a separate test key and feed for staging. From an authenticated and configured release Mac, check out the pushed tag and run `./scripts/release.sh 1.2.1 --publish`. Actions uses the same script.

## Promote an approved pre-release

After explicit approval, run **Actions → Publish Dockyard → Run workflow** from `main` and choose **promote** and the approved tag. On a configured release Mac, run the equivalent command.

```sh
./scripts/promote-release.sh v1.2.1
```

Promotion verifies the public checksums and ZIP signature against the existing appcast entry. It changes the GitHub release flag, marks it latest when no newer stable semantic release exists, and re-signs the appcast with the channel element removed. The signed binaries, URLs, checksums and build stay the same. Settings identifies the binary’s original distribution even after promotion.

An authorised GitHub release edit that changes the pre-release flag also starts appcast reconciliation. Use the promotion action when possible so verification runs before the GitHub state changes. Use **sync** to retry reconciliation after a GitHub edit. Any existing appcast entry must correspond to a published GitHub release. Keep the old release assets available.

## GitHub Actions and signing

Keep the `production` environment and any applicable protection rules. Allow authorised release tags and `main` to use the environment. The publication and promotion jobs share one concurrency group. The Pages update uses the original file SHA to prevent overwriting concurrent changes.

| Name | Kind | Purpose |
| --- | --- | --- |
| `DOCKYARD_RELEASE_TOKEN` | Secret | Repository Contents write access. Use a token capable of triggering a branch-based Pages build. |
| `DOCKYARD_SPARKLE_PRIVATE_KEY` | Secret | Existing Dockyard EdDSA key. Passed to Sparkle via stdin. |
| `DOCKYARD_SIGN_IDENTITY` | Variable | Developer ID Application signing identity. |
| `DOCKYARD_DEVELOPER_P12` | Secret | Base64-encoded, password-protected Developer ID PKCS#12. |
| `DOCKYARD_P12_PASSWORD` | Secret | PKCS#12 password. |
| `DOCKYARD_NOTARY_KEY_P8` | Secret | Base64-encoded notarisation API key. |
| `DOCKYARD_NOTARY_KEY_ID` | Secret | App Store Connect key ID. |
| `DOCKYARD_NOTARY_ISSUER` | Secret | App Store Connect issuer ID. |

On the release Mac, set `DOCKYARD_SIGN_IDENTITY` and `DOCKYARD_NOTARY_PROFILE` in the environment or the ignored `Config/Release.local.env`. The production Sparkle key lives in the release Mac’s Keychain under the `dockyard` account. Use `.deps/sparkle/bin/generate_keys --account dockyard -p` to compare the local public key against [Config/Info.plist](Config/Info.plist). Recover the original key from backup if needed. [Sparkle signing and publishing](https://sparkle-project.org/documentation/publishing/) · [Apple notarisation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

Keep Pages on **Deploy from a branch → gh-pages → / (root)**. The workflow writes with the release token because the built-in Actions token does not trigger branch-based Pages builds. Keep `.nojekyll` and the original HTTPS feed URL. [GitHub Pages publishing sources](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)

## Verify and recover

- Rerun a failed publication job to restore its signed staging artifact. An incomplete draft requires the original signed files so existing uploads can be compared and missing assets added. An already published release uses its public signed assets to resume appcast generation or deployment verification. Keep the release tag and uploaded files intact.
- Run `Tests/Integration/sparkle-appcast.sh` after building. It generates a mixed appcast with a temporary key and checks Sparkle’s actual update selection, channel switching, build eligibility, promotion and tamper rejection using a loopback feed.
- Before stable promotion, use an isolated macOS account or VM to install a signed build and update to a newer build. Verify the notes, installation and relaunch, and that preferences survive. Check that an active DDEV operation defers relaunch and an open terminal requests confirmation. Compare running project containers before and after the update.
- For a Pages delay, compare the signed branch appcast with the deployed URL and inspect the Pages deployment. After recovery, rerun publication or sync to verify the deployed bytes.
