package app.thisdog

import app.thisdog.data.DayPlan
import app.thisdog.data.DogStore
import app.thisdog.data.Kinds
import app.thisdog.data.SyncRecord
import app.thisdog.data.ThisDogJson
import app.thisdog.model.*
import app.thisdog.system.Reminders
import java.io.File
import java.nio.file.Files
import java.time.ZoneId
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Termine: „Wer übernimmt?“ und Kommentare (wie TermineTests.swift, nach TERMINE.md). */
class TermineTest {
    private val day = Day(2026, 11, 20)
    private fun file() = File(Files.createTempDirectory("termine").toFile(), "thisdog.json")
    private fun store(now: () -> Double = { System.currentTimeMillis().toDouble() }, f: File = file()) = DogStore(f, now)
    private fun weekly() = DogEvent("evt_ab12", "Tierarzt", "2026-11-06", time = "10:00", repetition = "weekly")

    // MARK: Zuständigkeit

    @Test fun takeID() {
        assertEquals("evt_ab12@2026-11-20", Take.id("evt_ab12", day))
        val s = store()
        s.setTake("evt_ab12", day, 15)
        assertEquals(listOf("evt_ab12@2026-11-20"), s.takes.map { it.id })
        assertEquals(15, s.take("evt_ab12", day)?.who)
        assertNull("nur dieses Vorkommen", s.take("evt_ab12", day.addingDays(7)))
        // L17: Ein einmaliger Termin wird verschoben – die Übernahme bleibt.
        s.save(app.thisdog.model.DogEvent(id = "evt_ab12", title = "Tierarzt", start = day.addingDays(3).iso))
        assertEquals(15, s.take("evt_ab12", day.addingDays(3))?.who)
    }

    @Test fun takeFormat() {
        val o = ThisDogJson.encodeToJsonElement(Take.serializer(), Take("evt_ab12@2026-11-20", "evt_ab12", "2026-11-20", 15)).jsonObject
        assertEquals(setOf("id", "eventID", "d", "who", "u"), o.keys)
        val read = ThisDogJson.decodeFromString(Take.serializer(), """{"id":"evt_ab12@2026-11-20","eventID":"evt_ab12","d":"2026-11-20","who":15,"u":0}""")
        assertEquals(15, read.who); assertEquals(day, read.day)
        assertEquals(read, ThisDogJson.decodeFromString(Take.serializer(), ThisDogJson.encodeToString(Take.serializer(), read)))
    }

    @Test fun nobodyDeletes() {
        val s = store()
        s.setTake("evt_ab12", day, 15)
        s.setTake("evt_ab12", day, null)
        assertNull(s.take("evt_ab12", day))
        assertTrue("als Grabstein", s.outgoingRecords().any { it.kind == "take" && it.id == "evt_ab12@2026-11-20" && it.payload == null })
        // „Niemand“ ohne Datensatz schreibt nichts.
        val t = store()
        t.setTake("evt_x", day, null)
        assertTrue(t.outgoingRecords().isEmpty())
    }

    @Test fun twoDevicesSameTake() {
        val a = store({ 100.0 }); val b = store({ 50.0 })
        a.setTake("evt_ab12", day, 15); b.setTake("evt_ab12", day, 16)
        // Was A schickt, landet bei B auf derselben Kennung; der jüngere gewinnt.
        b.applyIncoming(a.outgoingRecords().map { it.copy(by = 15) }, 1, emptyList())
        assertEquals(1, b.takes.size)
        assertEquals(15, b.take("evt_ab12", day)?.who)
    }

    // MARK: Kommentare

    @Test fun commentFormat() {
        val c = EventComment("cmt_ab12cd", "evt_ab12", "2026-11-20", "Ich kann erst ab 11.", 1731391200000.0)
        val o = ThisDogJson.encodeToJsonElement(EventComment.serializer(), c).jsonObject
        assertEquals(setOf("id", "eventID", "d", "text", "at", "u"), o.keys)
        val json = ThisDogJson.encodeToString(EventComment.serializer(), c)
        assertTrue(json, json.contains("\"at\":1.7313912E12") || json.contains("\"at\":1731391200000"))
        assertEquals(c, ThisDogJson.decodeFromString(EventComment.serializer(), json))
        val read = ThisDogJson.decodeFromString(EventComment.serializer(),
            """{"id":"cmt_ab12cd","eventID":"evt_ab12","d":"2026-11-20","text":"Ich kann erst ab 11.","at":1731391200000,"u":0}""")
        assertEquals(1731391200000.0, read.at, 0.0)
        assertTrue(Regex("^cmt_[a-z0-9]+$").matches(EventComment().id))
    }

    @Test fun commentsByOccurrence() {
        val s = store()
        s.save(weekly())
        s.addComment("evt_ab12", day, "Kann jemand tauschen?")
        s.addComment("evt_ab12", day.addingDays(7), "Nächste Woche ich.")
        s.upsert(Kinds.comment, EventComment("cmt_serie", "evt_ab12", "", "Gilt immer", 1.0))
        s.addComment("evt_anders", day, "Anderer Termin")
        assertEquals(listOf("Gilt immer", "Kann jemand tauschen?"), s.comments("evt_ab12", day, series = true).map { it.text })
        assertEquals(listOf("Gilt immer", "Nächste Woche ich."), s.comments("evt_ab12", day.addingDays(7), series = true).map { it.text })
        assertEquals("einmalige Termine: alle", 3, s.comments("evt_ab12", day, series = false).size)
    }

    @Test fun commentLimits() {
        val s = store()
        assertNull("leer bleibt ungeschrieben", s.addComment("evt_ab12", day, "   "))
        val long = s.addComment("evt_ab12", day, "x".repeat(1500))
        assertEquals(EventComment.MAX, long?.text?.length)
        assertTrue(long!!.at > 0)
        s.deleteComment(long.id)
        assertTrue(s.comments.isEmpty())
        assertTrue(s.outgoingRecords().any { it.kind == "comment" && it.payload == null })
    }

    // MARK: Abgleich

    @Test fun syncOutInAbsorb() {
        val a = store({ 10.0 })
        a.setTake("evt_ab12", day, 15)
        val c = a.addComment("evt_ab12", day, "Hallo")!!
        val out = a.outgoingRecords()
        assertEquals(setOf("take", "comment"), out.map { it.kind }.toSet())
        // Herein bei einem anderen Gerät, mit Autor aus dem Abgleich.
        val b = store()
        b.applyIncoming(out.map { it.copy(by = 7) }, 3, emptyList())
        assertEquals(15, b.take("evt_ab12", day)?.who)
        assertEquals("Hallo", b.comments.single().text)
        assertEquals(7, b.changer(EventComment.KIND, c.id))
        // Über die Datei hinweg erhalten.
        val f = file(); val d = store(f = f)
        d.applyIncoming(out, 1, emptyList())
        val again = store(f = f)
        assertEquals(1, again.takes.size); assertEquals(1, again.comments.size)
        // „Derselbe Hund“: wandert mit.
        val target = store()
        target.absorb(a)
        assertEquals(15, target.take("evt_ab12", day)?.who); assertEquals(1, target.comments.size)
        assertTrue(target.outgoingRecords().any { it.kind == "take" })
        // Ein Grabstein von außen löscht.
        b.applyIncoming(listOf(SyncRecord("take", Take.id("evt_ab12", day), 99.0, 7, null)), 4, emptyList())
        assertNull(b.take("evt_ab12", day))
    }

    @Test fun emptyIgnoresTalk() {
        val s = store()
        s.setTake("evt_ab12", day, 15); s.addComment("evt_ab12", day, "Waise")
        assertTrue("ohne Termin zeigt die App sie nirgends", s.isEmpty)
    }

    @Test fun oldDataUntouched() {
        // Eine Datei aus einer Fassung ohne die neuen Arten lädt wie bisher, und unbekannte Arten bleiben unbeachtet.
        val f = file()
        f.writeText("""{"items":{"event":[{"id":"evt_ab12","title":"Tierarzt","start":"2026-11-20","u":1}],"neu":[{"id":"x"}]},"rev":2}""")
        val s = store(f = f)
        assertEquals("Tierarzt", s.event("evt_ab12")?.title)
        assertTrue(s.takes.isEmpty()); assertTrue(s.comments.isEmpty())
        assertTrue(s.outgoingRecords().isEmpty())
        s.setTake("evt_ab12", day, 15)
        assertEquals(1, store(f = f).events.size)
    }

    // MARK: Anzeige

    @Test fun texts() {
        assertEquals("übernimmst du", EventTalk.takeMeta(true, "Du"))
        assertEquals("übernimmt Andreas", EventTalk.takeMeta(false, "Andreas"))
        assertNull(EventTalk.takeMeta(false, null))
        assertEquals("Tierarzt 10:00 – du übernimmst", EventTalk.planTitle("Tierarzt", "10:00"))
        assertEquals("Tierarzt – du übernimmst", EventTalk.planTitle("Tierarzt", ""))
        assertEquals("Andreas: übernimmt Tierarzt", EventTalk.newsTake("Andreas", "Tierarzt"))
        assertEquals("Anna: „Ich kann erst ab 11.“", EventTalk.newsComment("Anna", "Ich kann erst ab 11.\nNoch was"))
        assertEquals("Fr 20.11.", EventTalk.occurrence(day))
        assertEquals("Übernimmt Andreas", EventTalk.reminderLine("Andreas"))
        val zone = ZoneId.of("Europe/Berlin")
        fun ms(d: Day, h: Int, m: Int) = d.date.atTime(h, m).atZone(zone).toInstant().toEpochMilli().toDouble()
        assertEquals("heute 14:10", EventTalk.relative(ms(day, 14, 10), day, zone))
        assertEquals("gestern 9:05", EventTalk.relative(ms(day.addingDays(-1), 9, 5), day, zone))
        assertEquals("Mo 16.11., 8:00", EventTalk.relative(ms(Day(2026, 11, 16), 8, 0), day, zone))
    }

    @Test fun reminderSaysWhoTakes() {
        val e = CalendarBuilder.occurrences(weekly(), day).first { it.start == day }
        assertEquals("Um 10:00 Uhr", Reminders.body(e))
        assertEquals("Um 10:00 Uhr · Übernimmt Andreas", Reminders.body(e, "Andreas"))
    }

    @Test fun planShowsMyTakes() {
        val s = store()
        s.save(weekly())
        s.save(DogEvent("evt_einmal", "Friseur", day.iso))
        s.setTake("evt_ab12", day, 15)
        s.setTake("evt_einmal", day, 16)
        val rows = DayPlan(s, day, me = 15).rows.filter { it.kind == DayPlan.Kind.TAKE }
        assertEquals(listOf("Tierarzt 10:00 – du übernimmst"), rows.map { it.title })
        assertEquals("evt_ab12", rows.single().eventID); assertEquals(day, rows.single().occurrence)
        assertFalse(rows.single().done)
        assertEquals("kein Haken offen", DayPlan(s, day).open, DayPlan(s, day, me = 15).open)
        assertTrue("ohne Konto keine", DayPlan(s, day).rows.none { it.kind == DayPlan.Kind.TAKE })
        assertTrue("andere Woche", DayPlan(s, day.addingDays(7), me = 15).rows.none { it.kind == DayPlan.Kind.TAKE })
        assertNotNull(DayPlan(s, day, me = 16).rows.singleOrNull { it.kind == DayPlan.Kind.TAKE })
    }
}
