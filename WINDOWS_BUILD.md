# Personal Windows build and installation

This branch adds packaging tools only. The Swift application and its dependencies remain at
upstream v2.15.0, commit `e6bed12ad6f305c364ced30038c4c5b909533278`.

## Current verification boundary

The initial workflow successfully built v2.15.0 with Xcode 26.6 in run 49169974721. Its
build-for-testing output also contained test-host bundles; these were removed locally only
after confirming the app binaries do not link those test runtimes. The revised workflow
uses `xcodebuild build` so future packages contain only the installation app. No IPA has yet
been signed, installed or tested on the phone.
An unsigned IPA is an input to a signer; opening it on an iPhone will not install it.

## Build without personal credentials

1. Authenticate GitHub CLI interactively; never paste a token into chat or a command argument.
2. Create a public fork of `rayl15/OpenVision` under the user's own account.
3. Point `origin` at that fork, retain `upstream`, and push `setup/windows-cloud-build`.
4. Ensure the workflow file is present on the fork's default branch (GitHub requires this
   for manual dispatch). Enable Actions in the fork if GitHub asks.
5. Run **Actions → Personal unsigned IPA → Run workflow**, selecting this setup branch.
6. Download the artifact before its one-day expiry. Verify its IPA SHA-256 against
   `build-manifest.json` and `SHA256SUMS.txt`. Keep the manifest with the app version.

The workflow runs on standard `macos-26` and rejects private repositories. Public runner
compute is free; artifact/storage allowances still apply. It uses short retention and no
package cache. Do not enable paid runners or increase billing budgets.

It uses `xcodebuild build` with Debug configuration, and packages the device `.app` with
`ditto` to preserve bundles and resources. Upstream CI separately compiles the test target;
device tests are manual. No personal data or API keys belong in GitHub secrets for this
workflow. The successful first build's 16 resolved dependencies are saved in
`.ci/Package.resolved` and restored with `-onlyUsePackageVersionsFromResolvedFile` to avoid
silent dependency drift. Update this lock deliberately when changing dependency versions.
The exact source commit and resolved packages are also recorded in every artifact.

## Configure Meta locally before signing

For a personal Developer Mode trial, the current Meta portal says to omit production app
credentials. Official iOS guidance permits a custom-scheme callback in Developer Mode.
The helper supports this without reading a credential file:

```powershell
python scripts/prepare_ipa.py path/to/OpenVision-unsigned.ipa .private/OpenVision-devmode.ipa --developer-mode --bundle-id io.openvision.personal.e5f97db7
```

Enable Developer Mode in Meta AI first. This packaging mode removes MetaAppID, ClientToken,
and TeamID from the unsigned app's MWDAT plist and retains `openvision://`. It has offline
packaging tests only; validate registration on the pinned DAT 0.9.0 before treating it as
working. The upstream README instead describes a project-credential path, documented below.
Do not insert invented team IDs or leave `YOUR_*` placeholders as live credentials.

`Config.xcconfig` and `OpenVision/Config/Config.swift` were copied from their examples and
are ignored by Git. They still contain placeholders, and the Swift defaults contain no keys.

Once Apple signing has established the actual Team ID, update the ignored `Config.xcconfig`:

- `DEVELOPMENT_TEAM`: the Team ID of the Apple account actually signing the app.
- `PRODUCT_BUNDLE_IDENTIFIER`: a stable unique identifier; register exactly this in Meta.
- `META_APP_ID`: the app's numeric ID from Wearables Developer Center.
- `CLIENT_TOKEN`: full `AR|APP_ID|TOKEN` value. This is embedded in the app by design;
  keep personal builds private. This is not a Meta account password or app secret.
- `APP_LINK_URL_SCHEME`: `openvision`, matching the Meta app configuration.

Run from the repository, using existing directories and a new output filename:

```powershell
python scripts/prepare_ipa.py path/to/OpenVision-unsigned.ipa .private/OpenVision-personal.ipa
```

Codex can run this after the user enters values privately. The script changes only the
app's Info.plist, preserves every other ZIP member, and does not print configuration values.
It rejects signed/provisioned archives and simulator builds. This operation is deliberately
before signing: modifying a signed Info.plist invalidates the signature.

## Windows signing: candidate route, not yet proven for this app

Use the official Sideloadly Windows release with the installed Apple drivers. The user must
enter Apple credentials/2FA into the vendor's sign-in UI. The computer signs and provisions
the application with that user's own account. Do not send Apple passwords, provider API
keys, signing certificates, or provisioning profiles to GitHub or chat.

Before the glasses build, verify all of these on the actual phone:

1. USB pairing succeeds and the iPhone trusts this PC.
2. The generic unsigned app can be signed, installed, trusted, and launched.
3. Record the actual signing Team ID and final bundle ID without exporting private keys.
4. Sideloadly's custom-entitlements control requires Patreon. The user chose standard signing
   for the first baseline. The source's increased-memory entitlement remains unchanged, but
   unsigned compilation does not embed signing entitlements. Do not claim large MLX models
   have an increased memory allowance until the real signature/profile has been inspected.
   Apple Intelligence and cloud models are the initial baseline.
5. Configure Meta with the final Team ID, bundle ID, and camera access; prepare the personal
   IPA locally and sign again. If the signer changes the bundle ID, keep all IDs consistent.
6. Validate glasses registration and a real camera session. Compilation alone is insufficient.

Free personal provisioning expires after seven days. Sideloadly can refresh through the PC;
the PC need not stay on while the app is used, but periodic refresh needs an available
computer. Use the same Apple account and bundle ID for updates. Test data/Keychain retention
before assuming updates preserve it. Do not delete the installed app as an update procedure.

If personal signing or Meta registration fails, diagnose the actual error first. Paid Apple
membership with CI signing/ad-hoc provisioning or TestFlight is a possible fallback, requiring
explicit purchase approval and a properly registered device/profile or App Store Connect setup.
Cloud Mac rental alone does not provide signing credentials or solve device provisioning.
