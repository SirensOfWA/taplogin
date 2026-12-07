# TapLogin for Android

The Android app does everything the iPhone app does, on the same protocol, so one Mac can have iPhones and Android phones paired at once. Like the iPhone app, a tap **verifies** you to the Mac's TapLogin app and the Mac logs it. It does **not** unlock macOS (see [FEASIBILITY.md](FEASIBILITY.md)).

## What you need

| Item | Notes |
|---|---|
| Android 9 or later with NFC | A fingerprint or face unlock rated **strong (Class 3)** must be set up. Most fingerprint sensors are; many phones' face unlock isn't. |
| The Mac companion running on the iMac | Same Wi-Fi or Ethernet network as the phone. |
| NTAG213, NTAG215 or NTAG216 stickers | On-metal (anti-metal) stickers for the iMac's aluminium. |
| To build it yourself: JDK 17+ and the Android SDK | Installing [Android Studio](https://developer.android.com/studio) gives you both. Any Mac, Windows or Linux computer works. |

No paid developer account is needed to build or install the Android app.

## Get the APK

### Option A: let GitHub build it (no tools on your computer)

1. Put the project in a **private** GitHub repository.
2. GitHub Actions runs `.github/workflows/build.yml` on every push. It runs the protocol tests and builds the debug APK.
3. Open the repository's **Actions** tab, open the latest **Build** run, and download **TapLogin-android-debug** under Artifacts. Unzip it to get `app-debug.apk`.

To use your own tag domain, either set a repository variable `TAPLOGIN_LINK_HOST` (Settings › Secrets and variables › Actions › Variables) or press **Run workflow** and type it in.

### Option B: build on your computer

```bash
./scripts/build-android.sh --host links.example.com            # writes build/TapLogin-debug.apk
./scripts/build-android.sh --host links.example.com --install  # and installs it over USB
```

Or open the `android/` folder in Android Studio, let it sync, and press Run with the phone connected.

The protocol library also has its own tests, which need only a JDK:

```bash
cd android && ./gradlew :core:test
```

## Install it on the phone

Copy `app-debug.apk` to the phone (USB, Google Drive, email to yourself) and open it. Android asks you to allow installs from that app (for example Files or Chrome) the first time; allow it for this install. Every APK from this project is signed with the same included debug key, so a newer build installs over an older one without losing your pairings.

The debug key is for testing on your own phones. Before giving the app to other people, sign a release build with your own key.

## Configure the tag domain

The tags hold `https://<domain>/t/<computer ID>`. Use the same domain as the iPhone app (`TAPLOGIN_LINK_HOST` in `android/gradle.properties`, or `--host` above).

When the tag is written by the Android app with **Also add an Android app record** on (the default), Android phones open TapLogin straight from the tag even if the domain isn't set up. For links opened anywhere else to go to the app, also publish `docs/server/.well-known/assetlinks.json` on the domain. It already holds the included debug key's fingerprint; if you change the package name (`TAPLOGIN_APPLICATION_ID`) or the signing key, update it.

## Use it

1. **Pair.** On the Mac: menu bar icon › **Pair New Phone**. On the phone: **Add computer** › **Scan QR code**. Check the Mac key fingerprint matches, name the phone, then **Continue** and confirm with your fingerprint. Both screens show the same six-digit code; click **Codes Match, Approve** on the Mac.
2. **Write the tag.** On the phone, open the computer's menu (⋮) › **Write NFC tag** › **Write tag**, and hold the phone on a blank sticker. Test it before you turn on **Lock the tag permanently**.
3. **Tap.** Unlock the phone and hold it to the tag. TapLogin opens, asks for your fingerprint, and shows **Verified on <Mac>**. The Mac shows a notification and logs it.

Android reads NFC tags only while the phone's screen is on and unlocked. That's an Android rule, not a TapLogin setting.

## How the Android app protects you

- **Hardware key per computer.** Created in the Android Keystore: in the StrongBox secure element when the phone has one, otherwise in the Trusted Execution Environment. Settings shows which. The key can't be exported.
- **Biometric on every use.** Each signature needs a fresh strong-biometric check (no timeout window), the same policy as the iPhone's Secure Enclave key.
- **Destroyed when biometrics change.** Enrolling a new fingerprint or face invalidates the key, so the phone must pair again.
- **Pinned Mac key.** The phone only signs after the Mac proves it holds the identity key seen at pairing, so a fake Mac on the network gets nothing.
- **No backups.** Paired computers and history are excluded from cloud backup and device transfer. Only public keys and names are stored.
- **Copied tags are harmless.** The tag holds no secret; a phone without the key gets nothing from it.

## Code layout

```
android/
├── core/       Kotlin/JVM protocol library (byte-for-byte compatible with Shared/TapLoginCore) + 25 tests
└── app/        Android app: Compose UI, Keystore keys, BiometricPrompt, NFC, DNS-SD discovery
    └── src/main/kotlin/com/taplogin/android/
        ├── data/AppStore.kt        paired computers and history
        ├── security/DeviceKeys.kt  Keystore keys (StrongBox/TEE, per-use biometric)
        ├── security/Biometrics.kt  system BiometricPrompt bound to the key
        ├── net/MacFinder.kt        finds the Mac with DNS-SD (Bonjour)
        ├── net/TapLoginClient.kt   pairing and verification flows
        ├── nfc/TagIO.kt            tag reading and writing
        └── ui/                     screens
```
