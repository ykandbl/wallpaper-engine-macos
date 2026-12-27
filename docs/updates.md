# App updates

Wallpaper Engine uses [Sparkle 2.11.1](https://sparkle-project.org/documentation/) to check for updates daily. Users can turn off background checks or check manually in **Settings → About & Updates**. A person confirms installation. Builds without Sparkle need one manual upgrade.

## Preparing a stable release

1. Increase the integer CFBundleVersion and set the marketing version. Build the arm64 Release app, run the scene checks, and package the final application with scripts/package-release.sh.
2. Run the command below with the Sparkle 2.11.1 tools, the previous **public** build number, and a UTF-8 release note. Use the project signing account in the macOS login Keychain. Keep a separate encrypted recovery copy outside the repository. Never upload a signing key as a release asset. The public key is pinned in Info.plist. Forks must replace the feed URL, signing key and project identity before distributing builds.
3. Stage the unchanged ZIP, SHA256SUMS.txt and appcast.xml on the same GitHub release tagged vX.Y.Z. Check the immutable versioned ZIP URL before promoting the release to latest. The feed is served from releases/latest/download/appcast.xml. Do not edit either signed file. A missing feed is not an indication that the installed version is current.
4. Test a real upgrade from the previous Sparkle build on a separate Mac. Verify the updated build, relaunch and existing library. Keep the previous ZIP. For rollback through Sparkle ship a corrected build with a higher number.

    python3 scripts/sign-appcast.py "$ZIP" --previous-build "$PREVIOUS_BUILD" \
      --sign-tool "$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" --notes "$NOTES"

The packaging script uses ad-hoc signing, not Developer ID or notarization. Ad-hoc builds lack a Team ID and need an app-specific library-validation exception for the embedded framework. The rest of the hardened runtime remains enabled. For Developer ID distribution sign nested code and the app with the same team, remove this exception and notarize before creating the final ZIP. Sparkle signatures authenticate updates; they do not replace macOS distribution signing.

## Local upgrade test

On macOS, use the extracted SDK and the output directory created by package-release.sh:

    python3 scripts/update-test/check.py --sdk "$SPARKLE_SDK" --package "$OUTPUT"

The test uses only a loopback server, disposable test keys and two test app versions in a temporary directory. It checks rejection of a modified feed and modified ZIP, then downloads, installs, and relaunches the signed version. It never replaces the installed wallpaper app.
