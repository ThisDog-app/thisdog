package app.thisdog.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.DogStore
import app.thisdog.data.Graph
import app.thisdog.i18n.L
import app.thisdog.model.*

// MARK: Anzeige in Zeitleiste und Startseite

/**
 * Was an einem Vorkommen hängt: wer es übernimmt (Text für die Meta-Zeile und Bild) und wie viele Kommentare es hat.
 * Null für Einträge ohne Termin dahinter (Hinweise, Geburtstag) und für verwaiste.
 */
data class EntryTalk(val takeText: String?, val taker: Author?, val comments: Int)

fun entryTalk(e: CalendarEntry): EntryTalk? {
    val id = e.eventID ?: return null
    val s = Graph.dogs.store(e)
    val ev = s.event(id) ?: return null
    val take = s.take(id, e.occurrenceDay)
    val count = s.comments(id, e.occurrenceDay, ev.rule != null).size
    if (take == null) return if (count == 0) null else EntryTalk(null, null, count)
    val me = Graph.account.me
    val mine = take.who == me
    val who = if (mine) Author(L.t("Du"), me?.let { m -> s.avatars.firstOrNull { it.id == Avatar.member(m) }?.jpeg }) else author(take.who, s)
    return EntryTalk(EventTalk.takeMeta(mine, who?.name), who, count)
}

/** Rechts am Eintrag: das Bild dessen, der übernimmt, und eine Sprechblase mit der Zahl der Kommentare. */
@Composable
fun TalkBadges(t: EntryTalk) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (t.comments > 0) CommentBubble(t.comments)
        t.taker?.let { AvatarView(it.jpeg, it.name, 26.dp) }
    }
}

/** Eine kleine Sprechblase mit Zahl – ein eigenes Zeichen gibt es dafür nicht. */
@Composable
fun CommentBubble(count: Int) {
    val p = LocalPalette.current
    val describe = if (count == 1) L.t("1 Kommentar") else L.t("%1\$s Kommentare", count)
    Box(Modifier.semantics { contentDescription = describe }) {
        Text("$count", fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = p.ink2,
            modifier = Modifier.clip(RoundedCornerShape(8.dp)).background(p.soft).padding(horizontal = 6.dp, vertical = 1.dp))
        Canvas(Modifier.align(Alignment.BottomStart).offset(x = 4.dp, y = 4.dp).size(6.dp, 5.dp)) {
            drawPath(Path().apply { moveTo(0f, 0f); lineTo(size.width, 0f); lineTo(0f, size.height); close() }, p.soft)
        }
    }
}

// MARK: Im Termin-Editor

/**
 * „Wer übernimmt?“ – Niemand, ich, dann die anderen im Rudel dieses Hundes. Nur mit Rudel: Allein gibt es niemanden,
 * mit dem man sich abstimmen müsste. Bei Serien darunter das Vorkommen, damit klar ist, dass es nur dieses betrifft.
 */
@Composable
fun TakeSection(store: DogStore, eventID: String, day: Day, series: Boolean) {
    val p = LocalPalette.current
    val a = Graph.account
    val me = a.me ?: return
    val members = a.takers(store)
    if (members.isEmpty()) return
    val options: List<Int?> = listOf(null, me) + members.filter { it.id != me }.map { it.id }
    val current = store.take(eventID, day)?.who
    // Wer nicht mehr im Rudel ist, bleibt sichtbar, bis jemand anderes übernimmt.
    val shown = if (current != null && current !in options) options + current else options
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Choice(L.t("Wer übernimmt?"), shown, current, { id ->
            when (id) { null -> L.t("Niemand"); me -> L.t("Ich"); else -> members.firstOrNull { it.id == id }?.name ?: L.t("Jemand") }
        }) { store.setTake(eventID, day, it) }
        if (series) Text(EventTalk.occurrence(day), fontSize = 13.sp, color = p.ink3)
    }
}

/**
 * Die Kommentare zum Vorkommen, älteste zuerst, darunter das Feld zum Schreiben. Eigene lassen sich lange gedrückt
 * löschen; fremde nicht – das bietet die App nur dem Autor an.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun CommentsSection(store: DogStore, eventID: String, day: Day, series: Boolean, draft: String, onDraft: (String) -> Unit) {
    val p = LocalPalette.current
    val me = Graph.account.me
    // Gelöscht wird sofort, aber 6 Sekunden lang mit „Rückgängig“ – das Blatt liegt über der Leiste unten.
    var deleted by remember { mutableStateOf<EventComment?>(null) }
    LaunchedEffect(deleted) { if (deleted != null) { kotlinx.coroutines.delay(6000); deleted = null } }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(L.t("Kommentare"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
        store.comments(eventID, day, series).forEach { c ->
            val by = store.changer(EventComment.KIND, c.id)
            val mine = by == null || by == me
            val who = if (mine) Author(L.t("Du"), me?.let { m -> store.avatars.firstOrNull { it.id == Avatar.member(m) }?.jpeg })
                else author(by, store) ?: Author(L.t("Jemand"), null)
            var menu by remember(c.id) { mutableStateOf(false) }
            Box {
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).combinedClickable(onClick = {}, onLongClick = { if (mine) menu = true })
                    .padding(vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    AvatarView(who.jpeg, who.name, 30.dp)
                    Column(Modifier.weight(1f)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(who.name, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = p.ink)
                            Text(EventTalk.relative(c.at.takeIf { it > 0 } ?: c.u), fontSize = 13.sp, color = p.ink3)
                        }
                        Text(c.text, fontSize = 15.sp, color = p.ink)
                    }
                }
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem(text = { Text(L.t("Löschen"), color = p.danger) }, onClick = { store.deleteComment(c.id); deleted = c; menu = false })
                }
            }
        }
        deleted?.let { c ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(L.t("Kommentar gelöscht"), fontSize = 14.sp, color = p.ink2, modifier = Modifier.weight(1f))
                TextLink(L.t("Rückgängig")) { store.upsert(app.thisdog.data.Kinds.comment, c); deleted = null }
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // Der angefangene Kommentar liegt beim Editor: Er fragt nach, bevor er verloren ginge.
            OutlinedTextField(draft, { onDraft(it.take(EventComment.MAX)) }, placeholder = { Text(L.t("Kommentar schreiben")) }, modifier = Modifier.weight(1f), maxLines = 4)
            TextLink(L.t("Senden"), enabled = EventTalk.isPending(draft)) { if (store.addComment(eventID, day, draft) != null) onDraft("") }
        }
    }
}
