package app.thisdog.data

import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** Die Schnittstelle unter thisdog.app/api – dieselben Aufrufe wie Api.swift. Angemeldet wird über das Sitzungs-Cookie. */
class Api(private val base: String = "https://thisdog.app/api/", private val cookies: CookieStore = CookieStore.Memory()) {
    sealed class Failure(msg: String) : Exception(msg) {
        object NotSignedIn : Failure("not_signed_in")
        object Offline : Failure("offline")
        /** `body`: die ganze Antwort, etwa `from` bei `not_started`. */
        class Server(val code: String, val body: kotlinx.serialization.json.JsonObject? = null) : Failure(code)
    }

    /** Wo das Sitzungs-Cookie liegt (auf dem Gerät in den Einstellungen, im Test im Speicher). */
    interface CookieStore {
        fun load(): List<Cookie>
        fun save(c: List<Cookie>)
        class Memory : CookieStore { private var c = listOf<Cookie>(); override fun load() = c; override fun save(c: List<Cookie>) { this.c = c } }
    }

    companion object { const val SESSION = "stella_session" }

    private val client = OkHttpClient.Builder()
        .cookieJar(object : CookieJar {
            override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
                val keep = this@Api.cookies.load().filterNot { old -> cookies.any { it.name == old.name } } + cookies
                this@Api.cookies.save(keep.filter { it.expiresAt > System.currentTimeMillis() })
            }
            override fun loadForRequest(url: HttpUrl) = this@Api.cookies.load().filter { it.matches(url) }
        })
        .callTimeout(java.time.Duration.ofSeconds(20))
        .build()

    /**
     * Der Wert des Sitzungs-Cookies, das die nächste Anfrage mitschickt (null: keins). Abseits des Hauptfadens: Der
     * erste Zugriff liest die Sicherung (Block Store) und wartet darauf.
     */
    suspend fun session(): String? = withContext(Dispatchers.IO) { currentSession() }
    private fun currentSession() = cookies.load().firstOrNull { it.name == SESSION && it.expiresAt > System.currentTimeMillis() }?.value

    /**
     * Die Sitzung wegwerfen – mit ihr verschwindet auch die Sicherung (BackedCookieStore). `only`: nur, wenn es noch
     * dieselbe ist. Ein „nicht angemeldet“ zu einer Anfrage ohne oder mit älterem Cookie darf eine inzwischen neu
     * gesetzte Sitzung (Konto für das Gerät beim Einlösen einer Einladung) nicht treffen.
     */
    suspend fun forgetSession(only: String? = null) = withContext(Dispatchers.IO) { dropSession(only) }
    private fun dropSession(only: String?) {
        val all = cookies.load()
        val s = all.firstOrNull { it.name == SESSION } ?: return
        if (only != null && s.value != only) return
        cookies.save(all.filterNot { it.name == SESSION })
    }

    suspend fun get(path: String, query: Map<String, String> = emptyMap()): JsonElement = send(path, query, null)

    /** Ein Bild mit weiteren Feldern als multipart/form-data (Fotos von Orten). */
    suspend fun upload(path: String, query: Map<String, String>, fields: Map<String, String>, file: String, jpeg: ByteArray): JsonElement = withContext(Dispatchers.IO) {
        val form = okhttp3.MultipartBody.Builder().setType(okhttp3.MultipartBody.FORM).apply {
            fields.forEach { (k, v) -> addFormDataPart(k, v) }
            addFormDataPart(file, "foto.jpg", jpeg.toRequestBody("image/jpeg".toMediaType()))
        }.build()
        val url = (base + path).toHttpUrl().newBuilder().apply { query.forEach { (k, v) -> addQueryParameter(k, v) } }.build()
        val sent = currentSession()
        val response = try { client.newBuilder().callTimeout(java.time.Duration.ofSeconds(60)).build().newCall(Request.Builder().url(url).post(form).build()).execute() } catch (e: IOException) { throw Failure.Offline }
        response.use { r ->
            val text = r.body.string()
            if (r.code == 401) { sent?.let(::dropSession); throw Failure.NotSignedIn }
            if (r.code !in 200..299) throw Failure.Server(runCatching { ThisDogJson.parseToJsonElement(text).jsonObject["error"]?.jsonPrimitive?.content }.getOrNull() ?: "status_${r.code}")
            ThisDogJson.parseToJsonElement(text)
        }
    }

    /** Ein Bild laden (Fotos von Orten), mit der Sitzung – eigene, noch nicht freigegebene Fotos brauchen sie. */
    suspend fun bytes(url: String): ByteArray? = withContext(Dispatchers.IO) {
        runCatching { client.newCall(Request.Builder().url(url).build()).execute().use { if (it.isSuccessful) it.body.bytes() else null } }.getOrNull()
    }

    suspend fun <B> post(path: String, query: Map<String, String> = emptyMap(), body: B, serializer: KSerializer<B>): JsonElement =
        send(path, query, ThisDogJson.encodeToString(serializer, body))

    suspend fun post(path: String, query: Map<String, String> = emptyMap(), body: JsonElement): JsonElement =
        send(path, query, ThisDogJson.encodeToString(JsonElement.serializer(), body))

    private suspend fun send(path: String, query: Map<String, String>, body: String?): JsonElement = withContext(Dispatchers.IO) {
        val url = (base + path).toHttpUrl().newBuilder().apply { query.toSortedMap().forEach { (k, v) -> addQueryParameter(k, v) } }.build()
        val req = Request.Builder().url(url).apply {
            if (body != null) post(body.toRequestBody("application/json".toMediaType()))
        }.build()
        val sent = currentSession()
        val response = try { client.newCall(req).execute() } catch (e: IOException) { throw Failure.Offline }
        response.use { r ->
            val text = r.body.string()
            // Der Server kennt die mitgeschickte Sitzung nicht mehr: Sie ist dort tot, auch die Sicherung hilft nicht mehr.
            if (r.code == 401) { sent?.let(::dropSession); throw Failure.NotSignedIn }
            if (r.code !in 200..299) {
                val obj = runCatching { ThisDogJson.parseToJsonElement(text).jsonObject }.getOrNull()
                val code = runCatching { obj?.get("error")?.jsonPrimitive?.content }.getOrNull()
                throw Failure.Server(code ?: "status_${r.code}", obj)
            }
            ThisDogJson.parseToJsonElement(text)
        }
    }
}

// MARK: Antworten

@Serializable data class Me(val signedIn: Boolean, val email: String? = null)
/**
 * Ein Mitglied im Rudel. `role`: „owner“ (Besitzer:in) oder „sitter“ (Hundesitter:in); ältere Server kennen keine Rollen,
 * dann Besitzer:in. `notifyAllowed` legen Besitzer:innen fest, `notifyWanted` das Mitglied selbst.
 */
@Serializable data class Member(
    val id: Int, val name: String, val joinedAt: Int,
    val role: String? = null,
    val notifyAllowed: List<String>? = null,
    val notifyWanted: List<String>? = null,
    /** Betreuungszeitraum von Hundesitter:innen („JJJJ-MM-TT“ oder null = offen). Ältere Server: keiner. */
    val from: String? = null,
    val until: String? = null,
    /** Zuletzt aktiv (Sekunden seit 1970, auf 15 Minuten genau); null: nie. Ältere Server: null. */
    val lastSeenAt: Long? = null,
) {
    val isOwner: Boolean get() = role != "sitter"
    val fromDay get() = app.thisdog.model.Day.parse(from)
    val untilDay get() = app.thisdog.model.Day.parse(until)
    val hasSpan get() = fromDay != null || untilDay != null
    val roleLabel: String get() = if (isOwner) app.thisdog.i18n.L.t("Besitzer:in") else app.thisdog.i18n.L.t("Hundesitter:in")
    /** Was es tatsächlich bekommt: erlaubt und gewollt. */
    val notifies: List<NotifyKind> get() = NotifyKind.entries.filter { (notifyAllowed ?: emptyList()).contains(it.key) && (notifyWanted ?: emptyList()).contains(it.key) }
}

/** Wofür es sichtbare Mitteilungen gibt (wie NOTIFY_KINDS auf dem Server). */
enum class NotifyKind(val key: String) {
    TERMINE("termine"), GESUNDHEIT("gesundheit"), TAGEBUCH("tagebuch"), NOTFALL("notfall"), ALLTAG("alltag"), BERICHT("bericht");

    val title: String get() = when (this) {
        TERMINE -> app.thisdog.i18n.L.t("Termine")
        GESUNDHEIT -> app.thisdog.i18n.L.t("Gesundheit")
        TAGEBUCH -> app.thisdog.i18n.L.t("Tagebuch")
        NOTFALL -> app.thisdog.i18n.L.t("Notfall")
        ALLTAG -> app.thisdog.i18n.L.t("Alltag")
        BERICHT -> app.thisdog.i18n.L.t("Berichte")
    }
    val detail: String get() = when (this) {
        TERMINE -> app.thisdog.i18n.L.t("Ein Termin wird eingetragen, geändert oder gelöscht.")
        GESUNDHEIT -> app.thisdog.i18n.L.t("Impfung, Entwurmung, Medikament oder Gewicht.")
        TAGEBUCH -> app.thisdog.i18n.L.t("Ein neuer Eintrag im Gesundheitstagebuch.")
        NOTFALL -> app.thisdog.i18n.L.t("Jemand öffnet den Notfallpass, oder der Hund ist entlaufen.")
        ALLTAG -> app.thisdog.i18n.L.t("Eine Runde, Füttern oder ein Medikament.")
        BERICHT -> app.thisdog.i18n.L.t("Ein Bericht mit Text oder Foto.")
    }
    companion object { val keys: List<String> get() = entries.map { it.key } }
}
/**
 * `openInvites`: wie viele Einladungslinks noch gelten (nur für Besitzer:innen von Belang; ältere Server: 0).
 * `sitterScope`: was Hundesitter:innen sehen – „all“ oder „limited“ (ohne Tagebuch, Gewicht, Impfungen, Entwurmung,
 * Dokumente und Läufigkeit); ältere Server: alles.
 */
@Serializable data class Pack(val id: Int, val members: List<Member>, val sealed: Boolean? = null, val openInvites: Int = 0, val sitterScope: String? = null,
                              /** Keine Besitzer:innen mehr im Rudel (der letzte ist gegangen, ohne es zu übertragen). Ältere Server: false. */
                              val ownerless: Boolean = false) {
    val limitsSitters get() = sitterScope == "limited"
    /** Besitzer:innen im Rudel. */
    val owners get() = members.filter { it.isOwner }
}
/** Ein Rudel, dessen Betreuung noch nicht begonnen hat: Mitglied, aber noch ohne Zugriff (`not_started`). */
@Serializable data class UpcomingPack(val id: Int, val role: String? = null, val from: String? = null, val until: String? = null)
@Serializable data class PackList(val me: Int, val packs: List<Pack>, val upcoming: List<UpcomingPack> = emptyList())
/** Was eine Einladung verspricht, bevor man beitritt (`peek`). */
@Serializable data class InvitePreview(val pack: Int, val role: String = "owner", val from: String? = null, val until: String? = null,
                                       val invitedBy: String? = null, val members: Int = 0, val expiresAt: Double? = null, val already: Boolean = false)
/** `secret`: das Geheimnis G des kurzen Links – nur hier auf dem Gerät, der Server bekommt es nie. */
@Serializable data class Invite(val url: String, val expiresAt: Double, @kotlinx.serialization.Transient val secret: String? = null)
/**
 * `role`: als was man beigetreten ist (ältere Server schicken sie nicht). `sealedKey`: bei kurzen Links der
 * Rudel-Schlüssel, eingehüllt mit dem Schlüssel aus G (InviteSecret); bei alten Links null.
 */
@Serializable data class JoinResult(val pack: Int, val already: Boolean = false, val role: String? = null, val sealedKey: String? = null,
                                   /** Die Betreuung beginnt erst an diesem Tag; bis dahin kein Abgleich. */
                                   val startsOn: String? = null)
/**
 * `more`: Die Seite war voll (5000 Datensätze), mit `since = rev` kommt der Rest. Ältere Server: false. `refused`: Der
 * Server hat Datensätze abgelehnt (Hundesitter:in, zu viele Versorgungs-Einträge heute) – als Anzahl (so schickt es
 * sync.php), Liste oder Wahrheitswert; die Antwort enthält dann den Stand des Servers (Grabsteine). Ältere Server: fehlt.
 */
@Serializable data class SyncResponse(val pack: Int? = null, val rev: Int, val records: List<SyncRecord>, val more: Boolean = false,
                                      val refused: kotlinx.serialization.json.JsonElement? = null,
                                      /** Was der Server nicht gespeichert hat, mit Grund (`stale`, `limit`, `too_large`, `quota` …). */
                                      val rejected: List<Rejected> = emptyList(),
                                      /** Datensätze, deren Zeitstempel der Server gekappt hat (Uhr des Geräts ging vor). */
                                      val adjusted: List<Adjusted> = emptyList()) {
    @Serializable data class Rejected(val kind: String, val id: String, val reason: String = "")
    @Serializable data class Adjusted(val kind: String, val id: String, val updatedAt: Double)
    companion object {
        fun isRefused(e: kotlinx.serialization.json.JsonElement?): Boolean = when (e) {
            null, kotlinx.serialization.json.JsonNull -> false
            is kotlinx.serialization.json.JsonArray -> e.isNotEmpty()
            is kotlinx.serialization.json.JsonObject -> e.isNotEmpty()
            is kotlinx.serialization.json.JsonPrimitive -> e.content.let { it.isNotEmpty() && it != "false" && it != "0" }
        }
    }
}
