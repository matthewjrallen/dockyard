# Release Dockyard

Dockyard publishes GitHub pre-releases and signed Sparkle beta updates by default. Publishing or promoting a stable release requires Matthew’s explicit approval. GitHub also provides a universal DMG for manual installation. Dockyard uses ad hoc macOS code signing and authenticates the ZIP and appcast with its existing Sparkle EdDSA key.

## Update channels

Dockyard uses Sparkle 2.10.1. Keep the bundle identifier, EdDSA public key and feed URL in [Config/Info.plist](Config/Info.plist). GitHub Pages serves the [signed appcast](https://matthewallen.me/dockyard/appcast.xml) from the root of `gh-pages`. GitHub Releases hosts the DMG, ZIP, checksums and detached ZIP signature.

Stable receives feed entries with no channel element. Pre-release additionally receives entries marked `beta`. Sparkle selects an eligible build according to version, macOS requirements and signature validation. Selecting Stable keeps the installed build and selects the next eligible stable release.

Dockyard 1.2.1 and 1.3.0 were published as manual downloads. Their releases stay available on GitHub. Early builds without the current feed and public key need one manual installation.

## Publish from the release Mac

1. Start a `release/<version>` branch from the latest `origin/main`. Increase the marketing version and build in `Config/Release.xcconfig`, update the changelog, and run the checks in [BUILD.md](BUILD.md).
2. Open a pull request to `main` with the release notes and verification results. Stage local artifacts for review. Wait for approval and merge, then check that Build Dockyard passes on the merged release commit.
3. Tag only that verified commit and push the tag from a clean checkout of the release commit on `main`.
4. Authenticate GitHub CLI and run the signed publication script. It uses the original key in the macOS Keychain under the `dockyard` account.

```sh
git tag v1.3.3
git push origin refs/tags/v1.3.3
./scripts/release.sh 1.3.3 --publish
```

The script verifies the original key, runs the core, Sparkle and terminal tests, and packages the universal build. It verifies the archive signature and draft assets, publishes the pre-release, verifies the public assets, signs the updated appcast and checks that Pages serves the same bytes. The release remains a pre-release until explicitly approved for promotion. Use a fresh version and build for changes to published binaries.

For a new release with explicit stable approval, use `./scripts/release.sh VERSION --publish --stable` after the same PR and CI gates. It publishes a normal GitHub release, marks it as latest and signs a Sparkle entry without a channel. Use `--stable` when preparing local signed assets and when retrying an interrupted direct stable publication.

Use `./scripts/release.sh 1.3.3 --build 8 --dry-run` to validate arguments. Omitting the action creates local signed staging assets in `dist/Dockyard-1.3.3`. Run `Tests/Integration/sparkle-appcast.sh` for a disposable feed with a temporary key. On the release Mac, `.deps/sparkle/bin/generate_keys --account dockyard -p` reads the existing public key for comparison with the pinned key. [Sparkle signing and publishing](https://sparkle-project.org/documentation/publishing/)

## GitHub Actions and Pages

Use **Build Dockyard** for CI and the release Mac for production publication. **Publish Signed Sparkle Update** can also publish, promote or sync on demand when the GitHub production environment is configured with `DOCKYARD_RELEASE_TOKEN` and `DOCKYARD_SPARKLE_PRIVATE_KEY`. Keep the original private key in the release Mac’s Keychain for the local workflow.

Use authenticated GitHub CLI credentials with access to Releases and repository contents. A credential capable of triggering a branch-based Pages build is required. Keep Pages on **Deploy from a branch → gh-pages → / (root)**. The script checks the original appcast file SHA for concurrent changes and keeps `.nojekyll` and the existing HTTPS URL. [GitHub Pages publishing sources](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)

## Promote or recover

After explicit stable approval, run `./scripts/promote-release.sh v1.3.2`. Promotion verifies the signed assets, updates the GitHub pre-release flag, removes the beta channel from the feed entry and re-signs the feed. The published binaries and build remain unchanged.

Use `./scripts/release.sh VERSION --publish` to recover an interrupted publication. Keep signed staging files if a draft has partial uploads. The script compares existing uploads and adds missing assets. It reuses verified public assets when the release is already published. Use `--sync` to reconcile an existing feed entry after a GitHub release flag changes. Keep previous releases and tags accessible.

Before stable promotion, check an end-to-end Sparkle installation on an isolated macOS account or a disposable app copy. Verify launch, saved preferences and protection of critical operations and active terminals. Compare running DDEV projects before and after the update.
