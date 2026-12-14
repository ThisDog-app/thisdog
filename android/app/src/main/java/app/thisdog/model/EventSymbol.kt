package app.thisdog.model

/**
 * Welches Symbol neben einem Termin steht. Ein Feld für die Art gibt es nicht (niemand soll beim Anlegen eine Art
 * wählen müssen), also leitet die App es aus dem Titel ab – nach derselben Tabelle wie iOS, damit ein Termin auf beiden
 * Geräten gleich aussieht. Die Namen sind die der Linien-Icons (`icon_<name>`).
 */
object EventSymbol {
    const val DEFAULT = "kalender"
    const val BIRTHDAY = "herz"
    const val MEDICATION = "tablette"

    /**
     * Die Reihenfolge ist Absicht: Die erste passende Regel gewinnt. „Impfung beim Tierarzt“ ist eine Spritze, kein
     * Tierarztbesuch, und „Tierarzt: Wurmkur“ eine Tablette – das Genauere steht oben.
     */
    val NOT_MEANT = listOf("vorläufig", "parkplatz", "parkhaus", "parken", "preis", "pensionier")

    val RULES: List<Pair<List<String>, String>> = listOf(
        listOf("impf") to "spritze",
        listOf("wurmkur", "entwurm", "tablette", "medikament", "zeckenschutz", "spot-on") to "tablette",
        listOf("läufig") to "tropfen",
        listOf("tierarzt", "tierärzt", "tierklinik", "praxis", "untersuchung", "kontrolle", "operation", "zahnreinigung", "physio", "osteo", "röntgen", "blutbild") to "tierarzt",
        listOf("hundeschule", "schule", "training", "kurs", "welpengruppe", "welpenstunde", "agility", "mantrailing", "prüfung") to "pfeife",
        listOf("friseur", "frisör", "scheren", "trimmen", "krallen", "fellpflege", "grooming") to "schere",
        listOf("baden", "waschen", "shampoo") to "sauber",
        listOf("abholen", "bringen", "übergabe", "schlüssel") to "schluessel",
        listOf("betreu", "sitter", "pension", "hundehotel", "tagesstätte", "kita") to "haus",
        listOf("urlaub", "reise", "ferien", "ausflug", "wanderung") to "karte",
        listOf("gassi", "spaziergang") to "gassi",
        listOf("futter", "einkauf", "bestell") to "napf",
        listOf("treffen", "playdate", "besuch") to "rudel",
        listOf("hundezone", "hundewiese", "park") to "park",
    )

    /**
     * Das Symbol zu einem Titel. Gesucht wird als Teilwort, damit „Tierarztbesuch“ und „Welpenschule“ ohne eigene
     * Einträge passen. Klein geschrieben ohne Gebietsschema: Umlaute und „ß“ bleiben, wie die Stichwörter sie haben.
     */
    fun of(title: String): String {
        // Wörter, in denen ein Stichwort nur zufällig steckt („vorläufig“ ist keine Läufigkeit, „Parkplatz“ kein Park).
        val t = NOT_MEANT.fold(title.lowercase()) { acc, w -> acc.replace(w, " ") }
        return RULES.firstOrNull { (words, _) -> words.any { it in t } }?.second ?: DEFAULT
    }

    /**
     * Das Symbol eines Kalendereintrags; null bei saisonalen Hinweisen und Warnzeiträumen. Die gelten allen Hunden und
     * zeigen ihre Art schon über die Farbe – ein Symbol daneben täte so, als wären sie ein Termin.
     */
    fun of(entry: CalendarEntry): String? = when (entry.kind) {
        EntryKind.SEASONAL, EntryKind.WARNING -> null
        EntryKind.BIRTHDAY -> BIRTHDAY
        EntryKind.HEALTH -> of(entry.title).takeIf { it != DEFAULT } ?: healthFallback(entry.id)
        EntryKind.PERSONAL -> of(entry.title)
    }

    /**
     * „Apoquel endet“ nennt nur das Medikament, kein Stichwort. Die Kennung („due_<Datensatz>“, mit mehreren Hunden
     * „<hund>|due_…“) verrät dann, woher die Fälligkeit stammt – wie auf iOS, damit beide gleich entscheiden.
     */
    private fun healthFallback(id: String): String = when {
        "vaccination" in id -> "spritze"
        "meds" in id || "deworm" in id -> MEDICATION
        else -> DEFAULT
    }
}
