# Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Phone: "Local Network access is off" or it times out connecting | iOS Local Network permission denied | iPhone Settings › Privacy & Security › Local Network › TapLogin on |
| Phone times out, Mac shows nothing | Different networks, guest Wi-Fi or client isolation, VPN on either device | Put both on the same subnet. Turn off client isolation and VPN. Check with `dns-sd -B _taplogin._tcp` from another Mac. |
| Mac popover says "Waiting for network" or "Server failed" | No network, or Local Network permission denied on macOS 15 | System Settings › Privacy & Security › Local Network › TapLogin on. Quit and reopen TapLogin. |
| "The computer couldn't prove its identity" | Mac identity was rotated, Mac reinstalled, or a different machine is using the name | If you reset the Mac, remove it on the phone and pair again. Otherwise treat it as suspicious. |
| "Not authorized" | Phone revoked or removed on the Mac, a different macOS user is logged in, or the Mac's device list failed its integrity check | Check Registered Devices and Authentication History on the Mac. Pair again if needed. |
| "Too many attempts" | Rate limit (5 per minute) | Wait 60 seconds. |
| "The key for this computer is missing" / Face ID never appears | Face ID or Touch ID enrollment changed, so the key was destroyed by design | Remove the computer on the phone and pair again. |
| Tapping the tag opens Safari instead of the app | Universal link not associated | Check the AASA file URL (HTTP 200, no redirect, correct `<TeamID>.<bundleID>`). Check that `TAPLOGIN_LINK_HOST` matches the domain. Delete and reinstall the app so iOS fetches the association again. Developer tip: Settings › Developer › Universal Links › Diagnostics. |
| Tapping the tag does nothing | Tag not readable on metal, background reading unavailable (camera or Wallet open, airplane mode), or iPhone older than XS | Use an on-metal sticker. Use the in-app **Tap to Unlock** button. |
| "That tag is locked and can't be written" | The tag was locked earlier | Use a new tag. |
| Pairing: "Pairing is not open on the computer" | QR code expired (2 min) or already used | Click **Show Pairing Code** again. |
| Xcode: NFC or Associated Domains capability errors | Free personal team, or capability missing from the App ID | Use a paid Developer Program team. Let automatic signing add the capabilities. |
| Xcode: bundle identifier unavailable | `com.taplogin.*` taken | Change the IDs in `project.yml` and the AASA file. |
| `swift test` fails to build | Old Xcode | Xcode 15 or later (Swift 5.9). |
| The screen didn't unlock after a successful tap | Expected in Phase 1 | See [FEASIBILITY.md](FEASIBILITY.md). Real unlock is the Phase 3 smart card route. |

## Logs

- Mac: **Authentication History** (exportable). For network detail, run `log stream --predicate 'subsystem == "com.apple.network"' --info` while tapping.
- iPhone: **History** in the app. In Xcode, the debug console shows errors.
