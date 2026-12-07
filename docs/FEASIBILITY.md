# TapLogin technical feasibility

Researched December 2026 against Apple and Android documentation. Every item is labeled:

- **Supported**: documented, public API or built-in OS feature.
- **Experimental**: built only from documented APIs, but the combination isn't documented or tested by the vendor. It may break or not work at all.
- **Not securely possible**: no documented way to do it without storing or replaying the macOS password, or weakening macOS security.

## Verdict in one paragraph

A passive NFC tag plus a phone **cannot securely unlock or log in to macOS**. macOS gives third-party code no supported way to finish a login or unlock without the account password or a hardware smart card. The phone can still prove who you are to the Mac (Phase 1, built here). The supported route to real unlocking is **macOS smart card (PIV) login** through a USB NFC reader. That works today with a physical NFC security key, and experimentally with an Android phone emulating a smart card. It can't work with an iPhone unless Apple grants a restricted entitlement. On a 2019 iMac with FileVault on, **the first unlock after every restart always needs the password**. No third-party code runs before FileVault unlocks.

## The 2019 Intel iMac

| Fact | Consequence |
|---|---|
| Intel CPU, **no T2 chip** | No Secure Enclave and no Touch ID on the Mac. The Mac's identity key is a software key in the login keychain. |
| Newest macOS is **15 Sequoia**. macOS 26 Tahoe dropped the 2019 iMac ([Apple](https://support.apple.com/en-mz/122867)). | Target Sequoia 15. The app is built for macOS 13+ so it also runs on Ventura and Sonoma. |
| No NFC hardware | The phone reads a sticker tag (Phases 1 and 2), or a USB NFC reader reads a credential (Phase 3). |
| Wi-Fi, Ethernet, Bluetooth LE | The phone reaches the Mac over the LAN (built) or BLE (Phase 2). |

## Answers to the questions in section 8

### 1. Can third-party software securely authenticate users at the login window?

| Mechanism | Status | Notes |
|---|---|---|
| Authorization plugin (SecurityAgentPlugins in the `system.login.console` right) | API **supported**. Password-less login **not securely possible**. | The plugin runs at the login window (Jamf Connect, XCreds and NoMAD Login use it). But macOS still needs the account password to finish: to unlock the login keychain and, with FileVault, for the user's secure token. A phone-only login would mean storing or relaying the password, which you ruled out, or removing `builtin:authenticate`, which removes macOS's own check. Neither is acceptable. |
| Smart card login with a PIV card (CryptoTokenKit, built in) | **Supported** | macOS has built-in PIV support for login. It needs a hardware token the Mac sees through a smart card reader. |
| CryptoTokenKit *persistent* (software) token | **Not possible at the login window** | Apple DTS: a persistent token's data lives in the user's home folder, "and thus it can't be used to log in. It's a chicken'n'egg problem" ([Apple Developer Forums](https://developer.apple.com/forums/thread/820314)). |
| Apple Watch Auto Unlock | **Not available** | Private Apple feature. No third-party API. |
| Platform SSO (macOS 13+) | Supported, but **not for this** | Built for organizations with MDM and an identity provider. Its Secure Enclave method needs a Mac with a Secure Enclave, which the 2019 iMac lacks. |

### 2. Is unlocking a locked session different from logging into a signed-out account?

**Yes.**

- Login (signed out): the login window and the `system.login.console` right.
- Unlock (screen locked, session running): handled by loginwindow's lock screen. Developers report that authorization plugins aren't reliably invoked there on macOS 14 and later, and Apple hasn't documented support ([forum thread](https://developer.apple.com/forums/thread/739038)). Treat plugin-based unlock as **not supported**.
- Smart card unlock of the lock screen: **supported**, same PIV path as login.
- Persistent-token screen unlock (keys forwarded to a phone): Apple hasn't said whether it works. **Experimental**, and it would still need the password after every restart.

### 3. Is authentication possible right after restarting the iMac?

- **FileVault on (recommended)**: no. The FileVault unlock screen runs before macOS loads, and third-party code can't run there. On Intel Macs it takes the password (or recovery key). Smart card FileVault unlock is for Macs with Apple silicon ([Apple Platform Deployment](https://support.apple.com/guide/deployment/dep806850525/web)). **Not possible on a 2019 iMac.**
- **FileVault off**: the login window appears, and the answer to question 1 applies. Smart card works, phone-only doesn't. Turning FileVault off to get this is not recommended, and TapLogin never does it.

### 4. How does FileVault affect authentication?

FileVault decides what happens at boot (see 3). After the first unlock, smart card login and unlock work normally for accounts that have a paired smart card. Users who unlock FileVault must have a secure token, which comes from a password. That's another reason a phone can't replace the password at the login window.

### 5. Can authorization plugins, smart card authentication or another documented mechanism support this project?

| Option | Status | Fit |
|---|---|---|
| **Smart card (PIV) login over a USB NFC reader with a PIV security key** (e.g. a YubiKey 5 NFC tapped on a CCID NFC reader) | **Supported** | Real login-window and lock-screen unlock with a tap. Uses a key fob, not a phone. Asks for the card PIN unless your organization configures otherwise. |
| **Android phone emulating a PIV card (Host Card Emulation) on a USB NFC reader** | **Experimental** | Android HCE is a documented API, and macOS sees a standard smart card. Nobody documents this combination. Risks: reader compatibility, APDU timing, PIN entry. This is the only way a phone can truly unlock macOS. |
| **iPhone emulating a card** | **Not available to most developers** | iOS HCE needs Apple's NFC & SE Platform entitlement: a commercial agreement with Apple, fees, an approved use case such as Corporate Badge, an independent security lab review, and an eligible region, on iOS 18.1+ ([Apple](https://developer.apple.com/kr/support/nfc-se-platform/)). An organization could apply. An individual can't. |
| Authorization plugin | API supported, password-less use **not securely possible** | See 1. |
| Persistent token forwarding to the phone | **Experimental**, screen unlock only | See 2. |
| **Phone verifies over the network and the Mac records it** (this prototype) | **Supported** | Works on both phones with a passive tag. Proves presence and identity. Does not unlock macOS. |

### 6. Does iOS make the user tap an NFC notification?

**Yes** ([Apple: background tag reading](https://developer.apple.com/documentation/corenfc/adding-support-for-background-tag-reading.md)):

- iPhone XS and later read tags in the background while the phone is in use. The system shows a notification, and the app gets the link only after the user taps it. If the iPhone is locked, it asks the user to unlock first.
- It needs a **universal link**. Custom URL schemes aren't supported for background reading. So you need a domain that serves an `apple-app-site-association` file.
- It's unavailable when the phone has never been unlocked since restart, a Core NFC session is running, Wallet or the camera is in use, or airplane mode is on.
- In-app scanning also shows a system sheet.

The iPhone flow is: tap the tag, tap the notification, then Face ID. Face ID runs while the network exchange happens, so it adds little time.

### 7. Can Android start authentication automatically?

**Yes, almost.** An `NDEF_DISCOVERED` intent filter for the tag's https link opens the app directly, with no notification. NFC only reads while the screen is on and, by default, unlocked. The app then shows BiometricPrompt, which is one glance or touch. This is **supported**.

### 8. Can the system run entirely offline?

**Yes.**

- Phone to Mac over the local network: Bonjour (mDNS) and TCP on the same Wi-Fi or Ethernet subnet. No internet is needed.
- Phone to Mac over Bluetooth LE (Phase 2): no network at all.
- iOS universal links: iOS downloads the association file once, when the app is installed or updated. After that, tag-to-app works offline.
- No cloud server is used anywhere in Phase 1.

### 9. Which capabilities need special entitlements or enterprise management?

| Capability | Requirement |
|---|---|
| iOS NFC tag reading and writing, Associated Domains | Paid Apple Developer Program. Free personal teams don't support these capabilities. |
| Distributing the Mac app outside the App Store | Developer ID certificates and notarization (paid program) |
| Authorization plugin (if ever used) | Root install into `/Library/Security/SecurityAgentPlugins`. No entitlement. Fragile across macOS updates. |
| Built-in smart card login | No entitlement. Pairing with `sc_auth` or System Settings. Organizations can enforce it with MDM configuration profiles. |
| iPhone card emulation (HCE) | NFC & SE Platform entitlement (commercial agreement, approved use case) |
| Android HCE | No special permission beyond declaring the service. Users may need to allow it under NFC settings. |
| Organization-wide deployment | Optional MDM: smart card profiles, pushing the companion app, revocation. |

## What this means for the build

1. **Phases 1 and 2 (built here, starting now)**: a secure, honest prototype. The phone proves identity with a hardware key and biometrics, the Mac verifies and logs it, and the tag only starts the flow. It **does not unlock macOS**, and the apps say so.
2. **Phase 3 (supported unlock)**: macOS smart card login with a USB NFC reader, first with a PIV security key (supported), then an Android HCE PIV applet (experimental). The Phase 1 pairing, revocation and logging carry over.
3. **Never**: storing, sending or typing the macOS password; disabling FileVault, SIP or Gatekeeper; removing `builtin:authenticate`; private Apple APIs.
