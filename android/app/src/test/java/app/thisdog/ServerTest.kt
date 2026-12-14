package app.thisdog

import app.thisdog.data.Account
import app.thisdog.data.Api
import app.thisdog.data.DogStore
import app.thisdog.data.Dogs
import app.thisdog.data.KeyVault
import app.thisdog.model.DogEvent
import java.io.File
import java.net.ServerSocket
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import okhttp3.Cookie
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test

/**
 * Die Android-Fassung gegen den echten Server (public/ mit `php -S`, Wegwerf-Datenbank):
 * Umzug auf Verschlüsselung, Einladung mit Schlüssel im Link, Abgleich in beide Richtungen.
 */
class ServerTest {
    private val php = listOf("/opt/homebrew/bin/php", "/usr/bin/php", "/usr/local/bin/php").firstOrNull { File(it).exists() }
    private val root = File("../../public").canonicalFile
    private lateinit var dir: File
    private lateinit var server: Process
    private var port = 0

    @Before fun start() {
        assumeTrue("php fehlt", php != null && root.exists())
        dir = Files.createTempDirectory("server").toFile()
        File(dir, "config.php").writeText("<?php return ['DATA_DIR' => '${dir.path}/daten', 'APP_URL' => 'https://thisdog.app'];")
        File(dir, "daten").mkdirs()
        sql("""foreach (["anna@example.org" => "sitzung-anna-0123456789", "ben@example.org" => "sitzung-ben-0123456789"] as ${'$'}m => ${'$'}s) {
            ${'$'}pdo->prepare("INSERT INTO accounts (email, created_at) VALUES (?, ?)")->execute([${'$'}m, time()]);
            ${'$'}id = (int) ${'$'}pdo->lastInsertId();
            ${'$'}pdo->prepare("INSERT INTO sessions (token_hash, account_id, created_at, expires_at, last_seen_at) VALUES (?, ?, ?, ?, ?)")->execute([secret_hash(${'$'}s), ${'$'}id, time(), time() + 3600, time()]); }""")
        port = ServerSocket(0).use { it.localPort }
        // Eigener Temp-Ordner je Lauf: Dort legt der Server seine Ratenzähler ab (rate_ok). Im gemeinsamen Ordner überlebten
        // sie den Lauf, und wer die Tests innerhalb einer Stunde wiederholte, stieß an die Grenzen (etwa zehn neue Konten).
        server = ProcessBuilder(php, "-S", "127.0.0.1:$port", "-t", root.path).apply {
            environment()["STELLA_CONFIG"] = "${dir.path}/config.php"; environment()["TMPDIR"] = dir.path
            redirectErrorStream(true); redirectOutput(File(dir, "server.log"))
        }.start()
        Thread.sleep(700)
    }

    @After fun stop() { if (::server.isInitialized) server.destroy() }

    private fun sql(code: String): String {
        val p = ProcessBuilder(php, "-r", "require '${root.path}/api/lib-pack.php'; \$pdo = db(); $code").apply { environment()["STELLA_CONFIG"] = "${dir.path}/config.php"; redirectErrorStream(true) }.start()
        p.waitFor(20, TimeUnit.SECONDS)
        return p.inputStream.bufferedReader().readText()
    }

    private fun client(session: String): Triple<Account, DogStore, KeyVault> {
        val cookies = Api.CookieStore.Memory().also {
            it.save(listOf(Cookie.Builder().name("stella_session").value(session).hostOnlyDomain("127.0.0.1").path("/").expiresAt(System.currentTimeMillis() + 3_600_000).build()))
        }
        val dogs = Dogs(Files.createTempDirectory("geraet").toFile())
        val keys = KeyVault.Memory()
        return Triple(Account(Api("http://127.0.0.1:$port/api/", cookies), dogs, keys, CoroutineScope(Dispatchers.IO)), dogs.active, keys)
    }

    /** Konto ohne E-Mail, App gelöscht und neu installiert: Aus der Sicherung (Block Store) ist es dasselbe Konto. */
    @Test fun reinstallKeepsDeviceAccount() = runBlocking {
        val backup = app.thisdog.data.SessionBackup.Memory()
        fun phone() = Account(Api("http://127.0.0.1:$port/api/", app.thisdog.data.BackedCookieStore(Api.CookieStore.Memory(), backup, "http://127.0.0.1:$port/")),
            Dogs(Files.createTempDirectory("geraet").toFile()), KeyVault.Memory(), CoroutineScope(Dispatchers.IO))
        val before = phone()
        before.refresh()
        before.ensureOwnPack()
        assertTrue(before.signedIn && before.deviceOnly)
        val me = before.me
        assertTrue("Sitzung gesichert", backup.value != null && me != null)

        val after = phone()   // leerer Cookie-Speicher, Sicherung da
        after.refresh()
        assertTrue("wieder angemeldet", after.signedIn)
        assertEquals("dasselbe Konto", me, after.me)
    }

    @Test fun encryptedPackBetweenTwoPhones() = runBlocking {
        val (anna, annaStore, annaKeys) = client("sitzung-anna-0123456789")
        annaStore.save(DogEvent(id = "evt_tierarzt", title = "Tierarzt", start = "2026-10-20"))
        anna.refresh()
        assertTrue(anna.signedIn)
        assertTrue("Annas Rudel ist verschlüsselt", anna.currentPack?.sealed == true)
        assertEquals("0", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM pack_records WHERE payload LIKE '%Tierarzt%'\")->fetchColumn();").trim())
        assertEquals("1", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM pack_records WHERE payload LIKE '{\\\"e\\\":%'\")->fetchColumn();").trim())

        val link = anna.invite().url
        assertTrue("kurzer Link: thisdog.app/rudel/#<22 Zeichen>", link.matches(Regex("https://thisdog\\.app/rudel/#[A-Za-z0-9_-]{22}")))
        val secret = link.substringAfter('#')
        assertEquals("Der Server kennt das Geheimnis nicht", "0", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM pack_invites WHERE sealed_key LIKE '%$secret%' OR token_hash LIKE '%$secret%'\")->fetchColumn();").trim())
        val (ben, benStore, benKeys) = client("sitzung-ben-0123456789")
        ben.refresh()
        val path = link.substringAfter("https://thisdog.app").substringBefore('#')
        ben.open(path, secret)
        ben.acceptWhenAsked()
        Thread.sleep(2500)
        assertEquals("Ben sieht Annas Termin", "Tierarzt", benStore.event("evt_tierarzt")?.title)
        assertArrayEquals("derselbe Rudel-Schlüssel", annaKeys.packKey(anna.currentPack!!.id), benKeys.packKey(anna.currentPack!!.id))

        benStore.save(benStore.event("evt_tierarzt")!!.copy(title = "Tierarzt, 10:30"))
        ben.sync(); anna.sync()
        assertEquals("Anna sieht Bens Änderung", "Tierarzt, 10:30", annaStore.event("evt_tierarzt")?.title)
        assertEquals("0", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM pack_records WHERE payload LIKE '%10:30%'\")->fetchColumn();").trim())
    }

    /** Die Hundesitterin: kein Konto, keine E-Mail – Einladungslink öffnen genügt, auch mit dem Schlüssel als Zusatz. */
    @Test fun inviteWithoutAccount() = runBlocking {
        val (anna, annaStore, _) = client("sitzung-anna-0123456789")
        annaStore.save(DogEvent(id = "evt_tierarzt", title = "Tierarzt", start = "2026-10-20"))
        anna.refresh()
        val link = anna.invite().url
        val path = link.substringAfter("https://thisdog.app").substringBefore('#')

        val (sitter, sitterStore, sitterKeys) = client("")
        sitter.refresh()
        assertTrue("noch nicht angemeldet", !sitter.signedIn)
        sitter.open(path, link.substringAfter('#'))
        assertTrue("vor dem Beitreten wird gefragt", sitter.waitForQuestion() && !sitter.signedIn)
        sitter.acceptWhenAsked()
        var waited = 0
        while ((sitter.joining || sitterStore.event("evt_tierarzt") == null) && waited < 50) { Thread.sleep(100); waited++ }
        assertTrue("Konto ohne E-Mail", sitter.signedIn && sitter.deviceOnly)
        assertEquals("Sitterin sieht Annas Termin", "Tierarzt", sitterStore.event("evt_tierarzt")?.title)
        assertEquals("nur Annas Rudel, kein leeres eigenes", 1, sitter.packs.size)
        assertTrue(sitterKeys.packKey(anna.currentPack!!.id) != null)

        // Ein zweiter Mensch mit demselben Link (gilt jetzt für mehrere), diesmal über die gescannte Adresse.
        val (second, secondStore, _) = client("")
        assertTrue(second.open(link))
        second.acceptWhenAsked()
        waited = 0
        while ((second.joining || secondStore.event("evt_tierarzt") == null) && waited < 50) { Thread.sleep(100); waited++ }
        assertEquals("Tierarzt", secondStore.event("evt_tierarzt")?.title)
        anna.loadPacks()
        assertEquals(3, anna.currentPack?.members?.size)
    }

    /** Links von vor dem Umstieg (Geheimnis im Pfad, Schlüssel als #k=…) gelten weiter. */
    @Test fun oldInviteLinkStillWorks() = runBlocking {
        val (anna, annaStore, annaKeys) = client("sitzung-anna-0123456789")
        annaStore.save(DogEvent(id = "evt_alt", title = "Alter Link", start = "2026-10-20"))
        anna.refresh()
        val pack = anna.currentPack!!.id
        // So hat die App früher eingeladen: ohne lookup/sealedKey, das Geheimnis kommt vom Server im Pfad.
        val url = anna.api.post("pack.php", mapOf("action" to "invite"), kotlinx.serialization.json.buildJsonObject { put("pack", kotlinx.serialization.json.JsonPrimitive(pack)); put("role", kotlinx.serialization.json.JsonPrimitive("owner")) })
            .let { (it as kotlinx.serialization.json.JsonObject)["url"].toString().trim('"') }
        assertTrue(url.matches(Regex("https://thisdog\\.app/rudel/[A-Za-z0-9_-]{20,}")))
        val link = anna.withKey(url, pack)!!

        val (ben, benStore, benKeys) = client("")
        assertTrue(ben.open(link))
        ben.acceptWhenAsked()
        var waited = 0
        while ((ben.joining || benStore.event("evt_alt") == null) && waited < 50) { Thread.sleep(100); waited++ }
        assertEquals("Alter Link", benStore.event("evt_alt")?.title)
        assertArrayEquals(annaKeys.packKey(pack), benKeys.packKey(pack))
    }

    /** Ein kurzer Link, dem ein Zeichen fehlt, tritt nirgends bei und sagt es. */
    @Test fun brokenShortLinkSaysSo() = runBlocking {
        val (anna, _, _) = client("sitzung-anna-0123456789")
        anna.refresh()
        val link = anna.invite().url
        val (ben, _, _) = client("")
        assertTrue(ben.open(link.dropLast(1)))
        Thread.sleep(500)
        assertTrue(!ben.signedIn)
        assertEquals("Dieser Link ist unvollständig. Bitte um einen neuen.", ben.joinMessage)
    }

    @Test fun rolesAndNotifications() = runBlocking {
        val (anna, annaStore, _) = client("sitzung-anna-0123456789")
        annaStore.save(DogEvent(id = "evt_rollen", title = "Hundeschule", start = "2026-11-12"))
        anna.refresh()
        assertTrue("Anna ist Besitzerin", anna.isOwner)
        val link = anna.invite("sitter").url

        val (sitter, sitterStore, _) = client("")
        assertTrue(sitter.open(link))
        sitter.acceptWhenAsked()
        var waited = 0
        while ((sitter.joining || sitterStore.event("evt_rollen") == null) && waited < 50) { Thread.sleep(100); waited++ }
        val me = sitter.currentPack!!.members.first { it.id == sitter.me }
        assertEquals("als Hundesitterin dabei", "sitter", me.role)
        assertTrue("will von sich aus nichts", me.notifies.isEmpty())
        assertTrue(!sitter.isOwner)

        // Hundesitter:innen laden nicht ein und vergeben keine Rollen.
        assertEquals("not_owner", (runCatching { sitter.invite("sitter") }.exceptionOrNull() as? app.thisdog.data.Api.Failure.Server)?.code)
        assertEquals("not_owner", (runCatching { sitter.setRole("owner", me.id) }.exceptionOrNull() as? app.thisdog.data.Api.Failure.Server)?.code)

        // Sie wünscht sich Notfälle und Termine, Anna erlaubt nur Notfälle.
        sitter.setNotify(me.id, wanted = listOf("notfall", "termine"))
        anna.setNotify(me.id, allowed = listOf("notfall"))
        anna.loadPacks()
        val seen = anna.currentPack!!.members.first { it.id == me.id }
        assertEquals(listOf(app.thisdog.data.NotifyKind.NOTFALL), seen.notifies)
        assertEquals("not_yours", (runCatching { sitter.setNotify(anna.me!!, wanted = emptyList()) }.exceptionOrNull() as? app.thisdog.data.Api.Failure.Server)?.code)

        // Die letzte Besitzerin bleibt Besitzerin; Anna macht die Sitterin zur Besitzerin.
        assertEquals("last_owner", (runCatching { anna.setRole("sitter", anna.me!!) }.exceptionOrNull() as? app.thisdog.data.Api.Failure.Server)?.code)
        anna.setRole("owner", me.id)
        sitter.loadPacks()
        assertTrue(sitter.isOwner)
    }

    /** Hundesitter:innen mit eigenem Hund: Der fremde Hund kommt als zweiter dazu, die Daten bleiben getrennt, keine Frage. */
    @Test fun sitterKeepsOwnDogSeparate() = runBlocking {
        val (anna, annaStore, _) = client("sitzung-anna-0123456789")
        annaStore.save(DogEvent(id = "evt_stella", title = "Tierarzt", start = "2026-10-20"))
        anna.refresh()
        val link = anna.invite("sitter").url

        val (ben, benStore, _) = client("sitzung-ben-0123456789")
        benStore.save(app.thisdog.model.DogProfile(name = "Bello"))
        benStore.save(DogEvent(id = "evt_bello", title = "Hundeschule", start = "2026-10-21"))
        ben.refresh()
        assertTrue(ben.open(link))
        ben.acceptWhenAsked()
        var waited = 0
        while ((ben.joining || ben.dogs.stores.none { it.event("evt_stella") != null }) && waited < 50) { Thread.sleep(100); waited++ }
        assertEquals("zwei Hunde", 2, ben.dogs.stores.size)
        val stella = ben.dogs.stores.first { it.event("evt_stella") != null }
        assertTrue("Annas Hund ist ein eigener Hund", stella !== benStore)
        assertEquals(null, stella.event("evt_bello"))
        assertEquals(null, benStore.event("evt_stella"))
        assertEquals("Hundesitter:innen werden nicht gefragt", null, ben.sameDogQuestion)
        assertTrue("Der Kalender zeigt beide", ben.dogs.entries(emptyList()).map { it.eventID }.containsAll(listOf("evt_stella", "evt_bello")))
        anna.sync()
        assertEquals("Bellos Termin bleibt bei Ben", null, annaStore.event("evt_bello"))
        assertEquals("0", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM pack_records WHERE record_id = 'evt_bello' AND pack_id = ${anna.currentPack!!.id}\")->fetchColumn();").trim())
    }

    @Test fun memberWithoutRoleIsOwner() {
        val m = app.thisdog.data.ThisDogJson.decodeFromString(app.thisdog.data.Member.serializer(), """{"id":1,"name":"Alex","joinedAt":1}""")
        assertTrue(m.isOwner)
        assertTrue(m.notifies.isEmpty())
    }

    @Test fun recoveryCodeBringsTheDataBack() = runBlocking {
        val (anna, annaStore, _) = client("sitzung-anna-0123456789")
        annaStore.save(DogEvent(id = "evt_impfung", title = "Impfung", start = "2026-10-20"))
        anna.refresh(); anna.sync()
        val code = anna.recoveryCode()!!

        // Alle Telefone weg: ein neues Gerät, dasselbe Konto, kein Schlüssel.
        val (neu, neuStore, _) = client("sitzung-anna-0123456789")
        neu.refresh(); neu.sync()
        assertTrue(neu.keyMissing)
        assertTrue(neuStore.events.isEmpty())

        val fremd = app.thisdog.crypto.RecoveryCode.encode(app.thisdog.crypto.Sealing.newKey())
        val falsch = runCatching { neu.restore(fremd) }.exceptionOrNull()
        assertTrue(falsch is app.thisdog.crypto.RecoveryCode.Failure.WrongPack)
        assertTrue(neu.keyMissing)

        neu.restore(code)
        assertTrue(!neu.keyMissing)
        assertEquals("Impfung", neuStore.events.single().title)
    }

    @Test fun dogFriendsSeeEachOtherOnlyWhileWalking() = runBlocking {
        val (anna, annaStore, _) = client("sitzung-anna-0123456789")
        val (ben, benStore, _) = client("sitzung-ben-0123456789")
        for (a in listOf(anna, ben)) a.friends = app.thisdog.gassi.Friends(a, CoroutineScope(Dispatchers.IO))
        annaStore.upsert(app.thisdog.data.Kinds.profile, annaStore.profile.copy(name = "Stella"))
        benStore.upsert(app.thisdog.data.Kinds.profile, benStore.profile.copy(name = "Bello"))
        anna.refresh(); ben.refresh()
        assertTrue("zwei eigene Rudel", annaStore.packID != null && benStore.packID != null && annaStore.packID != benStore.packID)

        val link = anna.friends.invite()
        assertTrue("kurzer Link", link.matches(Regex("https://thisdog\\.app/freund/#[A-Za-z0-9_-]{22}")))
        ben.open(link.substringAfter("https://thisdog.app").substringBefore('#'), link.substringAfter('#'))
        Thread.sleep(2500)
        assertEquals(null, ben.friends.message)
        anna.sync(); anna.friends.load(); ben.friends.load()
        // Der zweite load holt den Steckbrief, den der erste beim anderen ausgelöst hat.
        anna.friends.load(); ben.friends.load()
        assertEquals("Ben sieht Stella", listOf("Stella"), ben.friends.list.map { it.name })
        assertEquals("Anna sieht Bello", listOf("Bello"), anna.friends.list.map { it.name })

        // Nahe am Start (Haustür) geht nichts hinaus.
        anna.friends.walked(app.thisdog.model.LatLng(48.2214, 16.3851), System.currentTimeMillis(), app.thisdog.model.LatLng(48.2220, 16.3851))
        Thread.sleep(1500)
        ben.friends.refreshLive()
        assertTrue("Innerhalb von 200 m um den Start nichts", ben.friends.live.isEmpty())
        anna.friends.walked(app.thisdog.model.LatLng(48.2214, 16.3851), System.currentTimeMillis(), app.thisdog.model.LatLng(48.2250, 16.3851))
        Thread.sleep(1500)
        ben.friends.refreshLive()
        assertEquals("Ben sieht Stella unterwegs", 1, ben.friends.live.size)
        assertEquals(48.2214, ben.friends.live[0].at.lat, 1e-9)
        assertEquals("Der Server kennt keine Koordinaten", "0", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM friend_blobs WHERE blob LIKE '%48.22%'\")->fetchColumn();").trim())

        anna.friends.walkEnded()
        Thread.sleep(1500)
        ben.friends.refreshLive()
        assertTrue("Nach der Runde ist der Standort weg", ben.friends.live.isEmpty())

        val zone = app.thisdog.gassi.Place("Hundezone Augarten", "dog_park", "Hundezone", 0, 48.2253, 16.3762, serverID = "way/1")
        anna.friends.checkedIn(app.thisdog.gassi.CheckIn.of(zone))
        Thread.sleep(1500)
        ben.friends.refreshVisits()
        assertEquals("Ben sieht Stellas Check-in", listOf("Hundezone Augarten"), ben.friends.visits.map { it.place })
        assertEquals("Der Server kennt den Ort nicht", "0", sql("echo \$pdo->query(\"SELECT COUNT(*) FROM friend_blobs WHERE blob LIKE '%Augarten%'\")->fetchColumn();").trim())
    }

    /** Wartet, bis die App zur Einladung fragt (Vorschau). */
    private fun Account.waitForQuestion(): Boolean {
        var waited = 0
        while (inviteQuestion == null && waited < 50) { Thread.sleep(100); waited++ }
        return inviteQuestion != null
    }

    /** Wie ein Tipp auf „Beitreten“. */
    private fun Account.acceptWhenAsked() { if (waitForQuestion()) acceptQuestion() }
}
