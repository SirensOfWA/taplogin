package com.taplogin.android.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.taplogin.android.data.HistoryEntry
import com.taplogin.core.PairedComputer
import kotlinx.coroutines.CancellationException

private sealed interface VerifyState {
    data object Working : VerifyState
    data class Verified(val message: String, val milliseconds: Long) : VerifyState
    data class Failed(val message: String) : VerifyState
}

/**
 * One verification: the Mac's signed challenge is fetched while the
 * biometric prompt is up, then the phone signs and the Mac checks it.
 * The Mac logs the result; macOS itself stays locked (see FEASIBILITY.md).
 */
@Composable
fun VerifyDialog(activity: MainActivity, computer: PairedComputer, onDismiss: () -> Unit) {
    var state by remember { mutableStateOf<VerifyState>(VerifyState.Working) }
    var attempt by remember { mutableIntStateOf(0) }

    LaunchedEffect(computer.id, attempt) {
        state = VerifyState.Working
        state = try {
            val outcome = activity.client.verify(computer)
            activity.store.record(HistoryEntry.Kind.VERIFIED, computer.name, outcome.result.message, outcome.milliseconds)
            VerifyState.Verified(outcome.result.message, outcome.milliseconds)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = friendlyMessage(e)
            activity.store.record(HistoryEntry.Kind.FAILED, computer.name, message)
            VerifyState.Failed(message)
        }
    }

    AlertDialog(
        onDismissRequest = { if (state !is VerifyState.Working) onDismiss() },
        title = { Text(computer.name) },
        text = {
            Column {
                when (val current = state) {
                    VerifyState.Working -> {
                        CircularProgressIndicator()
                        Spacer(Modifier.height(12.dp))
                        Text("Confirm with your fingerprint or face while TapLogin checks with the Mac.")
                    }
                    is VerifyState.Verified -> {
                        Text(current.message, style = MaterialTheme.typography.titleMedium)
                        Spacer(Modifier.height(8.dp))
                        Text("Took %.1f s. The Mac logged this tap; it doesn't unlock the screen.".format(current.milliseconds / 1000.0))
                    }
                    is VerifyState.Failed -> Text(current.message)
                }
            }
        },
        confirmButton = {
            if (state is VerifyState.Failed) {
                TextButton(onClick = { attempt++ }) { Text("Try again") }
            } else if (state is VerifyState.Verified) {
                TextButton(onClick = onDismiss) { Text("Done") }
            }
        },
        dismissButton = {
            if (state is VerifyState.Failed) TextButton(onClick = onDismiss) { Text("Close") }
        },
    )
}
