# Boing — native app (React Native)

The web app's jump measurement, as an Android/iOS app that records at the camera's highest frame rate
(up to 240 fps) and measures each jump again from **every recorded frame**.
Design: `../docs/superpowers/specs/2026-10-14-react-native-app-design.md`.

- Expo (continuous native generation: `android/` and `ios/` are generated, not committed)
- Camera: [VisionCamera 5](https://visioncamera.margelo.com) (preview + video recording + frame output)
- Pose: MediaPipe Pose Landmarker (same models as the web app), in the local Nitro module
  `modules/react-native-boing-pose` (live frames and video files)
- Analysis: the web app's `../src/analysis` (shared, unchanged)

## Live mode

The camera records in clips while the full model follows you live. When a jump is seen, the live
analysis pauses (no skeleton, "Measuring · not ready"), the clip ends 0.5 s after landing, and the jump is
measured again from every recorded frame with the heavy model (loaded ahead of time), each frame on its own,
from 0.6 s before the takeoff to 0.4 s after the landing (plus the padding below). Where that finds no measurable
jump (dim light, someone else in the picture), the same frames are measured again with tracking. Nothing is
recorded meanwhile, so a jump made while measuring isn't seen: one height at a time. After the height
is out, the next clip starts and the skeleton comes back (green: ready).

On Android, CPU copies of the heavy model share the frames with the GPU one while a jump is measured: on a slow tablet
239 → 162 ms per frame with one, 142 with two, same heights. A copy takes a frame only while that can't delay the end,
and is freed after the measurement. How many: up to two, as the phone's cores and memory allow (two cores are left for
the GPU, decoding and the app, then one copy per three cores: 8 cores → 2, 6 → 1, 4 → none; one copy below 3 GB of
memory, none on low-RAM devices). The log says what the phone got (`CPU helpers: 1 of 2 (8 cores, 2.4 GB)`).

Each measured jump's diagnostics line says where the time went (menu → Diagnostics), e.g.
`took 6.8 s: wait 1.5, model 0.0, pose 4.1 (GPU + 1 CPU, 40 frames on those), decode 1.8 alongside, 192 frames`:
waiting for the clip to end, loading the model, the pose model on all frames (and how many the CPU copies took), and
decoding (overlapped with the pose model). To compare, menu → "Re-measure jumps on: GPU / CPU" (from the next Start).
The recording starts ≈ 0.15–0.2 s later than the live clock says (steady for a phone and camera); after a
re-measured jump the app corrects for it (`clockShift` in the log, `offset` is then what's left) and remembers it for
the camera. With the correction known, the window is padded by 0.1 s on both sides, else by 0.3 s (the first jump on
a new phone, or after the remembered shift failed a jump: then it's forgotten, `clockShiftForgotten` in the log).
A live "jump" over 1 s in the air isn't re-measured (a false alarm, not a jump).

Every jump shown as "Measuring…" ends with an announcement: its height, or "Couldn't determine the
height" (also when re-measuring timed out or the recording couldn't be read).

**Blind mode**: with the back camera on and the screen facing below the horizon (nobody can read it),
most of the screen turns one colour — red: not ready, green: ready for a jump, orange: in the air or
measuring — at full brightness (also when automatic brightness would dim it, e.g. with the light
sensor against a wall). "Measuring" is spoken in every mode (when the sound is on), like the height.

**Flashlight**: the pill under the top bar (shown when some camera on the chosen side has a flash,
normally the back) cycles Off (default) → Auto → On and is remembered. Auto lights the torch once the camera picture has stayed dark for 1.5 s (mean brightness
below 12 %, read from a sparse grid of the live frames) and keeps it on until you press Stop, because
the light itself would otherwise brighten the picture and switch it off again. The pill turns yellow
while the torch is lit.

**Which camera**: the same rule for front and back (`pickCamera` in `src/logic/camera.ts`). Among the
cameras on the chosen side: with the torch wanted (On, or Auto once it is dark) only those with a flash;
then drop the ones whose top frame rate is more than 10 % below the best; then the system's default camera
if it is left, otherwise the lowest id. No lens names are used. Auto starts without the torch and asks
again once it is dark; the camera only restarts if that picks a different one.
The flip button goes round the front cameras, the back cameras, then each camera without a side (a USB camera on
an iPad or a Mac) on its own (`cameraSlots`), and shows only when there is more than one. A side the device lacks
is skipped (only a back camera: the app starts on it).

## Build and run (Android)

Needs JDK 17 and the Android SDK (`brew install openjdk@17 && brew install --cask android-commandlinetools`;
the NDK and CMake are downloaded by Gradle on the first build).

```
export JAVA_HOME=/opt/homebrew/opt/openjdk@17
export ANDROID_HOME=/opt/homebrew/share/android-commandlinetools
npm install
npx expo prebuild --platform android --clean   # generates android/
cd android && ./gradlew assembleRelease -PreactNativeArchitectures=arm64-v8a
adb install -r app/build/outputs/apk/release/app-release.apk
```

The release APK is signed with the debug key (fine for installing on your own phone).

CI builds every push to `main` and `dev` and publishes the APK on a rolling GitHub release,
downloadable without a GitHub login:

- main: https://github.com/ljungqvist/boing/releases/latest/download/boing.apk
- dev: https://github.com/ljungqvist/boing/releases/download/dev-latest/boing-dev.apk

Each CI build is numbered (the workflow's run number) and carries its commit: the app's settings show
"Version 0.1.2 · build 37 (be5d3b1, dev)", Android's app info shows version "0.1.0 (build 37, be5d3b1)", and the
diagnostics start with it. Local builds say "local".
For development with hot reload: `npx expo run:android` (debug build + Metro).

### Google Play bundle (AAB)

Actions → **Build Play Store bundle** → **Run workflow** builds a signed AAB.
Choose the source branch and a version code: start at `1` for a new Play app,
then use a higher code than every previous Play upload. Download
`boing-play-aab-<version_code>` from the completed run's **Artifacts** section;
extract `app-release.aab` and upload it to Play Console. The action always uses
the production package `info.ljungqvist.boing`, including when run from `dev`.
It builds the same arm64 architecture as the APK action. It does not publish
to Play or change the existing APK action or APK signing key.
The Play version name is the app version (for example `0.1.1`); the numeric
version code is the workflow input. The app's Version row shows the version and code (`0.1.2 (3)`); diagnostics add the
source commit.

After the signed AAB has been verified and uploaded to GitHub's artifacts, a
separate job creates an annotated Git tag `v<app version>` on the exact source
commit (for example `v0.1.2`). The tag message records the Play version code and
build link. This uses GitHub's built-in token; no extra secret is needed.
The build job retains read-only repository access; only the tagging job can
write tags.

Version tags must never be moved. The workflow checks for conflicts before
building: rerunning the same source commit is allowed, but different source
requires bumping `expo.version` in `mobile/app.json` and keeping the version in
`mobile/package.json` and `mobile/package-lock.json` in sync. Choose a higher
Play version code for each new upload. A failed build does not create a tag;
if only tagging fails, the AAB remains available under Artifacts.

The first two signed bundles were tagged retrospectively:

- `v0.1.0`: `50f936e6567632a013ac5622287229e40a8fe560`, Play version code `1`.
- `v0.1.1`: `48f056d59d2a4a600d5a743df7808e545b42f1b8`, Play version code `2`.

Google Play signs the APKs it delivers to users. The AAB must first be signed
with your **upload key**. For a new app, let Google generate the app signing key
in Play Console; the key signing your first uploaded bundle becomes the upload
key. For an existing Play app, use its registered upload key instead of creating
a replacement. See [Android's signing guide](https://developer.android.com/studio/publish/app-signing).

For a new app, create the upload key locally, outside this public repository:

```sh
mkdir -p "$HOME/code/boing-play-store/signing"
export JAVA_HOME=/opt/homebrew/opt/openjdk@17
"$JAVA_HOME/bin/keytool" -genkeypair -v -storetype JKS \
  -keystore "$HOME/code/boing-play-store/signing/boing-upload.jks" \
  -alias boing-upload -keyalg RSA -keysize 2048 -validity 10000
```

The command prompts for passwords and certificate details. Keep the keystore
and passwords backed up privately. Add these repository secrets under
**Settings → Secrets and variables → Actions → New repository secret**:

- `ANDROID_UPLOAD_KEYSTORE_BASE64`: the Base64-encoded keystore.
- `ANDROID_UPLOAD_STORE_PASSWORD`: the keystore password.
- `ANDROID_UPLOAD_KEY_ALIAS`: `boing-upload` (or your existing alias).
- `ANDROID_UPLOAD_KEY_PASSWORD`: the key password; if you accepted the default
  during creation, this is the same as the keystore password.

With GitHub CLI signed in, upload the encoded keystore without writing a text
copy or printing it:

```sh
base64 < "$HOME/code/boing-play-store/signing/boing-upload.jks" | \
  gh secret set ANDROID_UPLOAD_KEYSTORE_BASE64 --repo ljungqvist/boing
```

The existing `BOING_UPLOAD_KEY` secret is also required so the Play build can
send consented recordings. The workflow checks all five secrets before building,
decodes the keystore into the runner's temporary directory, signs and verifies
the bundle, uploads only the AAB artifact, and removes the temporary keystore.
See [GitHub's secret setup guide](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets).

GitHub requires a manually triggered workflow to be present on the default
branch before it appears in the Actions workflow list. Once available, select
the desired source branch in **Run workflow**.

## App Store / TestFlight

Actions → **Upload iOS build to TestFlight** → **Run workflow** builds a signed
App Store archive on a macOS runner and uploads it to App Store Connect, where it
appears in TestFlight once Apple has processed it. Choose the source branch and a
build number. Like the Play bundle, it always builds the production bundle id
`info.ljungqvist.boing`, also when run from `dev`.

- `CFBundleShortVersionString` is the app version (`expo.version` in `app.json`).
- `CFBundleVersion` is the build number input (`app.config.js` sets `ios.buildNumber`).
  Every upload of a version needs a higher build number than the previous upload of
  that version: App Store Connect rejects a number it has seen. Using the Play version
  code of the same release is fine.
- The app's Version row shows `0.2.1 (12)`, as on Play builds.

### One-time setup

1. **Agreements:** the account holder accepts the current Apple Developer Program
   License Agreement in App Store Connect (**Business**, or the banner on the home page).
   Uploads fail while an agreement is pending.
2. **App record:** create the app in App Store Connect first (**Apps → + → New App**,
   platform iOS, bundle id `info.ljungqvist.boing`). If the bundle id is not offered,
   register it as an explicit App ID under **Certificates, Identifiers & Profiles →
   Identifiers** on developer.apple.com.
3. **API key:** App Store Connect → **Users and Access → Integrations → App Store Connect
   API → Team Keys → +**. Give it the **Admin** role: export signs with the team's
   cloud-managed distribution certificate, which Admin keys may use by default. An
   **App Manager** key can do the upload but may be refused that certificate ("You haven't
   been given access to cloud-managed distribution certificates"). Download the
   `AuthKey_<key id>.p8` file (only possible once) and note the **Key ID** and the
   **Issuer ID** shown on the same page.
4. **Team ID:** developer.apple.com → **Account → Membership details**.
5. **Repository secrets** (**Settings → Secrets and variables → Actions**):

   - `APP_STORE_CONNECT_KEY_BASE64`: the Base64 of the whole `.p8` file.
   - `APP_STORE_CONNECT_KEY_ID`: the Key ID.
   - `APP_STORE_CONNECT_ISSUER_ID`: the Issuer ID.
   - `APPLE_TEAM_ID`: the Team ID.
   - `BOING_UPLOAD_KEY`: already there; the same secret as the Android builds use, built
     into the app so that consented recordings can be sent.

   With GitHub CLI, without printing or saving a text copy of the key:

   ```sh
   base64 < AuthKey_XXXXXXXXXX.p8 | gh secret set APP_STORE_CONNECT_KEY_BASE64 --repo ljungqvist/boing
   gh secret set APP_STORE_CONNECT_KEY_ID --repo ljungqvist/boing      # prompts for the value
   gh secret set APP_STORE_CONNECT_ISSUER_ID --repo ljungqvist/boing
   gh secret set APPLE_TEAM_ID --repo ljungqvist/boing
   ```

   Keep the `.p8` file backed up privately, outside this repository. To revoke the key,
   use the same Integrations page.

Until all five secrets exist, the workflow stops at its first step with
`Missing repository secret: <name>`.

### What the workflow does

1. Checks the build number and the secrets, and writes the API key to the runner's
   temporary directory (readable only by the runner user).
2. Checks the version tag (below), then `npx expo prebuild --platform ios --clean` and
   `pod install`, as in the iOS CI build.
3. `xcodebuild archive` with automatic signing for `APPLE_TEAM_ID`, `-allowProvisioningUpdates`
   and the API key (`-authenticationKeyPath/-KeyID/-KeyIssuerID`): Xcode creates or fetches the
   signing certificate and profiles itself. Nothing in the generated `ios/` folder is committed.
   Any certificate private key created on the runner goes into a throwaway keychain.
4. `scripts/check-ios-archive.sh` checks the archive's bundle id, version and build number, and
   that the JS bundle carries the commit and the upload key. The `EXPO_PUBLIC_*` values are inlined
   when the JS is bundled; `metro.config.js` puts a hash of them into Metro's cache key, since Metro's
   transform cache ignores them and `expo export:embed` skips `--reset-cache` when `CI` is set
   (otherwise a build could reuse another build's values, or none).
5. `xcodebuild -exportArchive` with `scripts/ios-export-options.plist` (method
   `app-store-connect`, destination `upload`; the team id is added at run time): signs with the
   cloud-managed distribution certificate and uploads the build to App Store Connect. No `.ipa`
   is kept: it would contain the upload key, and the build is in App Store Connect anyway.
6. Deletes the API key file and the keychain, also when a step fails.
7. A separate job tags the source commit, like the Play bundle.

Archiving with automatic signing on a fresh runner can create a new Apple Development
certificate in each run. If old "Created via API" certificates pile up under
**Certificates, Identifiers & Profiles → Certificates**, revoke the unused ones.

### Version tag

The Play bundle and the TestFlight build share one tag per version: `v<app version>` on the
source commit (`scripts/tag-play-release.sh`). The workflow checks it before building and
creates it after a successful upload. An iOS build of a version that Play already released
must come from the same commit; for any other source, bump `expo.version` first (in
`app.json`, `package.json` and `package-lock.json`). Both workflows share the concurrency group
`store-release`, so a Play and a TestFlight run never race for the tag: the second waits for the
first. GitHub keeps only one waiting run per group; starting a third cancels the waiting one.

### After the upload

Processing takes a few minutes to an hour; App Store Connect then lists the build under
**TestFlight**. Export compliance is already answered in the app (`ITSAppUsesNonExemptEncryption`
is false). Internal testers can install right away. External testers need Beta App Review first.

## iOS

Needs iPadOS/iOS 16.4 or later (Expo SDK 57). Built and tested in CI on a macOS runner
(`.github/workflows/ios.yml`, on every push that touches `mobile/`): prebuild, `pod install`, a
simulator build, then the app analyses two generated test videos in an iPad simulator and must
measure their known 30 cm jump within ±1.5 cm (stored upright and stored sideways with a rotation,
like an iPhone portrait video). The run also uploads an unsigned device build
(`Boing-unsigned.ipa`) that can be signed and installed with a free Apple ID (Sideloadly, AltStore).

On a Mac with Xcode:

```
npm install
npx expo prebuild --platform ios
npx expo run:ios --device          # or: cd ios && pod install && open Boing.xcworkspace
scripts/make-test-jump.sh videos   # the CI test videos (needs ffmpeg)
scripts/analyze-on-simulator.sh videos/jump-upright.mp4   # app installed on a booted simulator
```

`analyze-on-simulator.sh` copies the video into the app's `Documents` folder, restarts the app with
the launch argument `-boingAnalyze <path>` (links would wait for an "Open in Boing?" prompt) and reads
the result from the app's
`Documents/boing-file-result.json` (iOS release builds don't log). The app's status lines go to
`Documents/boing-test-log.txt` meanwhile.

Recording uploads (with consent): a background URLSession in `modules/boing-upload/ios` sends each kept
jump the way Android's upload service does (clips, session.json, then `/done`; the folder is deleted after
that), and carries on while the app is suspended or closed: iOS wakes the app in the background to queue
the next request. No notification, no extra permission. `scripts/test-upload-on-simulator.sh <clip.mp4>`
tests it against a local stub server (`scripts/upload-stub.py`): it sets `uploadServer` in the app's
settings.json to `http://localhost:<port>` (only loopback addresses are taken; a launch argument would be
lost when iOS starts the app in the background) and checks that nothing reached the real server. CI runs
it after the analysis test. Background URLSessions need a signed app, so the simulator build is signed to
run locally (`CODE_SIGN_IDENTITY=-`): unsigned, the system's transfer daemon rejects the app.

- The simulator runs MediaPipe on the CPU: its GPU path aborts there. Devices try the GPU first.
- Not yet tried on an iPhone or iPad: the 120/240 fps formats. The live camera and the GPU path have run on a
  Mac (below).
- iPhone slow-motion videos: files saved from Photos are already slowed down (≈ 30 fps playback) and
  store no capture rate (Android's do), so the app can't convert them to real time. A slowed-down jump
  is longer in the air than any human jump and falls slower than gravity: when a file shows no jump in
  real time but does at 4× or 8× speed, the app says "Slow motion? Not measured" and shows no
  height.

### Run on a Mac (Designed for iPad)

An Apple-silicon Mac runs the iPad app natively, in a window. macOS only starts it with an Apple Development
signature: unsigned or ad-hoc-signed iPad apps are refused (Gatekeeper, "bad app wrapper"). Add an Apple ID in
Xcode → Settings → Accounts; automatic signing then creates the development certificate and profile and registers
the Mac.

```
npx expo prebuild --platform ios
cd ios && pod install
open Boing.xcworkspace
```

In Xcode: target Boing → Signing & Capabilities → Team; Product → Scheme → Edit Scheme → Run → Build Configuration
**Release** (Debug needs Metro, `npx expo start`); destination **My Mac (Designed for iPad)**; Run. Launch it from
Xcode: Xcode wraps the app the way macOS wants it, while `open` on the built `Boing.app` fails ("incorrect
executable format"). A command-line build to check that it compiles:
`xcodebuild -workspace Boing.xcworkspace -scheme Boing -configuration Release -destination 'platform=macOS,variant=Designed for iPad' -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM=<team id> build`.

What differs from an iPad:

- Camera: a USB webcam (or a MacBook's built-in camera) gives 30–60 fps, e.g. 1280×720 at 60; no 120/240 fps, no
  slow motion, no torch. A USB camera has no front or back side; with several, the flip button goes round them.
- The window is portrait like an iPad and the 16:9 webcam picture is cropped to it, so stand further back to get
  your feet in.
- Most Macs have no motion sensors: blind mode never turns on and recordings carry no accelerometer data.
- MediaPipe runs on the Mac's GPU (Metal), unlike the simulator: the 5 s, 60 fps test video
  (`scripts/make-test-jump.sh`) is measured in about 4 s, with the same height as in the simulator.
- Test links work with `open`, e.g. serve `videos/` with `python3 -m http.server 8765` and
  `open 'boing://analyze?url=http%3A%2F%2Flocalhost%3A8765%2Fjump-upright.mp4'`. The app's Documents folder is in a
  protected container (`~/Library/Containers/<id>/`) that a terminal can't read without extra permission: read the
  result off the screen.
- Settings and other sheets are taller than the window: scroll them (e.g. to Diagnostics).
- Don't turn on "Keep recordings" in a local build: it sends to the real server, which refuses it without the upload
  key, and retries on every start. Test uploads in the simulator (`scripts/test-upload-on-simulator.sh`).

## Frame rates

The app asks for the highest frame rate the camera offers (capped at 240) and shows the selected rate in
the menu.

- **iPhone:** 120/240 fps formats are available to apps.
- **Android:** VisionCamera uses CameraX in normal (not "high-speed") sessions, so expect 30 or 60 fps.
  For 120/240 fps, record with the phone's own slow-motion mode and open the file with the film button:
  Android slow-motion files are converted to real time from their metadata.

## Testing

```
npm test                    # (repo root) unit tests, including mobile/src/logic
npm run typecheck           # (mobile/)
scripts/analyze-on-device.sh <video.mp4>   # analyse a file with the installed app (adb), prints JSON
scripts/bench-on-device.sh <video.mp4> '<cases>'   # time the re-measurement per setting (adb), prints JSON
```

`analyze-on-device.sh` serves the video from this computer over `adb reverse`, opens the app's
`boing://analyze?url=http://localhost:8765/…` link (the app downloads and analyses it) and reads the
result from the log (`BOING_FILE …`). Live jumps log `BOING_LIVE` and `BOING_LOG` lines.
`bench-on-device.sh` opens `boing://bench?url=…&cases=…` the same way: the app runs `analyzeVideo` on the file for each
case (model, GPU or CPU, per frame or tracking, CPU helpers, window) and logs the timing and the heights found
(`BOING_BENCH …`); the script's header describes the cases. Dev builds take `boing-dev://` links (`PKG=info.ljungqvist.boing.dev`).

On an Apple-silicon Mac, use an Android 13 emulator image with `-gpu host`: newer images advertise
CPU features (SME) the hypervisor doesn't provide, and MediaPipe's CPU path crashes (SIGILL).

## Debug recordings

- Menu → "Keep recordings of measured jumps": first asks for consent (`src/logic/consent.ts`, GDPR;
  bump `CONSENT_VERSION` whenever the text changes, so everyone is asked again). From the next Start,
  each re-measured jump's clip stays on the phone with a `session.json` (diagnostics, pose per frame,
  accelerometer/gyroscope around the jump, the phone's recording ID and the consent). "Send
  recordings" uploads them into `<session>_<recording ID>/` on the server, marks the session complete
  (`/done`) and frees the phone.
- "Withdraw consent" turns keeping off, deletes unsent recordings and, if ticked, asks the server to
  delete everything the phone sent (`/erase?phone=<recording ID>`; retried at start when offline).
- Server (hard-coded): https://ljungqvist.info/boing, so anyone with the APK can send recordings.
  Uploads need the `X-Boing-Key` header; CI builds the key into the APK from the GitHub secret
  `BOING_UPLOAD_KEY` (a local build without `EXPO_PUBLIC_BOING_UPLOAD_KEY` set gets 403).

## Native module

After changing `modules/react-native-boing-pose/src/specs/BoingPose.nitro.ts`, run `npm run specs`
(Nitrogen) and rebuild.
