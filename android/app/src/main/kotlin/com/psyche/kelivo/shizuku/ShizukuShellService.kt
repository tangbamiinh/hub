package com.psyche.kelivo.shizuku

import android.content.Context
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.TimeUnit

/**
 * Shizuku user service that runs shell commands with the identity of the
 * Shizuku server (uid 2000 when started through adb, uid 0 when started as
 * root).
 *
 * Shizuku loads this class by name from the APK in a plain app_process
 * process, not an Android application process. Do not use app resources,
 * receivers or content resolvers here. Keep the class and the AIDL stub out of
 * R8 renaming (see proguard-rules.pro).
 */
class ShizukuShellService : IShizukuShell.Stub {

    constructor() : super()

    @Suppress("UNUSED_PARAMETER")
    constructor(context: Context) : super()

    override fun exec(command: String?, timeoutMs: Int): String {
        val cmd = command?.trim().orEmpty()
        if (cmd.isEmpty()) return JSONObject().put("error", "empty_command").toString()

        val limit = timeoutMs.coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)
        val startedAt = System.nanoTime()
        val payload = JSONObject()
        var process: Process? = null
        try {
            process = ProcessBuilder("/system/bin/sh", "-c", cmd)
                .redirectErrorStream(false)
                .start()
            // Close stdin so a command that waits for input cannot hang.
            runCatching { process.outputStream.close() }

            val out = StreamDrain(process.inputStream).also { it.start() }
            val err = StreamDrain(process.errorStream).also { it.start() }

            val finished = process.waitFor(limit.toLong(), TimeUnit.MILLISECONDS)
            if (!finished) {
                process.destroyForcibly()
                process.waitFor(1, TimeUnit.SECONDS)
            }
            out.join(READER_GRACE_MS)
            err.join(READER_GRACE_MS)

            payload.put("exitCode", if (finished) process.exitValue() else -1)
            payload.put("timedOut", !finished)
            payload.put("stdout", out.output())
            payload.put("stderr", err.output())
            payload.put("truncated", out.truncated || err.truncated)
        } catch (t: Throwable) {
            runCatching { process?.destroyForcibly() }
            payload.put("error", "${t.javaClass.simpleName}: ${t.message.orEmpty()}")
        }
        payload.put("durationMs", (System.nanoTime() - startedAt) / 1_000_000L)
        return payload.toString()
    }

    override fun destroy() {
        System.exit(0)
    }

    /** Reads a stream in the background and keeps at most [MAX_STREAM_BYTES]. */
    private class StreamDrain(private val input: InputStream) : Thread() {
        private val buffer = ByteArrayOutputStream()

        @Volatile
        private var value = ""
        var truncated = false
            private set

        init {
            isDaemon = true
        }

        override fun run() {
            val chunk = ByteArray(8192)
            try {
                while (true) {
                    val read = input.read(chunk)
                    if (read < 0) break
                    val room = MAX_STREAM_BYTES - buffer.size()
                    if (room > 0) buffer.write(chunk, 0, minOf(read, room))
                    if (read > room) truncated = true
                }
            } catch (_: Exception) {
                // Stream closed after a timeout kill.
            } finally {
                value = buffer.toString(Charsets.UTF_8.name())
            }
        }

        fun output(): String = value
    }

    private companion object {
        const val MIN_TIMEOUT_MS = 100
        const val MAX_TIMEOUT_MS = 120_000
        const val READER_GRACE_MS = 500L
        const val MAX_STREAM_BYTES = 64 * 1024
    }
}
