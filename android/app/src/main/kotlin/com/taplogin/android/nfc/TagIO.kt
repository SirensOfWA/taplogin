package com.taplogin.android.nfc

import android.content.Intent
import android.net.Uri
import android.nfc.NdefMessage
import android.nfc.NdefRecord
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.nfc.tech.NdefFormatable
import android.os.Build
import com.taplogin.core.TagPayload

/** Reading TapLogin links from intents and tags, and writing them to blank NTAG stickers. */
object TagIO {
    class WriteException(message: String) : Exception(message)

    /** The link from a tag tap (NDEF_DISCOVERED) or an opened app link (VIEW), if any. */
    fun linkFrom(intent: Intent?): String? {
        intent ?: return null
        if (intent.action == NfcAdapter.ACTION_NDEF_DISCOVERED) {
            messagesFrom(intent).firstNotNullOfOrNull(::firstUri)?.let { return it }
        }
        return intent.data?.toString()
    }

    /** The first URI on a tag discovered in reader mode. */
    fun linkFrom(tag: Tag): String? {
        val ndef = Ndef.get(tag) ?: return null
        return ndef.cachedNdefMessage?.let(::firstUri)
    }

    @Suppress("DEPRECATION")
    private fun messagesFrom(intent: Intent): List<NdefMessage> {
        val raw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableArrayExtra(NfcAdapter.EXTRA_NDEF_MESSAGES, NdefMessage::class.java)?.toList()
        } else {
            intent.getParcelableArrayExtra(NfcAdapter.EXTRA_NDEF_MESSAGES)?.mapNotNull { it as? NdefMessage }
        }
        return raw ?: emptyList()
    }

    private fun firstUri(message: NdefMessage): String? =
        message.records.firstNotNullOfOrNull { record -> record.toUri()?.toString() }

    /**
     * The NDEF message for a computer's tag: a URI record, plus optionally an
     * Android Application Record so Android phones always open TapLogin
     * (iPhones ignore it). Both fit on an NTAG213.
     */
    fun message(payload: TagPayload, androidPackage: String?): NdefMessage {
        val records = mutableListOf(NdefRecord.createUri(Uri.parse(payload.url)))
        if (androidPackage != null) records += NdefRecord.createApplicationRecord(androidPackage)
        return NdefMessage(records.toTypedArray())
    }

    /**
     * Writes [message]. With [lock], the tag is made permanently read-only so
     * nobody can overwrite it with a different link. Blocking: call off the main thread.
     */
    fun write(tag: Tag, message: NdefMessage, lock: Boolean) {
        val size = message.byteArrayLength
        val ndef = Ndef.get(tag)
        if (ndef != null) {
            ndef.connect()
            try {
                if (!ndef.isWritable) throw WriteException("That tag is locked and can't be written.")
                if (ndef.maxSize < size) throw WriteException("That tag only holds ${ndef.maxSize} bytes; this link needs $size.")
                ndef.writeNdefMessage(message)
                if (lock) {
                    if (!ndef.canMakeReadOnly()) throw WriteException("Written, but this tag type can't be locked.")
                    if (!ndef.makeReadOnly()) throw WriteException("Written, but locking failed. Try locking again.")
                }
            } finally {
                runCatching { ndef.close() }
            }
            return
        }
        val formatable = NdefFormatable.get(tag)
            ?: throw WriteException("That tag doesn't support NDEF. Use an NTAG213, NTAG215 or NTAG216 sticker.")
        formatable.connect()
        try {
            if (lock) formatable.formatReadOnly(message) else formatable.format(message)
        } finally {
            runCatching { formatable.close() }
        }
    }
}
