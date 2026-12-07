package com.taplogin.core

import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException

/**
 * Length-prefixed JSON envelopes over TCP, the same framing as the Swift
 * `FramedConnection`: 4-byte big-endian length, then the `Envelope` JSON.
 * Blocking; call it from a background thread or `Dispatchers.IO`.
 */
class FramedConnection private constructor(private val socket: Socket) : AutoCloseable {
    private val input = DataInputStream(socket.getInputStream().buffered())
    private val output = DataOutputStream(socket.getOutputStream())

    companion object {
        fun connect(address: InetSocketAddress, timeoutMs: Int = TapLogin.NETWORK_TIMEOUT_MS): FramedConnection {
            val socket = Socket()
            try {
                socket.tcpNoDelay = true
                socket.connect(address, timeoutMs)
            } catch (e: SocketTimeoutException) {
                socket.close()
                throw TapLoginException.Timeout()
            } catch (e: IOException) {
                socket.close()
                throw e
            }
            return FramedConnection(socket)
        }

        /** Server side, for tests. */
        fun accepted(socket: Socket): FramedConnection = FramedConnection(socket)
    }

    fun send(envelope: Envelope) {
        val body = WireCoding.encode(envelope)
        if (body.size > TapLogin.MAX_FRAME_SIZE) throw TapLoginException.FrameTooLarge()
        output.writeInt(body.size)
        output.write(body)
        output.flush()
    }

    fun receive(timeoutMs: Int = TapLogin.NETWORK_TIMEOUT_MS): Envelope {
        socket.soTimeout = timeoutMs
        try {
            val length = input.readInt()
            if (length <= 0 || length > TapLogin.MAX_FRAME_SIZE) throw TapLoginException.FrameTooLarge()
            val body = ByteArray(length)
            input.readFully(body)
            return WireCoding.decode(body)
        } catch (e: SocketTimeoutException) {
            throw TapLoginException.Timeout()
        } catch (e: EOFException) {
            throw TapLoginException.ConnectionClosed()
        }
    }

    override fun close() {
        try {
            socket.close()
        } catch (e: IOException) {
            // already closed
        }
    }
}
