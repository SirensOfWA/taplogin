package com.taplogin.android.ui

import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import com.taplogin.android.net.TapLoginClient
import com.taplogin.core.PairedComputer
import com.taplogin.core.PairingInvitation
import com.taplogin.core.Signatures
import kotlinx.coroutines.CancellationException

private sealed interface PairStep {
    data object Scanning : PairStep
    data class Confirm(val invitation: PairingInvitation) : PairStep
    data class Waiting(val draft: TapLoginClient.PairingDraft) : PairStep
    data class Done(val computer: PairedComputer) : PairStep
    data class Failed(val message: String) : PairStep
}

/**
 * Pairing, the same steps as the iPhone app: scan the Mac's QR code, check
 * the computer, then compare the six-digit code on both screens while the
 * person at the Mac approves.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PairScreen(activity: MainActivity, onDone: () -> Unit) {
    var step by remember { mutableStateOf<PairStep>(PairStep.Scanning) }
    var pasted by remember { mutableStateOf("") }
    var deviceName by remember { mutableStateOf(Build.MODEL ?: "Android phone") }

    fun accept(text: String) {
        step = try {
            PairStep.Confirm(PairingInvitation.parse(text))
        } catch (e: Exception) {
            PairStep.Failed("That isn't a TapLogin pairing code. On the Mac, choose Pair New Phone and scan the code it shows.")
        }
    }

    val scanner = rememberLauncherForActivityResult(ScanContract()) { result ->
        result.contents?.let(::accept)
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("Add computer") },
                navigationIcon = {
                    IconButton(onClick = onDone) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier.fillMaxSize().padding(padding).padding(20.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            when (val current = step) {
                PairStep.Scanning -> {
                    Text("1. On the Mac, open TapLogin from the menu bar and choose Pair New Phone.")
                    Text("2. Scan the QR code it shows. The code works once and expires after two minutes.")
                    Button(onClick = {
                        scanner.launch(
                            ScanOptions()
                                .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                                .setPrompt("Scan the QR code on the Mac")
                                .setBeepEnabled(false)
                                .setOrientationLocked(false),
                        )
                    }) { Text("Scan QR code") }
                    Text("Or paste the text inside the QR code (it starts with taplogin-pair:)", style = MaterialTheme.typography.bodySmall)
                    OutlinedTextField(
                        value = pasted,
                        onValueChange = { pasted = it },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("Pairing text") },
                    )
                    OutlinedButton(onClick = { accept(pasted) }, enabled = pasted.isNotBlank()) { Text("Use pasted text") }
                }

                is PairStep.Confirm -> {
                    val invitation = current.invitation
                    Text("Pair with ${invitation.computerName}?", style = MaterialTheme.typography.titleLarge)
                    Text("Mac key fingerprint: ${Signatures.fingerprint(invitation.computerPublicKey)}")
                    Text(
                        "It should match the fingerprint in the Mac's TapLogin window. This phone will only ever trust " +
                            "a computer that can prove it holds that key.",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    OutlinedTextField(
                        value = deviceName,
                        onValueChange = { deviceName = it.take(64) },
                        modifier = Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("Name this phone on the Mac") },
                    )
                    Button(
                        enabled = deviceName.isNotBlank(),
                        onClick = {
                            step = try {
                                PairStep.Waiting(activity.client.preparePairing(invitation, deviceName.trim()))
                            } catch (e: Exception) {
                                PairStep.Failed(friendlyMessage(e))
                            }
                        },
                    ) { Text("Continue") }
                }

                is PairStep.Waiting -> {
                    val draft = current.draft
                    LaunchedEffect(draft) {
                        step = try {
                            val computer = activity.client.completePairing(draft)
                            activity.store.add(computer)
                            PairStep.Done(computer)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            PairStep.Failed(friendlyMessage(e))
                        }
                    }
                    Text("Check that the Mac shows this code:")
                    Text(
                        draft.confirmationCode.chunked(3).joinToString(" "),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 44.sp,
                        style = MaterialTheme.typography.displayMedium,
                    )
                    Text("Confirm with your fingerprint or face, then approve on the Mac only if the codes match.")
                    CircularProgressIndicator()
                }

                is PairStep.Done -> {
                    Text("Paired with ${current.computer.name}", style = MaterialTheme.typography.titleLarge)
                    Text("This phone can verify as ${current.computer.account}. Next, write the NFC tag from the computer's menu.")
                    Button(onClick = onDone) { Text("Done") }
                }

                is PairStep.Failed -> {
                    Text("Pairing didn't finish", style = MaterialTheme.typography.titleLarge)
                    Text(current.message)
                    Button(onClick = { step = PairStep.Scanning }) { Text("Start again") }
                }
            }
        }
    }
}
