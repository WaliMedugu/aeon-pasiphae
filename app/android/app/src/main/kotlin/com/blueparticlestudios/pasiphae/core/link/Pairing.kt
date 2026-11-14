package com.blueparticlestudios.pasiphae.core.link

import android.net.Uri
import com.blueparticlestudios.pasiphae.core.Core
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/**
 * Pairs this phone with a relay: proves you hold the relay's pairing token and
 * registers this phone's Keystore public key. After that the phone signs in by
 * itself on every connect; the token isn't stored on the phone.
 */
object Pairing {

    /** A parsed `pasiphae://pair?relay=…&token=…` link (from `npm run setup`). */
    data class Link(val relayUrl: String, val token: String)

    fun parseLink(uri: Uri?): Link? {
        if (uri == null || uri.scheme != "pasiphae" || uri.host != "pair") return null
        val relay = uri.getQueryParameter("relay") ?: return null
        val token = uri.getQueryParameter("token") ?: return null
        return Link(normalize(relay), token)
    }

    fun normalize(url: String): String {
        var u = url.trim().trimEnd('/')
        if (!u.startsWith("http://") && !u.startsWith("https://")) u = "https://$u"
        return u
    }

    /** @return null on success, or a message saying what went wrong. */
    suspend fun pair(relayUrl: String, token: String): String? = withContext(Dispatchers.IO) {
        val url = normalize(relayUrl)
        val parsed = Uri.parse(url)
        val host = parsed.host ?: return@withContext "That doesn't look like a web address."
        val local = host == "localhost" || host == "127.0.0.1" || host == "10.0.2.2" || host.endsWith(".local")
        if (parsed.scheme != "https" && !local) return@withContext "The relay address must start with https://"

        DeviceKey.reset() // fresh identity per pairing
        val body = JSONObject()
            .put("token", token.trim())
            .put("public_key", DeviceKey.publicKeyB64())
            .put("name", RelayLink.deviceName())
            .toString()
            .toRequestBody("application/json".toMediaType())
        val http = OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build()
        try {
            http.newCall(Request.Builder().url("$url/device/pair").post(body).build()).execute().use { res ->
                val text = res.body?.string().orEmpty()
                if (!res.isSuccessful) {
                    return@withContext try { JSONObject(text).optString("error", "Pairing failed (${res.code})") } catch (e: Exception) { "Pairing failed (${res.code})" }
                }
            }
        } catch (e: Exception) {
            return@withContext "Couldn't reach the relay: ${e.message}"
        }
        Core.config.relayUrl = url
        Core.config.userId = "owner"
        Core.link?.restart()
        null
    }

    /**
     * Hosted mode: pair with the signed-in Pasiphae account. The app hands over its
     * session token once; the relay links this phone's Keystore key to the account.
     * @return null on success, or what went wrong.
     */
    suspend fun pairWithAccount(relayUrl: String, accessToken: String): String? = withContext(Dispatchers.IO) {
        val url = normalize(relayUrl)
        DeviceKey.reset()
        val body = JSONObject()
            .put("public_key", DeviceKey.publicKeyB64())
            .put("name", RelayLink.deviceName())
            .toString()
            .toRequestBody("application/json".toMediaType())
        val http = OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build()
        val userId = try {
            http.newCall(
                Request.Builder().url("$url/device/pair").header("Authorization", "Bearer $accessToken").post(body).build(),
            ).execute().use { res ->
                val text = res.body?.string().orEmpty()
                val json = try { JSONObject(text) } catch (e: Exception) { JSONObject() }
                if (!res.isSuccessful) return@withContext json.optString("error", "Couldn't link this phone (${res.code})")
                json.optString("user_id").ifEmpty { return@withContext "The server didn't confirm the account." }
            }
        } catch (e: Exception) {
            return@withContext "Couldn't reach Pasiphae: ${e.message}"
        }
        Core.config.relayUrl = url
        Core.config.userId = userId
        Core.link?.restart()
        null
    }

    fun unpair() {
        Core.config.userId = null
        Core.config.relayUrl = null
        Core.link?.stop()
        DeviceKey.reset()
    }
}
