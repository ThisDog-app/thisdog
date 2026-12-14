package app.thisdog

import app.thisdog.model.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Das Symbol neben einem Termin, aus dem Titel abgeleitet (gleiche Tabelle wie iOS). */
class SymbolTest {
    private fun of(t: String) = EventSymbol.of(t)

    @Test fun eachRule() {
        assertEquals("spritze", of("Impfung Tollwut"))
        assertEquals("tablette", of("Zeckenschutz Spot-on"))
        assertEquals("tablette", of("Medikament abholen"))
        assertEquals("tierarzt", of("Tierarztbesuch"))
        assertEquals("tierarzt", of("Termin bei der Tierärztin"))
        assertEquals("tierarzt", of("Tierärzt:in Dr. Lehner"))
        assertEquals("tierarzt", of("Zahnreinigung"))
        assertEquals("tierarzt", of("Röntgen Hüfte"))
        assertEquals("pfeife", of("Welpenschule"))
        assertEquals("pfeife", of("Mantrailing"))
        assertEquals("schere", of("Hundefriseur"))
        assertEquals("schere", of("Krallen schneiden"))
        assertEquals("sauber", of("Baden nach dem See"))
        assertEquals("schluessel", of("Luna abholen"))
        assertEquals("schluessel", of("Schlüsselübergabe"))
        assertEquals("haus", of("Hundepension"))
        assertEquals("haus", of("Hundesitter Anna"))
        assertEquals("haus", of("Hundesitter:in Anna"))
        assertEquals("haus", of("Du betreust Luna"))
        assertEquals("haus", of("Betreuung: Anna"))
        assertEquals("karte", of("Urlaub an der Ostsee"))
        assertEquals("karte", of("Wanderung im Harz"))
        assertEquals("gassi", of("Gassi mit Bello"))
        assertEquals("gassi", of("Spaziergang"))
        assertEquals("napf", of("Futter bestellen"))
        assertEquals("rudel", of("Playdate mit Bruno"))
        assertEquals("rudel", of("Treffen im Wald"))
        assertEquals("park", of("Hundewiese"))
        assertEquals("park", of("Stadtpark"))
        assertEquals("tropfen", of("Läufigkeit erwartet"))
        assertEquals("kalender", of("Termin"))
        assertEquals("kalender", of(""))
    }

    @Test fun firstRuleWins() {
        assertEquals("spritze", of("Impfung beim Tierarzt"))
        assertEquals("tablette", of("Tierarzt: Wurmkur"))
        assertEquals("pfeife", of("Hundeschule Prüfung"))
        assertEquals("schluessel", of("Vom Hundesitter abholen"))
    }

    @Test fun caseAndUmlauts() {
        assertEquals("spritze", of("IMPFUNG"))
        assertEquals("tierarzt", of("TIERÄRZTIN Dr. Klein"))
        assertEquals("pfeife", of("PRÜFUNG"))
        assertEquals("haus", of("Hunde-Tagesstätte"))
    }

    private val d = Day(2026, 11, 14)
    private fun entry(title: String, kind: EntryKind, id: String = "x") =
        CalendarEntry(id, null, title, d, d, "", "", kind, null, "")

    @Test fun entries() {
        assertEquals("herz", EventSymbol.of(entry("Stella wird 3", EntryKind.BIRTHDAY)))
        assertNull(EventSymbol.of(entry("Zecken-Saison", EntryKind.SEASONAL)))
        assertNull(EventSymbol.of(entry("Giftköder gemeldet", EntryKind.WARNING)))
        assertEquals("karte", EventSymbol.of(entry("Urlaub", EntryKind.PERSONAL)))
        assertEquals("kalender", EventSymbol.of(entry("Termin", EntryKind.PERSONAL)))
    }

    @Test fun healthDues() {
        val dues = listOf(
            HealthDue("due_vaccinations_1", "Tollwut", "Impfung", null, d),
            HealthDue("due_deworming_2", "Milbemax", "Entwurmung", null, d),
            HealthDue("due_meds_3", "Rimadyl", "Medikament endet", null, d),
        )
        val out = CalendarBuilder.dogEntries(DogProfile(), dues, d).associate { it.title to EventSymbol.of(it) }
        assertEquals("spritze", out["Impfung fällig: Tollwut"])
        assertEquals("tablette", out["Entwurmung fällig: Milbemax"])
        assertEquals("tablette", out["Rimadyl endet"])
    }

    @Test fun healthByID() {
        assertEquals("tablette", EventSymbol.of(entry("Apoquel endet", EntryKind.HEALTH, "due_meds_ab12")))
        assertEquals("spritze", EventSymbol.of(entry("Fällig: Nobivac", EntryKind.HEALTH, "hund|due_vaccinations_cd34")))
        // Der Titel geht vor; die Kennung zählt nur, wenn er nichts hergibt.
        assertEquals("spritze", EventSymbol.of(entry("Impfung fällig: Tollwut", EntryKind.HEALTH, "due_meds_x")))
        assertEquals("tropfen", EventSymbol.of(entry("Läufigkeit", EntryKind.HEALTH, "heat_1")))
        // Bei eigenen Terminen bleibt die Kennung außen vor.
        assertEquals("kalender", EventSymbol.of(entry("Termin", EntryKind.PERSONAL, "evt_vaccination")))
    }
}
