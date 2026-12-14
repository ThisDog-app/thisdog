package app.thisdog

import app.thisdog.data.DogStore
import app.thisdog.data.Feed
import app.thisdog.data.Kinds
import app.thisdog.data.SyncRecord
import app.thisdog.data.ThisDogJson
import app.thisdog.model.*
import java.io.File
import java.nio.file.Files
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Der Feed „Neues“: Reaktionen, Kommentare, Nachtragen und Verschieben von Versorgung, Gruppierung (wie FeedTests.swift). */
class FeedTest {
    private val day = Day(2026, 11, 12)
    private fun store(now: () -> Double = { System.currentTimeMillis().toDouble() }) =
        DogStore(File(Files.createTempDirectory("feed").toFile(), "thisdog.json"), now)
    private fun ms(d: Day, h: Int, m: Int) = d.date.atTime(h, m).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()
    private fun <T : SyncedItem> incoming(s: DogStore, k: app.thisdog.data.Kind<T>, item: T, by: Int, u: Double = 5.0) =
        s.applyIncoming(listOf(SyncRecord(k.name, item.id, u, by, ThisDogJson.encodeToJsonElement(k.serializer, item))), s.rev + 1, emptyList())

    @Test fun kennungenWieAufIOS() {
        val ref = FeedRef(FeedRef.REPORT, "rep_abc")
        assertEquals("report/rep_abc", ref.key)
        assertEquals("report/rep_abc@5", Reaction.id(ref, 5))
        assertTrue(Regex("^report/rep_abc#[a-z0-9]{8}$").matches(Reply.newID(ref)))
        assertEquals(ref, FeedRef.parse("report/rep_abc"))
        assertEquals(FeedRef("care", "2026-11-12_futter_0800"), FeedRef.parse("care/2026-11-12_futter_0800"))
        assertNull(FeedRef.parse("event/evt_1"))
        assertNull(FeedRef.parse("report/"))
        assertNull(FeedRef.parse(null))
        assertEquals("herz", Sticker.icon("icon:herz"))
        assertNull(Sticker.icon("🐶"))
    }

    @Test fun reagierenSchaltetUmUndErsetzt() {
        val s = store()
        val ref = FeedRef(FeedRef.WALK, "walk_1")
        s.react(ref, 3, Reaction.LIKE)
        assertEquals(listOf("❤️"), s.reactions(ref).map { it.emoji })
        s.react(ref, 3, "😂")
        assertEquals(listOf("😂"), s.reactions(ref).map { it.emoji })
        s.react(ref, 3, "😂")
        assertTrue(s.reactions(ref).isEmpty())
        // Gelöscht reist als Grabstein mit.
        assertTrue(s.outgoingRecords().any { it.kind == Reaction.KIND && it.id == "walk/walk_1@3" && it.payload == null })
    }

    @Test fun kommentareImAbgleich() {
        val s = store()
        val ref = FeedRef(FeedRef.REPORT, "rep_1")
        assertNull(s.reply(ref, "   "))
        val r = s.reply(ref, "Wie süß!")!!
        s.reply(ref, "", "icon:herz")
        assertEquals(listOf("Wie süß!", ""), s.replies(ref).map { it.text })
        val out = s.outgoingRecords().first { it.id == r.id }
        assertEquals(Reply.KIND, out.kind)
        // Was von iOS kommt, liest Android genauso.
        val other = store()
        other.applyIncoming(listOf(out), 1, emptyList())
        assertEquals("Wie süß!", other.replies(ref).single().text)
    }

    @Test fun versorgungUeberDieTagesgrenzeVerschieben() {
        val s = store()
        s.save(Handover(meals = listOf(Meal("08:00", "200 g"))))
        val id = s.addCare(ms(day, 8, 5), Care.FEED, meal = "08:00")
        assertEquals("2026-11-12_futter_0800", id)
        // Dieselbe Mahlzeit noch einmal: zusätzlich statt überschrieben.
        val extra = s.addCare(ms(day, 8, 30), Care.FEED, meal = "08:00")
        assertTrue(extra.startsWith("2026-11-12_futter_x"))
        // Auf den Vortag: neue Kennung, alte weg.
        val moved = s.move(s.care(id)!!, ms(day.addingDays(-1), 7, 50))
        assertEquals("2026-11-11_futter_0800", moved)
        assertNull(s.care(id))
        assertEquals("2026-11-11", s.care(moved)!!.d)
        // Gleicher Tag: nur die Zeit.
        assertEquals(moved, s.move(s.care(moved)!!, ms(day.addingDays(-1), 7, 40)))
        // Auf einen Tag, an dem die Mahlzeit schon abgehakt ist: zusätzlich.
        s.addCare(ms(day, 8, 0), Care.FEED, meal = "08:00")
        val clash = s.move(s.care(moved)!!, ms(day, 9, 0))
        assertTrue(clash.startsWith("2026-11-12_futter_x"))
        assertEquals("", s.care(clash)!!.slot)
        // Gabe: Kennung aus Tag, Medikament, Uhrzeit.
        val med = s.addCare(ms(day, 20, 10), Care.MED, med = "meds_a", slot = "20:00", note = " halbe ")
        assertEquals("2026-11-12_med_meds_a_2000", med)
        assertEquals("halbe", s.care(med)!!.note)
        assertEquals("2026-11-13_med_meds_a_2000", s.move(s.care(med)!!, ms(day.addingDays(1), 20, 0)))
    }

    @Test fun feedNachTagenUndUngelesen() {
        val now = ms(day, 18, 0)
        val s = store { now }
        s.save(Report(id = "rep_1", d = day.iso, time = "12:00", text = "Alles gut"))
        incoming(s, Kinds.report, Report(id = "rep_2", d = day.addingDays(-1).iso, time = "09:00", text = "Gestern"), by = 2, u = now - 1000)
        incoming(s, Kinds.walk, Walk("walk_1", ms(day, 7, 0), ms(day, 7, 40), 2400.0, 2100.0, ""), by = 2, u = now - 500)
        // Älter als 30 Tage: nicht im Feed.
        s.save(Report(id = "rep_alt", d = day.addingDays(-40).iso, time = "10:00"))
        val items = Feed.items(listOf(s), me = 1, now = now)
        assertEquals(listOf("rep_1", "walk_1", "rep_2"), items.map { it.id })
        assertNull(items.first().by)
        assertEquals(2, items[1].by)
        val groups = Feed.grouped(items)
        assertEquals(listOf(day, day.addingDays(-1)), groups.map { it.first })
        // Ungelesen: nur, was andere beitragen, nach dem Stand.
        assertEquals(2, Feed.unread(listOf(s), 1, seen = now - 5000, now = now))
        assertEquals(1, Feed.unread(listOf(s), 1, seen = now - 800, now = now))
        incoming(s, Kinds.reaction, Reaction.of(FeedRef(FeedRef.REPORT, "rep_1"), 2, "😍"), by = 2, u = now)
        assertEquals(1, Feed.unread(listOf(s), 1, seen = now - 1, now = now))
    }

    @Test fun eineRundeMitZweiHundenStehtEinmalDa() {
        val now = ms(day, 18, 0)
        val a = store { now }; val b = store { now }
        val w = Walk("walk_9", ms(day, 7, 0), ms(day, 8, 0), 3600.0, 4000.0, "")
        a.save(w); b.save(w)
        val items = Feed.items(listOf(a, b), me = 1, now = now)
        assertEquals(1, items.size)
        assertEquals(2, items.single().dogs.size)
        assertEquals(a, Feed.home(listOf(a, b), FeedRef(FeedRef.WALK, "walk_9"), b))
        assertNotNull(items.single().ref)
        assertNotEquals(Feed.Kind.CARE, items.single().kind)
    }
}
