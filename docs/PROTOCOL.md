# TapLogin protocol, version 1

Implemented in `Shared/TapLoginCore` and shared by both apps. All cryptography uses Apple CryptoKit.

## Keys

| Key | Where | Algorithm | Purpose |
|---|---|---|---|
| Mac identity key | Mac login keychain (software: no Secure Enclave on a 2019 iMac) | P-256 ECDSA | Signs challenges and pairing acceptances. Phones pin its public key. |
| Device key, one per paired computer | iPhone Secure Enclave, `.privateKeyUsage` + `.biometryCurrentSet`, this device only | P-256 ECDSA | Signs assertions. Usable only after Face ID or Touch ID. Destroyed if biometric enrollment changes. |
| Ephemeral keys, one pair per authentication | Memory | P-256 ECDH | Forward-secret session encryption |
| Pairing secret | QR code only, single use, 120 s | 32 random bytes | Keys the pairing channel and the confirmation code |
| Registry MAC key | Mac keychain | HMAC-SHA256 | Detects tampering with the device list on disk |

Signatures are DER-encoded ECDSA P-256 with SHA-256. Public keys are X9.63 uncompressed (65 bytes). IDs are 16 random bytes as unpadded base64url (22 characters).

## Transport

- The Mac advertises Bonjour `_taplogin._tcp` as `TapLogin-<computerID>` and listens on TCP. The port is chosen by the system.
- A frame is a 4-byte big-endian length followed by a JSON `Envelope {v, kind, body}`. The maximum frame is 16 KiB.
- Each connection carries one exchange, then closes. Every read and write has a deadline: 8 s, or 22 s while the user does Face ID, or 75 s while the person at the Mac approves a pairing.
- Sealed bodies use ChaCha20-Poly1305 with an implicit counter nonce (4 zero bytes + 8-byte big-endian counter). Each direction has its own key, so messages can't be reordered, replayed or reflected. The associated data is `"TapLogin/<v>/<kind>"`, so a body can't be moved to another message type.

Transcript hashes are SHA-256 over a domain label followed by length-prefixed fields: a 4-byte big-endian length, then the bytes. Integers are 8-byte big-endian.

## NFC tag

One NDEF URI record: `https://<your-domain>/t/<computerID>`. It holds no secret. See [NFC_TAGS.md](NFC_TAGS.md).

## Pairing

```
Mac                                                      Phone
 open window: pairingID, secret(32), expires = now+120s
 show QR "taplogin-pair:" + b64url(JSON{v, computerID,
   computerName, computerPublicKey, pairingID, secret, expiresAt})
                                                         scan QR, create Secure Enclave key K_dev
                                                         TH_p = H("TapLogin-pair-transcript-v1", computerID,
                                                                  computerPublicKey, pairingID, deviceID,
                                                                  deviceName, devicePub, phoneNonce)
                                                         code = HMAC(secret, label || TH_p) mod 10^6
                                                         Face ID; sig_dev = Sign(K_dev, TH_p)
         <---- pairRequest = Seal_c2s(PairRequest{pairingID, deviceID, deviceName,
                                                  devicePub, phoneNonce, sig_dev})
 open (proves the sender holds the QR secret)
 check fields, verify sig_dev (proof of possession)
 consume window (single use)
 show the 6-digit code; the person compares and clicks Approve
         ----> pairResponse = Seal_s2c(PairResponse{accepted, computerName, account,
                                       sig_mac = Sign(K_mac, H(pairAccept, TH_p, account))})
                                                         verify sig_mac with computerPublicKey from the QR
                                                         store PairedComputer (pins computerPublicKey)
 store RegisteredDevice{deviceID, name, devicePub, account = current macOS user}
```

The pairing channel keys are `HKDF-SHA256(ikm: secret, salt: pairingID, info: "TapLogin-pair-c2s-v1" / "...-s2c-v1")`.

A request that fails to decrypt does not use up the QR code. A request that decrypts and verifies does, even if the person then rejects it.

## Authentication (one tap)

```
Phone                                                     Mac
 tag → computerID → PairedComputer (pinned Mac key)
 start Face ID in parallel
 eph_c, nonce_c(32)
         ----> authHello{computerID, deviceID, eph_c.pub, nonce_c, action:"verify"}
                                                          rate-limit by address and deviceID
                                                          check: computerID, device known, not revoked,
                                                                 device.account == logged-in user,
                                                                 action allowed
                                                          eph_s, nonce_s(32), challengeID,
                                                          issuedAt, expiresAt = issuedAt + 20 s
                                                          TH = H("TapLogin-auth-transcript-v1",
                                                                 computerID, macPub, deviceID, action,
                                                                 eph_c.pub, nonce_c, challengeID,
                                                                 eph_s.pub, nonce_s, issuedAt, expiresAt,
                                                                 account)
                                                          sig_mac = Sign(K_mac, TH)
                                                          store pending challenge (single use)
         <---- authChallenge{challengeID, eph_s.pub, nonce_s, issuedAt, expiresAt,
                             account, computerName, sig_mac}
 recompute TH, verify sig_mac with the PINNED key
   (fails → impostor; nothing is signed)
 check lifetime ≤ 21 s (independent of clock skew)
 k = ECDH(eph_c, eph_s); keys = HKDF(k, salt: TH, info: c2s / s2c)
 Face ID done → sig_dev = Sign(K_dev, "TapLogin-assertion-v1" || TH)
         ----> authAssertion = Seal_c2s{challengeID, sig_dev}
                                                          redeem challenge (removes it): must exist,
                                                          match the device, and be before expiresAt
                                                          re-read device (revocation mid-tap works)
                                                          verify sig_dev with the registered device key
                                                          log it, reset failure counter
         <---- authResult = Seal_s2c{ok, message, account, computerName}
```

### Properties

- **Mutual authentication.** The Mac proves itself with `sig_mac` over a transcript that includes the phone's fresh nonce and ephemeral key. The phone proves itself with `sig_dev` over the same transcript.
- **Replay protection.** Each challenge is single-use, expires after 20 s, and is bound to both nonces and both ephemeral keys. A recorded assertion is worthless.
- **Forward secrecy.** Session keys come from ephemeral ECDH. Leaking a long-term key later doesn't decrypt old sessions.
- **No secrets on the tag or in transit.** The only personal data on the wire is the macOS short user name and computer name, which appear in plaintext in the signed challenge. A LAN sniffer can read them. Moving them into the sealed result is a Phase 2 hardening item.
- **Generic errors.** Refusals say only "Not authorized", so an attacker can't probe which devices exist.

### Failure codes

`denied`, `rateLimited`, `expired`, `pairingClosed`, `unsupported`, carried in a plaintext `failure` envelope.

### Rate limiting

A sliding 60-second window, 5 attempts per device ID and 5 per remote address, and 30 for the whole Mac. A successful verification resets that device's and that address's counters, so normal use never trips the limit.

### Actions

`verify` is the only action the Phase 1 companion accepts. `unlock` is reserved for Phase 3 and is refused today (unit-tested).

## Versioning

Every envelope carries `v`. Any change to message fields, labels or transcript order increments `TapLogin.protocolVersion`. Peers refuse versions they don't know.
