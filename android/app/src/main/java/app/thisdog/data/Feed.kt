package app.thisdog.data

import app.thisdog.model.*
import java.time.Instant
import java.time.ZoneId

/**
 * Der Feed „Neues“: was im Rudel passiert ist, über alle Hunde, neueste zuerst – auch Eigenes. Ohne Oberfläche, damit es
 * sich prüfen lässt; die Texte setzt `FeedScreen.kt` zusammen.
 */
object Feed {
    /** So weit reicht der Feed zurück. */
    const val DAYS = 30

    enum class Kind { REPORT, WALK, CARE, EVENT, TAKE, COMMENT, NOTE }

    /**
     * Ein Eintrag. `by`: wer ihn geschrieben hat, `null` = ich. `ref`: worauf man reagieren kann (Bericht, Runde,
     * Versorgung). `dogs`: bei Runden alle Hunde, die dabei waren – die Runde steht nur einmal da, ihre Reaktionen und
     * Kommentare liegen beim ersten Hund (`store`).
     */
    data class Item(
        val kind: Kind, val store: DogStore, val id: String, val at: Double, val u: Double, val by: Int?,
        val ref: FeedRef? = null, val dogs: List<DogStore> = listOf(store),
    ) {
        val key get() = "${store.id}|${kind.name}|$id"
        val day get() = dayOf(at)
    }

    fun dayOf(ms: Double) = Day(Instant.ofEpochMilli(ms.toLong()).atZone(ZoneId.systemDefault()).toLocalDate())
    private fun ms(day: Day?, time: String, fallback: Double): Double {
        val d = day ?: return fallback
        val parts = time.split(":").mapNotNull { it.trim().toIntOrNull() }
        val t = if (parts.size == 2 && parts[0] in 0..23 && parts[1] in 0..59) d.date.atTime(parts[0], parts[1]) else d.date.atStartOfDay()
        return t.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()
    }

    /** Wann ein Bericht geschrieben wurde: aus Tag und Uhrzeit, sonst aus dem Stand. */
    fun reportAt(r: Report) = ms(r.day, r.time, r.u)

    /** Alle Einträge der letzten [DAYS] Tage, neueste zuerst. `me`: mein Konto (meine Änderungen tragen kein `changedBy`). */
    fun items(stores: List<DogStore>, me: Int?, now: Double = System.currentTimeMillis().toDouble()): List<Item> {
        val since = now - DAYS * 86_400_000.0
        val out = mutableListOf<Item>()
        fun who(s: DogStore, kind: String, id: String): Int? = s.changer(kind, id)?.takeIf { it != me }
        val walksSeen = mutableSetOf<String>()
        for (s in stores) {
            for (r in s.reports) { val at = reportAt(r); if (at >= since) out += Item(Kind.REPORT, s, r.id, at, r.u, who(s, Report.KIND, r.id), FeedRef(FeedRef.REPORT, r.id)) }
            for (w in s.walks) {
                if (w.start < since || !walksSeen.add(w.id)) continue
                val with = stores.filter { o -> o.walks.any { it.id == w.id } }
                out += Item(Kind.WALK, s, w.id, w.start, w.u, who(s, Walk.KIND, w.id), FeedRef(FeedRef.WALK, w.id), with)
            }
            for (c in s.cares) { val at = if (c.at > 0) c.at else c.u; if (at >= since && at <= now + 3600_000) out += Item(Kind.CARE, s, c.id, at, c.u, who(s, Care.KIND, c.id), FeedRef(FeedRef.CARE, c.id)) }
            for (e in s.events) if (e.u >= since) out += Item(Kind.EVENT, s, e.id, e.u, e.u, who(s, DogEvent.KIND, e.id))
            // Übernahmen und Kommentare – nur zu Terminen, die es noch gibt.
            for (t in s.takes) if (t.u >= since && s.event(t.eventID) != null) out += Item(Kind.TAKE, s, t.id, t.u, t.u, who(s, Take.KIND, t.id))
            for (c in s.comments) { val at = if (c.at > 0) c.at else c.u; if (at >= since && s.event(c.eventID) != null) out += Item(Kind.COMMENT, s, c.id, at, c.u, who(s, EventComment.KIND, c.id)) }
            for (n in s.notes) { val at = ms(n.day, n.time, n.u); if (at >= since) out += Item(Kind.NOTE, s, n.id, at, n.u, who(s, HealthNote.KIND, n.id)) }
        }
        return out.sortedByDescending { it.at }
    }

    /** Nach Tagen gruppiert, neueste zuerst. */
    fun grouped(items: List<Item>): List<Pair<Day, List<Item>>> =
        items.groupBy { it.day }.toList().sortedByDescending { it.first }.map { (d, l) -> d to l.sortedByDescending { it.at } }

    /** Der Hund, bei dem Reaktionen und Kommentare zu `ref` liegen: bei einer Runde der erste, der sie hat. */
    fun home(stores: List<DogStore>, ref: FeedRef, fallback: DogStore): DogStore =
        if (ref.kind == FeedRef.WALK) stores.firstOrNull { s -> s.walks.any { it.id == ref.id } } ?: fallback else fallback

    /**
     * Wie viel andere seit `seen` beigetragen haben: neue Einträge, Reaktionen und Kommentare (nach dem Stand `u`, nicht nach
     * dem Zeitpunkt – eine Runde von vor zwei Stunden, die eben ankam, ist neu).
     */
    fun unread(stores: List<DogStore>, me: Int?, seen: Double, now: Double = System.currentTimeMillis().toDouble()): Int {
        val others = items(stores, me, now).count { it.by != null && it.u > seen }
        val talk = stores.sumOf { s ->
            s.reactions.count { it.u > seen && it.who != me && s.changer(Reaction.KIND, it.id)?.let { by -> by != me } == true } +
                s.replies.count { it.u > seen && s.changer(Reply.KIND, it.id)?.let { by -> by != me } == true }
        }
        return others + talk
    }
}
