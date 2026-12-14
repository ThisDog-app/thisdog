package app.thisdog

import app.thisdog.data.BackedKeyVault
import app.thisdog.data.BlockStoreKeyBackup
import app.thisdog.data.DogStore
import app.thisdog.data.KeyVault
import app.thisdog.data.PackKeyBackup
import app.thisdog.data.SyncRecord
import app.thisdog.data.SyncResponse
import app.thisdog.data.ThisDogJson
import app.thisdog.gassi.Friends
import app.thisdog.model.DogEvent
import app.thisdog.model.LatLng
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Korrekturen aus dem Audit vom 14.11.2026, die ohne Server prüfbar sind. */
class AuditFixTest {
    private var clock = 1_000_000.0
    private fun fresh() = DogStore(File(Files.createTempDirectory("store").toFile(), "thisdog.json")) { clock += 10; clock }
    private fun record(id: String, title: String, at: Double) = SyncRecord("event", id, at, null,
        ThisDogJson.encodeToJsonElement(DogEvent.serializer(), DogEvent(id = id, title = title, start = "2026-10-20", u = at)))

    /** Hundefreunde: rund um den Start (meist die Haustür) geht keine Position hinaus, auch nicht auf dem Rückweg. */
    @Test fun noPositionNearStart() {
        val start = LatLng(48.2214, 16.3851)
        assertFalse(Friends.mayShare(start, start))
        assertFalse("150 m", Friends.mayShare(LatLng(48.22275, 16.3851), start))
        assertTrue("250 m", Friends.mayShare(LatLng(48.22365, 16.3851), start))
        assertFalse("ohne Start nie", Friends.mayShare(LatLng(48.3, 16.4), null))
    }

    /** L08: Rudel-Schlüssel überstehen eine Neuinstallation über die Sicherung. */
    @Test fun packKeyComesBackFromBackup() {
        val backup = PackKeyBackup.Memory()
        val now: (() -> Unit) -> Unit = { it() }
        val key = ByteArray(32) { it.toByte() }
        BackedKeyVault(KeyVault.Memory(), backup, now).setPackKey(key, 7)
        val reinstalled = BackedKeyVault(KeyVault.Memory(), backup, now)
        assertNull(reinstalled.packKey(7))
        assertArrayEquals(key, reinstalled.restorePackKey(7))
        assertArrayEquals("liegt danach wieder auf dem Gerät", key, reinstalled.packKey(7))
        reinstalled.removePackKey(7)
        assertTrue(backup.keys.isEmpty())
    }

    @Test fun keyBackupFormat() {
        val keys = mapOf(3 to ByteArray(32) { 1 }, 12 to ByteArray(32) { 2 })
        val back = BlockStoreKeyBackup.decode(BlockStoreKeyBackup.encode(keys))
        assertEquals(keys.keys, back.keys)
        assertArrayEquals(keys[12], back[12])
    }

    /** L01: Lehnt der Server eine Fassung als veraltet ab, gilt seine – auch wenn der Stempel hier jünger ist. */
    @Test fun staleRejectionTakesServerVersion() {
        val s = fresh()
        s.save(DogEvent(id = "evt_a", title = "Tierarzt 11:00", start = "2026-10-20"))
        val sent = s.outgoingRecords()
        val local = sent.single().updatedAt
        s.applyIncoming(listOf(record("evt_a", "Tierarzt 10:00", local - 100)), 5, sent,
            rejected = listOf(SyncResponse.Rejected("event", "evt_a", "stale")))
        assertEquals("Tierarzt 10:00", s.event("evt_a")?.title)
        assertTrue(s.outgoingRecords().isEmpty())
    }

    /** L41: Kappt der Server den Stempel, übernimmt ihn das Gerät – sonst gewönne es gegen spätere Änderungen anderer. */
    @Test fun adjustedStampIsTaken() {
        val s = fresh()
        s.save(DogEvent(id = "evt_b", title = "Hundeschule", start = "2026-10-20"))
        val sent = s.outgoingRecords()
        s.applyIncoming(emptyList(), 5, sent, adjusted = listOf(SyncResponse.Adjusted("event", "evt_b", 500.0)))
        assertTrue("nicht mehr offen", s.outgoingRecords().isEmpty())
        s.applyIncoming(listOf(record("evt_b", "Hundeschule 18 Uhr", 600.0)), 6, emptyList())
        assertEquals("Hundeschule 18 Uhr", s.event("evt_b")?.title)
    }

    /** L07: Zu große Einträge meldet die App; an der Speichergrenze bleibt der Eintrag offen. */
    @Test fun tooLargeAndQuotaAreReported() {
        val s = fresh()
        s.save(DogEvent(id = "evt_c", title = "Lang", start = "2026-10-20"))
        val sent = s.outgoingRecords()
        val out = s.applyIncoming(emptyList(), 5, sent, rejected = listOf(SyncResponse.Rejected("event", "evt_c", "quota")))
        assertEquals(listOf("quota"), out.map { it.reason })
        assertEquals(1, s.outgoingRecords().size)
    }

    /** L16: Wird eine Mahlzeit gelöscht, rutscht „erledigt“ nicht auf die nächste. */
    @Test fun doneMealStaysWithItsTime() {
        val s = fresh()
        val day = app.thisdog.model.Day(2026, 11, 14)
        s.save(app.thisdog.model.Handover(meals = listOf(app.thisdog.model.Meal("08:00"), app.thisdog.model.Meal("18:00"))))
        val morning = app.thisdog.data.DayPlan(s, day).meals.first()
        s.save(morning.care!!.copy(at = 1.0))
        assertTrue(app.thisdog.data.DayPlan(s, day).meals.first().done)
        s.save(app.thisdog.model.Handover(meals = listOf(app.thisdog.model.Meal("18:00"))))
        assertFalse("18:00 ist nicht gefüttert", app.thisdog.data.DayPlan(s, day).meals.single().done)
        assertEquals(listOf("0800", "0800_2"), app.thisdog.model.Handover(meals = listOf(app.thisdog.model.Meal("08:00"), app.thisdog.model.Meal("08:00"))).mealKeys)
    }
}
