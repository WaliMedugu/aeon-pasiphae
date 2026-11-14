package com.blueparticlestudios.pasiphae.core.link

import android.net.LocalServerSocket
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Process
import android.util.Log
import kotlinx.coroutines.runBlocking
import java.io.IOException
import kotlin.concurrent.thread

/**
 * Phase 0 link: drive the phone from your PC over USB/wireless ADB, no cloud.
 *
 *   adb forward tcp:7333 localabstract:pasiphae
 *
 * Security: an abstract socket is reachable by any app on the phone, so every
 * connection is checked by the kernel-reported uid of the peer. Only the ADB
 * shell (uid 2000), root, and Pasiphae itself are accepted. Debug builds only.
 */
class DevLink(private val dispatcher: Dispatcher) {

    @Volatile var running = false
        private set
    private var server: LocalServerSocket? = null

    fun start() {
        val s = try {
            LocalServerSocket(SOCKET_NAME)
        } catch (e: IOException) {
            Log.w(TAG, "dev link unavailable: ${e.message}")
            return
        }
        server = s
        running = true
        thread(name = "pasiphae-devlink", isDaemon = true) {
            while (running) {
                val client = try { s.accept() } catch (e: IOException) { break }
                if (!running) { client.close(); break }
                val uid = try { client.peerCredentials.uid } catch (e: IOException) { -1 }
                if (uid !in allowedUids()) {
                    Log.w(TAG, "rejected dev link client uid=$uid")
                    client.close()
                    continue
                }
                thread(name = "pasiphae-devlink-client", isDaemon = true) { serve(client) }
            }
        }
        Log.i(TAG, "dev link listening on localabstract:$SOCKET_NAME")
    }

    private fun serve(client: LocalSocket) = client.use { c ->
        val reader = c.inputStream.bufferedReader(Charsets.UTF_8)
        val writer = c.outputStream.bufferedWriter(Charsets.UTF_8)
        try {
            while (running) {
                val line = reader.readLine() ?: break
                if (line.isBlank()) continue
                val response = runBlocking { dispatcher.handle(line, source = "usb") }
                writer.write(response)
                writer.newLine()
                writer.flush()
            }
        } catch (e: IOException) {
            Log.d(TAG, "dev link client left: ${e.message}")
        }
    }

    fun stop() {
        running = false
        // accept() doesn't wake up on close() on many Android versions; poke it.
        try { LocalSocket().use { it.connect(LocalSocketAddress(SOCKET_NAME)) } } catch (_: IOException) {}
        try { server?.close() } catch (_: IOException) {}
        server = null
    }

    private fun allowedUids() = setOf(SHELL_UID, ROOT_UID, Process.myUid())

    companion object {
        const val SOCKET_NAME = "pasiphae"
        private const val TAG = "Pasiphae"
        private const val SHELL_UID = 2000
        private const val ROOT_UID = 0
    }
}
