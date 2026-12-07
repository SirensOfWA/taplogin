package com.taplogin.android.ui

import android.text.format.DateUtils
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.taplogin.android.AppConfig
import com.taplogin.android.security.DeviceKeys
import com.taplogin.core.PairedComputer
import com.taplogin.core.TagPayload

sealed interface Screen {
    data object Home : Screen
    data object Pair : Screen
    data class TagSetup(val computerId: String) : Screen
    data object History : Screen
    data object Settings : Screen
}

@Composable
fun TapLoginAppUi(activity: MainActivity) {
    var screen by remember { mutableStateOf<Screen>(Screen.Home) }
    var verifyTarget by remember { mutableStateOf<PairedComputer?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    var lastLink by remember { mutableStateOf<Pair<String, Long>?>(null) }
    val link by activity.incomingLink.collectAsState()

    // A tag tap or app link: find the computer it names and start verifying.
    LaunchedEffect(link) {
        val text = link ?: return@LaunchedEffect
        activity.incomingLink.value = null
        if (activity.tagWriter != null) return@LaunchedEffect
        val payload = TagPayload.parse(text, setOf(AppConfig.linkHost))
        if (payload == null) {
            notice = "That tag isn't a TapLogin tag for ${AppConfig.linkHost}."
            return@LaunchedEffect
        }
        val now = System.currentTimeMillis()
        val previous = lastLink
        if (previous != null && previous.first == payload.computerID && now - previous.second < 2_000) return@LaunchedEffect
        lastLink = payload.computerID to now
        val computer = activity.store.computer(payload.computerID)
        if (computer == null) {
            // A copied or foreign tag: harmless, because this phone holds no key for it.
            notice = "This phone isn't paired with that computer. Pair it from the Mac's menu bar first."
        } else {
            verifyTarget = computer
        }
    }

    BackHandler(enabled = screen != Screen.Home) { screen = Screen.Home }

    when (val current = screen) {
        Screen.Home -> HomeScreen(
            activity = activity,
            onVerify = { verifyTarget = it },
            onNavigate = { screen = it },
        )
        Screen.Pair -> PairScreen(activity, onDone = { screen = Screen.Home })
        is Screen.TagSetup -> {
            val computer = activity.store.computer(current.computerId)
            if (computer == null) {
                LaunchedEffect(current) { screen = Screen.Home }
            } else {
                TagSetupScreen(activity, computer, onBack = { screen = Screen.Home })
            }
        }
        Screen.History -> HistoryScreen(activity.store, onBack = { screen = Screen.Home })
        Screen.Settings -> SettingsScreen(activity, onBack = { screen = Screen.Home })
    }

    verifyTarget?.let { computer ->
        VerifyDialog(activity, computer, onDismiss = { verifyTarget = null })
    }

    notice?.let { text ->
        AlertDialog(
            onDismissRequest = { notice = null },
            confirmButton = { TextButton(onClick = { notice = null }) { Text("OK") } },
            title = { Text("TapLogin") },
            text = { Text(text) },
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HomeScreen(activity: MainActivity, onVerify: (PairedComputer) -> Unit, onNavigate: (Screen) -> Unit) {
    val computers by activity.store.computers.collectAsState()
    var removing by remember { mutableStateOf<PairedComputer?>(null) }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("TapLogin") },
                actions = {
                    IconButton(onClick = { onNavigate(Screen.History) }) {
                        Icon(Icons.AutoMirrored.Filled.List, contentDescription = "History")
                    }
                    IconButton(onClick = { onNavigate(Screen.Settings) }) {
                        Icon(Icons.Filled.Settings, contentDescription = "Settings")
                    }
                },
            )
        },
        floatingActionButton = {
            ExtendedFloatingActionButton(
                onClick = { onNavigate(Screen.Pair) },
                icon = { Icon(Icons.Filled.Add, contentDescription = null) },
                text = { Text("Add computer") },
            )
        },
    ) { padding ->
        LazyColumn(
            modifier = Modifier.fillMaxSize().padding(padding),
            contentPadding = PaddingValues(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item { NfcBanner(activity) }
            if (computers.isEmpty()) {
                item {
                    Column(Modifier.padding(top = 24.dp)) {
                        Text("No computers yet", style = MaterialTheme.typography.titleLarge)
                        Spacer(Modifier.height(8.dp))
                        Text(
                            "On the Mac, open TapLogin from the menu bar and choose Pair New Phone. " +
                                "Then tap Add computer here and scan the QR code.",
                        )
                    }
                }
            }
            items(computers, key = { it.id }) { computer ->
                ComputerCard(
                    computer = computer,
                    onVerify = { onVerify(computer) },
                    onWriteTag = { onNavigate(Screen.TagSetup(computer.id)) },
                    onRemove = { removing = computer },
                )
            }
            item { Spacer(Modifier.height(72.dp)) }
        }
    }

    removing?.let { computer ->
        AlertDialog(
            onDismissRequest = { removing = null },
            title = { Text("Remove ${computer.name}?") },
            text = {
                Text(
                    "This phone's key for that computer is deleted. To stop the Mac accepting this phone too, " +
                        "revoke it in TapLogin on the Mac.",
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    DeviceKeys.delete(computer.id)
                    activity.store.remove(computer)
                    removing = null
                }) { Text("Remove") }
            },
            dismissButton = { TextButton(onClick = { removing = null }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun NfcBanner(activity: MainActivity) {
    val adapter = activity.nfcAdapter
    val text = when {
        adapter == null -> "This phone has no NFC. You can still verify with the Verify button."
        !adapter.isEnabled -> "NFC is off. Turn it on in Settings to verify by tapping the tag."
        else -> null
    } ?: return
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.errorContainer)) {
        Text(text, modifier = Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onErrorContainer)
    }
}

@Composable
private fun ComputerCard(computer: PairedComputer, onVerify: () -> Unit, onWriteTag: () -> Unit, onRemove: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(computer.name, style = MaterialTheme.typography.titleMedium)
                    Text("Account: ${computer.account}", style = MaterialTheme.typography.bodyMedium)
                    Text("Mac key ${computer.fingerprint}", style = MaterialTheme.typography.bodySmall)
                    val last = computer.lastVerifiedAtMillis
                    Text(
                        if (last == null) "Not verified yet" else "Last verified ${DateUtils.getRelativeTimeSpanString(last)}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                IconButton(onClick = { menu = true }) {
                    Icon(Icons.Filled.MoreVert, contentDescription = "More")
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text("Write NFC tag") }, onClick = { menu = false; onWriteTag() })
                    DropdownMenuItem(text = { Text("Remove") }, onClick = { menu = false; onRemove() })
                }
            }
            Spacer(Modifier.height(12.dp))
            Row {
                Button(onClick = onVerify) { Text("Verify now") }
                Spacer(Modifier.width(12.dp))
                Text(
                    "or tap the tag on the Mac",
                    modifier = Modifier.align(Alignment.CenterVertically),
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }
    }
}
