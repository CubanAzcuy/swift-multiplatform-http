package dev.swiftmultiplatform.http

// SwiftMultiplatformHttp's requests, on HttpURLConnection and threads of their own. Swift's half is Http.android.swift.

import java.io.InputStream
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

object HttpEngine {
    @JvmStatic external fun start()
    @JvmStatic private external fun head(id: Long, status: Int, headers: Array<String>)
    @JvmStatic private external fun data(id: Long, bytes: ByteArray?, count: Int)
    @JvmStatic private external fun failed(id: Long, timeout: Boolean, message: String)

    private val number = AtomicInteger()
    // A thread only while a step of a request runs; idle ones end after a minute.
    private val pool = Executors.newCachedThreadPool { Thread(it, "compose-http-${number.incrementAndGet()}").apply { isDaemon = true } }

    private class Call {
        @Volatile var connection: HttpURLConnection? = null
        @Volatile var input: InputStream? = null
    }
    private val calls = ConcurrentHashMap<Long, Call>()

    private fun step(id: Long, work: (Call) -> Unit) {
        val call = calls[id] ?: return
        pool.execute {
            try {
                work(call)
            } catch (e: Exception) {
                if (calls.remove(id) != null) failed(id, e is SocketTimeoutException, e.toString())
                call.connection?.disconnect()
            }
        }
    }

    /** Sends the request and answers with [head]. Redirects are followed in Swift. */
    @JvmStatic fun open(id: Long, method: String, url: String, headers: Array<String>, body: ByteArray?, connectMillis: Int, readMillis: Int) {
        calls[id] = Call()
        step(id) { call ->
            val c = URL(url).openConnection() as HttpURLConnection
            call.connection = c
            if (!calls.containsKey(id)) return@step
            c.requestMethod = method
            c.instanceFollowRedirects = false
            c.useCaches = false
            c.connectTimeout = connectMillis
            c.readTimeout = readMillis
            for (i in headers.indices step 2) c.addRequestProperty(headers[i], headers[i + 1])
            val bytes = body ?: if (method == "POST" || method == "PUT" || method == "PATCH") ByteArray(0) else null
            // Asking for the output stream turns a GET into a POST: better to fail than to send another method.
            require(bytes == null || method != "GET") { "Android cannot send a body with GET" }
            if (bytes != null) {
                c.doOutput = true
                c.setFixedLengthStreamingMode(bytes.size)
                c.outputStream.use { it.write(bytes) }
            }
            val status = c.responseCode
            val fields = ArrayList<String>()
            for ((name, values) in c.headerFields) if (name != null) for (v in values) { fields.add(name); fields.add(v) }
            val raw = if (status >= 400) c.errorStream else c.inputStream
            // Asked for by the request's own Accept-Encoding, gzip is left to us here; curl and URLSession decode it.
            val gzip = raw != null && method != "HEAD" && status != 204 && status != 304 && c.contentLength != 0 && c.contentEncoding.equals("gzip", true)
            call.input = if (gzip) java.util.zip.GZIPInputStream(raw) else raw
            head(id, status, fields.toTypedArray())
        }
    }

    /** One part of the body, answered with [data]. */
    @JvmStatic fun read(id: Long) = step(id) { call ->
        val buffer = ByteArray(64 * 1024)
        val n = call.input?.read(buffer) ?: -1
        if (n < 0) {
            calls.remove(id)
            call.input?.close()
            data(id, null, 0)
        } else {
            data(id, buffer, n)
        }
    }

    @JvmStatic fun cancel(id: Long) {
        val call = calls.remove(id) ?: return
        pool.execute { call.connection?.disconnect() }
    }
}
