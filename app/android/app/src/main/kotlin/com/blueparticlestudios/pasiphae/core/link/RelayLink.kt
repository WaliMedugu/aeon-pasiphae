package com.blueparticlestudios.pasiphae.core.link

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.util.Log
import com.blueparticlestudios.pasiphae.core.Core
import com.blueparticlestudios.pasiphae.core.safety.Approvals
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.random.Random

/**
 * The phone's line to the relay. The phone always dials out (works behind
 * carrier NAT), proves who it is with its Keystore key, then serves Claude's
 * tool calls through the same Dispatcher the USB dev link uses.
 */
class RelayLink(private val context: Context, private val dispatcher: Dispatcher) {

    enum class State { UNPAIRED, CONNECTING, ONLINE, OFFLINE }

    @Volatile var state: State = State.OFFLINE
        private set
    @Volatile var lastError: String? = null
        private set
    @Volatile var onlineSince: Long = 0
        private set

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val http = OkHttpClient.Builder()
        .pingInterval(20, TimeUnit.SECONDS) // keeps NATs open; detects dead links
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .build()
    private var socket: WebSocket? = null
    private var reconnectJob: Job? = null
    private var attempt = 0
    @Volatile private var stopped = true
    private val requests = ConcurrentHashMap<String, CompletableDeferred<JsonObject>>()

    /** Tool calls being served right now, so Stop can cut them off. */
    private val calls = ConcurrentHashMap.newKeySet<Job>()

    /** Stop: every call in flight is cancelled; each answers STOPPED (see [serve]). */
    fun cancelCalls() {
        for (j in calls) j.cancel()
    }

    private val netCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            // Network came back: don't wait for the backoff timer.
            if (!stopped && state != State.ONLINE) reconnectSoon(0)
        }
    }

    fun start() {
        if (Core.config.relayUrl == null) {
            state = State.UNPAIRED
            return
        }
        if (!stopped) return
        stopped = false
        try {
            context.getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(netCallback)
        } catch (e: Exception) {
            Log.w(TAG, "network callback: ${e.message}")
        }
        connect()
    }

    fun stop() {
        stopped = true
        reconnectJob?.cancel()
        socket?.close(1000, "stopping")
        socket = null
        state = if (Core.config.relayUrl == null) State.UNPAIRED else State.OFFLINE
        try {
            context.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(netCallback)
        } catch (_: Exception) {
        }
    }

    fun shutdown() {
        stop()
        scope.cancel()
    }

    fun restart() {
        stop()
        attempt = 0
        start()
    }

    private fun connect() {
        val base = Core.config.relayUrl ?: run { state = State.UNPAIRED; return }
        state = State.CONNECTING
        val uid = Core.config.userId?.let { "?uid=" + java.net.URLEncoder.encode(it, "UTF-8") } ?: ""
        val wsUrl = base.trimEnd('/').replaceFirst("https://", "wss://").replaceFirst("http://", "ws://") + "/phone" + uid
        socket = http.newWebSocket(Request.Builder().url(wsUrl).build(), Listener())
    }

    private fun reconnectSoon(delayMs: Long? = null) {
        if (stopped) return
        reconnectJob?.cancel()
        val wait = delayMs ?: (minOf(30_000L, 1_000L shl minOf(attempt, 5)) + Random.nextLong(500))
        attempt++
        reconnectJob = scope.launch {
            delay(wait)
            if (!stopped && state != State.ONLINE) connect()
        }
    }

    private inner class Listener : WebSocketListener() {
        override fun onMessage(webSocket: WebSocket, text: String) {
            if (webSocket !== socket) return
            val msg = try { Json.parseToJsonElement(text) as JsonObject } catch (e: Exception) { return }
            when (msg.str("type")) {
                "challenge" -> {
                    val nonce = msg.str("nonce") ?: return
                    webSocket.send(buildJsonObject { put("type", "auth"); put("sig", DeviceKey.sign(nonce)) }.toString())
                }
                "ready" -> {
                    state = State.ONLINE
                    onlineSince = System.currentTimeMillis()
                    lastError = null
                    attempt = 0
                    Log.i(TAG, "relay online")
                    // Deliver answers given while we were reconnecting.
                    while (true) webSocket.send(Core.outbox.poll() ?: break)
                }
                "call" -> {
                    val job = scope.launch(start = kotlinx.coroutines.CoroutineStart.LAZY) { serve(webSocket, msg) }
                    calls += job
                    job.invokeOnCompletion { calls -= job }
                    job.start()
                }
                // Stop pressed elsewhere (the PC app, another screen): halt here too.
                "halt" -> Core.halt(hold = false)
                "approval" -> {
                    val id = msg.str("id") ?: return
                    val client = msg.str("client") ?: "An app"
                    val host = msg.str("redirect_host") ?: ""
                    if (Core.approvals.get(id) != null) return
                    val created = (msg["created_at"] as? JsonPrimitive)?.content?.toLongOrNull()
                    val code = msg.str("code")
                    Core.approvals.request(
                        // A question from your PC ("let Pasiphae click Send?") is an action, not a sign-in.
                        kind = if (msg.str("kind") == "action") Approvals.Kind.ACTION else Approvals.Kind.SIGN_IN,
                        // The relay words "link this computer" itself; sign-ins use ours.
                        title = msg.str("title") ?: "Allow $client to use this phone?",
                        detail = msg.str("detail") ?: (
                            (if (code != null) "Number on the sign-in page: $code. Only approve if it matches.\n\n" else "") +
                                "$client ($host) wants to see your screen and act on your phone through Pasiphae. " +
                                "Only approve if you just started connecting it."
                            ),
                        id = id,
                        createdAt = created ?: System.currentTimeMillis(),
                    ) { approved ->
                        // Not `socket`: by now this link may be gone and replaced.
                        Core.sendToRelay(buildJsonObject { put("type", "approval_result"); put("id", id); put("approved", approved) }.toString())
                        Core.audit.add(org.json.JSONObject().put("src", "relay").put("op", if (msg.str("kind") == "action") "pc_ok" else "sign_in").put("app", client).put("ok", approved))
                    }
                }
                // The server finished an assistant run after the app went away.
                "assistant_reply" -> msg.str("text")?.let { com.blueparticlestudios.pasiphae.core.notify.ReplyNotifier.show(context, it) }
                "grants", "revoked" -> msg.str("req")?.let { requests.remove(it)?.complete(msg) }
            }
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(code, reason)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = lost(webSocket, code, reason)

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) =
            lost(webSocket, response?.code ?: -1, t.message ?: t.javaClass.simpleName)
    }

    private fun lost(webSocket: WebSocket, code: Int, reason: String) {
        if (webSocket !== socket) return
        socket = null
        state = State.OFFLINE
        lastError = when (code) {
            4001 -> "The relay didn't recognize this phone. Pair again."
            4002 -> "Another phone was paired with this relay."
            403 -> "This relay has no phone paired. Pair again."
            else -> reason.ifBlank { "Disconnected ($code)" }
        }
        Log.w(TAG, "relay link lost: $code $reason")
        when (code) {
            4002 -> Unit // replaced by a new pairing: stay down until re-paired
            4001, 403 -> reconnectSoon(60_000)
            else -> reconnectSoon()
        }
    }

    private suspend fun serve(ws: WebSocket, msg: JsonObject) {
        val id = msg["id"] ?: return
        val call = buildJsonObject {
            put("id", id)
            put("tool", msg["tool"] ?: JsonPrimitive("?"))
            put("args", msg["args"] ?: JsonObject(emptyMap()))
        }
        val body = try {
            Json.parseToJsonElement(dispatcher.handle(call.toString(), source = "relay"))
        } catch (e: kotlinx.coroutines.CancellationException) {
            // Stopped mid-call: answer at once, so the server isn't left waiting on it.
            ws.send(buildJsonObject {
                put("type", "result"); put("id", id)
                put("body", buildJsonObject {
                    put("id", id); put("ok", false)
                    put("error", buildJsonObject { put("code", "STOPPED"); put("message", Dispatcher.STOPPED_MESSAGE) })
                })
            }.toString())
            throw e
        }
        ws.send(buildJsonObject { put("type", "result"); put("id", id); put("body", body) }.toString())
    }

    /** Sends if online; false means the caller should queue it. */
    fun trySend(message: String): Boolean {
        val ws = socket ?: return false
        return state == State.ONLINE && ws.send(message)
    }

    /** Connected Claude clients (OAuth grants), straight from the relay. */
    suspend fun grants(): JsonArray {
        val reply = ask(buildJsonObject { put("type", "grants") })
        return reply["grants"] as? JsonArray ?: JsonArray(emptyList())
    }

    suspend fun revoke(grantId: String) {
        ask(buildJsonObject { put("type", "revoke"); put("grant_id", grantId) })
    }

    private suspend fun ask(body: JsonObject): JsonObject {
        val ws = socket?.takeIf { state == State.ONLINE } ?: throw IllegalStateException("Relay not connected")
        val req = UUID.randomUUID().toString()
        val waiter = CompletableDeferred<JsonObject>()
        requests[req] = waiter
        ws.send(JsonObject(body + ("req" to JsonPrimitive(req))).toString())
        return try {
            withTimeout(15_000) { waiter.await() }
        } finally {
            requests.remove(req)
        }
    }

    private fun JsonObject.str(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content

    companion object {
        private const val TAG = "Pasiphae"
        fun deviceName() = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
    }
}

@Suppress("unused")
private fun JsonElement.contentOrNull(): String? = (this as? JsonPrimitive)?.jsonPrimitive?.content
