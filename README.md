# TapLogin

Tap your phone on an NFC sticker on your iMac to prove it's you: the phone uses a hardware key and Face ID, and the Mac verifies a signed, single-use, encrypted challenge.

**Status: Phase 1 prototype.** The Mac companion, iPhone app and Android app pair securely and exchange real authentication requests. **They do not unlock macOS**, because macOS offers no supported way to do that from a phone and a passive tag without the password ([docs/FEASIBILITY.md](docs/FEASIBILITY.md)). The supported route to real unlocking is macOS smart card login through a USB NFC reader (Phase 3, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)).

## Feasibility at a glance

| Goal | Status |
|---|---|
| Phone proves identity to the Mac with a tap (LAN, offline-capable) | **Supported**, built |
| Unlock or log in to macOS from a phone and a passive tag | **Not securely possible** |
| Log in and unlock with a PIV security key on a USB NFC reader | **Supported** (Phase 3a) |
| Log in and unlock with an Android phone emulating a PIV card | **Experimental** (Phase 3b) |
| Same with an iPhone | Needs Apple's restricted NFC & SE entitlement |
| Unlock right after a restart with FileVault on (2019 iMac) | **Not possible**: password required |
| iPhone opens on a tag tap with no extra tap | No: iOS shows a notification to tap |
| Android opens on a tag tap directly | **Supported** |
| Works fully offline, no paid server | **Yes** |

## Folder structure

```
taplogin/
├── project.yml                     XcodeGen spec for both apps (set Team ID and domain here)
├── Shared/TapLoginCore/            Swift package: protocol, crypto, framing (+ unit tests)
│   ├── Sources/TapLoginCore/
│   │   ├── Constants.swift         versions, labels, IDs, base64url, errors
│   │   ├── Crypto.swift            transcripts, signers, ChaCha20-Poly1305 channel, pairing code
│   │   ├── Messages.swift          envelope and message types, transcript layouts
│   │   ├── AuthProtocol.swift      Mac and phone authentication state machines
│   │   ├── PairingProtocol.swift   QR pairing state machines
│   │   ├── Guards.swift            single-use challenge store, rate limiter
│   │   ├── TagPayload.swift        NFC link format
│   │   └── FramedConnection.swift  length-prefixed TCP over Network.framework
│   └── Tests/TapLoginCoreTests/ProtocolTests.swift   19 tests
├── macOS/TapLoginMac/              Menu bar companion (SwiftUI, sandboxed, x86_64 + arm64)
│   ├── App/TapLoginMacApp.swift
│   ├── Services/                   AuthServer (Bonjour/TCP), AppModel, keychain, registry, history
│   ├── Views/                      menu, pairing, devices, NFC tag, history, security settings
│   └── Resources/                  Info.plist, entitlements
├── android/                        Android app (Kotlin, Compose) — see docs/ANDROID.md
│   ├── core/                       Kotlin protocol library, wire-compatible with TapLoginCore (+ 25 tests)
│   └── app/                        Keystore/StrongBox keys, BiometricPrompt, NFC, DNS-SD, screens
├── iOS/TapLogin/                   iPhone app (SwiftUI)
│   ├── App/TapLoginApp.swift       universal-link and background-tag entry
│   ├── Services/                   Secure Enclave keys, app state, network client
│   ├── NFC/NFCService.swift        Core NFC read and write (with optional lock)
│   ├── Views/                      home, tap to unlock, add computer, tag setup, history, settings
│   └── Resources/                  Info.plist, entitlements
├── .github/workflows/build.yml     cloud build: Android APK to download, Swift tests, unsigned Mac/iPhone compile
├── scripts/
│   ├── build-ios.sh                one command: build, sign with your account, install on your iPhone (or TestFlight)
│   ├── build-android.sh            one command: build the debug APK and optionally install it
│   ├── build-mac-installer.sh      Developer ID-signed, notarized .pkg
│   └── uninstall-mac.sh
└── docs/
    ├── FEASIBILITY.md              what macOS, iOS and Android allow, with sources
    ├── ARCHITECTURE.md             design, components, Phase 3 plan
    ├── PROTOCOL.md                 pairing and authentication protocol
    ├── THREAT_MODEL.md
    ├── INSTALL.md                  requirements, build, pair, installer
    ├── ANDROID.md                  Android: get the APK, install, use
    ├── NFC_TAGS.md                 tag format, writing, placement on an iMac
    ├── TESTING_IMAC.md             step-by-step test plan for a physical 2019 iMac
    ├── TROUBLESHOOTING.md
    └── server/                     apple-app-site-association, assetlinks.json, fallback page for your domain
```

## Quick start

1. Set `DEVELOPMENT_TEAM` and `TAPLOGIN_LINK_HOST` in `project.yml`, and host `docs/server` on that domain.
2. `brew install xcodegen && xcodegen generate && open TapLogin.xcodeproj`
3. `cd Shared/TapLoginCore && swift test`
4. Run **TapLoginMac** on the iMac. Put the iPhone app on your phone with `./scripts/build-ios.sh --team <TeamID> --host <domain>`, or the Android app with `./scripts/build-android.sh --install` (or download the APK from the GitHub Actions build). Pair with the QR code and write a tag.

Details: [docs/INSTALL.md](docs/INSTALL.md).

## Roadmap

| Phase | Scope | State |
|---|---|---|
| 1 | Mac companion + iPhone app: secure pairing and authentication requests | **Code complete, needs on-device testing** |
| 2 | NFC tag read and write, computer identification | Core done (tag format, read, write, universal links). To add: BLE transport and a proximity check against relay attacks, and sealing the account name. |
| 3 | Supported macOS unlock: PIV smart card login with a USB NFC reader (3a security key, 3b Android HCE, experimental) | Planned |
| 4 | Android app (Kotlin, Compose, Keystore/StrongBox, BiometricPrompt, `NDEF_DISCOVERED`) on the same protocol | **Code complete** (protocol tested, app type-checked), needs on-device testing |
| 5 | Multiple users and computers, admin roles, organization enrollment, signed revocation lists | Data model ready |
| 6 | Security review, fuzzing the parser, performance, MDM deployment | Planned |

## Never

TapLogin never stores, sends or types your macOS password, and never changes FileVault, SIP, Gatekeeper or macOS's own password checks. Password login always works.
