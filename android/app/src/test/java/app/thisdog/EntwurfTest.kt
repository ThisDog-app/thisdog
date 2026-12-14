package app.thisdog

import app.thisdog.ui.AppTab
import app.thisdog.model.EventTalk
import app.thisdog.ui.Entwuerfe
import app.thisdog.ui.Entwuerfe.Wahl
import app.thisdog.ui.EntwurfText
import app.thisdog.ui.Schliessen
import app.thisdog.ui.Ziel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mitteilung angetippt, während ein Editor ungesicherte Änderungen hat – dieselben Fälle wie DraftsTests.swift auf iOS. */
class EntwurfTest {
    private val termin = Ziel(AppTab.KALENDER, Ziel.Zeige.Termin("evt_1", null), pack = 7)

    @Test fun ohneAenderungenGleichZumZiel() {
        val e = Entwuerfe()
        assertFalse(e.abfangen(termin))
        e.melde(1, false)
        assertFalse(e.abfangen(termin))
        assertNull(e.fragt)
    }

    @Test fun sichernWartetBisDerEditorZuIst() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        assertEquals(1L, e.fragt)
        e.waehle(Wahl.SICHERN, 1)
        assertNull(e.fragt)
        e.melde(1, false)
        assertNull(e.frei)
        e.zu(1)
        assertEquals(termin, e.frei)
        assertFalse(e.wartetGerade)
    }

    @Test fun sichernScheitertZielVerfaellt() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        e.waehle(Wahl.SICHERN, 1)
        e.gescheitert(1)
        assertFalse(e.wartetGerade)
        e.zu(1)
        assertNull(e.frei)
    }

    @Test fun serienfrageAbgebrochenZielVerfaellt() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        e.aufgeben()
        assertTrue("Solange gefragt wird, bleibt das Ziel", e.wartetGerade)
        e.waehle(Wahl.SICHERN, 1)
        e.aufgeben()
        e.zu(1)
        assertNull(e.frei)
    }

    @Test fun verwerfenFuehrtZumZiel() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        e.waehle(Wahl.VERWERFEN, 1)
        e.zu(1)
        assertEquals(termin, e.frei)
    }

    @Test fun weiterBearbeitenZielVerfaellt() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        e.waehle(Wahl.WEITER, 1)
        assertNull(e.fragt)
        assertFalse(e.wartetGerade)
        assertTrue(e.hatEntwuerfe)
        e.zu(1)
        assertNull(e.frei)
    }

    @Test fun gestapeltFragtDerOberste() {
        val e = Entwuerfe()
        e.melde(1, true)
        e.melde(2, true)
        e.melde(1, true)
        assertEquals(2L, e.oben)
        assertTrue(e.abfangen(termin))
        assertEquals(2L, e.fragt)
        e.waehle(Wahl.SICHERN, 2)
        e.zu(2)
        assertEquals(termin, e.frei)
        e.frei = null
        assertTrue(e.abfangen(termin))
        assertEquals(1L, e.fragt)
    }

    @Test fun antwortenAndererZaehlenNicht() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        e.waehle(Wahl.VERWERFEN, 2)
        assertEquals(1L, e.fragt)
        e.zu(2)
        assertNull(e.frei)
    }

    @Test fun editorVerschwindetWaehrendDerFrage() {
        val e = Entwuerfe()
        e.melde(1, true)
        assertTrue(e.abfangen(termin))
        e.zu(1)
        assertEquals(termin, e.frei)
        assertNull(e.fragt)
        assertFalse(e.hatEntwuerfe)
    }

    // Schließen: Abbrechen, Wegwischen, Zurück, Tippen daneben – wie auf iOS.

    @Test fun ohneAenderungenSchliesstSofort() {
        var zu = 0
        val s = Schliessen({ false }, { zu++ })
        s.schliessen()
        assertEquals(1, zu)
        assertFalse(s.fragt)
        assertTrue("Wegwischen geht", s.darf(verborgen = true))
    }

    @Test fun mitAenderungenFragtStattZuSchliessen() {
        var zu = 0
        val s = Schliessen({ true }, { zu++ })
        s.schliessen()
        assertEquals("Abbrechen und Zurück schließen nicht", 0, zu)
        assertTrue(s.fragt)
        s.fragt = false
        assertFalse("Wegwischen ist gesperrt", s.darf(verborgen = true))
        assertTrue("… und fragt stattdessen", s.fragt)
        assertEquals(0, zu)
    }

    @Test fun aufziehenBleibtErlaubt() {
        val s = Schliessen({ true }, {})
        assertTrue(s.darf(verborgen = false))
        assertFalse(s.fragt)
    }

    @Test fun aenderungZaehltImAugenblickDesSchliessens() {
        var geaendert = true
        var zu = 0
        val s = Schliessen({ geaendert }, { zu++ })
        assertFalse(s.darf(verborgen = true))
        // Gesichert oder zurückgenommen: Jetzt geht es ohne Rückfrage zu.
        geaendert = false
        s.fragt = false
        assertTrue(s.darf(verborgen = true))
        s.schliessen()
        assertEquals(1, zu)
    }

    // Kommentar am Termin.

    @Test fun angefangenerKommentar() {
        assertFalse(EventTalk.isPending(""))
        assertFalse("Nur Leerzeichen", EventTalk.isPending("  \n "))
        assertTrue(EventTalk.isPending("Ich kann erst ab 11."))
    }

    @Test fun rueckfrageImTerminEditor() {
        assertEquals(EntwurfText.sichern, EntwurfText.termin(geaendert = true, kommentar = false))
        assertEquals(EntwurfText.kommentar, EntwurfText.termin(geaendert = false, kommentar = true))
        val beides = EntwurfText.termin(geaendert = true, kommentar = true)
        assertEquals(EntwurfText.sichernUndSenden, beides)
        assertEquals("Sichern und senden", beides.aktion)
        assertEquals("Senden", EntwurfText.kommentar.aktion)
        assertEquals("Erst senden?", EntwurfText.kommentar.titel)
    }

    @Test fun schluesselHeisstWiederherstellen() {
        assertEquals("Wiederherstellen", EntwurfText.schluessel.aktion)
        assertEquals("Erst wiederherstellen?", EntwurfText.schluessel.titel)
    }
}
