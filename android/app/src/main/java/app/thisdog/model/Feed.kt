package app.thisdog.model

import app.thisdog.i18n.L
import kotlinx.serialization.Serializable

// Der Feed („Neues“): Was im Rudel passiert ist, über alle Hunde, und was das Rudel dazu sagt – Reaktionen (ein Emoji je
// Person) und Kommentare (Text oder Sticker). Beides sind eigene Datensätze wie am Termin: Niemand überschreibt beim
// Kommentieren den Bericht eines anderen, und Hundesitter:innen dürfen beides auch bei „nur das Nötige“. Wird der Eintrag
// gelöscht, bleiben sie als Waisen liegen und werden nicht gezeigt. Dieselben Arten, Felder und Kennungen wie auf iOS
// (`FeedTalk.swift`).

/** Ein Eintrag, auf den man reagieren und den man kommentieren kann: „report/<id>“, „walk/<id>“, „care/<id>“. */
data class FeedRef(val kind: String, val id: String) {
    val key get() = "$kind/$id"

    companion object {
        const val REPORT = "report"; const val WALK = "walk"; const val CARE = "care"
        private val KINDS = setOf(REPORT, WALK, CARE)

        /** Aus „report/<id>“ (Nutzdaten einer Mitteilung, Feld `on` eines Datensatzes); sonst null. */
        fun parse(key: String?): FeedRef? {
            val k = key ?: return null
            val i = k.indexOf('/')
            if (i <= 0 || i == k.length - 1) return null
            val kind = k.substring(0, i)
            return if (kind in KINDS) FeedRef(kind, k.substring(i + 1)) else null
        }
    }
}

/**
 * Eine Reaktion: ein Emoji je Person und Eintrag. Die Kennung ist fest (`<Eintrag>@<Konto>`), damit ein zweites Gerät
 * derselben Person dieselbe Reaktion schreibt statt einer zweiten.
 */
@Serializable
data class Reaction(
    override val id: String,
    val on: String = "",
    val who: Int = 0,
    val emoji: String = LIKE,
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)

    companion object {
        const val KIND = "reaction"
        const val LIKE = "❤️"
        /** Die Auswahl beim langen Drücken; das Herz ist der schnelle Tipp. */
        val CHOICES = listOf("❤️", "😂", "😍", "🐾", "👏", "🥹")
        fun id(on: FeedRef, who: Int) = "${on.key}@$who"
        fun of(on: FeedRef, who: Int, emoji: String) = Reaction(id(on, who), on.key, who, emoji.take(8))
    }
}

/**
 * Ein Kommentar im Feed: Text, ein Sticker oder beides. Der Autor ist, wer ihn zuletzt geschrieben hat (`changedBy`;
 * nichts heißt: ich). Bearbeiten ist nicht vorgesehen, löschen nur für den Autor. Kennung `<Eintrag>#<Zufall>`.
 */
@Serializable
data class Reply(
    override val id: String,
    val on: String = "",
    val text: String = "",
    /** Ein Emoji oder „icon:<Name>“ für eines der Icons im Stil des Logos; leer ohne Sticker. */
    val sticker: String = "",
    /** Wann geschrieben, in Millisekunden seit 1970. */
    val at: Double = 0.0,
    override val u: Double = 0.0,
) : SyncedItem {
    override fun stamped(u: Double) = copy(u = u)

    companion object {
        const val KIND = "reply"
        const val MAX = 1000
        fun newID(on: FeedRef) = "${on.key}#" + (1..8).map { "abcdefghijklmnopqrstuvwxyz0123456789".random() }.joinToString("")
        fun of(on: FeedRef, text: String, sticker: String = "", at: Double) = Reply(newID(on), on.key, text.trim().take(MAX), sticker, at)
    }
}

/** Die Sticker zum Kommentieren: Icons im Stil des Logos und ein paar Emojis. Dieselbe Liste auf iOS. */
object Sticker {
    val ICONS = listOf("herz", "hund", "napf", "gassi", "park", "sonne", "haken-kreis", "pfeife")
    val EMOJIS = listOf("🐶", "🦴", "🎾", "💩", "😴", "🥰", "🎉", "👍")
    val ALL get() = ICONS.map { "icon:$it" } + EMOJIS

    /** Der Name des Icons bei „icon:<Name>“, sonst null (dann ist es ein Emoji). */
    fun icon(sticker: String): String? = if (sticker.startsWith("icon:")) sticker.removePrefix("icon:") else null
}

/** Die Texte rund um den Feed – an einer Stelle, damit sie sich prüfen lassen. */
object FeedText {
    /** „Anna“, „Anna und Ben“, „Anna und 2 weitere“ */
    fun reactors(names: List<String>): String = when (names.size) {
        0 -> ""
        1 -> names[0]
        2 -> L.t("%1\$s und %2\$s", names[0], names[1])
        else -> L.t("%1\$s und %2\$d weitere", names[0], names.size - 1)
    }

    /** „1 Kommentar“, „3 Kommentare“ */
    fun replies(n: Int): String = if (n == 1) L.t("1 Kommentar") else L.t("%1\$d Kommentare", n)
}
