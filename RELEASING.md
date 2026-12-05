# Release Dockyard

## Stable update feed

Dockyard uses Sparkle 2.10.1 through Swift Package Manager in Xcode. The released app reads its repository URL, feed URL and public EdDSA key from [Config/Info.plist](Config/Info.plist). The bundle identifier is `io.github.matthewjrallen.dockyard`.

The GitHub repository is [matthewjrallen/launchpad](https://github.com/matthewjrallen/launchpad). GitHub Pages deploys the root of the `gh-pages` branch. It contains `.nojekyll` and `appcast.xml`. Sparkle fetches the [stable appcast](https://matthewallen.me/launchpad/appcast.xml) over HTTPS. The appcast contains stable releases with embedded Markdown notes and signed ZIP enclosures. GitHub Releases hosts the ZIP, DMG and checksums.

If you need to restore Pages, choose **Settings → Pages → Deploy from a branch → gh-pages → / (root)**. Restore the most recent verified appcast from branch history. For a fresh feed with no stable release history, copy [the empty template](Config/empty-appcast.xml) to `appcast.xml` and sign it before pushing. [GitHub Pages publishing sources](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)

Both GitHub previews shipped without an appcast URL and public EdDSA key. Install the first configured build manually over the existing application once. Keep the existing bundle identifier so macOS continues to use the same preferences. Subsequent updates require the same feed URL and signing key.

## Signing keys

The production Sparkle key lives in the release Mac’s login Keychain under the `dockyard` account. The checked-in public key is safe to distribute. Use a separate Keychain account and feed for staging. If the production key is unavailable, recover it from backup.

```sh
./scripts/dependencies.sh
.deps/sparkle/bin/generate_keys --account dockyard -p
# Use an encrypted destination and restrict file permissions before exporting.
umask 077
.deps/sparkle/bin/generate_keys --account dockyard -x /secure/export/location
# On a replacement release Mac, restore the original key and compare its public key to Config/Info.plist.
.deps/sparkle/bin/generate_keys --account dockyard -f /secure/export/location
```

Transfer the export only through protected release storage. Delete any transient copy after verifying the backup. The first run of a Sparkle tool may prompt for access to the Keychain item. Sparkle verifies both the feed and the archive with the pinned public key. Developer ID signing and notarisation establish the app’s identity and macOS trust. Stable publication requires both. [Sparkle publishing](https://sparkle-project.org/documentation/publishing/) · [Apple notarisation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Publish a future stable update

1. Update `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in [Config/Release.xcconfig](Config/Release.xcconfig), and add the matching release notes to [CHANGELOG.md](CHANGELOG.md). Increase both the stable version and integer build number from the live feed. Use a build greater than 2 for the first stable release because the last preview used build 2.
2. Commit, push to `main` and confirm the build workflow passes. Qualify the update on two isolated builds using the matrix below.
3. Start **Actions → Publish Dockyard → Run workflow** on `main` with the new version and build. For publication from the release Mac instead, use an authenticated `gh`, Developer ID Application identity and notarisation Keychain profile.

For example, use the following commands for version 1.1.1, build 3.

```sh
./scripts/release.sh 1.1.1 --build 3 --dry-run
./scripts/release.sh 1.1.1 --build 3 --publish
```

Set `DOCKYARD_SIGN_IDENTITY` and `DOCKYARD_NOTARY_PROFILE` in the environment or the ignored `Config/Release.local.env` for the local command. An invocation without `--publish` prepares local signed assets and an appcast. Set `DOCKYARD_PREVIOUS_APPCAST` to a verified copy of the existing feed when rehearsing a release. Each preparation creates a fresh directory under `dist`. Move local rehearsal output aside before publishing that version. For personal ad hoc builds, use `scripts/build.sh universal` and `scripts/package.sh`.

The release script tests the project, builds both architectures, creates and verifies the notarised DMG and Sparkle ZIP, and runs Sparkle’s official appcast and signature tools. The signed feed preserves prior entries and embeds the changelog notes. The script publishes a draft as a stable release, downloads the public DMG, ZIP and checksums, and compares each against the local file. It then updates `gh-pages` using the previous file SHA and waits until Pages serves the exact generated XML. Keep old ZIPs available for retained entries.

## GitHub Actions setup

Create a `production` environment and configure protection and required reviewers where available. Set these environment values for the **Publish Dockyard** workflow.

| Name | Kind | Purpose |
| --- | --- | --- |
| DOCKYARD_RELEASE_TOKEN | Secret | Token scoped to this repository with Contents write access. It must be able to trigger a branch-based Pages build. |
| DOCKYARD_SPARKLE_PRIVATE_KEY | Secret | Exported Dockyard EdDSA key. The workflow passes it to Sparkle via stdin. |
| DOCKYARD_SIGN_IDENTITY | Variable | Developer ID Application signing identity. |
| DOCKYARD_DEVELOPER_P12 | Secret | Base64-encoded, password-protected Developer ID PKCS#12. |
| DOCKYARD_P12_PASSWORD | Secret | PKCS#12 password. |
| DOCKYARD_NOTARY_KEY_P8 | Secret | Base64-encoded App Store Connect notarisation API key. |
| DOCKYARD_NOTARY_KEY_ID | Secret | App Store Connect key ID. |
| DOCKYARD_NOTARY_ISSUER | Secret | App Store Connect issuer ID. |

GitHub’s built-in Actions token does not trigger a branch-based Pages build. Use the release token for the Pages branch write as well as the release. [GitHub Pages token behaviour](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)

GitHub prereleases use distinct tags such as `v1.2.0-preview.1`. Publish previews separately and keep their assets out of the stable feed. For Sparkle delivery of a preview, use an isolated test feed and matching test build.

## Verify and troubleshoot updates

- Use an isolated macOS account or VM, a separate EdDSA key and HTTPS test feed, and two builds with the same bundle identifier and signing identity. Give the second build a higher marketing version and build number. Install the first from its DMG and change an application preference. Confirm that manual and scheduled checks find the update, that Sparkle renders the notes, and that download, verification, installation and relaunch succeed. Compare preferences after relaunch.
- Use a disposable DDEV project while exercising database import, export, backup, WordPress search and replace, project creation, startup and shutdown. Check that installing waits for active operations and requests confirmation before closing active terminal sessions. Compare the list of running projects and containers before and after updating.
- If **Check for Updates…** is disabled, check the installed app’s feed URL and public key, and confirm the app has finished any current update check. The Updates pane in Settings shows the last check and the automatic update preferences.
- For “up to date” or signature errors, fetch the exact configured HTTPS URL, check its RSS and enclosure metadata, and confirm the candidate build number exceeds the installed build. Run `.deps/sparkle/bin/sign_update --account dockyard --verify /path/to/appcast.xml` on the release Mac. Run `Tests/Integration/sparkle-appcast.sh` after building to verify local generation, retention and tamper detection with a temporary key.
- If asset verification fails, inspect the release draft or publication and verify the public ZIP, DMG and checksums before touching Pages. If Pages deployment fails after successful asset verification, compare the public feed to `gh-pages`, inspect the Pages deployment, and redeploy the signed branch revision. Keep the previous appcast until the corresponding public assets are verified.

## Comparison with Distil

| | Distil | Dockyard |
| --- | --- | --- |
| App integration | Sparkle 2.10.1 through Swift Package Manager, standard updater controller, application menu check and Settings toggles. | Same Sparkle pin and controller. Dockyard additionally checks stable eligibility, defers installation for critical DDEV operations, and confirms before closing terminal sessions. |
| Pages | The live preview feed is `gh-pages:/prerelease/appcast.xml`. The stable workflow is prepared for a root feed deployed through GitHub Actions. | The stable feed is `gh-pages:/appcast.xml`, using the live branch-publishing approach. |
| Signing and notes | Sparkle tools sign both the feed and ZIP. The feed embeds Markdown, and separate signing identities are used for personal and official distribution. | Sparkle signs both with Dockyard’s own EdDSA key. The stable script retains earlier entries and embeds Markdown. |
| Release | Distil’s stable workflow is tag-driven and assigns an increasing CI build number. It verifies the published DMG, ZIP and checksum file before deploying Pages. | Dockyard uses an explicitly dispatched workflow and committed integer build numbers. It keeps its existing asset names and verifies every public file before updating Pages. |

## Rename the GitHub repository

Rename the repository through **Settings → General → Repository name** when you are ready. Set each clone’s origin to `https://github.com/matthewjrallen/dockyard.git` after GitHub confirms the new slug. Before distributing builds that use the current feed, either complete the rename, reconfigure Pages, and update the repository and feed in `Config/Info.plist`, or arrange for the old `/launchpad/appcast.xml` URL to remain reachable over HTTPS with the same signed feed. Installed apps continue using their embedded feed URL. GitHub treats project Pages URLs separately from repository redirects. [GitHub repository renaming](https://docs.github.com/en/repositories/creating-and-managing-repositories/renaming-a-repository)
