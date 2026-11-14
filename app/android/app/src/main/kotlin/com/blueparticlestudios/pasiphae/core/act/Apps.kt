package com.blueparticlestudios.pasiphae.core.act

import android.content.Intent
import android.content.pm.PackageManager
import com.blueparticlestudios.pasiphae.core.PasiphaeService
import com.blueparticlestudios.pasiphae.core.StepError
import com.blueparticlestudios.pasiphae.core.norm

/** Turns "WhatsApp", "settings" or "com.whatsapp" into a launchable package. */
object Apps {

    data class App(val label: String, val pkg: String)

    fun launchable(svc: PasiphaeService): List<App> = launchableFrom(svc.packageManager)

    fun launchableFrom(pm: PackageManager): List<App> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val found = if (android.os.Build.VERSION.SDK_INT >= 33) {
            pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION") pm.queryIntentActivities(intent, 0)
        }
        return found
            .map { App(it.loadLabel(pm).toString(), it.activityInfo.packageName) }
            .distinctBy { it.pkg }
    }

    fun resolve(svc: PasiphaeService, query: String): String {
        val q = query.trim()
        if (q.contains('.') && svc.packageManager.getLaunchIntentForPackage(q) != null) return q

        val apps = launchable(svc)
        val n = norm(q)
        val exact = apps.filter { norm(it.label) == n }
        val starts = apps.filter { norm(it.label).startsWith(n) }
        val contains = apps.filter { norm(it.label).contains(n) }
        val pool = exact.ifEmpty { starts.ifEmpty { contains } }
        return when (pool.size) {
            0 -> throw StepError("APP_NOT_FOUND", "No installed app matches \"$q\"")
            1 -> pool[0].pkg
            else -> throw StepError(
                "AMBIGUOUS",
                "Several apps match \"$q\": " + pool.take(6).joinToString { "${it.label} (${it.pkg})" } + ". Use the package name.",
            )
        }
    }
}
