package com.taplogin.android.ui

import android.text.format.DateFormat
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.taplogin.android.AppConfig
import com.taplogin.android.BuildConfig
import com.taplogin.android.data.AppStore
import com.taplogin.android.data.HistoryEntry
import com.taplogin.android.nfc.TagIO
import com.taplogin.android.security.Biometrics
import com.taplogin.android.security.DeviceKeys
import com.taplogin.core.PairedComputer
import com.taplogin.core.TagPayload
import com.taplogin.core.TapLoginException
import java.io.IOException

/** Readable text for any error the flows can throw. */
fun friendlyMessage(e: Throwable): String = when (e) {
    is TapLoginException -> e.message ?: "Something went wrong."
    is DeviceKeys.KeyChangedException, is DeviceKeys.MissingKeyException, is DeviceKeys.NoBiometricsException ->
        e.message ?: "Key problem."
    is IOException -> "Couldn't reach the Mac. Check that both are on the same network and TapLogin is running on the Mac."
    else -> e.message ?: "Something went wrong."
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun BackScaffold(title: String, onBack: () -> Unit, actions: @Composable () -> Unit = {}, content: @Composable (PaddingValues) -> Unit) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title) },
                navigationIcon = {
                    IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                },
                actions = { actions() },
            )
        },
        content = content,
    )
}

// MARK: - Tag setup

private sealed interface WriteState {
    data object Idle : WriteState
    data object Waiting : WriteState
    data class Done(val message: String) : WriteState
    data class Failed(val message: String) : WriteState
}

/**
 * Writes `https://<host>/t/<computerID>` to a blank NTAG213/215/216. The
 * tag holds no secret; copying it gains nothing without this phone's key.
 */
@Composable
fun TagSetupScreen(activity: MainActivity, computer: PairedComputer, onBack: () -> Unit) {
    val payload = remember(computer.id) { TagPayload(AppConfig.linkHost, computer.id) }
    var addAndroidRecord by remember { mutableStateOf(true) }
    var lock by remember { mutableStateOf(false) }
    var state by remember { mutableStateOf<WriteState>(WriteState.Idle) }

    DisposableEffect(Unit) {
        onDispose { activity.tagWriter = null }
    }

    BackScaffold("NFC tag for ${computer.name}", onBack) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).padding(20.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text("The tag will hold only this link:")
            Text(payload.url, style = MaterialTheme.typography.bodySmall)
            Text(
                "Use an NTAG213, NTAG215 or NTAG216 sticker. On the iMac's aluminium, use an on-metal (anti-metal) sticker or it won't read.",
                style = MaterialTheme.typography.bodySmall,
            )
            ToggleRow("Also add an Android app record", addAndroidRecord) { addAndroidRecord = it }
            Text(
                "Makes Android phones always open TapLogin. iPhones ignore it. Leave on if both kinds of phone will use the tag.",
                style = MaterialTheme.typography.bodySmall,
            )
            ToggleRow("Lock the tag permanently", lock) { lock = it }
            if (lock) {
                Text(
                    "Locking can't be undone. It stops anyone rewriting the tag with a different link.",
                    color = MaterialTheme.colorScheme.error,
                    style = MaterialTheme.typography.bodySmall,
                )
            }

            when (val current = state) {
                WriteState.Idle -> Button(onClick = {
                    if (activity.nfcAdapter?.isEnabled != true) {
                        state = WriteState.Failed("Turn on NFC in Android Settings first.")
                        return@Button
                    }
                    val message = TagIO.message(payload, if (addAndroidRecord) activity.packageName else null)
                    val shouldLock = lock
                    state = WriteState.Waiting
                    activity.tagWriter = { tag ->
                        activity.tagWriter = null
                        val result = try {
                            TagIO.write(tag, message, shouldLock)
                            WriteState.Done(if (shouldLock) "Written and locked." else "Written. Tap it to test.")
                        } catch (e: Exception) {
                            WriteState.Failed(e.message ?: "Writing failed. Hold the phone still on the tag and try again.")
                        }
                        activity.runOnUiThread { state = result }
                    }
                }) { Text("Write tag") }

                WriteState.Waiting -> Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator()
                    Spacer(Modifier.width(12.dp))
                    Text("Hold the back of the phone against the blank tag.")
                }

                is WriteState.Done -> {
                    Text(current.message, style = MaterialTheme.typography.titleMedium)
                    OutlinedButton(onClick = { state = WriteState.Idle }) { Text("Write another") }
                }

                is WriteState.Failed -> {
                    Text(current.message, color = MaterialTheme.colorScheme.error)
                    OutlinedButton(onClick = { state = WriteState.Idle }) { Text("Try again") }
                }
            }
        }
    }
}

@Composable
private fun ToggleRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onChange)
    }
}

// MARK: - History

@Composable
fun HistoryScreen(store: AppStore, onBack: () -> Unit) {
    val history by store.history.collectAsState()
    BackScaffold(
        "History",
        onBack,
        actions = {
            IconButton(onClick = { store.clearHistory() }, enabled = history.isNotEmpty()) {
                Icon(Icons.Filled.Delete, contentDescription = "Clear history")
            }
        },
    ) { padding ->
        if (history.isEmpty()) {
            Text("Nothing yet.", Modifier.padding(padding).padding(20.dp))
        } else {
            LazyColumn(Modifier.fillMaxSize().padding(padding), contentPadding = PaddingValues(16.dp)) {
                items(history, key = { it.id }) { entry ->
                    Column(Modifier.padding(vertical = 8.dp)) {
                        val label = when (entry.kind) {
                            HistoryEntry.Kind.VERIFIED -> "Verified"
                            HistoryEntry.Kind.FAILED -> "Failed"
                            HistoryEntry.Kind.PAIRED -> "Paired"
                            HistoryEntry.Kind.REMOVED -> "Removed"
                        }
                        Text("$label · ${entry.computerName}", style = MaterialTheme.typography.titleSmall)
                        Text(entry.detail, style = MaterialTheme.typography.bodyMedium)
                        val time = DateFormat.format("d MMM yyyy, HH:mm:ss", entry.atMillis)
                        val ms = entry.milliseconds?.let { " · %.1f s".format(it / 1000.0) } ?: ""
                        Text("$time$ms", style = MaterialTheme.typography.bodySmall)
                    }
                    HorizontalDivider()
                }
            }
        }
    }
}

// MARK: - Settings

@Composable
fun SettingsScreen(activity: MainActivity, onBack: () -> Unit) {
    val computers by activity.store.computers.collectAsState()
    BackScaffold("Settings", onBack) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).padding(20.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("What this version does", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "A tap proves to the Mac's TapLogin app that this phone and your fingerprint or face are present, " +
                            "and the Mac logs it. It doesn't unlock macOS: Apple offers no secure way for a phone to do that " +
                            "on a 2019 iMac. Your Mac password always keeps working.",
                    )
                }
            }
            Text("Tag link domain: ${AppConfig.linkHost}")
            Text("Strong biometrics available: ${if (Biometrics.isAvailable(activity)) "yes" else "no"}")
            Text("NFC: ${activity.nfcAdapter?.let { if (it.isEnabled) "on" else "off" } ?: "not available"}")
            Text("App version ${BuildConfig.VERSION_NAME}")
            if (computers.isNotEmpty()) {
                HorizontalDivider()
                Text("Device keys", style = MaterialTheme.typography.titleMedium)
                computers.forEach { computer ->
                    Text("${computer.name}: ${runCatching { DeviceKeys.storageDescription(computer.id) }.getOrDefault("unknown")}")
                }
            }
        }
    }
}
