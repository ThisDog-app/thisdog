package app.thisdog

import app.thisdog.data.Account
import app.thisdog.data.CareCheck
import app.thisdog.data.CareCheck.Who
import app.thisdog.data.DayPlan
import app.thisdog.data.DogStore
import app.thisdog.data.SyncResponse
import app.thisdog.model.*
import app.thisdog.ui.CareUndo
import app.thisdog.ui.InviteImage
import java.io.File
import java.nio.file.Files
import java.time.ZoneId
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Bildausschnitt, Rückfragen beim Abhaken, Rechte, Verlauf und Rückgängig (ALLTAG2.md, wie VersorgungTests.swift). */
class VersorgungTest {
    private val day = Day(2026, 11, 12)
    private fun store() = DogStore(File(Files.createTempDirectory("versorgung").toFile(), "thisdog.json"))
    private fun ms(d: Day, h: Int, m: Int) = d.date.atTime(h, m).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()
    private fun fed(h: Int, m: Int, id: String = "x$h$m") = Care("${day.iso}_futter_$id", day.iso, Care.FEED, at = ms(day, h, m))

    // MARK: Zuschneiden

    @Test fun cropWithoutGestureIsCenteredSquare() {
        assertEquals(AvatarCrop.Square(500.0, 0.0, 3000.0), AvatarCrop.square(4000, 3000))
        assertEquals(AvatarCrop.Square(0.0, 500.0, 3000.0), AvatarCrop.square(3000, 4000))
        assertEquals(AvatarCrop.Square(0.0, 0.0, 800.0), AvatarCrop.square(800, 800))
    }

    /** Genau der gewählte Ausschnitt: Zoom verkleinert die Seite, Verschieben zeigt mehr von der anderen Seite. */
    @Test fun cropFollowsZoomAndOffset() {
        val c = AvatarCrop.square(4000, 3000, zoom = 2f, x = 0.25f, y = -0.1f)
        assertEquals(1500.0, c.side, 1e-6)
        // Mitte 2000 − 0,25 · 3000/2 = 1625, links 1625 − 750.
        assertEquals(875.0, c.left, 1e-3)
        // Mitte 1500 + 0,1 · 1500 = 1650, oben 1650 − 750.
        assertEquals(900.0, c.top, 1e-3)
    }

    @Test fun cropStaysInsidePhotoAndZoomIsLimited() {
        // Zu weit geschoben: an den Rand, nie darüber hinaus.
        val far = AvatarCrop.square(4000, 3000, zoom = 1f, x = 5f, y = 5f)
        assertEquals(0.0, far.left, 1e-6); assertEquals(0.0, far.top, 1e-6); assertEquals(3000.0, far.side, 1e-6)
        val other = AvatarCrop.square(4000, 3000, zoom = 1f, x = -5f)
        assertEquals(1000.0, other.left, 1e-6)
        // Mehr als 4× gibt es nicht, weniger als „füllt den Rahmen“ auch nicht.
        assertEquals(750.0, AvatarCrop.square(4000, 3000, zoom = 10f).side, 1e-6)
        assertEquals(3000.0, AvatarCrop.square(4000, 3000, zoom = .2f).side, 1e-6)
        val (z, x, y) = AvatarCrop.clamp(4000, 3000, 2f, 1f, 1f)
        assertEquals(2f, z); assertEquals((4000 * 2f / 3000 - 1) / 2, x, 1e-6f); assertEquals(.5f, y, 1e-6f)
        for (zoom in listOf(1f, 1.7f, 4f)) for (dx in listOf(-2f, -.3f, 0f, .4f, 2f)) {
            val s = AvatarCrop.square(1200, 1600, zoom, dx, -dx)
            assertTrue(s.left >= 0 && s.top >= 0 && s.left + s.side <= 1200.0001 && s.top + s.side <= 1600.0001)
        }
    }

    /** Größenstufen: 512, dann 400, dann 320 – je mit allen Qualitäten, und nie über der Grenze. */
    @Test fun cropEncodingSteps() {
        val tried = mutableListOf<Pair<Int, Int>>()
        // Erst bei 400 px und Qualität 45 klein genug.
        val out = AvatarCrop.fit { side, q -> tried += side to q; "x".repeat(side * q * 4) }
        assertEquals(listOf(512 to 72, 512 to 60, 512 to 45, 512 to 30, 400 to 72, 400 to 60, 400 to 45, 400 to 30), tried)
        assertEquals(400 * 30 * 4, out?.length)
        assertTrue(out!!.length <= AvatarCrop.MAX_LENGTH)
        assertEquals(512 * 72, AvatarCrop.fit { side, q -> "x".repeat(side * q) }?.length)
        assertNull(AvatarCrop.fit { _, _ -> "x".repeat(AvatarCrop.MAX_LENGTH + 1) })
        assertEquals(60_000, AvatarCrop.MAX_LENGTH)
    }

    /** Das Einladungsbild zeigt das Quadrat rechts, ohne in die Texte zu ragen. */
    @Test fun inviteShowsSquare() {
        val (x, y, side) = InviteImage.PHOTO
        assertEquals(400f, side)
        assertTrue(x + side <= InviteImage.WIDTH - 40)
        assertTrue(y >= 0 && y + side <= InviteImage.HEIGHT)
        // Um −3° gedreht ragt das Quadrat links um höchstens 400 · sin 3° / 2 + Rundung hinaus.
        assertTrue(x - 12 > InviteImage.LEFT + InviteImage.TITLE_WIDTH + 20)
    }

    // MARK: Rückfragen

    @Test fun earlyMealAndDose() {
        val meal = Care(Care.mealID(day, "1800"), day.iso, Care.FEED, "18:00")
        assertEquals("Die Mahlzeit um 18:00 ist erst in 10 Std. Schon jetzt eintragen?", CareCheck.early(meal, ms(day, 7, 50)))
        assertNull("Weniger als 3 Stunden: kein Nachfragen", CareCheck.early(meal, ms(day, 15, 30)))
        assertNull("Genau 3 Stunden: noch nicht", CareCheck.early(meal, ms(day, 15, 0)))
        assertNull("Schon vorbei", CareCheck.early(meal, ms(day, 20, 0)))
        // Gerundet: 9 Std. 50 Min. sind „10 Std.“
        assertEquals("Die Mahlzeit um 18:00 ist erst in 10 Std. Schon jetzt eintragen?", CareCheck.early(meal, ms(day, 8, 10)))
        val dose = Care(Care.medID(day, "m1", "08:00"), day.iso, Care.MED, "08:00", medID = "m1")
        assertEquals("Rimadyl 1 Tablette um 08:00 ist erst in 9 Std. dran. Schon jetzt eintragen?", CareCheck.early(dose, ms(day.addingDays(-1), 23, 10), "Rimadyl 1 Tablette"))
        assertNull(CareCheck.early(dose, ms(day, 6, 0)))
    }

    @Test fun extraFeedRecentAndCount() {
        val list = listOf(fed(7, 12))
        assertEquals("Stella wurde schon um 07:12 von Andreas gefüttert. Noch einmal?",
            CareCheck.extraFeed(list, 0, ms(day, 8, 30), "Stella") { Who.Other("Andreas") })
        assertEquals("Stella wurde schon um 07:12 von dir gefüttert. Noch einmal?", CareCheck.extraFeed(list, 0, ms(day, 9, 11), "Stella") { Who.Me })
        assertEquals("Stella wurde schon um 07:12 gefüttert. Noch einmal?", CareCheck.extraFeed(list, 0, ms(day, 9, 11), "Stella") { Who.Nobody })
        assertNull("Zwei Stunden später: kein Nachfragen", CareCheck.extraFeed(list, 0, ms(day, 9, 12), "Stella") { Who.Me })
        assertNull("Eine Fütterung in der Zukunft (andere Uhr) zählt nicht als „gerade eben“", CareCheck.extraFeed(list, 0, ms(day, 6, 0), "Stella") { Who.Me })
        // Ohne Plan zählen drei Fütterungen als genug.
        val three = listOf(fed(7, 0), fed(12, 0), fed(15, 0))
        assertEquals("Heute schon 3× gefüttert. Wirklich noch einmal?", CareCheck.extraFeed(three, 0, ms(day, 19, 0), "Stella") { Who.Me })
        assertNull(CareCheck.extraFeed(three.take(2), 0, ms(day, 19, 0), "Stella") { Who.Me })
        // Mit Plan: so viele wie Mahlzeiten.
        assertEquals("Heute schon 2× gefüttert. Wirklich noch einmal?", CareCheck.extraFeed(three.take(2), 2, ms(day, 19, 0), "Stella") { Who.Me })
        // Kurz nach der letzten geht die Frage nach der Zeit vor; Gaben zählen nicht.
        assertTrue(CareCheck.extraFeed(three, 0, ms(day, 15, 30), "Stella") { Who.Me }!!.contains("von dir"))
        val med = Care(Care.medID(day, "m", "18:00"), day.iso, Care.MED, "18:00", at = ms(day, 18, 0), medID = "m")
        assertNull(CareCheck.extraFeed(listOf(med), 0, ms(day, 18, 30), "Stella") { Who.Me })
    }

    // MARK: Rechte, Verlauf, Ändern, Rückgängig

    @Test fun rights() {
        assertTrue("Eigene immer (aus dem Abgleich ohne Autor)", CareCheck.canEdit(null, 7, false))
        assertTrue("Eigene immer", CareCheck.canEdit(7, 7, false))
        assertFalse("Hundesitter:in: fremde nur lesen", CareCheck.canEdit(8, 7, false))
        assertTrue("Besitzer:in: auch fremde", CareCheck.canEdit(8, 7, true))
    }

    @Test fun historyGroupsLast14Days() {
        val today = day
        fun c(d: Day, h: Int, id: String, med: Boolean = false) = Care("${d.iso}_$id", d.iso, if (med) Care.MED else Care.FEED, at = ms(d, h, 0))
        val cares = listOf(c(today, 7, "a"), c(today, 18, "b"), c(today.addingDays(-1), 8, "c", med = true),
            c(today.addingDays(-13), 9, "d"), c(today.addingDays(-14), 9, "alt"), c(today.addingDays(1), 9, "morgen"))
        val h = CareCheck.history(cares, today)
        assertEquals(listOf(today, today.addingDays(-1), today.addingDays(-13)), h.map { it.first })
        assertEquals("Neuester Tag zuerst, im Tag nach Uhrzeit", listOf("${today.iso}_a", "${today.iso}_b"), h[0].second.map { it.id })
        assertTrue(h[1].second.single().isMed)
    }

    @Test fun titleAmountAndRetime() {
        val s = store()
        s.save(Handover(meals = listOf(Meal("07:00", "120 g"), Meal("18:00", "100 g"))))
        s.save(Medication("m1", "Rimadyl", "1 Tablette", times = listOf("08:00")))
        val meal = Care(Care.mealID(day, "1800"), day.iso, Care.FEED, "18:00", at = ms(day, 18, 5))
        assertEquals("100 g", CareCheck.amount(meal, s))
        assertEquals("", CareCheck.amount(fed(7, 0), s))
        assertEquals("1 Tablette", CareCheck.amount(Care("x", day.iso, Care.MED, "08:00", medID = "m1"), s))
        assertEquals("Gefüttert um 18:05 von Andreas", CareCheck.headline(meal, Who.Other("Andreas")))
        assertEquals("Gefüttert um 18:05 von dir", CareCheck.headline(meal, Who.Me))
        assertEquals("Gefüttert um 18:05", CareCheck.headline(meal, Who.Nobody))
        assertEquals("Gegeben um 08:00 von dir", CareCheck.headline(Care("x", day.iso, Care.MED, at = ms(day, 8, 0)), Who.Me))
        val moved = CareCheck.retimed(meal, 17, 45)
        assertEquals(ms(day, 17, 45), moved.at, 0.0)
        assertEquals(meal.id, moved.id)
    }

    @Test fun undoDeletesAtOnce() {
        val s = store()
        val c = fed(7, 12)
        s.save(c)
        assertEquals(1, DayPlan(s, day).fed.size)
        CareUndo.offer(s, c)
        assertNotNull(CareUndo.current)
        CareUndo.undo()
        assertNull(s.care(c.id))
        assertNull(CareUndo.current)
        // Als Grabstein, damit es andere Geräte erfahren, falls der Eintrag schon draußen war.
        assertTrue("care:${c.id}" in s.graves)
        assertTrue(DayPlan(s, day).fed.isEmpty())
        // Abgelaufen: Ein späteres „Ablaufen“ eines alten Eintrags lässt einen neuen stehen.
        CareUndo.offer(s, c); val token = CareUndo.current!!.token
        CareUndo.offer(s, fed(8, 0)); CareUndo.expire(token)
        assertNotNull(CareUndo.current)
        CareUndo.expire(CareUndo.current!!.token); assertNull(CareUndo.current)
    }

    /** Bei Versorgung wartet der Abgleich 6 Sekunden, sonst 2 – auch wenn danach noch etwas anderes geändert wird. */
    @Test fun syncWaitsLongerForCare() {
        assertEquals(2000L, Account.syncDelay(10_000, 0))
        assertEquals(6000L, Account.syncDelay(10_000, 16_000))
        assertEquals(4000L, Account.syncDelay(12_000, 16_000))
        assertEquals(2000L, Account.syncDelay(15_000, 16_000))
        assertEquals(6000L, CareCheck.UNDO_MS)
    }

    @Test fun refusedAnswer() {
        assertFalse(SyncResponse.isRefused(null))
        assertFalse(SyncResponse.isRefused(JsonNull))
        assertFalse(SyncResponse.isRefused(JsonArray(emptyList())))
        assertFalse(SyncResponse.isRefused(JsonPrimitive(false)))
        assertTrue(SyncResponse.isRefused(JsonPrimitive(true)))
        assertTrue(SyncResponse.isRefused(JsonArray(listOf(JsonPrimitive("care:2026-11-12_futter_xabc")))))
        val r = app.thisdog.data.ThisDogJson.decodeFromString(SyncResponse.serializer(), """{"rev":3,"records":[],"refused":["a"]}""")
        assertTrue(SyncResponse.isRefused(r.refused))
        assertNull(app.thisdog.data.ThisDogJson.decodeFromString(SyncResponse.serializer(), """{"rev":3,"records":[]}""").refused)
    }
}
