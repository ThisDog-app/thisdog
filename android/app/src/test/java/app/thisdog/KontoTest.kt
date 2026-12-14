package app.thisdog

import app.thisdog.data.Account
import app.thisdog.data.Api
import app.thisdog.data.BackedCookieStore
import app.thisdog.data.Dogs
import app.thisdog.data.KeyVault
import app.thisdog.data.Member
import app.thisdog.data.SessionBackup
import app.thisdog.model.PackMembers
import java.nio.file.Files
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import okhttp3.Cookie
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Kein doppeltes Konto (KONTO.md): Sitzung übersteht Neuinstallation, „zuletzt aktiv“, Doppelt-Hinweis. */
class KontoTest {
    private fun cookie(value: String, expires: Long = System.currentTimeMillis() + 86_400_000, host: String = "thisdog.app") =
        Cookie.Builder().name("stella_session").value(value).hostOnlyDomain(host).path("/").expiresAt(expires).httpOnly().build()

    // MARK: Sicherung der Sitzung

    @Test fun restoresFromBackupWhenStoreIsEmpty() {
        val backup = SessionBackup.Memory(cookie("alt-geraet").toString())
        val store = BackedCookieStore(Api.CookieStore.Memory(), backup)
        assertEquals("alt-geraet", store.load().single { it.name == "stella_session" }.value)
    }

    @Test fun doesNotRestoreExpiredSession() {
        val backup = SessionBackup.Memory(cookie("abgelaufen", System.currentTimeMillis() - 1000).toString())
        val store = BackedCookieStore(Api.CookieStore.Memory(), backup)
        assertTrue(store.load().none { it.name == "stella_session" })
        assertNull("abgelaufene Sicherung weg", backup.value)
    }

    @Test fun storeWinsOverBackup() {
        val inner = Api.CookieStore.Memory().apply { save(listOf(cookie("aktuell"))) }
        val backup = SessionBackup.Memory(cookie("alt").toString())
        val store = BackedCookieStore(inner, backup)
        assertEquals("aktuell", store.load().single().value)
        // Installationen von vor der Sicherung: Die laufende Sitzung wird nachgetragen.
        assertEquals(cookie("aktuell").toString(), backup.value)
    }

    @Test fun backsUpNewAndRenewedCookie() {
        val backup = SessionBackup.Memory()
        val store = BackedCookieStore(Api.CookieStore.Memory(), backup)
        store.save(listOf(cookie("neu")))
        assertEquals(cookie("neu").toString(), backup.value)
        val renewed = cookie("neu", System.currentTimeMillis() + 180L * 86_400_000)
        store.save(listOf(renewed))
        assertEquals("Verlängerung gesichert", renewed.toString(), backup.value)
        store.save(emptyList())
        assertNull("Sitzung weg, Sicherung weg", backup.value)
    }

    /** Ohne Sitzung darf eine Antwort ohne Cookie die Sicherung nicht wegwerfen (etwa wenn Block Store nicht antwortete). */
    @Test fun keepsBackupWhenThereWasNoSession() {
        val backup = object : SessionBackup {
            var value: String? = cookie("sicher").toString(); var reads = 0
            override fun read(): String? { reads++; return null }   // beim Start keine Antwort
            override fun write(value: String) { this.value = value }
            override fun clear() { value = null }
        }
        val store = BackedCookieStore(Api.CookieStore.Memory(), backup)
        store.save(emptyList())
        assertEquals(cookie("sicher").toString(), backup.value)
    }

    /** Ein Server, der `me` und `logout` beantwortet. `signedIn`: was `me` meldet; `status`: 401 statt Antwort. */
    private fun server(signedIn: Boolean, status: Int = 200) = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path ?: ""
                if (status != 200) return MockResponse().setResponseCode(status).setBody("""{"error":"not_signed_in"}""")
                return when {
                    "action=me" in path -> MockResponse().setBody("""{"signedIn":$signedIn}""")
                    "pack.php" in path -> MockResponse().setBody("""{"me":1,"packs":[]}""")
                    else -> MockResponse().setBody("{}")
                }
            }
        }
        start()
    }

    private fun account(server: MockWebServer, backup: SessionBackup): Account {
        val store = BackedCookieStore(Api.CookieStore.Memory(), backup, "http://127.0.0.1:${server.port}/")
        return Account(Api("http://127.0.0.1:${server.port}/api/", store), Dogs(Files.createTempDirectory("konto").toFile()), KeyVault.Memory(), CoroutineScope(Dispatchers.IO))
    }

    @Test fun signOutClearsBackup() = runBlocking {
        val s = server(signedIn = true)
        val backup = SessionBackup.Memory(cookie("sitzung", host = "127.0.0.1").toString())
        val a = account(s, backup)
        a.refresh()
        assertTrue(a.signedIn)
        a.signOut()
        assertNull(backup.value)
        assertNull(a.api.session())
        s.shutdown()
    }

    @Test fun deleteAccountClearsBackup() = runBlocking {
        val s = server(signedIn = true)
        val backup = SessionBackup.Memory(cookie("sitzung", host = "127.0.0.1").toString())
        val a = account(s, backup)
        a.refresh()
        a.deleteAccount()
        assertNull(backup.value)
        s.shutdown()
    }

    @Test fun deadSessionClearsBackup() = runBlocking {
        val s = server(signedIn = false)
        val backup = SessionBackup.Memory(cookie("tot", host = "127.0.0.1").toString())
        val a = account(s, backup)
        a.refresh()
        assertEquals(Account.State.SignedOut, a.state)
        assertNull(backup.value)
        s.shutdown()
    }

    @Test fun unauthorizedClearsBackup() = runBlocking {
        val s = server(signedIn = true, status = 401)
        val backup = SessionBackup.Memory(cookie("tot", host = "127.0.0.1").toString())
        val a = account(s, backup)
        a.refresh()
        assertNull(backup.value)
        s.shutdown()
    }

    /** Offline beim Start: Die Sicherung bleibt. */
    @Test fun offlineKeepsBackup() = runBlocking {
        val s = server(signedIn = true, status = 500)
        val backup = SessionBackup.Memory(cookie("sitzung", host = "127.0.0.1").toString())
        val a = account(s, backup)
        a.refresh()
        assertEquals(cookie("sitzung", host = "127.0.0.1").toString(), backup.value)
        s.shutdown()
    }

    // MARK: Zuletzt aktiv

    @Test fun lastSeenTexts() {
        val zone = ZoneId.of("Europe/Berlin")
        val now = ZonedDateTime.of(2026, 11, 12, 15, 0, 0, 0, zone).toInstant()
        fun text(at: ZonedDateTime?) = PackMembers.lastSeenText(at?.toInstant()?.epochSecond, now, zone)
        val today = ZonedDateTime.of(2026, 11, 12, 0, 0, 0, 0, zone)
        assertEquals("noch nie aktiv", text(null))
        assertEquals("gerade aktiv", text(today.withHour(14).withMinute(45)))
        assertEquals("heute aktiv", text(today.withHour(8)))
        assertEquals("gestern aktiv", text(today.minusDays(1).withHour(23)))
        assertEquals("vor 3 Tagen aktiv", text(today.minusDays(3).withHour(12)))
        assertEquals("vor 30 Tagen aktiv", text(today.minusDays(30)))
        assertEquals("seit über einem Monat nicht aktiv", text(today.minusDays(31)))
    }

    // MARK: Doppelt im Rudel

    @Test fun nameCore() {
        assertEquals("andreas", PackMembers.nameCore("Andreas 🐶🐾"))
        assertEquals("andreas", PackMembers.nameCore("  ANDREAS!  Müller"))
        assertEquals("jürgen2", PackMembers.nameCore("Jürgen2"))
        assertNull(PackMembers.nameCore("Rudelmitglied"))
        assertNull(PackMembers.nameCore("🐶 Andreas"))   // erstes Wort ohne Buchstaben: kein Kern
        assertNull(PackMembers.nameCore(""))
    }

    private fun member(id: Int, name: String, joined: Int = 1000 + id, seen: Long? = null) = Member(id, name, joined, "sitter", lastSeenAt = seen)

    @Test fun picksOlderAccount() {
        val me = member(1, "Alex", seen = 9_000)
        val old = member(2, "Andreas", seen = 1_000)
        val fresh = member(3, "Andreas 🐶🐾", seen = 5_000)
        val d = PackMembers.duplicates(listOf(me, fresh, old), me = 1).single()
        assertEquals(2, d.older.id); assertEquals(3, d.newer.id)
        // Nie aktiv zählt als ältestes.
        assertEquals(4, PackMembers.duplicates(listOf(old, member(4, "andreas")), me = 1).single().older.id)
        // Gleichstand: das früher beigetretene.
        assertEquals(6, PackMembers.duplicates(listOf(member(5, "Andreas", joined = 50, seen = 7), member(6, "Andreas", joined = 40, seen = 7)), me = 1).single().older.id)
    }

    @Test fun noHintForDifferentNamesOrDefaultName() {
        assertTrue(PackMembers.duplicates(listOf(member(2, "Andreas"), member(3, "Anna")), me = 1).isEmpty())
        assertTrue(PackMembers.duplicates(listOf(member(2, "Rudelmitglied"), member(3, "Rudelmitglied")), me = 1).isEmpty())
        // Man selbst zählt nicht mit.
        assertTrue(PackMembers.duplicates(listOf(member(1, "Andreas"), member(3, "Andreas")), me = 1).isEmpty())
    }
}
