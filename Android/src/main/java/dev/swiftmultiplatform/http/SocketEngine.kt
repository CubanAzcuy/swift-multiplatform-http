package dev.swiftmultiplatform.http

// SecureSocket's connections, on SSLSocket and threads of their own. Swift's half is SecureSocket.android.swift, which also keeps the time.

import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

object SocketEngine {
    @JvmStatic external fun start()
    @JvmStatic private external fun answer(socket: Long, id: Long, bytes: ByteArray?, count: Int, error: String?)

    private val number = AtomicInteger()
    // A thread only while a call runs; idle ones end after a minute.
    private val pool = Executors.newCachedThreadPool { Thread(it, "compose-socket-${number.incrementAndGet()}").apply { isDaemon = true } }

    private class Connection {
        val plain = Socket()
        @Volatile var secure: SSLSocket? = null
    }
    private val connections = ConcurrentHashMap<Long, Connection>()

    private fun step(socket: Long, id: Long, work: (Connection) -> Unit) {
        val c = connections[socket] ?: return
        pool.execute {
            try {
                work(c)
            } catch (e: Exception) {
                answer(socket, id, null, 0, e.toString())
            }
        }
    }

    @JvmStatic fun connect(socket: Long, id: Long, host: String, port: Int) {
        connections[socket] = Connection()
        step(socket, id) { c ->
            c.plain.connect(InetSocketAddress(host, port))
            val s = (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(c.plain, host, port, true) as SSLSocket
            c.secure = s
            // An SSLSocket does not compare the certificate with the host's name unless it is told to.
            s.sslParameters = s.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
            s.startHandshake()
            if (!HttpsURLConnection.getDefaultHostnameVerifier().verify(host, s.session)) throw SSLPeerUnverifiedException("the certificate is not $host's")
            answer(socket, id, null, 0, null)
        }
    }

    @JvmStatic fun write(socket: Long, id: Long, bytes: ByteArray) = step(socket, id) { c ->
        c.secure!!.outputStream.run { write(bytes); flush() }
        answer(socket, id, null, 0, null)
    }

    /** No bytes: the other side has ended. */
    @JvmStatic fun read(socket: Long, id: Long, count: Int) = step(socket, id) { c ->
        val buffer = ByteArray(count)
        val n = c.secure!!.inputStream.read(buffer)
        answer(socket, id, buffer, maxOf(n, 0), null)
    }

    @JvmStatic fun close(socket: Long) {
        val c = connections.remove(socket) ?: return
        pool.execute {
            // The plain one first: closing the TLS one may wait for a call that is still running.
            try { c.plain.close() } catch (_: Exception) {}
            try { c.secure?.close() } catch (_: Exception) {}
        }
    }
}
