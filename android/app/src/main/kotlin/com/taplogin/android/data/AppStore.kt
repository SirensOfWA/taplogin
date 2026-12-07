package com.taplogin.android.data

import android.util.AtomicFile
import com.taplogin.core.PairedComputer
import com.taplogin.core.WireCoding
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import java.io.File
import java.util.UUID

@Serializable
data class HistoryEntry(
    val id: String = UUID.randomUUID().toString(),
    val atMillis: Long = System.currentTimeMillis(),
    val kind: Kind,
    val computerName: String,
    val detail: String,
    val milliseconds: Long? = null,
) {
    @Serializable
    enum class Kind { VERIFIED, FAILED, PAIRED, REMOVED }
}

/**
 * Paired computers and local history, kept in the app's private storage
 * (encrypted at rest by Android's file-based encryption, excluded from
 * backups). Only public keys and names live here; the private keys stay in
 * the Android Keystore.
 */
class AppStore(directory: File) {
    private val computersFile = AtomicFile(File(directory, "computers.json"))
    private val historyFile = AtomicFile(File(directory, "history.json"))

    private val _computers = MutableStateFlow(load<List<PairedComputer>>(computersFile) ?: emptyList())
    val computers: StateFlow<List<PairedComputer>> = _computers.asStateFlow()

    private val _history = MutableStateFlow(load<List<HistoryEntry>>(historyFile) ?: emptyList())
    val history: StateFlow<List<HistoryEntry>> = _history.asStateFlow()

    fun computer(id: String): PairedComputer? = _computers.value.firstOrNull { it.id == id }

    @Synchronized
    fun add(computer: PairedComputer) {
        _computers.value = _computers.value.filterNot { it.id == computer.id } + computer
        save(computersFile, _computers.value)
        record(HistoryEntry.Kind.PAIRED, computer.name, "Paired as ${computer.account}.")
    }

    @Synchronized
    fun update(computer: PairedComputer) {
        _computers.value = _computers.value.map { if (it.id == computer.id) computer else it }
        save(computersFile, _computers.value)
    }

    @Synchronized
    fun remove(computer: PairedComputer) {
        _computers.value = _computers.value.filterNot { it.id == computer.id }
        save(computersFile, _computers.value)
        record(HistoryEntry.Kind.REMOVED, computer.name, "Removed from this phone. Its key was deleted.")
    }

    @Synchronized
    fun record(kind: HistoryEntry.Kind, computerName: String, detail: String, milliseconds: Long? = null) {
        _history.value = (listOf(HistoryEntry(kind = kind, computerName = computerName, detail = detail, milliseconds = milliseconds)) +
            _history.value).take(500)
        save(historyFile, _history.value)
    }

    @Synchronized
    fun clearHistory() {
        _history.value = emptyList()
        save(historyFile, _history.value)
    }

    private inline fun <reified T> load(file: AtomicFile): T? =
        try {
            WireCoding.decode<T>(file.readFully())
        } catch (e: Exception) {
            null
        }

    private inline fun <reified T> save(file: AtomicFile, value: T) {
        val stream = file.startWrite()
        try {
            stream.write(WireCoding.encode(value))
            file.finishWrite(stream)
        } catch (e: Exception) {
            file.failWrite(stream)
        }
    }
}
