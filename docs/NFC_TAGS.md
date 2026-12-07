# NFC tag programming

## What goes on the tag

One NDEF record, a URI record (TNF well-known, type `U`). Tags written by the Android app may also carry an Android app record after it (see below).

```
https://<your-domain>/t/<computerID>
```

Example: `https://taplogin.example.com/t/q0uQf7gJQ3mE0uJH2b8c1A`

- `computerID` is 16 random bytes in base64url, created by the Mac on first launch. It's shown in **Configure NFC Tag** on the Mac.
- No password, key, token, user name or personal data. Copying the tag gives nobody access ([THREAT_MODEL.md](THREAT_MODEL.md) T1).
- The message is about 50 bytes with a typical domain. NTAG213 holds 144 bytes, NTAG215 504, NTAG216 888.

## Writing with the iPhone app (recommended)

1. Pair the phone with the Mac first.
2. TapLogin › **NFC Tag Setup** › pick the computer.
3. Tap **Write Tag** and hold the top edge of the iPhone flat on the sticker until it confirms.
4. Test: close the app, tap the tag, and tap the notification. TapLogin should open and verify.
5. When it works, write it again with **Lock tag after writing** on. Locking is **permanent** and stops anyone from overwriting the tag with a different link.

## Writing with the Android app

Computer menu (⋮) › **Write NFC tag**. With **Also add an Android app record** on, the tag gets a second record (`android.com:pkg` = the app's package) after the link, so Android phones always open TapLogin. iPhones ignore that record and still use the link. Link plus app record is about 90 bytes, well within an NTAG213's 137.

## Writing with another tool

Any NFC writer app (for example NXP TagWriter or NFC Tools) works. Write a single **URL/URI** record with the link from the Mac's **Configure NFC Tag** window. Don't add other records: iOS uses the first URI record. Lock the tag afterwards if the tool offers it.

## Placement on a 2019 iMac

- The iMac's aluminium back and chin are metal, and metal detunes NFC. Use **on-metal (anti-metal) NTAG stickers**, which have a ferrite layer, or mount a normal sticker on a small plastic or wooden spacer about 3 mm or more off the metal.
- Good spots: the front of the chin below the Apple logo (on-metal sticker), the top front corner of the stand, or a small plastic stand or coaster next to the keyboard.
- The iPhone's NFC antenna is at the **top edge**. Android antennas are usually in the middle of the back.

## Several computers

Each Mac has its own ID and its own tag. A phone paired with several Macs opens the right one from the tag it reads. A tag for a Mac the phone isn't paired with gets the message "This phone isn't paired with that computer".

## Changing domains or resetting a Mac

If you change `TAPLOGIN_LINK_HOST` or reset the Mac's computer ID, rewrite the tags (locked tags must be replaced).
