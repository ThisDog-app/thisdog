package app.thisdog

import app.thisdog.model.Changelog
import app.thisdog.model.Day
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * „Was ist neu“: Die gemeinsame Datei `public/data/changelog.json` muss lesbar, absteigend sortiert und richtig nach
 * Plattform gefiltert sein. iOS liest dieselbe Datei (Gegenstück: ChangelogTests.swift).
 */
class ChangelogTest {
    /** Eine Datei im Repo. Gradle startet in `android/app`. */
    private fun repo(path: String): File = listOf("../../$path", "../$path", path).map(::File).first { it.exists() }

    private fun source() = repo("public/data/changelog.json").readText()
    private fun log() = Changelog.parse(source()) ?: error("changelog.json lässt sich nicht lesen")

    @Test fun mitgelieferteDateiIstDieAusPublicData() {
        assertEquals("android/app/src/main/assets/changelog.json aus public/data/changelog.json neu kopieren",
            source(), repo("android/app/src/main/assets/changelog.json").readText())
    }

    @Test fun gueltig() {
        val log = log()
        assertTrue(log.releases.isNotEmpty())
        for (r in log.releases) {
            assertNotNull("Datum ${r.date}", Day.parse(r.date))
            assertTrue("Eintrag vom ${r.date} ohne Fassung", r.ios != null || r.android != null)
            assertTrue("Eintrag vom ${r.date} ohne Punkte", r.items.isNotEmpty())
            for (item in r.items) {
                assertTrue(item.isNotBlank())
                // Nur die zwei bekannten Markierungen; eine vertippte („[ios]“) erschiene sonst auf beiden Plattformen.
                if (item.startsWith("[")) assertTrue("Markierung in „$item“", item.startsWith(Changelog.IOS_MARKER) || item.startsWith(Changelog.ANDROID_MARKER))
                assertFalse("Button, nie Knopf: „$item“", item.contains("Knopf") || item.contains("Knöpfe"))
            }
        }
    }

    @Test fun absteigendSortiert() {
        val log = log()
        val dates = log.releases.map { it.date }
        assertEquals(dates.sortedDescending(), dates)
        val android = log.releases.mapNotNull { it.android }
        android.zipWithNext().forEach { (a, b) -> assertTrue("Android $a vor $b", Changelog.compare(a, b) > 0) }
        val ios = log.releases.mapNotNull { it.ios }
        ios.zipWithNext().forEach { (a, b) -> assertTrue("iOS $a vor $b", a > b) }
    }

    @Test fun plattformfilter() {
        val log = log()
        val entries = log.androidEntries
        assertEquals(log.releases.count { it.android != null }, entries.size)
        entries.forEach { e -> assertTrue(e.items.isNotEmpty()); assertTrue(e.items.none { it.startsWith("[") }) }
        assertNull(Changelog.androidText("[iOS] Nur dort"))
        assertEquals("Nur hier", Changelog.androidText("[Android] Nur hier"))
        assertEquals("Für alle", Changelog.androidText("Für alle"))
        // Eine Fassung nur für iOS (z. B. Bau 18) erscheint auf Android nicht.
        assertTrue(entries.none { e -> e.items.any { it.contains("TestFlight") } })
    }

    @Test fun versionenVergleichen() {
        assertTrue(Changelog.compare("1.2", "1.19") < 0)
        assertTrue(Changelog.compare("1.20", "1.19") > 0)
        assertEquals(0, Changelog.compare("1.19", "1.19.0"))
    }

    @Test fun hinweisEinmalJeFassungNurInDerBeta() {
        val log = log()
        val newest = log.androidEntries.first().version
        assertTrue(Changelog.needsHint(log, newest, null))
        assertTrue(Changelog.needsHint(log, newest, "1.1"))
        assertFalse(Changelog.needsHint(log, newest, newest))
        // Eine Fassung ohne eigenen Eintrag gehört zur jüngsten davor.
        assertEquals(newest, log.entry("99.0")?.version)
        assertEquals("1.18", log.entry("1.18")?.version)
        assertFalse(Changelog.needsHint(log.copy(beta = false), newest, null))
    }
}
