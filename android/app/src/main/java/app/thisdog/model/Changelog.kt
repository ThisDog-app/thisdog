package app.thisdog.model

import app.thisdog.data.ThisDogJson
import kotlinx.serialization.Serializable

/**
 * „Was ist neu“: das Änderungsprotokoll der Beta aus `changelog.json` (Quelle: `public/data/changelog.json` im Repo,
 * Kopien in den Assets und in den iOS-Resources – dieselbe Datei, Gegenstück: WhatsNew.swift).
 *
 * Jede Fassung nennt ihren iOS-Bau und ihre Android-Fassung; fehlt eine davon, gab es sie auf dieser Plattform nicht.
 * Punkte mit „[iOS] “ oder „[Android] “ vorn gelten nur dort. Steht `beta` auf `false`, verschwinden Eintrag und Hinweis.
 */
@Serializable
data class Changelog(val beta: Boolean = false, val releases: List<Release> = emptyList()) {
    @Serializable
    data class Release(val date: String, val ios: Int? = null, val android: String? = null, val items: List<String> = emptyList())

    /** Eine Fassung, wie Android sie zeigt. */
    data class Entry(val version: String, val day: Day, val items: List<String>)

    /** Die Fassungen für Android, in der Reihenfolge der Datei (neueste zuerst). */
    val androidEntries: List<Entry>
        get() = releases.mapNotNull { r ->
            val v = r.android ?: return@mapNotNull null
            val day = Day.parse(r.date) ?: return@mapNotNull null
            Entry(v, day, r.items.mapNotNull(::androidText))
        }

    /** Die Fassung, die zu einer installierten gehört: dieselbe oder die jüngste davor. */
    fun entry(installed: String): Entry? =
        androidEntries.filter { compare(it.version, installed) <= 0 }.maxWithOrNull { a, b -> compare(a.version, b.version) }

    companion object {
        const val IOS_MARKER = "[iOS] "
        const val ANDROID_MARKER = "[Android] "

        fun parse(text: String): Changelog? = runCatching { ThisDogJson.decodeFromString(serializer(), text) }.getOrNull()

        /** Der Punkt, wie Android ihn zeigt: ohne Markierung, oder `null`, wenn er nur iOS betrifft. */
        fun androidText(item: String): String? = when {
            item.startsWith(IOS_MARKER) -> null
            item.startsWith(ANDROID_MARKER) -> item.removePrefix(ANDROID_MARKER)
            else -> item
        }

        /** Fassungen Stelle für Stelle vergleichen: 1.2 < 1.19 < 1.20. */
        fun compare(a: String, b: String): Int {
            val x = a.split(".").map { it.toIntOrNull() ?: 0 }
            val y = b.split(".").map { it.toIntOrNull() ?: 0 }
            for (i in 0 until maxOf(x.size, y.size)) {
                val c = x.getOrElse(i) { 0 }.compareTo(y.getOrElse(i) { 0 })
                if (c != 0) return c
            }
            return 0
        }

        /** Gibt es zur installierten Fassung einen Eintrag, der noch nicht gesehen wurde? Nur in der Beta. */
        fun needsHint(log: Changelog, installed: String, seen: String?): Boolean {
            if (!log.beta) return false
            val current = log.entry(installed) ?: return false
            return seen == null || compare(seen, current.version) < 0
        }
    }
}
