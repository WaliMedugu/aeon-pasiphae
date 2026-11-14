package com.blueparticlestudios.pasiphae.core.store

import android.content.Context
import org.json.JSONObject

/** How much Claude may do in an app. Enforced on the phone, whatever the relay or Claude ask for. */
enum class Trust(val id: String) {
    /** Act and send freely (still paced, rate-limited and duplicate-guarded). */
    TRUSTED("trusted"),
    /** Act freely; every send/post/delete needs your approval on the phone. */
    ASK("ask"),
    /** Look and scroll only. */
    READ_ONLY("read_only"),
    /** Invisible to Claude. */
    BLOCKED("blocked");

    companion object {
        fun of(id: String?): Trust? = entries.firstOrNull { it.id == id }
    }
}

class Config(context: Context) {
    private val prefs = context.getSharedPreferences("pasiphae", Context.MODE_PRIVATE)

    var relayUrl: String?
        get() = prefs.getString("relay_url", null)
        set(v) = prefs.edit().putString("relay_url", v).apply()

    /** The account this phone is paired to ("owner" when self-hosted). Routes the phone's line to its hub. */
    var userId: String?
        get() = prefs.getString("user_id", null)
        set(v) = prefs.edit().putString("user_id", v).apply()

    var paused: Boolean
        get() = prefs.getBoolean("paused", false)
        set(v) = prefs.edit().putBoolean("paused", v).apply()

    /** Level for apps you haven't set. ASK keeps every send behind an approval until you decide. */
    var defaultTrust: Trust
        get() = Trust.of(prefs.getString("default_trust", null)) ?: Trust.ASK
        set(v) = prefs.edit().putString("default_trust", v.id).apply()

    /** USB / wireless-ADB control for development (`adb forward`). */
    var devLinkEnabled: Boolean
        get() = prefs.getBoolean("dev_link", true)
        set(v) = prefs.edit().putBoolean("dev_link", v).apply()

    @Synchronized
    fun trustOverrides(): Map<String, Trust> {
        val o = JSONObject(prefs.getString("trust", "{}") ?: "{}")
        return o.keys().asSequence().mapNotNull { k -> Trust.of(o.optString(k))?.let { k to it } }.toMap()
    }

    @Synchronized
    fun setTrust(pkg: String, trust: Trust?) {
        val o = JSONObject(prefs.getString("trust", "{}") ?: "{}")
        if (trust == null) o.remove(pkg) else o.put(pkg, trust.id)
        prefs.edit().putString("trust", o.toString()).apply()
    }
}
