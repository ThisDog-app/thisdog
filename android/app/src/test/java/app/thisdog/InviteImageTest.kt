package app.thisdog

import app.thisdog.ui.InviteImage
import app.thisdog.ui.InviteImage.Kind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Was auf dem persönlichen Einladungsbild steht und wo (TEILEN.md). Gezeichnet wird mit android.graphics – das geht nur
 * auf dem Gerät; die Maße prüft der Test deshalb mit einer Ersatz-Messung, die Bricolage grob nachbildet.
 */
class InviteImageTest {
    /** Etwa die Breiten der Bricolage, abgemessen an og-einladung-rudel.jpg: „Komm in unser“ 533 px bei 84 px. */
    private val measure: (String, Float, Boolean) -> Float = { s, size, title -> s.length * size * (if (title) 0.5f else 0.53f) }

    @Test fun genitive() {
        assertEquals("Stellas", InviteImage.genitive("Stella"))
        assertEquals("Max’", InviteImage.genitive("Max"))
        assertEquals("Fritz’", InviteImage.genitive("Fritz"))
        assertEquals("Klaus’", InviteImage.genitive("Klaus"))
        assertEquals("Strauß’", InviteImage.genitive("Strauß"))
        assertEquals("Moritz’", InviteImage.genitive(" Moritz "))
        assertEquals("", InviteImage.genitive(""))
    }

    @Test fun titles() {
        assertEquals("Komm in Stellas Rudel.", InviteImage.title(Kind.PACK, "Stella"))
        assertEquals("Komm in Max’ Rudel.", InviteImage.title(Kind.PACK, "Max"))
        assertEquals("Komm in unser Rudel.", InviteImage.title(Kind.PACK, ""))
        assertEquals("Komm in unser Rudel.", InviteImage.title(Kind.PACK, "  "))
        assertEquals("Stella möchte mit deinem Hund befreundet sein.", InviteImage.title(Kind.FRIEND, "Stella"))
        assertEquals("Unsere Hunde als Freunde?", InviteImage.title(Kind.FRIEND, ""))
        assertEquals("Termine, Gassirunden und Gesundheit – gemeinsam in ThisDog.", InviteImage.subtitle(Kind.PACK))
        assertEquals("Befreundete Hunde sehen sich in ThisDog auf der Karte, solange beide Gassi gehen.", InviteImage.subtitle(Kind.FRIEND))
    }

    @Test fun size() {
        assertEquals(1200, InviteImage.WIDTH)
        assertEquals(630, InviteImage.HEIGHT)
    }

    @Test fun shortTitleKeepsFullSizeOnTwoLines() {
        val l = InviteImage.layout(InviteImage.title(Kind.PACK, "Stella"), InviteImage.subtitle(Kind.PACK), measure)
        assertEquals(InviteImage.TITLE_MAX, l.titleSize)
        assertEquals(listOf("Komm in Stellas", "Rudel."), l.title)
        assertEquals(InviteImage.TITLE_TOP, l.titleTop)
    }

    /** Lange Namen: kleinere Schrift statt abgeschnittener Zeilen, nichts ragt ins Foto oder in die Leine. */
    @Test fun longNamesShrinkAndStayInside() {
        val long = "Bella-Marie von Wolkenstein"
        for (kind in Kind.entries) for (name in listOf("Stella", long, "")) {
            val title = InviteImage.title(kind, name)
            val l = InviteImage.layout(title, InviteImage.subtitle(kind), measure)
            val what = "$kind/$name"
            assertEquals(what, title, l.title.joinToString(" "))
            assertTrue(what, l.title.all { measure(it, l.titleSize, true) <= InviteImage.TITLE_WIDTH })
            assertTrue(what, l.text.all { measure(it, InviteImage.TEXT_SIZE, false) <= InviteImage.TEXT_WIDTH })
            assertTrue(what, l.bottom <= InviteImage.TEXT_BOTTOM)
            assertTrue(what, l.titleTop >= InviteImage.TITLE_TOP_MIN)
            assertTrue(what, l.titleSize >= InviteImage.TITLE_MIN)
        }
        val l = InviteImage.layout(InviteImage.title(Kind.FRIEND, long), InviteImage.subtitle(Kind.FRIEND), measure)
        assertTrue(l.titleSize < InviteImage.TITLE_MAX)
    }

    @Test fun wrapBreaksOverlongWordsInsteadOfCutting() {
        val m: (String) -> Float = { it.length * 10f }
        assertEquals(listOf("Bella-", "Marie"), InviteImage.wrap("Bella-Marie", 70f, m))
        assertEquals(listOf("Wolken", "stein"), InviteImage.wrap("Wolkenstein", 60f, m))
        assertEquals(listOf("a b", "c"), InviteImage.wrap("a b c", 30f, m))
    }
}
