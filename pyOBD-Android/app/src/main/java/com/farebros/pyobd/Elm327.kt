package com.farebros.pyobd

import java.io.Closeable
import java.io.IOException
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.Locale
import java.util.concurrent.TimeUnit

internal enum class Sensor(
    val pid: Int,
    val title: String,
    val unit: String,
    val bytes: Int,
    val decode: (List<Int>) -> Double,
) {
    RPM(0x0C, "Engine speed", "rpm", 2, { (it[0] * 256 + it[1]) / 4.0 }),
    SPEED(0x0D, "Vehicle speed", "km/h", 1, { it[0].toDouble() }),
    COOLANT(0x05, "Coolant temperature", "°C", 1, { it[0] - 40.0 }),
    LOAD(0x04, "Engine load", "%", 1, { it[0] * 100.0 / 255 }),
    THROTTLE(0x11, "Throttle position", "%", 1, { it[0] * 100.0 / 255 });

    val code: String get() = "%02X".format(Locale.ROOT, pid)
}

/** Single-worker ELM327 session. Only adapter setup and OBD Mode 01 reads are sent. */
internal class Elm327(private val socket: Socket) : Closeable {
    private val input = socket.getInputStream().buffered()
    private val output = socket.getOutputStream()

    fun discoverSensors(): Set<Sensor> {
        val reset = exchange("ATZ")
        if (!reset.contains("ELM", ignoreCase = true) && !reset.contains("OBD", ignoreCase = true)) {
            throw IOException("The adapter didn’t respond as an ELM327 device.")
        }
        for (command in listOf("ATE0", "ATL0", "ATH0", "ATSP0")) {
            if (exchange(command).lineSequence().none { it.trim().equals("OK", true) }) {
                throw IOException("The adapter couldn’t complete setup.")
            }
        }
        val supported = payload("0100", "4100", 4)
            ?: throw IOException("The adapter is online, but the vehicle didn’t answer. Check the ignition.")
        return Sensor.entries.filterTo(mutableSetOf()) {
            val bit = it.pid - 1
            (supported[bit / 8] and (0x80 shr (bit % 8))) != 0
        }
    }

    fun read(sensor: Sensor): Double? =
        payload("01" + sensor.code, "41" + sensor.code, sensor.bytes)?.let(sensor.decode)

    private fun payload(command: String, prefix: String, bytes: Int): List<Int>? =
        exchange(command).lineSequence().mapNotNull { raw ->
            val line = raw.trim().uppercase(Locale.ROOT).removePrefix("SEARCHING...")
                .filterNot { it.isWhitespace() }
            if (!line.startsWith(prefix) || line.length < prefix.length + 2 * bytes) {
                return@mapNotNull null
            }
            line.substring(prefix.length, prefix.length + 2 * bytes)
                .chunked(2).map { it.toIntOrNull(16) ?: return@mapNotNull null }
        }.firstOrNull()

    private fun exchange(command: String): String {
        output.write((command + "\r").toByteArray(Charsets.US_ASCII))
        output.flush()
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(8)
        val response = StringBuilder()
        while (response.length < 4096) {
            val remaining = deadline - System.nanoTime()
            if (remaining <= 0) throw SocketTimeoutException("The adapter stopped responding.")
            socket.soTimeout = TimeUnit.NANOSECONDS.toMillis(remaining).coerceAtLeast(1).toInt()
            val byte = input.read()
            if (byte == -1) throw IOException("The adapter closed the connection.")
            if (byte == '>'.code) return response.toString()
            response.append(byte.toChar())
        }
        throw IOException("The adapter sent an unexpectedly long response.")
    }

    override fun close() = socket.close()
}
