package com.taplogin.android.net

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import com.taplogin.core.TapLogin
import com.taplogin.core.TapLoginException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeout
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Finds a Mac's TapLogin companion on the local network with DNS-SD
 * (Bonjour), by its instance name `TapLogin-<computerID>`. The address is
 * not trusted: the Mac must still prove its identity by signing with the
 * key this phone pinned at pairing.
 */
class MacFinder(context: Context) {
    private val nsd: NsdManager = requireNotNull(context.getSystemService(NsdManager::class.java)) { "Network service discovery is unavailable." }
    private val executor = Executors.newSingleThreadExecutor()

    suspend fun find(serviceName: String, timeoutMs: Long = 6_000): InetSocketAddress =
        try {
            withTimeout(timeoutMs) { resolve(discover(serviceName)) }
        } catch (e: TimeoutCancellationException) {
            throw TapLoginException.ComputerNotFound()
        }

    private suspend fun discover(serviceName: String): NsdServiceInfo = suspendCancellableCoroutine { continuation ->
        var started = false
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                started = true
            }

            override fun onServiceFound(info: NsdServiceInfo) {
                if (info.serviceName == serviceName && continuation.isActive) {
                    stop(this)
                    continuation.resume(info)
                }
            }

            override fun onServiceLost(info: NsdServiceInfo) = Unit
            override fun onDiscoveryStopped(serviceType: String) = Unit

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                if (continuation.isActive) continuation.resumeWithException(TapLoginException.ComputerNotFound())
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit

            fun stop(listener: NsdManager.DiscoveryListener) {
                if (started) {
                    started = false
                    runCatching { nsd.stopServiceDiscovery(listener) }
                }
            }
        }
        continuation.invokeOnCancellation { listener.stop(listener) }
        nsd.discoverServices(TapLogin.BONJOUR_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    private suspend fun resolve(info: NsdServiceInfo): InetSocketAddress =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) resolveModern(info) else resolveLegacy(info)

    private suspend fun resolveModern(info: NsdServiceInfo): InetSocketAddress = suspendCancellableCoroutine { continuation ->
        val callback = object : NsdManager.ServiceInfoCallback {
            override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                if (continuation.isActive) continuation.resumeWithException(TapLoginException.ComputerNotFound())
            }

            override fun onServiceUpdated(updated: NsdServiceInfo) {
                val address = pick(updated.hostAddresses) ?: return
                if (continuation.isActive) {
                    runCatching { nsd.unregisterServiceInfoCallback(this) }
                    continuation.resume(InetSocketAddress(address, updated.port))
                }
            }

            override fun onServiceLost() = Unit
            override fun onServiceInfoCallbackUnregistered() = Unit
        }
        continuation.invokeOnCancellation { runCatching { nsd.unregisterServiceInfoCallback(callback) } }
        nsd.registerServiceInfoCallback(info, executor, callback)
    }

    @Suppress("DEPRECATION")
    private suspend fun resolveLegacy(info: NsdServiceInfo): InetSocketAddress = suspendCancellableCoroutine { continuation ->
        nsd.resolveService(info, object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                if (continuation.isActive) continuation.resumeWithException(TapLoginException.ComputerNotFound())
            }

            override fun onServiceResolved(resolved: NsdServiceInfo) {
                val host = resolved.host
                if (continuation.isActive) {
                    if (host == null) continuation.resumeWithException(TapLoginException.ComputerNotFound())
                    else continuation.resume(InetSocketAddress(host, resolved.port))
                }
            }
        })
    }

    /** Prefer IPv4: link-local IPv6 needs a scope that not every network stack reports. */
    private fun pick(addresses: List<InetAddress>): InetAddress? =
        addresses.firstOrNull { it is Inet4Address } ?: addresses.firstOrNull()
}
