# Installing TapLogin (Phase 1)

## What you need

| Item | Notes |
|---|---|
| A Mac with **Xcode 15 or later** | To build both apps. It can be the 2019 iMac itself (Xcode 16 runs on Sequoia). |
| **Apple Developer Program** membership ($99/year) | Needed for NFC tag reading and Associated Domains on iPhone, and for Developer ID signing on the Mac. A free personal team can build the Mac app for your own Mac, but not the iPhone app's NFC features. |
| 2019 Intel iMac on macOS 15 Sequoia | macOS 13 Ventura and 14 Sonoma should also work (deployment target 13.0). |
| iPhone XS or later on iOS 17+ | Background tag reading needs an XS or later. An iPhone 7–X can still use in-app scanning. |
| NTAG213, NTAG215 or NTAG216 stickers | Any NFC Forum Type 2 tag. NTAG213 is enough. |
| A domain you control, served over HTTPS | For the universal link that background tag reading needs. GitHub Pages or any static host works. |
| [XcodeGen](https://github.com/yonaskolb/XcodeGen) | `brew install xcodegen` |
| Both devices on the same network | Same Wi-Fi or Ethernet subnet. Guest networks often block device-to-device traffic. |

## 1. Configure

Edit `project.yml`:

```yaml
DEVELOPMENT_TEAM: "ABCDE12345"           # your Team ID (developer.apple.com › Membership)
TAPLOGIN_LINK_HOST: "taplogin.example.com" # your domain
```

Bundle IDs default to `com.taplogin.mac` and `com.taplogin.ios`. If Xcode says they're taken, change `bundleIdPrefix` and both `PRODUCT_BUNDLE_IDENTIFIER` values to something you own, like `com.yourname.taplogin`. Use the same iOS ID in step 2.

## 2. Host the universal-link file

Edit `docs/server/.well-known/apple-app-site-association` and replace `ABCDE12345.com.taplogin.ios` with `<TeamID>.<your iOS bundle ID>`. Publish the `docs/server` folder at the root of your domain so that this URL returns the JSON with no redirect:

```
https://<your-domain>/.well-known/apple-app-site-association
```

Check it:

```bash
curl -sI https://<your-domain>/.well-known/apple-app-site-association   # expect HTTP 200, no redirect
```

GitHub Pages users: add an empty `.nojekyll` file so the `.well-known` folder is published.

## 3. Build

```bash
cd taplogin
xcodegen generate
open TapLogin.xcodeproj
```

**Run the protocol tests first** (on any Mac, no devices needed):

```bash
cd Shared/TapLoginCore && swift test
```

**Mac companion:** select the `TapLoginMac` scheme and **My Mac**, then Run. A wave icon appears in the menu bar. Allow notifications. When macOS asks to allow TapLogin to find devices on your local network, click **Allow**.

**iPhone app, one command:** with Xcode signed in to your developer account (Xcode › Settings › Accounts) and the iPhone connected and unlocked:

```bash
./scripts/build-ios.sh --team ABCDE12345 --host <your-domain>
```

It generates the project, builds, signs with your account (Xcode creates the App ID with NFC and Associated Domains automatically) and installs on the phone. Add `--bundle-id com.yourname.taplogin` if Apple says the default ID is taken, `--testflight` to upload to TestFlight instead, or `--adhoc` for an `.ipa` for registered iPhones.

**iPhone app, from Xcode:** connect the iPhone, select the `TapLogin` scheme and the phone, then Run. The first time, trust the developer on the phone under Settings › General › VPN & Device Management. If iOS asks, turn on Developer Mode. When the app asks for Local Network access, camera and Face ID, allow them.

## 4. Pair

(Android phones pair the same way; see [ANDROID.md](ANDROID.md).)

1. On the Mac: menu bar icon › **Pair New Phone**. A QR code appears for 2 minutes.
2. On the iPhone: **+** › scan the code › name the phone › **Pair with Face ID**.
3. The iPhone shows a 6-digit code. The Mac shows the same code. Click **Codes Match, Approve** on the Mac.
4. Both sides confirm. The phone appears in the Mac's **Registered Devices**.

## 5. Write the tag

iPhone: **NFC Tag Setup** › choose the Mac › **Write Tag** › hold the phone on a blank sticker. Test it before you turn on **Lock tag after writing**. Stick it on the iMac (see [NFC_TAGS.md](NFC_TAGS.md) for placement).

## 6. Use it

With the app closed, hold the top of the iPhone near the tag, tap the notification, and look at the phone. The Mac shows a "Tap verified" notification and logs it under **Authentication History**. In this phase macOS itself is **not** unlocked. Sign in as usual.

## Signed installer and uninstaller (distribution)

For installing on other Macs without Xcode:

```bash
xcrun notarytool store-credentials TapLoginNotary   # once
TEAM_ID=ABCDE12345 ./scripts/build-mac-installer.sh
```

This archives a universal app (x86_64 + arm64), signs it with Developer ID, builds a signed `.pkg`, notarizes it and staples the ticket. You need **Developer ID Application** and **Developer ID Installer** certificates.

To uninstall from a Mac:

```bash
./scripts/uninstall-mac.sh
```

It quits the app, deletes it and its container (paired phones, history), and removes its keychain items. On each phone, also remove the computer under Security & Devices. The macOS password and login are never touched, so nothing needs restoring.

For iPhones beyond your own, use TestFlight (`./scripts/build-ios.sh ... --testflight`; needs an app record in App Store Connect) or an ad hoc build (`--adhoc`).

## Android phones

See [ANDROID.md](ANDROID.md). The Android app needs no paid account; you can download a ready APK from the GitHub Actions build or build it with `./scripts/build-android.sh`.
