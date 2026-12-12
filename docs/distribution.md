# Releasing Typeee for macOS

## Merge to release

Use pull requests. The [macOS workflow](../.github/workflows/macos.yml) tests each PR without signing credentials and checks the exact merge commit again before releasing. Creating a branch, pushing directly, closing an unmerged PR or merging a feature straight into main cannot publish a build.

| Merge | GitHub release | Sparkle feed on gh-pages |
| --- | --- | --- |
| Feature branch into `dev` | Prerelease such as `v2.0.0-beta.19` | `v2/test/appcast.xml` |
| This repository’s `dev` into `main` | Stable and Latest, such as `v2.0.0` | `v2/appcast.xml` |

The beta uses the existing Sparkle `test` channel. Both channels share the same bundle ID and Developer ID team. Installing a beta replaces the current app. To leave the beta channel, install the latest stable DMG. Production gets a fresh signed build with its own feed.

The checked-in version in `Resources/Info.plist` sets the minimum marketing version. After 2.0.0 ships, the next release cycle defaults to 2.0.1. To start a new minor or major version, raise that minimum on a feature branch. Add reviewed notes in `docs/releases/X.Y.Z.html` when available. Otherwise the feed links to the GitHub release notes. The workflow computes the next build number across both feeds and release records. It updates the plist only on the runner. Keep the machine-generated HTML comment at the end of published release notes.

### One-time setup

In [GitHub environment settings](https://github.com/wozi-io/Typeee/settings/environments), open **macos-release**. Allow deployments only from the branches `dev` and `main`. Restrict who can merge trusted release code, especially workflow and signing changes. Add the following **environment secrets**. Signing runs without a 1Password session.

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Base64 of a password-protected Developer ID Application .p12 export with private key for team `FG3A7SZ6XU` |
| `DEVELOPER_ID_PASSWORD` | Password protecting that export |
| `ASC_KEY_P8_BASE64` | Base64 of the Apple notarization API private key file |
| `ASC_KEY_ID` | App Store Connect key ID |
| `ASC_ISSUER_ID` | Issuer UUID for a team key. Omit for an individual key. |
| `SPARKLE_ED_KEY` | The v2 Sparkle private key in Sparkle’s exported format. Preserve its existing encoding. |

From the provisioned release Mac, pipe each binary straight into GitHub CLI. Set the other secrets with `rtk gh secret set NAME --env macos-release --repo wozi-io/Typeee` and enter each value in the hidden prompt. Keep credentials out of Git, PRs and shell history.

```sh
rtk run 'base64 -i "$P12_PATH" | gh secret set DEVELOPER_ID_P12_BASE64 --env macos-release --repo wozi-io/Typeee'
rtk run 'base64 -i "$P8_PATH" | gh secret set ASC_KEY_P8_BASE64 --env macos-release --repo wozi-io/Typeee'
```

Publishing defaults to GitHub’s short-lived token. GitHub can [restrict release creation](https://docs.github.com/en/rest/releases/releases#create-a-release) for commits whose workflow files differ from the default branch. This includes the initial dev-only workflow. If GitHub rejects the tag with a 403 or 404, either bring the same workflow to main through review or set the optional `RELEASE_TOKEN` environment secret to a token restricted to this repository with Contents and Workflows write access. Only the publish step uses that override. Re-run the failed job.

### Verification and recovery

The release job checks the Developer ID team, Hardened Runtime, Apple’s accepted notarization log, stapling, Gatekeeper and the v2 Sparkle public key. It publishes the DMG and signed appcast together, compares anonymous downloads with the local image and then advances only the matching feed. The v1 feed stays separate. Raw GitHub content can take several minutes to refresh.

Use **Actions → Typeee macOS → Re-run failed jobs** after fixing credentials or a transient download failure. A completed upload for the same commit resumes from its original bytes. Review a partial draft or mismatched tag manually. Never overwrite a published asset. The existing empty 2.0.0 draft is reserved for the first stable promotion and retains its reviewed release notes.

## Manual release and local rehearsal

Use the v2 repository on an Apple silicon Mac with Xcode, Python 3 and macOS 26 or newer. Keep the installed development preview on its own bundle ID. The v2 scripts create new artifacts under `.build/distribution/`. They never replace the running app, edit the v1 site or publish to GitHub.

## Rehearse first

```sh
rtk bash scripts/test-notarize.sh
rtk bash scripts/test-verify-download.sh
rtk bash scripts/build-distribution.sh rehearse
rtk proxy /usr/bin/python3 -B scripts/test-appcast.py
sdk="$PWD/.build/distribution/Sparkle-2.10.1"
rtk env TYPEEE_RENDER_UI=1 swift test --scratch-path .build/distribution/test-updater \
  --no-parallel -Xswiftc -warnings-as-errors -Xswiftc -DTYPEEE_DISTRIBUTION \
  -Xswiftc -F -Xswiftc "$sdk" -Xlinker -F -Xlinker "$sdk" -Xlinker -rpath -Xlinker "$sdk"
```

The first build fetches [Sparkle 2.10.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1). The script verifies the archive's pinned SHA-256 and extracts the SDK and matching release tools. It starts the bundled updater with network checks blocked, excludes local diagnostics and packages an ad hoc signed `Typeee-Rehearsal.dmg` with ID `io.wozi.typeee-mac.rehearsal` and automatic checks off. Verification mounts the image read-only and checks its embedded signatures, executable, updater and configuration.

**Keep rehearsal images local.** Ad hoc signatures have no Team ID, so the rehearsal main executable runs without Hardened Runtime to allow its embedded framework to load. Both signed channels require Hardened Runtime, secure timestamps and the v1 signing team for the app and every nested executable. A clean installation and a v1 upgrade still need testing with those signatures.

## Prepare the release Mac

- Install the **Developer ID Application** certificate and matching private key for team `FG3A7SZ6XU` in the signing keychain. If several match, set `TYPEEE_SIGNING_SHA1` to the chosen fingerprint. A development certificate cannot sign a release.
- Store valid [Apple notarization credentials](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) under the `notarytool` keychain profile `Typeee` or set `TYPEEE_NOTARY_PROFILE` to the profile name.
- Use the v2 Sparkle EdDSA key from the secret manager. Set `TYPEEE_SPARKLE_KEY_STDIN=1` and pipe the key to the appcast command. Keep shell tracing off. Do not generate a replacement key. The scripts verify the DMG signature using `PUBLIC_KEY` in `scripts/distribution-common.sh`, which every v2 build embeds.
- In `Resources/Info.plist`, set a numeric three-part public version and an increasing integer build number across both channels. V1 ended at 18. Build 19 is the v2 major-upgrade boundary. A published test consumes its build number. Increase it again before stable. Provide the highest already published build as `TYPEEE_PREVIOUS_BUILD`.
- Check the [acceptance criteria](mvp-requirements.md), the changelog, the editor and provider matrix, privacy disclosures and license notices. Distribution builds exclude Typeee's local activity log. Stock Sparkle records its scheduling state and can write operational messages to the system log. Review this against X4 and AC42 before claiming zero logging.

## Build, notarize and sign the feed

Use a dedicated test Mac or VM for the test channel. Both signed channels use the production bundle ID. Installing either can replace v1. Test builds read `v2/test/appcast.xml` and accept the `test` channel. Stable builds read `v2/appcast.xml` with the default channel. Both files live on the `gh-pages` branch. Sparkle reads them directly from `https://raw.githubusercontent.com/wozi-io/Typeee/gh-pages/` to avoid custom-domain redirects and keep the v1 feed separate. Sparkle checks automatically by default and waits for approval to install.

```sh
channel=test
export TYPEEE_PREVIOUS_BUILD=18
rtk bash scripts/build-distribution.sh "$channel"
```

Set `image` to the printed absolute path. The file name carries the release version, such as `Typeee-2.0.0-beta.19.dmg` or `Typeee-2.0.0.dmg`. Keep that name because the later checks require it. Set `notes` to the absolute path of a reviewed, self-contained HTML release note. The next command **uploads the signed image to Apple**. Inspect the submission and log saved next to the DMG. The script checks the job ID, status, hash and issues before stapling. Gatekeeper must accept the stapled disk image and mounted app.

```sh
rtk bash scripts/notarize.sh "$channel" "$image"
rtk bash scripts/verify-distribution.sh "$channel" "$image"
out="${image%/*}/feed"
rtk mkdir "$out"
rtk bash scripts/make-appcast.sh "$channel" "$image" "$notes" "$out"
```

Each run uses the final stapled bytes. Keep the signed image, SHA-256, feed, release notes and notary log together. Never modify a DMG after generating the feed. If an artifact has been published, cut a new build and tag instead of replacing it.

## Verify publication in order

1. Upload the DMG under its versioned name to the `wozi-io/Typeee` GitHub Release. For test use a prerelease tag such as `v2.0.0-beta.19`. For stable use a tag such as `v2.0.0` and mark it Latest. The enclosure uses the immutable tag URL.
2. Run `rtk bash scripts/verify-download.sh "$channel" "$image"`. This downloads anonymously and compares all bytes. Stable also checks the website's Latest link.
3. Only after that succeeds, publish the generated XML to `v2/appcast.xml` for stable or `v2/test/appcast.xml` for test on the latest `gh-pages` branch. Preserve the existing website, CNAME, .nojekyll, other channel and v1 files. Never place the v2 feed at the site root.
4. Run `rtk bash scripts/verify-download.sh "$channel" "$image" "$out/appcast.xml"` to verify the live XML as well.

## Verify the upgrade before offering it to v1

- On a clean supported Mac, download the signed DMG, install it into Applications and launch normally without a Gatekeeper override.
- Start with v1 0.0.17 build 18 on a separate test machine with Accessibility enabled. Use an isolated copy of the feed to confirm the v1 client does not see test updates. The first stable v2 offer must require consent even with automatic updates enabled. [Sparkle's major upgrade rule](https://sparkle-project.org/documentation/publishing/) uses `sparkle:minimumAutoupdateVersion` of 19.
- After the signed upgrade, verify setup opens, permission survives, old preferences are ignored, old Keychain entries remain untouched and a correction works. Block the old domain. Check for another update from the raw GitHub feed, reject a modified test image, install the matching image and check again. With GitHub unavailable, verify proofreading still works.
- **Leave the live v1 feed alone until the paid-user decision is settled.** The note must explain that v2 requires setup, removes the composer and hosted service, supports on-device proofreading on eligible Macs and describes the approved terms for existing customers. Only then add a final ask-first stable item to `https://typeee.app/appcast.xml` using the same signed enclosure. Keep it available for late upgrades. No v1 keys or preferences need to be moved.
- **Test the signing key change first.** v1 embeds a different Sparkle public key, so it must accept v2 through Sparkle's [key rotation](https://sparkle-project.org/documentation/#rotating-signing-keys), which relies on the Developer ID signature. v2 also uses a newer certificate from the same team. Confirm that v1 0.0.17 installs the signed v2 DMG from an isolated feed before adding v2 to the live one. If it refuses, send v1 users to the download page instead.

