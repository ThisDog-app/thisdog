package app.thisdog.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.thisdog.model.Day

/**
 * Wohin das Antippen einer Mitteilung führt – wie `NoticeTarget.swift` auf iOS, mit denselben Schlüsseln und Arten.
 * Heute tragen es die Erinnerungen dieses Geräts (Termine, Fälligkeiten, Gaben); Mitteilungen aus dem Rudel über
 * Firebase docken später mit denselben Nutzdaten an (`kind`, `pack`, `ref` wie vom Server).
 */
data class Ziel(val tab: AppTab, val zeige: Zeige? = null, val pack: Int? = null, val hund: String? = null) {
    /** Was im Bereich gleich aufgeht. */
    sealed interface Zeige {
        /** Ein Termin; `tag`: das Vorkommen einer Serie, sonst das nächste. */
        data class Termin(val id: String, val tag: Day?) : Zeige
        /** Der Reiter „Gesundheit“ beim Hund (Impfungen, Tagebuch, Fälligkeiten). */
        data object Gesundheit : Zeige
        /**
         * Ein Eintrag im Feed „Neues“ (Bericht, Runde, Versorgung) – er geht dort als Unterhaltung auf. Ohne `ref`
         * nur der Feed.
         */
        data class Eintrag(val ref: app.thisdog.model.FeedRef?) : Zeige
        /** Der Notfallpass (entlaufen, Pass aufgerufen). */
        data object Notfall : Zeige
        /** Die Hundefreund:innen bei Gassi. */
        data object Freunde : Zeige
    }

    companion object {
        /** Die Schlüssel in den Nutzdaten (Extras), auf iOS und Android gleich. */
        const val KIND = "kind"; const val PACK = "pack"; const val REF = "ref"; const val HUND = "hund"; const val TAG = "tag"
        /** Der Eintrag im Feed: „report/<id>“, „walk/<id>“, „care/<id>“ (Kommentare und Reaktionen nennen ihr Ziel). */
        const val ITEM = "item"

        /** Die Arten: aus dem Rudel wie `NOTIFY_KINDS` auf dem Server, genauer beim Notfall; dazu die dieses Geräts. */
        const val TERMINE = "termine"; const val TAGEBUCH = "tagebuch"; const val GESUNDHEIT = "gesundheit"; const val BERICHT = "bericht"
        const val ALLTAG = "alltag"; const val NOTFALL = "notfall"; const val ENTLAUFEN = "entlaufen"; const val NOTFALLPASS = "notfallpass"
        const val FAELLIG = "faellig"; const val GABE = "gabe"; const val GEBURTSTAG = "geburtstag"; const val FREUND = "freund"

        /** Die Aktion des Intents beim Antippen – nur sie wird als Ziel gelesen. */
        const val ACTION = "app.thisdog.ZIEL"

        /** Das Ziel aus den Nutzdaten (`wert` liest einen Schlüssel); `null`, wenn Antippen nur die App öffnet. */
        fun aus(wert: (String) -> String?, text: String = ""): Ziel? {
            val pack = wert(PACK)?.toIntOrNull()
            val hund = wert(HUND)?.ifEmpty { null }
            val art = wert(KIND)?.let { aus(it, wert(REF)?.ifEmpty { null }, Day.parse(wert(TAG)), wert(ITEM)) }
            val (tab, zeige) = art ?: ausText(text) ?: return null
            return Ziel(tab, zeige, pack, hund)
        }

        /** Bereich und Ansicht zu einer Art; unbekannte Arten (neuere Server) → `null`, dann zählt der Text. */
        fun aus(art: String, ref: String?, tag: Day?, item: String? = null): Pair<AppTab, Zeige?>? = when (art) {
            TERMINE -> AppTab.KALENDER to ref?.let { Zeige.Termin(it, tag) }
            TAGEBUCH, GESUNDHEIT, FAELLIG -> AppTab.HUND to Zeige.Gesundheit
            // Aus dem Alltag in den Feed, zum Eintrag: `item` sagt welcher, bei Berichten genügt `ref`.
            BERICHT -> AppTab.NEUES to Zeige.Eintrag(app.thisdog.model.FeedRef.parse(item) ?: ref?.let { app.thisdog.model.FeedRef(app.thisdog.model.FeedRef.REPORT, it) })
            ALLTAG -> AppTab.NEUES to Zeige.Eintrag(app.thisdog.model.FeedRef.parse(item))
            GABE -> AppTab.HEUTE to null
            NOTFALL, ENTLAUFEN, NOTFALLPASS -> AppTab.HUND to Zeige.Notfall
            GEBURTSTAG -> AppTab.HUND to null
            FREUND -> AppTab.GASSI to Zeige.Freunde
            else -> null
        }

        /** Wohin das Antippen führt, wenn die Mitteilung es nur im Text sagt (Server vor den Nutzdaten mit `kind`). */
        fun ausText(body: String): Pair<AppTab, Zeige?>? {
            val t = body.lowercase()
            return when {
                "termin" in t -> AppTab.KALENDER to null
                "bericht" in t -> AppTab.NEUES to Zeige.Eintrag(null)
                listOf("gefüttert", "medikament gegeben", "runde", "unterwegs").any { it in t } -> AppTab.NEUES to Zeige.Eintrag(null)
                "übergabe" in t -> AppTab.HEUTE to null
                listOf("notfallpass", "entlaufen", "vermisst").any { it in t } -> AppTab.HUND to Zeige.Notfall
                listOf("tagebuch", "gesundheit", "impfung", "entwurmung", "gewicht", "läufigkeit", "dokument").any { it in t } -> AppTab.HUND to Zeige.Gesundheit
                else -> null
            }
        }
    }
}

/**
 * Das Ziel einer angetippten Mitteilung, bis die Oberfläche es aufnimmt (beim Start über die Mitteilung gibt es sie
 * noch nicht), und danach, was der Bereich öffnen soll.
 */
object ZielAblage {
    var ziel by mutableStateOf<Ziel?>(null)
    /** Was im gewählten Bereich aufgehen soll; der Bereich, der es zeigt, setzt es zurück. */
    var zeige by mutableStateOf<Ziel.Zeige?>(null)
}
