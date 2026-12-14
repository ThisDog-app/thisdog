package app.thisdog

import app.thisdog.data.Dogs
import app.thisdog.model.CalendarEntry
import app.thisdog.model.Day
import app.thisdog.model.DogEvent
import app.thisdog.model.EntryKind
import app.thisdog.model.FeedRef
import app.thisdog.system.Reminders
import app.thisdog.ui.AppTab
import app.thisdog.ui.Ziel
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

/** Wohin das Antippen einer Mitteilung führt – dieselben Fälle wie NoticeTargetTests.swift auf iOS. */
class ZielTest {
    private fun ziel(werte: Map<String, String>, text: String = "") = Ziel.aus({ werte[it] }, text)

    @Test fun ausDemRudel() {
        assertEquals(Ziel(AppTab.KALENDER, Ziel.Zeige.Termin("evt_9", null), pack = 7), ziel(mapOf("pack" to "7", "by" to "2", "kind" to "termine", "ref" to "evt_9")))
        assertEquals(Ziel(AppTab.KALENDER, pack = 7), ziel(mapOf("pack" to "7", "kind" to "termine")))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Gesundheit, pack = 7), ziel(mapOf("pack" to "7", "kind" to "tagebuch")))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Gesundheit, pack = 7), ziel(mapOf("pack" to "7", "kind" to "gesundheit")))
        // Berichte und Alltag führen in den Feed, zum Eintrag: `item` (auch Kommentare und Reaktionen), bei Berichten genügt `ref`.
        assertEquals(Ziel(AppTab.NEUES, Ziel.Zeige.Eintrag(FeedRef("report", "rep_1")), pack = 7), ziel(mapOf("pack" to "7", "kind" to "bericht", "ref" to "rep_1")))
        assertEquals(Ziel(AppTab.NEUES, Ziel.Zeige.Eintrag(FeedRef("walk", "w_9")), pack = 7), ziel(mapOf("pack" to "7", "kind" to "alltag", "item" to "walk/w_9")))
        assertEquals(Ziel(AppTab.NEUES, Ziel.Zeige.Eintrag(FeedRef("report", "rep_2")), pack = 7), ziel(mapOf("pack" to "7", "kind" to "bericht", "ref" to "rep_1", "item" to "report/rep_2")))
        assertEquals(Ziel(AppTab.NEUES, Ziel.Zeige.Eintrag(null), pack = 7), ziel(mapOf("pack" to "7", "kind" to "alltag")))
        assertEquals(Ziel(AppTab.HEUTE, pack = 7), ziel(mapOf("pack" to "7", "kind" to "gabe")))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Notfall, pack = 7), ziel(mapOf("pack" to "7", "kind" to "entlaufen")))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Notfall, pack = 7), ziel(mapOf("pack" to "7", "kind" to "notfallpass")))
    }

    @Test fun unbekannteArtUndAelterServer() {
        assertEquals(Ziel(AppTab.KALENDER, pack = 7), ziel(mapOf("pack" to "7", "kind" to "etwas-neues"), "hat einen Termin eingetragen."))
        assertEquals(Ziel(AppTab.NEUES, Ziel.Zeige.Eintrag(null), pack = 7), ziel(mapOf("pack" to "7"), "hat einen Bericht geschickt."))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Gesundheit, pack = 7), ziel(mapOf("pack" to "7"), "hat Gesundheitsdaten eingetragen."))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Notfall), ziel(emptyMap(), "Stella ist entlaufen. Zuletzt gesehen: Prater."))
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Notfall), ziel(emptyMap(), "Gerade hat jemand den Notfallpass von Stella aufgerufen."))
        assertEquals(Ziel(AppTab.NEUES, Ziel.Zeige.Eintrag(null), pack = 7), ziel(mapOf("pack" to "7"), "war mit dem Hund unterwegs."))
        assertNull(ziel(emptyMap(), "Irgendetwas"))
    }

    @Test fun erinnerungenDiesesGeraets() {
        val termin = CalendarEntry("evt_hs#3", "evt_hs", "Hundeschule", Day.parse("2026-11-19")!!, Day.parse("2026-11-19")!!, "18:00", "",
            EntryKind.PERSONAL, null, "")
        assertEquals(Ziel(AppTab.KALENDER, Ziel.Zeige.Termin("evt_hs", Day.parse("2026-11-19"))), ziel(Reminders.target(termin)))
        val faellig = CalendarEntry("due_v1", null, "Impfung fällig", Day.parse("2026-11-19")!!, Day.parse("2026-11-19")!!, "", "",
            EntryKind.HEALTH, null, "", dog = "hund-2")
        assertEquals(Ziel(AppTab.HUND, Ziel.Zeige.Gesundheit, hund = "hund-2"), ziel(Reminders.target(faellig)))
        assertEquals(Ziel(AppTab.HEUTE, hund = "hund-2"), ziel(mapOf("kind" to "gabe", "hund" to "hund-2")))
        assertEquals(Ziel(AppTab.GASSI, Ziel.Zeige.Freunde), ziel(mapOf("kind" to "freund")))
    }

    @Test fun terminDerMitteilung() {
        val dogs = Dogs(Files.createTempDirectory("ziel").toFile())
        val today = Day.today()
        dogs.active.save(DogEvent(id = "evt_hs", title = "Hundeschule", start = today.addingDays(-14).iso, time = "18:00", repetition = "weekly"))
        val second = dogs.add(2)
        second.save(DogEvent(id = "evt_vet", title = "Tierarzt", start = today.addingDays(3).iso))

        assertEquals(today, dogs.entry("evt_hs")?.start)
        assertEquals(today.addingDays(7), dogs.entry("evt_hs", day = today.addingDays(7))?.start)
        assertEquals(today.addingDays(14), dogs.entry("evt_hs@${today.addingDays(14).iso}")?.start)
        val vet = dogs.entry("${second.id}~evt_vet")
        assertEquals(today.addingDays(3), vet?.start)
        assertSame(second, vet?.let { dogs.event(it) }?.first)
        assertNull(dogs.entry("evt_vet", dog = dogs.stores[0].id))
        assertNull(dogs.entry("gibt-es-nicht"))
    }
}
