package app.thisdog

import app.thisdog.data.Billing
import app.thisdog.data.DayPlan
import app.thisdog.data.DogStore
import app.thisdog.data.Dogs
import app.thisdog.data.Kinds
import app.thisdog.data.SyncRecord
import app.thisdog.data.ThisDogJson
import app.thisdog.model.*
import java.io.File
import java.nio.file.Files
import java.time.YearMonth
import java.time.ZoneId
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Alltag für Besitzer:innen und Hundesitter:innen: Tagesplan, Versorgung, Läufigkeit, Abrechnung, Runden mit Markierungen (wie AlltagTests.swift). */
class AlltagTest {
    private val day = Day(2026, 11, 12)
    private fun store(now: () -> Double = { System.currentTimeMillis().toDouble() }) =
        DogStore(File(Files.createTempDirectory("alltag").toFile(), "thisdog.json"), now)
    private fun ms(d: Day, h: Int, m: Int) = d.date.atTime(h, m).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()
    /** Ein Datensatz, den jemand anderes (`by`) geschrieben hat, wie er aus dem Abgleich kommt. */
    private fun <T : SyncedItem> incoming(s: DogStore, k: app.thisdog.data.Kind<T>, item: T, by: Int, u: Double = 5.0) =
        s.applyIncoming(listOf(SyncRecord(k.name, item.id, u, by, ThisDogJson.encodeToJsonElement(k.serializer, item))), s.rev + 1, emptyList())

    // MARK: Kennungen und Formate

    @Test fun careIDs() {
        assertEquals("2026-11-12_futter_0700", Care.mealID(day, "0700"))
        assertEquals("2026-11-12_med_meds_abc_0800", Care.medID(day, "meds_abc", "08:00"))
        val extra = Care.extraID(day)
        assertTrue(extra, Regex("^2026-11-12_futter_x[a-z0-9]{6}$").matches(extra))
        assertTrue(Care.extraID(day) != Care.extraID(day))
    }

    @Test fun careFormat() {
        val c = Care("2026-11-12_futter_0", "2026-11-12", "futter", "07:00", 1731391200000.0)
        val o = ThisDogJson.encodeToJsonElement(Care.serializer(), c).jsonObject
        assertEquals(setOf("id", "d", "what", "slot", "at", "medID", "note", "u"), o.keys)
        // Unbekannte Felder stören nicht, fehlende bekommen Vorgaben.
        val read = ThisDogJson.decodeFromString(Care.serializer(), """{"id":"x","d":"2026-11-12","what":"med","neu":1,"u":0}""")
        assertEquals("med", read.what); assertEquals("", read.slot); assertEquals(0.0, read.at, 0.0)
    }

    @Test fun handoverFormat() {
        val h = Handover(meals = listOf(Meal("07:00", "120 g Trockenfutter")), food = "Trocken")
        val o = ThisDogJson.encodeToJsonElement(Handover.serializer(), h).jsonObject
        assertEquals("handover", o["id"].toString().trim('"'))
        assertEquals(setOf("id", "meals", "food", "treats", "routine", "commands", "quirks", "leash", "home", "contacts", "notes", "u"), o.keys)
        val s = store()
        s.save(h.copy(id = "anders"))
        assertEquals("Die Übergabe hat immer die Kennung handover", listOf("handover"), s.list(Kinds.handover).map { it.id })
        assertEquals("120 g Trockenfutter", s.handover.meals.single().amount)
    }

    @Test fun walkMarksAndManualRoundTrip() {
        // Eine alte Runde ohne die neuen Felder bleibt lesbar.
        val old = ThisDogJson.decodeFromString(Walk.serializer(), """{"id":"walk_1","start":1000,"end":2000,"seconds":60,"meters":500,"path":"","u":3}""")
        assertTrue(old.marks.isEmpty()); assertFalse(old.manual)
        val w = old.copy(marks = listOf(WalkMark(1500.0, WalkMark.PIPI, 48.1, 16.3), WalkMark(1600.0, WalkMark.VOMIT)), manual = true)
        val json = ThisDogJson.encodeToString(Walk.serializer(), w)
        assertTrue(json, json.contains("\"marks\":[{\"t\":1500.0,\"k\":\"pipi\",\"lat\":48.1,\"lng\":16.3},{\"t\":1600.0,\"k\":\"erbrochen\"}]"))
        assertTrue(json.contains("\"manual\":true"))
        assertEquals(w, ThisDogJson.decodeFromString(Walk.serializer(), json))
    }

    @Test fun medicationTimes() {
        val old = ThisDogJson.decodeFromString(Medication.serializer(), """{"id":"meds_1","name":"Antibiotikum","u":1}""")
        assertTrue(old.times.isEmpty())
        val m = Medication("meds_1", "Antibiotikum", "1 Tablette", "2026-11-10", "2026-11-14", listOf("08:00", "20:00"))
        assertTrue(m.runs(day)); assertTrue(m.runs(Day(2026, 11, 14)))
        assertFalse(m.runs(Day(2026, 11, 9))); assertFalse(m.runs(Day(2026, 11, 15)))
        // Leeres „bis“: laufend; leeres „ab“: schon jetzt.
        assertTrue(m.copy(to = "").runs(Day(2027, 1, 1)))
        assertTrue(m.copy(from = "", to = "").runs(day))
        assertFalse("ohne Uhrzeiten keine Gaben", m.copy(times = emptyList()).runs(day))
    }

    // MARK: Tagesplan

    @Test fun planWithMeals() {
        val s = store()
        s.save(Handover(meals = listOf(Meal("18:00", "100 g"), Meal("07:00", "120 g"))))
        val plan = DayPlan(s, day)
        assertEquals("nach Uhrzeit, Kennung nach Uhrzeit", listOf("2026-11-12_futter_0700", "2026-11-12_futter_1800"), plan.meals.map { it.id })
        assertEquals(0, plan.meals.count { it.done })
        s.toggleCare(plan.meals.first().care!!)
        val after = DayPlan(s, day)
        assertTrue(after.meals.first().done)
        assertNull("ich war es", after.meals.first().doneBy)
        assertNotNull(after.meals.first().doneAt)
        assertTrue(after.summary, after.summary.startsWith("1 von 2 Mahlzeiten"))
        // Noch einmal: rückgängig, als Grabstein.
        s.toggleCare(after.meals.first().care!!)
        assertFalse(DayPlan(s, day).meals.first().done)
        assertTrue(s.outgoingRecords().any { it.id == "2026-11-12_futter_0700" && it.payload == null })
    }

    @Test fun twoDevicesSameMeal() {
        val a = store { 100.0 }; val b = store { 50.0 }
        a.save(Handover(meals = listOf(Meal("07:00", "120 g")))); b.save(Handover(meals = listOf(Meal("07:00", "120 g"))))
        a.toggleCare(DayPlan(a, day).meals.single().care!!)
        b.toggleCare(DayPlan(b, day).meals.single().care!!)
        // Was A schickt, landet bei B auf derselben Kennung: eine Mahlzeit, kein Doppel.
        b.applyIncoming(a.outgoingRecords().filter { it.kind == "care" }.map { it.copy(by = 7) }, 1, emptyList())
        assertEquals(1, b.cares.size)
        assertEquals(7, DayPlan(b, day).meals.single().doneBy)
    }

    @Test fun planWithoutMeals() {
        val s = store()
        val plan = DayPlan(s, day)
        val feed = plan.rows.single { it.kind == DayPlan.Kind.FEED }
        assertEquals("Füttern", feed.title); assertFalse(feed.done); assertEquals(0, feed.count)
        s.feedExtra(day); s.feedExtra(day)
        val again = DayPlan(s, day).rows.single { it.kind == DayPlan.Kind.FEED }
        assertTrue(again.done); assertEquals(2, again.count)
        assertEquals("andere Tage zählen nicht", 0, DayPlan(s, day.addingDays(1)).rows.single { it.kind == DayPlan.Kind.FEED }.count)
    }

    @Test fun planMedsInsideAndOutside() {
        val s = store()
        s.save(Medication("meds_a", "Antibiotikum", "1 Tablette", "2026-11-10", "2026-11-12", listOf("20:00", "08:00")))
        s.save(Medication("meds_b", "Salbe", "", "2026-11-13", "", listOf("09:00")))
        s.save(Medication("meds_c", "Ohne Uhrzeit", "", "", "", emptyList()))
        val meds = DayPlan(s, day).rows.filter { it.kind == DayPlan.Kind.MED }
        assertEquals(listOf("2026-11-12_med_meds_a_0800", "2026-11-12_med_meds_a_2000"), meds.map { it.id })
        assertEquals("Antibiotikum 1 Tablette", meds.first().title)
        assertTrue(DayPlan(s, day).summary.endsWith("Medikament offen"))
        assertEquals(listOf("2026-11-13_med_meds_b_0900"), DayPlan(s, day.addingDays(1)).rows.filter { it.kind == DayPlan.Kind.MED }.map { it.id })
        s.toggleCare(meds.first().care!!)
        assertEquals("med", s.care("2026-11-12_med_meds_a_0800")?.what)
        assertEquals("meds_a", s.care("2026-11-12_med_meds_a_0800")?.medID)
        assertEquals("08:00", s.care("2026-11-12_med_meds_a_0800")?.slot)
        // Gegebenes fehlt in den Erinnerungen.
        assertEquals(listOf("2026-11-12_med_meds_a_2000", "2026-11-13_med_meds_b_0900"), DayPlan.doses(s, day, 2).map { it.careID })
    }

    @Test fun planWalkAndDues() {
        val s = store()
        assertFalse(DayPlan(s, day).rows.single { it.kind == DayPlan.Kind.WALK }.done)
        s.save(Walk("walk_1", ms(day, 8, 0), ms(day, 8, 42), 42 * 60.0, 2100.0, ""))
        s.save(Walk("walk_0", ms(day.addingDays(-1), 8, 0), ms(day.addingDays(-1), 9, 0), 3600.0, 3000.0, ""))
        val walk = DayPlan(s, day).rows.single { it.kind == DayPlan.Kind.WALK }
        assertTrue(walk.done); assertEquals(1, walk.count); assertEquals("Eine Runde, 42 Min.", walk.detail)
        s.save(Vaccination("vac_1", "Tollwut", "2025-11-01", "2026-11-01"))
        s.save(Vaccination("vac_2", "Staupe", "2025-12-01", "2026-12-01"))
        val dues = DayPlan(s, day).rows.filter { it.kind == DayPlan.Kind.DUE }
        assertEquals("nur bis heute fällig", listOf("due_vac_1"), dues.map { it.dueID })
    }

    // MARK: Läufigkeit

    @Test fun heatForecast() {
        assertNull(HeatForecast.of(emptyList()))
        val one = listOf(Heat("heat_1", "2026-03-02", "2026-03-23"))
        assertEquals(Day(2026, 3, 2).addingDays(182), HeatForecast.of(one)!!.start)
        assertEquals(21, HeatForecast.length(one))
        val two = listOf(Heat("heat_1", "2025-09-01", "2025-09-19"), Heat("heat_2", "2026-03-01", ""))
        val f = HeatForecast.of(two)!!
        val gap = Day(2025, 9, 1).daysUntil(Day(2026, 3, 1))
        assertEquals(Day(2026, 3, 1).addingDays(gap), f.start)
        assertEquals("nur abgeschlossene zählen für die Dauer", 18, f.start.daysUntil(f.end))
    }

    @Test fun heatInCalendar() {
        val s = store()
        s.save(Heat("heat_1", "2026-05-01", "2026-05-20"))
        assertTrue("nur bei Hündinnen", s.heatEntries(day).isEmpty())
        s.save(DogProfile(name = "Luna", sex = "f"))
        val entries = s.heatEntries(day)
        assertEquals(listOf("Läufigkeit", "Läufigkeit erwartet"), entries.map { it.title })
        assertTrue(entries.all { it.kind == EntryKind.HEALTH && !it.isEditable })
        // Liegt die erwartete schon hinter uns, steht sie nicht mehr da.
        assertEquals(listOf("Läufigkeit"), s.heatEntries(Day(2027, 6, 1)).map { it.title })
        assertTrue(s.ownEntries.any { it.title == "Läufigkeit" })
    }

    // MARK: Abrechnung

    @Test fun billingOnlyMineInMonth() {
        val s = store()
        val nov = Day(2026, 11, 3)
        s.save(Walk("walk_mine", ms(nov, 9, 0), ms(nov, 9, 30), 30 * 60.0, 1500.0, ""))
        s.save(Walk("walk_oct", ms(Day(2026, 10, 30), 9, 0), ms(Day(2026, 10, 30), 10, 0), 3600.0, 3000.0, ""))
        incoming(s, Kinds.walk, Walk("walk_owner", ms(nov, 18, 0), ms(nov, 19, 0), 3600.0, 4000.0, ""), by = 1)
        s.save(Care(Care.mealID(Day(2026, 11, 4), "0700"), "2026-11-04", Care.FEED, "07:00", ms(Day(2026, 11, 4), 7, 5)))
        incoming(s, Kinds.care, Care(Care.mealID(nov, "1800"), nov.iso, Care.FEED, "18:00", 1.0), by = 1)

        val b = Billing(s, "Luna", YearMonth.of(2026, 11), me = 2, hourly = 12.0, perVisit = 5.0)
        assertEquals(listOf("walk_mine"), b.walks.map { it.id })
        assertEquals(1, b.cares.size)
        assertEquals(30, b.minutes)
        assertEquals("Tage mit eigener Runde oder Versorgung", listOf(nov, Day(2026, 11, 4)), b.days)
        assertEquals(12.0 * 0.5 + 5.0 * 2, b.total, 0.001)
        val csv = b.csv().lines()
        assertEquals("Datum;Hund;Art;Minuten;km;Betrag", csv[0])
        assertTrue(csv.toString(), csv.contains("03.11.2026;Luna;Runde;30;1,50;6,00"))
        assertTrue(csv.toString(), csv.contains("Summe;;;30;1,50;16,00"))

        // Mit Betreuungszeitraum zählen dessen Tage im Monat.
        val span = listOf(Dogs.SitterSpan("Anna", Day(2026, 10, 28), Day(2026, 11, 5), mine = true), Dogs.SitterSpan("Ben", Day(2026, 11, 1), Day(2026, 11, 30), mine = false))
        assertEquals(5, Billing(s, "Luna", YearMonth.of(2026, 11), 2, span).days.size)
    }

    // MARK: Abgleich

    @Test fun emptinessAndAbsorbWithNewKinds() {
        val s = store()
        assertTrue(s.isEmpty)
        s.save(Report(text = "Alles gut"))
        assertFalse("ein Bericht zählt", s.isEmpty)
        val t = store()
        t.feedExtra(day)
        assertFalse("Versorgung zählt", t.isEmpty)
        val u = store(); u.save(Heat(from = "2026-01-01")); assertFalse(u.isEmpty)
        val v = store(); v.save(DogDoc(title = "Impfpass", jpeg = "abc")); assertFalse(v.isEmpty)
        val w = store(); w.save(Handover(notes = "Schlüssel bei Nachbar:innen")); assertTrue("die Übergabe allein ist kein Hund", w.isEmpty)

        val pack = store()
        pack.absorb(s); pack.absorb(t); pack.absorb(w)
        assertEquals(1, pack.reports.size); assertEquals(1, pack.cares.size)
        assertEquals("Schlüssel bei Nachbar:innen", pack.handover.notes)
        assertTrue(pack.outgoingRecords().map { it.kind }.containsAll(listOf("report", "care", "handover")))
    }

    @Test fun switchPackClearsNewKinds() {
        val s = store()
        s.save(Report(text = "x")); s.feedExtra(day)
        s.switchPack(3, keepLocal = false)
        assertTrue(s.reports.isEmpty() && s.cares.isEmpty())
    }

    @Test fun newKindsSurviveRestart() {
        val dir = Files.createTempDirectory("alltag").toFile()
        val s = DogStore(File(dir, "thisdog.json"))
        s.save(Report(id = "rep_1", text = "Hallo")); s.save(Handover(meals = listOf(Meal("07:00", "1 Napf"))))
        val again = DogStore(File(dir, "thisdog.json"))
        assertEquals("Hallo", again.reports.single().text)
        assertEquals("1 Napf", again.handover.meals.single().amount)
    }

    // MARK: Betreuung im Kalender

    @Test fun sitterSpansInCalendar() {
        val dogs = Dogs(Files.createTempDirectory("hunde").toFile())
        dogs.active.save(DogProfile(name = "Luna"))
        dogs.sitterSpans = mapOf(dogs.active.id to listOf(Dogs.SitterSpan("Anna", Day(2026, 11, 14), Day(2026, 11, 18), mine = false),
            Dogs.SitterSpan("Ben", null, null, mine = false)))
        val e = dogs.entries(emptyList()).filter { it.id.startsWith("sit_") }
        assertEquals(listOf("Betreuung: Anna"), e.map { it.title })
        assertEquals(EntryKind.PERSONAL, e.single().kind); assertFalse(e.single().isEditable)
        dogs.sitterSpans = mapOf(dogs.active.id to listOf(Dogs.SitterSpan("Anna", Day(2026, 11, 14), Day(2026, 11, 18), mine = true)))
        assertEquals(listOf("Du betreust Luna"), dogs.entries(emptyList()).filter { it.id.startsWith("sit_") }.map { it.title })
    }

    // MARK: Bilder

    @Test fun imageFitsUnderLimit() {
        assertEquals(1600 to 1200, ImageFit.start(4000, 3000, ImageFit.DOC_EDGE))
        assertEquals(800 to 600, ImageFit.start(800, 600, ImageFit.DOC_EDGE))
        // Ein Kodierer, dessen Länge mit der Fläche wächst: Es wird so lange kleiner, bis es passt.
        var tried = 0
        val out = ImageFit.fit(4000, 3000, ImageFit.REPORT_EDGE, ImageFit.REPORT_LIMIT, { w, h -> tried++; "x".repeat(w * h / 4) }) { it.length }
        assertNotNull(out)
        assertTrue(out!!.length <= ImageFit.REPORT_LIMIT)
        assertTrue("erst verkleinert, dann weiter", tried > 1)
        assertNull("was nie passt, gibt es nicht", ImageFit.fit(4000, 3000, 1600, 10, { w, h -> "x".repeat(w * h) }) { it.length })
    }
}
