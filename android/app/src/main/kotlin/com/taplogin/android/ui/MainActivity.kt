package com.taplogin.android.ui

import android.content.Intent
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.taplogin.android.TapLoginApplication
import com.taplogin.android.data.AppStore
import com.taplogin.android.net.TapLoginClient
import com.taplogin.android.nfc.TagIO
import kotlinx.coroutines.flow.MutableStateFlow

class MainActivity : ComponentActivity() {
    lateinit var store: AppStore
        private set
    lateinit var client: TapLoginClient
        private set

    /** Links that arrived from a tag tap or an app link, consumed by the UI. */
    val incomingLink = MutableStateFlow<String?>(null)

    /** When set, the next tag the phone touches is handed here instead of being read. */
    @Volatile
    var tagWriter: ((Tag) -> Unit)? = null

    val nfcAdapter: NfcAdapter? by lazy { NfcAdapter.getDefaultAdapter(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        store = (application as TapLoginApplication).store
        client = TapLoginClient(this, store)
        // Only a fresh launch carries a new tap; a recreated activity keeps its old intent.
        if (savedInstanceState == null) handle(intent)
        setContent {
            TapLoginTheme {
                TapLoginAppUi(this)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    override fun onResume() {
        super.onResume()
        // While TapLogin is open it reads tags itself (and writes them on the Tag screen).
        nfcAdapter?.enableReaderMode(
            this,
            { tag -> onTag(tag) },
            NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_NFC_F or
                NfcAdapter.FLAG_READER_NFC_V,
            null,
        )
    }

    override fun onPause() {
        super.onPause()
        nfcAdapter?.disableReaderMode(this)
    }

    private fun onTag(tag: Tag) {
        val writer = tagWriter
        if (writer != null) {
            writer(tag)
            return
        }
        val link = TagIO.linkFrom(tag) ?: return
        runOnUiThread { incomingLink.value = link }
    }

    private fun handle(intent: Intent?) {
        TagIO.linkFrom(intent)?.let { incomingLink.value = it }
    }
}
