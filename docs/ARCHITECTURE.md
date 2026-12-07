# TapLogin architecture

## Chosen design

Two tracks share one identity, pairing and logging system:

```
                 Phases 1–2 (built now)                          Phase 3 (supported unlock)
┌──────────────┐  NFC (read)   ┌─────────────┐               ┌──────────────┐  NFC (ISO 14443-4)  ┌──────────────┐
│ Passive tag  │──────────────▶│   iPhone /  │               │ PIV security │───────────────────▶│ USB CCID NFC │
│ NTAG213/5/6  │  link + ID    │   Android   │               │ key, or      │                    │ reader       │
└──────────────┘               │ Secure Encl.│               │ Android HCE  │                    └──────┬───────┘
                               │ + biometrics│               └──────────────┘                           │ PC/SC
                               └──────┬──────┘                                                          ▼
                                      │ LAN: Bonjour + TCP (BLE in Phase 2)             ┌───────────────────────────┐
                                      │ signed, single-use, encrypted                   │ macOS built-in smart card │
                                      ▼                                                 │ login + lock-screen unlock│
                              ┌────────────────┐                                        └───────────────────────────┘
                              │ TapLogin Mac   │  verifies, logs, notifies
                              │ menu bar app   │  (does NOT unlock macOS)
                              └────────────────┘
```

**Why this design:**

1. Feasibility research ([FEASIBILITY.md](FEASIBILITY.md)) shows that no documented macOS mechanism lets a phone over the network finish a login or unlock without the password. So the phone-and-tag track is built as an honest **verification** system.
2. macOS's **built-in PIV smart card login** is the only supported password-less login and unlock path. Phase 3 plugs into it rather than fighting the OS.
3. The local network comes first because it's reliable on a 2019 iMac (Wi-Fi or Ethernet), needs no pairing UI from macOS, and works offline. BLE is added in Phase 2 as a fallback and as a proximity signal against relay attacks.

## Components

| Component | Language | Role |
|---|---|---|
| `Shared/TapLoginCore` | Swift package (CryptoKit, Network) | Wire format, transcripts, signing abstraction, encrypted channel, challenge store, rate limiter, pairing and auth state machines, framed TCP. Unit-tested without devices. |
| `macOS/TapLoginMac` | Swift, SwiftUI `MenuBarExtra`, sandboxed | Bonjour listener, device registry (HMAC'd), history, pairing QR code with local approval, tag link, settings, open at login |
| `iOS/TapLogin` | Swift, SwiftUI | Secure Enclave keys per computer, Face ID or Touch ID, QR pairing, Core NFC read and write, universal-link handling, history, device management |
| `docs/server` | Static files | `apple-app-site-association` and a fallback page for your domain |
| Android app (`android/`) | Kotlin, Compose | Same protocol through a Kotlin port of TapLoginCore (`android/core`, wire-compatible, own tests). Android Keystore key per computer (StrongBox where available, per-use strong biometric), system BiometricPrompt, `NDEF_DISCOVERED` launch, DNS-SD discovery. See ANDROID.md. |

## Data stored

| Where | What | Protection |
|---|---|---|
| iPhone Secure Enclave | One device private key per paired Mac | Never leaves the chip. Biometrics needed per use. |
| iPhone app support | Paired Macs (ID, name, account, Mac public key), history | Complete file protection (unreadable while locked) |
| Mac login keychain | Mac identity private key, registry MAC key | This device only, after first unlock |
| Mac app container | Registered phones (public keys, names, accounts, revoked flag), history, settings | Sandbox, HMAC on the registry |
| NFC tag | `https://<domain>/t/<computerID>` | Public by design |

Nothing stores a macOS password.

## Timing budget for one tap (target under 3 s)

| Step | Typical |
|---|---|
| Background tag read and notification (iOS) | ~0.3 s, plus the user's tap on the notification |
| App launch from notification | 0.3–0.8 s (warm), up to 1.5 s (cold) |
| Bonjour resolve, TCP connect, hello and challenge | 0.1–0.4 s on a home LAN |
| Face ID (runs at the same time as the step above) | ~0.5–1 s |
| Assertion and result | < 0.1 s |

The phone shows the measured time on success and saves it in History, so you can measure it on your own hardware ([TESTING_IMAC.md](TESTING_IMAC.md)).

## Multiple users and computers

The data model already supports it: each Mac has many registered phones, each enrolled for one macOS account, and each phone holds one key per Mac. In Phase 1 the companion runs per user and enrolls the logged-in account, so two people on one iMac each run it in their own session. Phase 5 adds an admin view across accounts, organization enrollment, and signed revocation lists.

## Phase 3 plan (supported unlock)

1. A USB CCID NFC reader on the iMac (for example ACS ACR1252U or Identiv uTrust 3700 F). Check that macOS lists it with `system_profiler SPSmartCardsDataType`.
2. **Track 3a, supported**: a PIV security key with NFC (YubiKey 5 NFC). Generate a key and certificate in the PIV authentication slot, pair it with `sc_auth pair` or in System Settings, then tap to log in or unlock. The macOS card PIN prompt still applies.
3. **Track 3b, experimental**: an Android HCE service implementing the PIV applet subset macOS uses (SELECT PIV AID, GET DATA for the CHUID and certificate, VERIFY PIN, GENERAL AUTHENTICATE with ECC P-256), with the key in Android Keystore and BiometricPrompt gating it.
4. The TapLogin companion becomes the management layer: pairing, revocation, history, and an optional "lock when you walk away" based on BLE proximity.
