# Testing on a physical 2019 Intel iMac

Work through these in order. Each step says what you should see. Note the results, because they decide the Phase 2 and 3 work.

## 0. Baseline

```bash
sw_vers                       # ProductVersion 15.x expected
uname -m                      # x86_64
fdesetup status               # note whether FileVault is on (recommended: on)
csrutil status                # SIP should be enabled; TapLogin never changes it
```

## 1. Protocol unit tests (no devices)

```bash
cd Shared/TapLoginCore && swift test
```

Expect all tests to pass: success, impostor Mac, wrong key, unknown and revoked device, wrong account, expiry, replay, unlock action refused, rate limit, tampering, pairing round trip, single-use QR, missing secret, expired pairing, tag size and domain checks, base64url.

## 2. Companion starts

Run `TapLoginMac` from Xcode. Check:

- [ ] The wave icon is in the menu bar and there's no Dock icon.
- [ ] The popover says "Listening on port N".
- [ ] macOS asked for Local Network access and you allowed it.
- [ ] The service is visible from Terminal:

```bash
dns-sd -B _taplogin._tcp            # shows TapLogin-<computerID>
dns-sd -L "TapLogin-<computerID>" _taplogin._tcp   # shows host and port
```

## 3. Pairing

- [ ] QR code appears and expires after 2 minutes (wait it out once and check the message).
- [ ] Phone and Mac show the same 6-digit code.
- [ ] **Reject** on the Mac: the phone shows "Pairing was rejected", nothing is added, and history shows "Pairing rejected".
- [ ] Pair again and **Approve**: the device appears with your account name. Its fingerprint matches the phone's Security screen.
- [ ] Scanning the same QR code a second time fails (single use).

## 4. Verification over the network

From the phone's home screen, tap **Verify** on the computer card (no tag yet).

- [ ] Face ID prompt names the computer and account.
- [ ] Success animation, with a time in ms. Write down five readings.
- [ ] Mac notification "Tap verified", plus a history entry.
- [ ] Cancel Face ID: the phone shows the error and the Mac logs "phone did not complete authentication".

## 5. NFC

- [ ] Write a tag (NFC Tag Setup). The Mac's **Configure NFC Tag** window shows the same link.
- [ ] App in the foreground: **Tap to Unlock** reads the tag and verifies.
- [ ] App closed, phone unlocked: tap the tag, tap the notification, and the app opens straight into verification.
- [ ] Phone locked: tapping the notification asks you to unlock first. That's iOS behavior.
- [ ] Measure the full time from tag touch to the Mac's notification with a stopwatch, five times. **Target under 3 s** after the notification tap.
- [ ] A tag written with another domain opens Safari, not TapLogin.

## 6. Security checks

- [ ] **Revoke** the phone on the Mac, then tap: refused, and logged as "revoked device". **Restore**: works again.
- [ ] Six quick failed attempts (cancel Face ID): the next one says "Too many attempts". After 60 s it works.
- [ ] Turn **Accept taps** off: refused with "paused".
- [ ] Log in as a second macOS user, run the companion there, and tap with the phone enrolled for the first user: refused (account mismatch).
- [ ] **Rotate Computer Identity**: the phone now shows "couldn't prove its identity" until it pairs again (impostor protection).
- [ ] Optional, Wi-Fi attacker simulation: on a second Mac, advertise the same Bonjour name with `dns-sd -R "TapLogin-<computerID>" _taplogin._tcp local 9999` and run `nc -l 9999`. Stop the real companion and tap. The phone must not sign anything (it times out or errors).

## 6b. Android phone (if you have one)

1. Install the APK ([ANDROID.md](ANDROID.md)) and run `cd android && ./gradlew :core:test` once if you built it yourself.
2. Pair it with the same Mac that the iPhone is paired with. **Expect:** both phones listed under Registered Devices.
3. **Verify now** on the Android phone. **Expect:** fingerprint prompt, then "Verified on <Mac>" in under 3 s on Wi-Fi; Mac notification and history entry naming the Android phone.
4. Write a tag from the Android app with the app record on, then tap it with the phone unlocked and TapLogin closed. **Expect:** TapLogin opens straight away (no chooser) and verifies.
5. Tap the same tag with the iPhone. **Expect:** the iPhone ignores the app record and opens TapLogin from the link as before.
6. Revoke the Android phone on the Mac and tap again. **Expect:** "Not authorized." The iPhone keeps working.
7. Add a new fingerprint in Android Settings, then tap. **Expect:** the app says the key was destroyed and to pair again.

## 7. Lock screen and restart (records the OS limits)

- [ ] Lock the screen (Control-Command-Q) and tap. Expected: verified and logged as "Verified while the screen was locked…", and **the screen stays locked**. That is correct for Phase 1.
- [ ] Restart. With FileVault on, the FileVault screen needs your password, as documented. After login, open TapLogin (or turn on **Open TapLogin at login**) and confirm it listens again.

## 8. Phase 3 readiness (optional, if you have a USB NFC reader)

```bash
system_profiler SPSmartCardsDataType   # the reader should be listed
```

With a PIV security key (e.g. a YubiKey 5 NFC) tapped on the reader, `sc_auth identities` should show the PIV identity. This confirms the hardware path for supported smart card login.

## Reporting

For each failure, note the macOS version, iOS version, network type (Wi-Fi or Ethernet, same subnet or not), and the entries in both apps' histories. The Mac's history can be exported as JSON.
