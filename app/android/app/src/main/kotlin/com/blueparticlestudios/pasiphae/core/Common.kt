package com.blueparticlestudios.pasiphae.core

import android.os.SystemClock
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull

/**
 * A failure Claude can act on. [code] is stable and machine-readable
 * (NOT_FOUND, AMBIGUOUS, STALE_REF…); [message] says what to do next.
 */
class StepError(val code: String, message: String) : Exception(message)

internal fun now(): Long = SystemClock.uptimeMillis()

// Small JSON accessors so tool handlers read like the protocol, not like parsing code.
internal fun JsonObject.str(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
internal fun JsonObject.int(key: String): Int? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
internal fun JsonObject.num(key: String): Double? = (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull
internal fun JsonObject.bool(key: String): Boolean? = (this[key] as? JsonPrimitive)?.booleanOrNull
internal fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject
internal fun JsonElement.asText(): String? = (this as? JsonPrimitive)?.contentOrNull

/** Lowercase, collapse whitespace. Used for every text match so "Send " == "send". */
internal fun norm(s: String): String = s.lowercase().replace(Regex("\\s+"), " ").trim()
