# TapLogin threat model (Phase 1)

## Scope

Phase 1 verifies that an enrolled person with their enrolled phone is present, and records it. It does **not** unlock macOS. So the worst outcome of a break in Phase 1 is a false entry in TapLogin's history, not access to the Mac. The model below is written for the protocol as if it gated real access, because Phase 3 reuses it.

## Assets

1. The right to authenticate as an enrolled macOS account on a given Mac
2. Device private keys (iPhone Secure Enclave)
3. The Mac identity private key (login keychain)
4. The device registry (which phones may authenticate as which account)
5. Authentication history (integrity and privacy)
6. The macOS password. TapLogin never stores, sends or types it, so it isn't exposed by TapLogin.

## Attackers

- **A1** Someone nearby with an NFC reader or writer and a blank tag
- **A2** Someone on the same Wi-Fi or LAN who can sniff, spoof Bonjour and inject traffic
- **A3** A thief holding a locked phone
- **A4** Someone who sees the screen during pairing
- **A5** Malware running as the logged-in Mac user (largely out of scope; see below)
- **A6** Someone who can relay radio or network traffic between a victim and the real Mac

## Threats and mitigations

| # | Threat | Mitigation | Residual risk |
|---|---|---|---|
| T1 | **Cloned tag** (A1 copies the sticker) | The tag holds only a computer ID and link. Access needs the phone's Secure Enclave key, biometrics, and a fresh challenge signed by the Mac. | None from the clone itself. It can only start the flow on an already-paired phone. |
| T2 | **Overwritten tag**: A1 rewrites the sticker to a phishing link | The app accepts only links on your domain with a valid ID. Other links open Safari, never the app. Lock tags after writing (Tag Setup option). | A rewritten tag could send a user to a phishing web page. Locking the tag prevents it. |
| T3 | **Impersonated Mac**: A2 advertises the same Bonjour name | The phone pinned the Mac's public key at pairing and verifies `sig_mac` over a transcript containing its own fresh nonce before signing anything. The app shows "couldn't prove its identity". | Denial of service only |
| T4 | **Man in the middle** on the LAN | Session keys come from ephemeral ECDH bound to the signed transcript. Changing any field breaks `sig_mac` or decryption. | Denial of service only |
| T5 | **Replay** of a captured assertion | Challenges are single-use, expire after 20 s, and are bound to nonces and ephemeral keys. Sealed messages use per-direction counter nonces. | None (unit-tested) |
| T6 | **Stolen phone** (A3) | Device keys need Face ID or Touch ID on every use (`.biometryCurrentSet`), and only while the phone is unlocked. Revoke the phone on each Mac under Registered Devices. Revocation is checked again mid-tap. | Phase 1 revocation is per Mac. Organization-wide revocation is Phase 5. |
| T7 | **Biometric enrollment changed** (attacker adds a face after learning the passcode) | `.biometryCurrentSet` destroys the device key when enrollment changes. The phone must pair again, which needs the person at the Mac. | None |
| T8 | **Pairing hijack** (A4 photographs the QR code) | The QR code is single-use and lasts 120 s. The Mac shows the phone's name and a 6-digit code derived from the full transcript and secret, and enrollment happens only after the person at the Mac clicks Approve. | An inattentive person could approve the wrong phone. The Devices list, history and Revoke cover this. |
| T9 | **Online guessing or flooding** | Rate limits (5 per minute per device and per address, 30 per minute per Mac), at most 8 concurrent connections, 16 KiB frames, short deadlines | A LAN attacker can still slow responses (DoS). |
| T10 | **Registry tampering on disk** | The device list is HMAC-SHA256'd with a keychain key. If the check fails, the list loads empty (fail closed) and the event is logged. | See A5 |
| T11 | **Wrong account**: a phone enrolled for "sam" used while "alex" is logged in | The Mac only issues challenges when the device's enrolled account equals the logged-in user. | None |
| T12 | **Relay attack** (A6): the victim taps a fake tag elsewhere, the attacker relays to the real Mac on its LAN, and the victim does Face ID | The Face ID prompt names the computer and account. The Mac logs every verification with the time. | **Real residual risk** for any tap-to-authenticate design without distance bounding. Planned mitigations: require a BLE proximity check (RSSI) to the Mac in Phase 2, and require the Mac to see local activity in Phase 3. |
| T13 | **Privacy leak** on the network | The hello carries only random IDs and an ephemeral key. Generic error messages. | Bonjour reveals that a TapLogin Mac is on the network and its random computer ID. The signed challenge shows the macOS short user name and computer name in plaintext. Sealing them is planned for Phase 2. |
| T14 | **Downgrade** to an old protocol | A version field in every envelope, domain-separated labels, and refusal of unknown versions | None |

## Out of scope for Phase 1

- **A5, malware running as the logged-in user.** It could read the keychain item holding the Mac identity key (2019 iMacs have no Secure Enclave), edit preferences, or simply use the unlocked session. macOS's own protections (Gatekeeper, notarization, TCC, SIP) are the defense. TapLogin doesn't weaken them.
- **Physical attacks** on the Secure Enclave.
- **An attacker who knows the macOS password.** Password login is deliberately unchanged.

## Security invariants (must hold in every phase)

1. The tag never holds a secret.
2. TapLogin never stores, sends or synthesizes the macOS password, and never changes FileVault, SIP, Gatekeeper or the authorization database's built-in password checks.
3. Every authentication needs a fresh, single-use, Mac-signed challenge and a biometric-gated hardware key signature.
4. Only explicitly enrolled (device, account) pairs are accepted, and revocation takes effect immediately.
5. Password login keeps working at all times.
