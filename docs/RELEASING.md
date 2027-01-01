# Releasing Grañipa

## One-time setup (maintainer)

1. **Developer ID certificate** — Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application.
2. **Notarization credentials**:
   ```sh
   xcrun notarytool store-credentials granipa --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
   ```
3. **Sparkle update-signing keys** — download the Sparkle tools from
   https://github.com/sparkle-project/Sparkle/releases (the `Sparkle-2.x.tar.xz`
   archive contains `bin/generate_keys` and `bin/generate_appcast`; put them on
   your PATH). Then:
   ```sh
   generate_keys
   ```
   The private key is stored in your Keychain. Copy the printed **public** key
   into `Resources/Info.plist` → `SUPublicEDKey` (replacing the placeholder)
   and commit.

## Every release

1. Update the changelog and bump both `CFBundleShortVersionString` (display version) and `CFBundleVersion` (build number) in `Resources/Info.plist`. The build number must exceed the current appcast `sparkle:version` so Sparkle offers the update. Merge that commit to `main`, then tag the same commit. A GitHub Release without that merge leaves `git clone` and the repo homepage on the previous default-branch version, while Sparkle users already get the new zip from `releases/latest`.
2. Prepare the GitHub release notes from the first version in [the changelog](../CHANGELOG.md). Check that the heading matches the version and build in
   `Resources/Info.plist`. Preview the notes locally before publishing.

   ```sh
   mkdir -p build
   awk '/^## / { if (++section == 2) exit; next } section == 1' CHANGELOG.md > build/release-notes.md
   cat build/release-notes.md
   ```

3. Build and notarize the tagged version. This step sends the archive to Apple.

   ```sh
   ./Scripts/release.sh
   ```
   This builds, signs (Developer ID + hardened runtime, Sparkle framework
   included), notarizes, staples, zips, and generates `build/appcast.xml`
   (signed with your Sparkle key). It refuses to start on a dirty git tree
   (uncommitted or untracked changes), and the bundle fails hard if
   `Sparkle.framework` is missing.
   Signing requires a Developer ID Application certificate for team
   `R4V252C833`. `Scripts/bundle.sh` validates the identity (override with
   `CODESIGN_ID`, given as exact certificate name or hash) before building
   and stops if the identity is missing or signing fails. It never switches
   identities. Both debug and release bundles request timestamps from Apple.
   Confirm that the script found `generate_appcast` and produced a fresh
   `build/appcast.xml` before proceeding.
4. Use the reviewed notes from step 2 in place of the script's `--generate-notes`
   example. Attach **both the ZIP and the appcast** so the stable
   `releases/latest/download/appcast.xml` URL serves the update.

   ```sh
   gh release create vX.Y.Z 'build/Granipa-vX.Y.Z.zip' build/appcast.xml --title 'Grañipa vX.Y.Z' --notes-file build/release-notes.md
   ```

Installed apps check the appcast automatically and offer "Install and Relaunch".
People who build from source need to rebuild after pulling updates.
