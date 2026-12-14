package app.thisdog

import app.thisdog.data.BillingCSV
import app.thisdog.data.DogStore
import app.thisdog.data.ThisDogJson
import app.thisdog.model.*
import java.io.File
import java.nio.file.Files
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Termin-Serien: „Nur dieser Termin“, „Dieser und alle folgenden“, „Alle Termine“ – und die gemeinsamen Beispiele, die
 * iOS genauso lesen muss (`tests/gemeinsam/`). Gegenstück: SeriesTests.swift.
 */
class SerienTest {
    /** Eine Datei aus `tests/gemeinsam/` im Repo – dieselbe, die die iOS-Tests lesen. Gradle startet in `android/app`. */
    private fun shared(name: String): JsonObject {
        val file = listOf("../../tests/gemeinsam/$name", "../tests/gemeinsam/$name", "tests/gemeinsam/$name").map(::File).first { it.exists() }
        return ThisDogJson.parseToJsonElement(file.readText()).jsonObject
    }

    private fun store() = DogStore(File(Files.createTempDirectory("serien").toFile(), "thisdog.json"))
    private val thursday = Day(2026, 11, 5)
    private fun series() = DogEvent(id = "evt_hs", title = "Hundeschule", start = thursday.iso, time = "18:00", endTime = "19:00", repetition = "weekly")
    private fun days(s: DogStore, id: String? = null) = CalendarBuilder.expand(s.events, Day(2026, 11, 14))
        .filter { id == null || it.eventID == id }.filter { it.start <= Day(2026, 12, 10) }.map { it.start.iso }
    private fun String.s(o: JsonObject) = o[this]!!.jsonPrimitive.content

    // MARK: Gemeinsame Beispiele

    @Test fun sharedSeries() {
        val file = shared("serien.json")
        val events = ThisDogJson.decodeFromJsonElement(ListSerializer(DogEvent.serializer()), file["datensaetze"]!!)
        val today = Day.parse("heute".s(file))!!

        assertEquals(file["abgesagt"]!!.jsonArray.map { it.jsonPrimitive.content }.sorted(), events.filter { it.isCancelled }.map { it.id }.sorted())
        for ((id, pair) in file["ausnahmen"]!!.jsonObject) {
            val x = events.first { it.id == id }.exceptionOf!!
            assertEquals(pair.jsonArray.map { it.jsonPrimitive.content }, listOf(x.first, x.second.iso))
        }
        assertFalse(events.first { it.id == "evt_x@morgen" }.isException)

        val got = CalendarBuilder.expand(events, today).sortedWith(compareBy({ it.start }, { it.id }))
            .map { listOf(it.id, it.eventID ?: "", it.title, it.start.iso, it.end.iso, it.time, it.endTime, it.original?.iso ?: "") }
        val want = file["vorkommen"]!!.jsonArray.map { it.jsonObject }
            .map { o -> listOf("id", "eventID", "title", "start", "end", "time", "endTime", "original").map { k -> k.s(o) } }
        assertEquals(want, got)
    }

    @Test fun sharedBilling() {
        for (fall in shared("abrechnung.json")["faelle"]!!.jsonArray.map { it.jsonObject }) {
            val blocks = fall["hunde"]!!.jsonArray.map { it.jsonObject }.map { h ->
                "hund".s(h) to (h["zeilen"] as JsonArray).map { it.jsonObject }.map { z ->
                    BillingCSV.Row(Day.parse("tag".s(z))!!, BillingCSV.Kind.of("art".s(z)), z["minuten"]!!.jsonPrimitive.int,
                        z["meter"]!!.jsonPrimitive.double, z["betrag"]!!.jsonPrimitive.double)
                }
            }
            val want = fall["csv"]!!.jsonArray.joinToString("\n") { it.jsonPrimitive.content } + "\n"
            assertEquals("name".s(fall), want, BillingCSV.text(blocks))
        }
    }

    // MARK: Nur dieser Termin

    @Test fun onlyThis() {
        val s = store()
        val ev = series()
        s.save(ev)
        val day = Day(2026, 11, 12)
        s.setTake(ev.id, day, 4)
        s.addComment(ev.id, day, "Ich bring sie hin")
        val shown = s.shown(ev, day)
        assertEquals("2026-11-12", shown.start); assertEquals(Repetition.WEEKLY, shown.rule)
        s.saveOccurrence(shown.copy(start = "2026-11-13", time = "17:00"), ev, day)

        val x = s.event("evt_hs@2026-11-12")!!
        assertTrue(x.repetition.isEmpty() && x.start == "2026-11-13" && x.exceptionOf?.first == "evt_hs")
        assertEquals(Repetition.WEEKLY, s.event(ev.id)?.rule)
        assertEquals(listOf("2026-11-05", "2026-11-13", "2026-11-19", "2026-11-26", "2026-12-03", "2026-12-10"), days(s))
        val entry = CalendarBuilder.expand(s.events, day).first { it.start == Day(2026, 11, 13) }
        assertEquals(ev.id, entry.eventID); assertEquals(day, entry.occurrenceDay); assertEquals("17:00", entry.time)
        assertEquals(4, s.take(ev.id, entry.occurrenceDay)?.who)
        assertEquals(listOf("Ich bring sie hin"), s.comments(ev.id, entry.occurrenceDay, true).map { it.text })
        assertEquals("2026-11-13", s.shown(ev, day).start)
    }

    @Test fun cancelOne() {
        val s = store()
        val ev = series()
        s.save(ev)
        s.cancelOccurrence(ev, Day(2026, 11, 19))
        assertEquals(listOf("2026-11-05", "2026-11-12", "2026-11-26", "2026-12-03", "2026-12-10"), days(s))
        val x = s.event("evt_hs@2026-11-19")!!
        assertTrue(x.isCancelled); assertEquals("Hundeschule", x.title)
        // Was eine ältere Fassung damit macht: ohne Beginn kein Vorkommen, kein Absturz.
        assertNull(x.startDay)
        val sent = s.outgoingRecords().first { it.id == "evt_hs@2026-11-19" }
        assertEquals("event", sent.kind); assertNotNull(sent.payload)
    }

    // MARK: Dieser und alle folgenden

    @Test fun following() {
        val s = store()
        val ev = series()
        s.save(ev)
        val split = Day(2026, 11, 19)
        s.setTake(ev.id, Day(2026, 11, 12), 1)
        s.setTake(ev.id, Day(2026, 11, 26), 2)
        s.addComment(ev.id, Day(2026, 11, 26), "Danach Leckerli")
        s.cancelOccurrence(ev, Day(2026, 12, 3))

        s.saveFollowing(s.shown(ev, split).copy(title = "Hundeschule (neu)", time = "19:00", endTime = "20:00"), ev, split)

        val old = s.event(ev.id)!!
        assertEquals("2026-11-18", old.repeatUntil); assertEquals("Hundeschule", old.title)
        val next = s.events.first { it.title == "Hundeschule (neu)" }
        assertNotEquals(ev.id, next.id); assertEquals("2026-11-19", next.start); assertEquals(Repetition.WEEKLY, next.rule); assertFalse(next.isException)
        assertEquals(listOf("2026-11-05", "2026-11-12"), days(s, ev.id))
        assertEquals(listOf("2026-11-19", "2026-11-26", "2026-12-10"), days(s, next.id))
        assertEquals(1, s.take(ev.id, Day(2026, 11, 12))?.who)
        assertEquals(2, s.take(next.id, Day(2026, 11, 26))?.who)
        assertEquals(listOf("Danach Leckerli"), s.comments(next.id, Day(2026, 11, 26), true).map { it.text })
        assertEquals(true, s.event("${next.id}@2026-12-03")?.isCancelled)
        assertNull(s.event("evt_hs@2026-12-03"))
    }

    @Test fun followingFromFirst() {
        val s = store()
        val ev = series()
        s.save(ev)
        s.saveFollowing(s.shown(ev, thursday).copy(title = "Welpenkurs"), ev, thursday)
        assertEquals(listOf(ev.id), s.events.map { it.id }); assertEquals("Welpenkurs", s.events[0].title)
    }

    // MARK: Alle Termine

    @Test fun all() {
        val s = store()
        val ev = series()
        s.save(ev)
        s.setTake(ev.id, Day(2026, 11, 19), 3)
        s.saveAll(s.shown(ev, Day(2026, 11, 12)).copy(start = "2026-11-13", title = "Hundeschule freitags"), ev, Day(2026, 11, 12))
        val e = s.event(ev.id)!!
        assertEquals("2026-11-06", e.start); assertEquals("Hundeschule freitags", e.title); assertEquals(Repetition.WEEKLY, e.rule)
        assertEquals(3, s.take(ev.id, Day(2026, 11, 20))?.who)
        assertNull(s.take(ev.id, Day(2026, 11, 19)))
    }

    // MARK: Löschen

    @Test fun delete() {
        val s = store()
        val ev = series()
        s.save(ev)
        s.cancelOccurrence(ev, Day(2026, 11, 12))
        s.saveOccurrence(ev.occurrence(Day(2026, 11, 27)), ev, Day(2026, 11, 26))
        s.deleteFollowing(ev, Day(2026, 11, 19))
        assertEquals("2026-11-18", s.event(ev.id)?.repeatUntil)
        assertNull(s.event("evt_hs@2026-11-26"))
        assertEquals(true, s.event("evt_hs@2026-11-12")?.isCancelled)
        assertEquals(listOf("2026-11-05"), days(s))
        s.deleteSeries(s.event(ev.id)!!)
        assertTrue(s.events.isEmpty())
    }
}
