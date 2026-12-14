package app.thisdog.data

import android.content.Context
import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrl

/**
 * Eine Kopie des Sitzungs-Cookies an einem Ort, der das Löschen der App übersteht (auf dem Gerät Google Block Store).
 * Ein Konto ohne E-Mail hängt allein an diesem Cookie: Ohne Kopie war es nach einer Neuinstallation weg, und die
 * nächste Einladung legte ein zweites an – derselbe Mensch stand zweimal im Rudel.
 * Hinter einer Schnittstelle, damit die Tests ohne Google-Dienste laufen.
 */
interface SessionBackup {
    /** Der gesicherte Wert (`Cookie.toString()`) oder null. Darf blockieren, wird nie auf dem Hauptfaden gerufen. */
    fun read(): String?
    fun write(value: String)
    fun clear()

    class Memory(var value: String? = null) : SessionBackup {
        override fun read() = value
        override fun write(value: String) { this.value = value }
        override fun clear() { value = null }
    }
}

/**
 * Der Cookie-Speicher mit Sicherung: Liest beim ersten Zugriff – also vor der ersten Anfrage – die Sicherung und holt
 * die Sitzung zurück, wenn der normale Speicher keine hat (Neuinstallation). Sichert jedes neue oder erneuerte
 * `stella_session` und löscht die Sicherung, sobald die Sitzung aus dem Speicher verschwindet (Abmelden, abgelaufen,
 * vom Server für tot erklärt).
 */
class BackedCookieStore(
    private val inner: Api.CookieStore,
    private val backup: SessionBackup,
    private val url: String = "https://thisdog.app/",
    private val now: () -> Long = System::currentTimeMillis,
) : Api.CookieStore {
    private var checked = false
    /** Was zuletzt in der Sicherung stand – damit nicht jede Antwort neu schreibt. */
    private var backedUp: String? = null

    @Synchronized override fun load(): List<Cookie> {
        if (!checked) { checked = true; restore() }
        return inner.load()
    }

    @Synchronized override fun save(c: List<Cookie>) {
        if (!checked) { checked = true; restore() }
        val before = inner.load().session()
        inner.save(c)
        val after = c.session()
        when {
            after != null -> keep(after)
            // Nur ein Übergang von „hatte eine Sitzung“ zu „keine“ löscht: Eine Antwort ohne Sitzung, solange noch keine
            // da war (etwa wenn Block Store beim Start nicht antwortete), darf die Sicherung nicht wegwerfen.
            before != null -> forget()
        }
    }

    private fun restore() {
        val saved = runCatching { backup.read() }.getOrNull()
        backedUp = saved
        val current = inner.load().session()
        if (current != null) {
            // Installationen von vor der Sicherung: Die laufende Sitzung einmal nachtragen.
            keep(current)
            return
        }
        val cookie = saved?.let { Cookie.parse(url.toHttpUrl(), it) } ?: return
        if (cookie.name != SESSION || cookie.expiresAt <= now()) { forget(); return }
        inner.save(inner.load().filterNot { it.name == SESSION } + cookie)
    }

    private fun keep(cookie: Cookie) {
        val value = cookie.toString()
        if (value == backedUp) return
        // Erst merken, wenn es geklappt hat: Sonst versucht es die nächste Antwort noch einmal.
        if (runCatching { backup.write(value) }.isSuccess) backedUp = value
    }

    private fun forget() {
        runCatching { backup.clear() }
        backedUp = null
    }

    private fun List<Cookie>.session() = firstOrNull { it.name == SESSION && it.expiresAt > now() }

    companion object { const val SESSION = "stella_session" }
}

/**
 * Block Store ohne Cloud-Sicherung: Die Sitzung übersteht das Löschen und Neuinstallieren der App auf diesem Telefon,
 * wandert aber nicht über die Google-Sicherung auf andere Geräte – ein Gerätekonto gehört zu diesem Gerät.
 * Ohne Google-Dienste (oder wenn sie nicht antworten) geht alles still weiter wie ohne Sicherung.
 */
class BlockStoreBackup(context: Context) : SessionBackup {
    private val client = runCatching { com.google.android.gms.auth.blockstore.Blockstore.getClient(context.applicationContext) }.getOrNull()

    override fun read(): String? {
        val c = client ?: return null
        val request = com.google.android.gms.auth.blockstore.RetrieveBytesRequest.Builder().setKeys(listOf(BackedCookieStore.SESSION)).build()
        val r = await(c.retrieveBytes(request)) ?: return null
        return r.blockstoreDataMap[BackedCookieStore.SESSION]?.bytes?.toString(Charsets.UTF_8)
    }

    override fun write(value: String) {
        val c = client ?: return
        val data = com.google.android.gms.auth.blockstore.StoreBytesData.Builder()
            .setKey(BackedCookieStore.SESSION).setBytes(value.toByteArray(Charsets.UTF_8)).setShouldBackupToCloud(false).build()
        await(c.storeBytes(data)) ?: error("Block Store nicht erreichbar")
    }

    override fun clear() {
        val c = client ?: return
        await(c.deleteBytes(com.google.android.gms.auth.blockstore.DeleteBytesRequest.Builder().setKeys(listOf(BackedCookieStore.SESSION)).build()))
    }

    /** Wartet kurz: Die erste Anfrage hängt daran. Antwortet Block Store nicht, null – dann eben ohne Sicherung. */
    private fun <T> await(task: com.google.android.gms.tasks.Task<T>): T? =
        runCatching { com.google.android.gms.tasks.Tasks.await(task, 3, java.util.concurrent.TimeUnit.SECONDS) }.getOrNull()
}

/** Die Rudel-Schlüssel in Block Store (ohne Cloud): ein Eintrag mit allen Rudeln, je Schlüssel Base64. */
class BlockStoreKeyBackup(context: Context) : PackKeyBackup {
    private val client = runCatching { com.google.android.gms.auth.blockstore.Blockstore.getClient(context.applicationContext) }.getOrNull()

    override fun read(): Map<Int, ByteArray> {
        val c = client ?: return emptyMap()
        val request = com.google.android.gms.auth.blockstore.RetrieveBytesRequest.Builder().setKeys(listOf(KEY)).build()
        val r = runCatching { com.google.android.gms.tasks.Tasks.await(c.retrieveBytes(request), 3, java.util.concurrent.TimeUnit.SECONDS) }.getOrNull() ?: return emptyMap()
        val text = r.blockstoreDataMap[KEY]?.bytes?.toString(Charsets.UTF_8) ?: return emptyMap()
        return decode(text)
    }

    override fun write(keys: Map<Int, ByteArray>) {
        val c = client ?: return
        if (keys.isEmpty()) {
            runCatching { com.google.android.gms.tasks.Tasks.await(c.deleteBytes(com.google.android.gms.auth.blockstore.DeleteBytesRequest.Builder().setKeys(listOf(KEY)).build()), 3, java.util.concurrent.TimeUnit.SECONDS) }
            return
        }
        val data = com.google.android.gms.auth.blockstore.StoreBytesData.Builder()
            .setKey(KEY).setBytes(encode(keys).toByteArray(Charsets.UTF_8)).setShouldBackupToCloud(false).build()
        com.google.android.gms.tasks.Tasks.await(c.storeBytes(data), 3, java.util.concurrent.TimeUnit.SECONDS)
    }

    companion object {
        const val KEY = "rudel-schluessel"
        fun encode(keys: Map<Int, ByteArray>): String = keys.entries.joinToString(";") { (pack, key) -> "$pack=" + java.util.Base64.getEncoder().encodeToString(key) }
        fun decode(text: String): Map<Int, ByteArray> = text.split(';').mapNotNull { part ->
            val (pack, key) = part.split('=', limit = 2).takeIf { it.size == 2 } ?: return@mapNotNull null
            val id = pack.toIntOrNull() ?: return@mapNotNull null
            runCatching { id to java.util.Base64.getDecoder().decode(key) }.getOrNull()
        }.toMap()
    }
}
