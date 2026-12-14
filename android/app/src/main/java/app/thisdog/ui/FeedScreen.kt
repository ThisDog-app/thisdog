package app.thisdog.ui

import android.content.Context
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.Billing
import app.thisdog.data.CareCheck
import app.thisdog.data.DogStore
import app.thisdog.data.Feed
import app.thisdog.data.Graph
import app.thisdog.i18n.L
import app.thisdog.model.*
import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId

/**
 * „Neues“: der Feed des Rudels über alle Hunde – Berichte, Runden, Versorgung, Termine, Tagebuch –, nach Tagen, neueste
 * zuerst. Auf Berichte, Runden und Versorgung kann man reagieren und sie kommentieren. Oben die schnellen Wege: Bericht
 * schicken, Füttern und Runden nachtragen. Hierher führen Mitteilungen aus dem Alltag (wie `FeedScreen.swift`).
 */
object FeedUi {
    /** Ein Eintrag, der gleich als Unterhaltung aufgehen soll (Mitteilung, Teaser auf Heute). */
    var open by mutableStateOf<FeedRef?>(null)
    /** Wann zuletzt in den Feed geschaut wurde (ms) – daraus der Punkt am Tab. Auf dem Gerät, nicht im Rudel. */
    var seen by mutableStateOf(0.0); private set

    private fun prefs(c: Context) = c.getSharedPreferences("feed", Context.MODE_PRIVATE)
    fun load(c: Context) { seen = prefs(c).getLong("gesehen", 0L).toDouble() }
    fun markSeen(c: Context, now: Double = System.currentTimeMillis().toDouble()) {
        seen = now
        prefs(c).edit().putLong("gesehen", now.toLong()).apply()
    }
}

/** „heute 14:10“ → „14:10“, „Gestern, 9:05“, sonst „12. Nov., 14:10“. */
fun feedWhen(ms: Double, today: Day = Day.today()): String {
    val d = Feed.dayOf(ms)
    return when (d) { today -> clockOf(ms); today.addingDays(-1) -> L.t("Gestern") + ", " + clockOf(ms); else -> d.shortText + ", " + clockOf(ms) }
}

private fun dayHeader(d: Day, today: Day = Day.today()) = when (d) { today -> L.t("Heute"); today.addingDays(-1) -> L.t("Gestern"); else -> weekdayDate(d) }

/** Wer einen Eintrag geschrieben hat: Name und Bild; ich heiße „Du“. */
private fun feedAuthor(by: Int?, store: DogStore): Author {
    if (by == null) {
        val me = Graph.account.me
        return Author(L.t("Du"), me?.let { m -> store.avatars.firstOrNull { it.id == Avatar.member(m) }?.jpeg })
    }
    return author(by, store) ?: Author(L.t("Jemand"), null)
}

/** Der Satz zu einem kleinen Eintrag: „Anna hat Stella gefüttert“, „Du hast Stella Apoquel gegeben“. */
fun feedLine(item: Feed.Item): String {
    val s = item.store
    val dog = Graph.dogs.name(s)
    val name = if (item.by == null) null else Graph.account.name(item.by, s) ?: L.t("Jemand")
    return when (item.kind) {
        Feed.Kind.CARE -> {
            val c = s.care(item.id) ?: return ""
            if (c.isMed) {
                val med = s.meds.firstOrNull { it.id == c.medID }?.name?.ifEmpty { null } ?: L.t("Medikament")
                if (name == null) L.t("Du hast %1\$s %2\$s gegeben", dog, med) else L.t("%1\$s hat %2\$s %3\$s gegeben", name, dog, med)
            } else if (name == null) L.t("Du hast %1\$s gefüttert", dog) else L.t("%1\$s hat %2\$s gefüttert", name, dog)
        }
        Feed.Kind.EVENT -> {
            val title = s.event(item.id)?.title ?: ""
            if (name == null) L.t("Termin „%1\$s“ von dir", title) else L.t("Termin „%1\$s“ von %2\$s", title, name)
        }
        Feed.Kind.TAKE -> {
            val t = s.takes.firstOrNull { it.id == item.id } ?: return ""
            val title = s.event(t.eventID)?.title ?: ""
            val me = Graph.account.me
            when {
                name == null && t.who == me -> L.t("Du übernimmst %1\$s", title)
                name == null -> L.t("Du hast %1\$s für %2\$s eingeteilt", Graph.account.name(t.who, s) ?: L.t("Jemand"), title)
                t.who == item.by -> EventTalk.newsTake(name, title)
                t.who == me -> EventTalk.newsTake(name, title, null)
                else -> EventTalk.newsTake(name, title, Graph.account.name(t.who, s) ?: L.t("Jemand"))
            }
        }
        Feed.Kind.COMMENT -> {
            val c = s.comments.firstOrNull { it.id == item.id } ?: return ""
            EventTalk.newsComment(name ?: L.t("Du"), c.text)
        }
        Feed.Kind.NOTE -> {
            val n = s.notes.firstOrNull { it.id == item.id } ?: return ""
            if (name == null) L.t("Du hast ins Tagebuch geschrieben: %1\$s", n.headline) else L.t("%1\$s hat ins Tagebuch geschrieben: %2\$s", name, n.headline)
        }
        Feed.Kind.REPORT -> if (name == null) L.t("Du hast einen Bericht geschickt") else L.t("%1\$s hat einen Bericht geschickt", name)
        Feed.Kind.WALK -> {
            val dogs = item.dogs.joinToString(", ") { Graph.dogs.name(it) }
            if (name == null) L.t("Du warst mit %1\$s unterwegs", dogs) else L.t("%1\$s war mit %2\$s unterwegs", name, dogs)
        }
    }
}

private fun symbolOf(kind: Feed.Kind, store: DogStore, id: String) = when (kind) {
    Feed.Kind.CARE -> if (store.care(id)?.isMed == true) Sym.PILL else Sym.DRINK
    Feed.Kind.EVENT, Feed.Kind.TAKE -> Sym.CALENDAR
    Feed.Kind.COMMENT -> "sprechblase"
    Feed.Kind.NOTE -> Sym.RATE
    Feed.Kind.REPORT -> Sym.RATE
    Feed.Kind.WALK -> Sym.ROUTE
}

/** Der Bereich „Neues“. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun FeedScreen(wide: Boolean, onTab: (AppTab) -> Unit) {
    val p = LocalPalette.current
    val context = LocalContext.current
    val dogs = Graph.dogs
    val me = Graph.account.me
    val items = Feed.items(dogs.stores, me)
    val groups = Feed.grouped(items)
    var writes by remember { mutableStateOf(false) }
    var addsCare by remember { mutableStateOf(false) }
    var addsWalk by remember { mutableStateOf(false) }
    var thread by remember { mutableStateOf<Pair<DogStore, FeedRef>?>(null) }
    var careOpen by remember { mutableStateOf<Pair<DogStore, String>?>(null) }
    // Beim Hinsehen gilt alles als gelesen – auch, was während des Hinsehens dazukommt.
    LaunchedEffect(items.size, dogs.stores.sumOf { it.reactions.size + it.replies.size }) { FeedUi.markSeen(context) }
    // Mitteilung oder Teaser: den Eintrag gleich öffnen.
    val wanted = FeedUi.open
    LaunchedEffect(wanted, items.size) {
        val ref = wanted ?: return@LaunchedEffect
        val hit = items.firstOrNull { it.ref == ref } ?: return@LaunchedEffect
        FeedUi.open = null
        if (ref.kind == FeedRef.CARE) careOpen = hit.store to hit.id else thread = Feed.home(dogs.stores, ref, hit.store) to ref
    }
    val bottom = dockClearance()
    val pad = if (wide) 32.dp else 20.dp
    LazyColumn(Modifier.fillMaxSize().background(p.paper).statusBarsPadding(), contentPadding = PaddingValues(start = pad, end = pad, top = 8.dp, bottom = bottom),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        item(key = "kopf") {
            Column(verticalArrangement = Arrangement.spacedBy(14.dp), modifier = Modifier.widthIn(max = 680.dp)) {
                DogSwitcher()
                Text(L.t("Neues"), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 38.sp, color = p.ink)
                Text(L.t("Was im Rudel passiert, mit Reaktionen und Kommentaren."), fontSize = 15.sp, color = p.ink2)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    AccentButton(L.t("Bericht schicken"), icon = Sym.RATE) { writes = true }
                    QuietButton(L.t("Füttern nachtragen"), icon = Sym.DRINK) { addsCare = true }
                    QuietButton(L.t("Runde nachtragen"), icon = Sym.ROUTE) { addsWalk = true }
                }
            }
        }
        if (groups.isEmpty()) item(key = "leer") {
            Column(Modifier.fillMaxWidth().widthIn(max = 680.dp).clip(RoundedCornerShape(24.dp)).background(p.surface).padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LineIcon("sprechblase", p.accent, 32.dp)
                Text(L.t("Noch ist es ruhig."), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink)
                Text(L.t("Hier erscheint, was ihr mit %1\$s erlebt: Berichte, Runden, Fütterungen und Termine – von allen im Rudel.", dogs.name(Graph.store)), fontSize = 15.sp, color = p.ink2)
            }
        }
        groups.forEach { (d, list) ->
            item(key = "tag-${d.iso}") {
                Text(dayHeader(d), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2, modifier = Modifier.padding(top = 10.dp, start = 4.dp))
            }
            items(list, key = { it.key }) { item ->
                Box(Modifier.widthIn(max = 680.dp)) {
                    FeedEntry(item, onThread = { thread = Feed.home(dogs.stores, it, item.store) to it }, onCare = { careOpen = item.store to item.id }, onTab = onTab)
                }
            }
        }
    }
    if (writes) ReportEditor(Graph.store) { writes = false }
    if (addsCare) CareAddSheet(Graph.store) { addsCare = false }
    if (addsWalk) ManualWalkSheet { addsWalk = false }
    careOpen?.let { (s, id) -> CareSheet(s, id) { careOpen = null } }
    thread?.let { (s, ref) -> FeedThread(s, ref, onTab) { thread = null } }
}

/** Ein Eintrag im Feed: groß bei Berichten und Runden, als Zeile bei allem anderen. */
@Composable
fun FeedEntry(item: Feed.Item, onThread: (FeedRef) -> Unit, onCare: () -> Unit, onTab: (AppTab) -> Unit) {
    when (item.kind) {
        Feed.Kind.REPORT -> item.store.reports.firstOrNull { it.id == item.id }?.let { r ->
            // Die ganze Karte öffnet den Bericht mit seinen Kommentaren, wie bei Runden.
            FeedCard(item, onClick = { onThread(item.ref!!) }) {
                ReportBody(r, item.store)
                FeedTalkBar(item.store, item.ref!!) { onThread(item.ref) }
            }
        }
        Feed.Kind.WALK -> item.store.walks.firstOrNull { it.id == item.id }?.let { w ->
            val home = item.store
            FeedCard(item, onClick = { onThread(item.ref!!) }) {
                WalkBody(w)
                FeedTalkBar(home, item.ref!!) { onThread(item.ref) }
            }
        }
        else -> FeedRow(item) {
            when (item.kind) {
                Feed.Kind.CARE -> onCare()
                Feed.Kind.NOTE -> { Graph.dogs.activate(item.store); ZielAblage.zeige = Ziel.Zeige.Gesundheit; onTab(AppTab.HUND) }
                else -> { Graph.dogs.activate(item.store); onTab(AppTab.KALENDER) }
            }
        }
    }
}

/** Die Karte eines Berichts oder einer Runde: wer, wann, bei welchem Hund – darunter der Inhalt. */
@Composable
private fun FeedCard(item: Feed.Item, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val p = LocalPalette.current
    val who = feedAuthor(item.by, item.store)
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(p.surface)
        .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            AvatarView(who.jpeg, who.name, 36.dp)
            Column(Modifier.weight(1f)) {
                Text(feedLine(item), fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                val dogs = if (Graph.dogs.hasSeveral && item.kind == Feed.Kind.REPORT) Graph.dogs.name(item.store) else null
                Text(listOfNotNull(clockOf(item.at), dogs).joinToString(" · "), fontSize = 13.sp, color = p.ink2)
            }
        }
        content()
    }
}

@Composable
private fun ReportBody(r: Report, store: DogStore) {
    val p = LocalPalette.current
    if (r.text.isNotBlank()) Text(r.text, fontSize = 17.sp, lineHeight = 24.sp, color = p.ink)
    val bmp = remember(r.jpeg) { NotePhoto.bitmap(r.jpeg.ifEmpty { null }) }
    bmp?.let { Image(it, L.t("Foto"), Modifier.fillMaxWidth().heightIn(max = 380.dp).clip(RoundedCornerShape(18.dp)), contentScale = ContentScale.Crop) }
}

@Composable
private fun WalkBody(w: Walk) {
    val p = LocalPalette.current
    WalkSketch(w, Modifier.fillMaxWidth().height(150.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
        listOf(L.t("Strecke") to WalkText.distance(w.meters), L.t("Zeit") to WalkText.duration(w.seconds)).forEach { (l, v) ->
            Column {
                Text(l, fontSize = 13.sp, color = p.ink2)
                Text(v, fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink)
            }
        }
    }
    if (w.marks.isNotEmpty()) Text(WalkMark.KINDS.mapNotNull { k -> w.marks.count { it.k == k }.takeIf { it > 0 }?.let { "${WalkMark.label(k)} ×$it" } }.joinToString(" · "), fontSize = 14.sp, color = p.ink2)
    if (w.notes.isNotBlank()) Text(w.notes, color = p.ink)
}

/** Die Strecke als Linie, ohne Karte: aus den Koordinaten in die Fläche eingepasst. Nachgetragene Runden haben keine. */
@Composable
fun WalkSketch(w: Walk, modifier: Modifier = Modifier) {
    val p = LocalPalette.current
    val points = remember(w.path) { w.coordinates }
    Box(modifier.clip(RoundedCornerShape(18.dp)).background(p.soft), contentAlignment = Alignment.Center) {
        if (points.size < 2) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LineIcon(Sym.ROUTE, p.accent, 28.dp)
                Text(if (w.manual) L.t("nachgetragen") else L.t("ohne Strecke"), color = p.ink2)
            }
        } else Canvas(Modifier.fillMaxSize().padding(18.dp).semantics { contentDescription = L.t("Strecke der Runde") }) {
            val lat0 = points.minOf { it.lat }; val lat1 = points.maxOf { it.lat }
            val lng0 = points.minOf { it.lng }; val lng1 = points.maxOf { it.lng }
            // Längengrade werden zu den Polen hin kürzer: so bleibt die Form, wie sie auf der Karte aussieht.
            val k = kotlin.math.cos(Math.toRadians((lat0 + lat1) / 2))
            val w0 = ((lng1 - lng0) * k).coerceAtLeast(1e-6); val h0 = (lat1 - lat0).coerceAtLeast(1e-6)
            val scale = minOf(size.width / w0, size.height / h0).toFloat()
            val dx = (size.width - (w0 * scale).toFloat()) / 2; val dy = (size.height - (h0 * scale).toFloat()) / 2
            fun at(i: Int) = Offset(dx + ((points[i].lng - lng0) * k * scale).toFloat(), dy + ((lat1 - points[i].lat) * scale).toFloat())
            val path = Path().apply { moveTo(at(0).x, at(0).y); for (i in 1 until points.size) lineTo(at(i).x, at(i).y) }
            drawPath(path, p.accent, style = Stroke(width = 5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round))
            drawCircle(p.accent, 6.dp.toPx(), at(0))
            drawCircle(p.paper, 3.dp.toPx(), at(points.size - 1))
            drawCircle(p.accent, 6.dp.toPx(), at(points.size - 1), style = Stroke(2.dp.toPx()))
        }
    }
}

/** Ein kleiner Eintrag: Icon, Satz, Uhrzeit. */
@Composable
private fun FeedRow(item: Feed.Item, onClick: () -> Unit) {
    val p = LocalPalette.current
    val line = feedLine(item)
    if (line.isEmpty()) return
    val who = feedAuthor(item.by, item.store)
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).clickable(onClick = onClick).padding(horizontal = 4.dp, vertical = 9.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box {
            AvatarView(who.jpeg, who.name, 36.dp)
            Box(Modifier.align(Alignment.BottomEnd).offset(4.dp, 4.dp).size(20.dp).clip(CircleShape).background(p.paper).padding(2.dp).clip(CircleShape).background(p.soft),
                contentAlignment = Alignment.Center) { LineIcon(symbolOf(item.kind, item.store, item.id), p.accent, 12.dp) }
        }
        Column(Modifier.weight(1f)) {
            Text(line, fontWeight = FontWeight.Medium, color = p.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
            val extra = if (item.kind == Feed.Kind.COMMENT) item.store.comments.firstOrNull { it.id == item.id }?.let { c -> item.store.event(c.eventID)?.title?.let { L.t("zu „%1\$s“", it) } } else null
            Text(listOfNotNull(clockOf(item.at), extra, if (Graph.dogs.hasSeveral && item.kind != Feed.Kind.CARE) Graph.dogs.name(item.store) else null).joinToString(" · "), fontSize = 13.sp, color = p.ink3)
        }
        if (item.kind == Feed.Kind.CARE) {
            val n = item.store.replies(item.ref!!).size
            if (n > 0) Row(verticalAlignment = Alignment.CenterVertically) { LineIcon("sprechblase", p.ink3, 15.dp); Text("$n", fontSize = 13.sp, color = p.ink3) }
        }
    }
}

/**
 * Reaktionen und Kommentare unter einem Eintrag: Herz antippen = gefällt mir (noch einmal: zurück), lange drücken =
 * Emoji wählen; daneben die Reaktionen der anderen, gruppiert, und die Kommentare mit dem letzten als Vorschau.
 */
@OptIn(ExperimentalFoundationApi::class, ExperimentalLayoutApi::class)
@Composable
fun FeedTalkBar(store: DogStore, ref: FeedRef, showLast: Boolean = true, onComments: () -> Unit) {
    val p = LocalPalette.current
    val me = Graph.account.me ?: 0
    val haptic = LocalHapticFeedback.current
    val reactions = store.reactions(ref)
    val mine = reactions.firstOrNull { it.who == me }
    val replies = store.replies(ref)
    var picking by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            Box {
                Row(Modifier.heightIn(min = 40.dp).clip(RoundedCornerShape(50)).background(if (mine != null) p.soft else p.paper)
                    .border(1.dp, if (mine != null) p.accent.copy(alpha = .4f) else p.line, RoundedCornerShape(50))
                    .combinedClickable(role = Role.Button, onClickLabel = L.t("Gefällt mir"), onLongClickLabel = L.t("Reaktion wählen"),
                        onLongClick = { haptic.performHapticFeedback(HapticFeedbackType.LongPress); picking = true }) {
                        store.react(ref, me, if (mine != null && mine.emoji != Reaction.LIKE) mine.emoji else Reaction.LIKE)
                    }
                    .semantics { selected = mine != null; contentDescription = if (mine != null) L.t("Deine Reaktion: %1\$s", mine.emoji) else L.t("Gefällt mir") }
                    .padding(horizontal = 14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (mine != null && mine.emoji != Reaction.LIKE) Text(mine.emoji, fontSize = 18.sp)
                    else LineIcon(Sym.HEART, if (mine != null) p.accent else p.ink2, 20.dp)
                }
                DropdownMenu(picking, { picking = false }, containerColor = p.surface) {
                    Row(Modifier.padding(horizontal = 8.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                        Reaction.CHOICES.forEach { e ->
                            Text(e, fontSize = 28.sp, modifier = Modifier.clip(CircleShape).background(if (mine?.emoji == e) p.soft else p.surface)
                                .clickable(role = Role.Button) { store.react(ref, me, e); picking = false }.padding(8.dp))
                        }
                    }
                }
            }
            // Die Reaktionen gruppiert: Emoji und Zahl; die eigene hervorgehoben. Antippen reagiert genauso.
            reactions.groupBy { it.emoji }.toList().sortedByDescending { it.second.size }.forEach { (e, list) ->
                val own = list.any { it.who == me }
                Row(Modifier.heightIn(min = 36.dp).clip(RoundedCornerShape(50)).background(if (own) p.soft else p.line.copy(alpha = .35f))
                    .clickable(role = Role.Button) { store.react(ref, me, e) }.padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(e, fontSize = 16.sp)
                    Text("${list.size}", fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (own) p.accentText else p.ink2)
                }
            }
            Row(Modifier.heightIn(min = 40.dp).clip(RoundedCornerShape(50)).clickable(role = Role.Button, onClick = onComments).padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                LineIcon("sprechblase", p.ink2, 20.dp)
                Text(if (replies.isEmpty()) L.t("Kommentieren") else FeedText.replies(replies.size), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
            }
        }
        val names = reactions.map { r -> if (r.who == me) L.t("dir") else Graph.account.name(r.who, store) ?: L.t("Jemand") }
        if (names.isNotEmpty()) Text(L.t("Reaktionen von %1\$s", FeedText.reactors(names)), fontSize = 13.sp, color = p.ink3)
        // Die letzten beiden Kommentare in einer Papier-Fläche. Reine Sticker sitzen mittig auf Höhe des Namens.
        if (showLast && replies.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(p.paper).clickable(onClick = onComments).padding(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                replies.takeLast(2).forEach { r ->
                    val who = feedAuthor(store.changer(Reply.KIND, r.id)?.takeIf { it != Graph.account.me }, store)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = if (r.text.isBlank()) Alignment.CenterVertically else Alignment.Top) {
                        AvatarView(who.jpeg, who.name, 24.dp)
                        if (r.text.isBlank()) {
                            Text(who.name, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = p.ink)
                            if (r.sticker.isNotEmpty()) StickerView(r.sticker, 26.dp)
                        } else Text(androidx.compose.ui.text.buildAnnotatedString {
                            withStyle(androidx.compose.ui.text.SpanStyle(fontWeight = FontWeight.SemiBold)) { append(who.name) }
                            append("  "); append(r.text)
                        }, fontSize = 15.sp, color = p.ink, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 2.dp))
                    }
                }
                if (replies.size > 2) Text(L.t("Alle %1\$d Kommentare ansehen", replies.size), fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                    color = p.accentText, modifier = Modifier.padding(start = 32.dp))
            }
        }
    }
}

/**
 * Ein Sticker groß: ein Icon im Stil des Logos auf hellem Grund oder ein Emoji. `peeled` gibt ihm den weißen Rand und
 * den Schatten eines echten Aufklebers.
 */
@Composable
fun StickerView(sticker: String, size: androidx.compose.ui.unit.Dp = 64.dp, peeled: Boolean = false) {
    val p = LocalPalette.current
    val icon = Sticker.icon(sticker)
    if (icon != null) Box(Modifier.size(size)
        .then(if (peeled) Modifier.shadow(size * .06f, CircleShape, clip = false) else Modifier)
        .clip(CircleShape).background(p.soft)
        .then(if (peeled) Modifier.border(maxOf(2.dp, size * .05f), p.surface, CircleShape) else Modifier),
        contentAlignment = Alignment.Center) { LineIcon(icon, p.accent, size * .56f) }
    else Text(sticker, fontSize = (size.value * .7f).sp,
        style = if (peeled) androidx.compose.ui.text.TextStyle(shadow = androidx.compose.ui.graphics.Shadow(androidx.compose.ui.graphics.Color.Black.copy(alpha = .18f), Offset(0f, 3f), 6f)) else androidx.compose.ui.text.TextStyle.Default)
}

/**
 * Die Unterhaltung zu einem Bericht, einer Runde oder einer Versorgung: der Eintrag, darunter das Gespräch an der Leine –
 * jede Stimme hängt mit ihrem Bild daran –, unten in einer schwebenden Kapsel schreiben oder einen Sticker schicken.
 * Ein angefangener Kommentar geht nicht verloren – erst fragt die App (wie `FeedThreadSheet` auf iOS).
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun FeedThread(store: DogStore, ref: FeedRef, onTab: (AppTab) -> Unit, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val me = Graph.account.me
    var draft by remember { mutableStateOf("") }
    var stickers by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf<Reply?>(null) }
    var deletesReport by remember { mutableStateOf(false) }
    var editsWalk by remember { mutableStateOf<Walk?>(null) }
    val send = { if (store.reply(ref, draft) != null) draft = "" }
    val wache = EntwurfWache(draft.isNotBlank(), EntwurfText.kommentar, sichern = { send(); onDismiss(); true }, verwerfen = onDismiss)
    val replies = store.replies(ref)
    val scroll = androidx.compose.foundation.rememberScrollState()
    LaunchedEffect(replies.size) { if (replies.isNotEmpty()) scroll.animateScrollTo(scroll.maxValue) }
    EntwurfBlatt(wache, onDismiss) {
        Column(Modifier.imePadding()) {
            Text(if (replies.isEmpty()) L.t("Kommentare") else FeedText.replies(replies.size), fontWeight = FontWeight.SemiBold, fontSize = 17.sp, color = p.ink,
                modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Column(Modifier.weight(1f, fill = false).verticalScroll(scroll).padding(horizontal = 16.dp)) {
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    when (ref.kind) {
                        FeedRef.REPORT -> store.reports.firstOrNull { it.id == ref.id }?.let { r ->
                            val by = store.changer(Report.KIND, r.id)?.takeIf { it != me }
                            ThreadHead(feedAuthor(by, store), Feed.reportAt(r)); ReportBody(r, store)
                            if (by == null) TextLink(L.t("Bericht löschen"), danger = true, fontSize = 14.sp) { deletesReport = true }
                        } ?: Text(L.t("Dieser Eintrag ist nicht mehr da."), color = p.ink2)
                        FeedRef.WALK -> store.walks.firstOrNull { it.id == ref.id }?.let { w ->
                            ThreadHead(feedAuthor(store.changer(Walk.KIND, w.id)?.takeIf { it != me }, store), w.start)
                            WalkBody(w)
                            Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                TextLink(L.t("Bearbeiten"), icon = Sym.EDIT) { editsWalk = w }
                                if (!w.manual) TextLink(L.t("Auf der Karte"), icon = Sym.MAP) { gassiUi.show(w); onDismiss(); onTab(AppTab.GASSI) }
                            }
                        } ?: Text(L.t("Dieser Eintrag ist nicht mehr da."), color = p.ink2)
                        else -> store.care(ref.id)?.let { c ->
                            ThreadHead(feedAuthor(store.changer(Care.KIND, c.id)?.takeIf { it != me }, store), c.at)
                            Text(CareCheck.headline(c, careWho(store, c)), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink)
                        }
                    }
                    FeedTalkBar(store, ref, showLast = false) {}
                }
                LeashClip()
                replies.forEachIndexed { i, r ->
                    val by = store.changer(Reply.KIND, r.id)?.takeIf { it != me }
                    LeashReply(r, feedAuthor(by, store), mine = by == null, side = if (i % 2 == 0) 1f else -1f) { deleting = r }
                }
                LeashEnd(replies.isEmpty())
            }
            ThreadInput(draft, { draft = it.take(Reply.MAX) }, stickers, { stickers = it }, onSend = { send() }) { s -> store.reply(ref, "", s); stickers = false }
        }
    }
    deleting?.let { r -> ConfirmDialog(L.t("Kommentar löschen?"), null, L.t("Löschen"), { deleting = null }) { store.deleteReply(r.id) } }
    if (deletesReport) ConfirmDialog(L.t("Bericht löschen?"), L.t("Er verschwindet für alle im Rudel."), L.t("Löschen"), { deletesReport = false }) { store.deleteReport(ref.id); onDismiss() }
    editsWalk?.let { EditWalkSheet(it) { editsWalk = null } }
}

private val LEASH_COLUMN = 40.dp
private val LEASH_AVATAR_TOP = 10.dp

/** Die Leine wie im Kalender: ein zarter Schein und darauf die Linie. Stumpfe Enden, damit Stücke ohne Knoten aneinanderpassen. */
private fun androidx.compose.ui.graphics.drawscope.DrawScope.leash(points: List<Offset>, accent: androidx.compose.ui.graphics.Color, cap: StrokeCap = StrokeCap.Butt) {
    val path = leashCurve(points)
    drawPath(path, accent.copy(alpha = .14f), style = Stroke(9.dp.toPx(), cap = cap, join = StrokeJoin.Round))
    drawPath(path, accent, style = Stroke(2.5.dp.toPx(), cap = cap, join = StrokeJoin.Round))
}

/** Der Anfang der Leine direkt unter dem Eintrag: ein kleiner Karabiner, an dem das Gespräch hängt. */
@Composable
private fun LeashClip() {
    val p = LocalPalette.current
    Canvas(Modifier.width(LEASH_COLUMN).height(24.dp)) {
        val x = size.width / 2
        drawRoundRect(p.accent, Offset(x - 5.dp.toPx(), 4.dp.toPx()), androidx.compose.ui.geometry.Size(10.dp.toPx(), 16.dp.toPx()),
            androidx.compose.ui.geometry.CornerRadius(5.dp.toPx()), style = Stroke(2.5.dp.toPx()))
        leash(listOf(Offset(x, 19.dp.toPx()), Offset(x, size.height)), p.accent)
    }
}

/**
 * Ein Kommentar an der Leine: links das Bild auf der Leine, rechts Name, Zeit und Blase oder Sticker. Die Leine hängt
 * zwischen den Bildern abwechselnd leicht nach links und rechts durch – aneinandergereiht eine lockere, durchgehende Linie.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun LeashReply(r: Reply, who: Author, mine: Boolean, side: Float, onDelete: () -> Unit) {
    val p = LocalPalette.current
    val bubble = RoundedCornerShape(topStart = 6.dp, topEnd = 20.dp, bottomEnd = 20.dp, bottomStart = 20.dp)
    Row(Modifier.fillMaxWidth()
        .drawBehind {
            val x = LEASH_COLUMN.toPx() / 2; val h = size.height; val a = LEASH_AVATAR_TOP.toPx() + 17.dp.toPx()
            leash(listOf(Offset(x, 0f), Offset(x, a), Offset(x + side * 5.dp.toPx(), a + (h - a) * .55f), Offset(x, h)), p.accent)
        }
        .combinedClickable(enabled = mine, onClick = {}, onLongClickLabel = L.t("Kommentar löschen"), onLongClick = onDelete),
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.width(LEASH_COLUMN).padding(top = LEASH_AVATAR_TOP), contentAlignment = Alignment.TopCenter) {
            Box(Modifier.clip(CircleShape).background(p.paper).padding(3.dp)) { AvatarView(who.jpeg, who.name, 28.dp) }
        }
        Column(Modifier.weight(1f).padding(top = 14.dp, bottom = 10.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(who.name, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = p.ink)
                Text(feedWhen(r.at), fontSize = 12.sp, color = p.ink3)
            }
            if (r.sticker.isNotEmpty()) Box(Modifier.padding(vertical = 4.dp).rotate(side * -5f)) { StickerView(r.sticker, 84.dp, peeled = true) }
            if (r.text.isNotBlank()) Text(r.text, fontSize = 17.sp, lineHeight = 23.sp, color = p.ink,
                modifier = Modifier.clip(bubble).background(if (mine) p.soft else p.surface)
                    .then(if (mine) Modifier else Modifier.border(1.dp, p.line, bubble))
                    .padding(horizontal = 14.dp, vertical = 10.dp))
        }
    }
}

/** Das Ende der Leine: eine Schlinge zum Festhalten – ohne Kommentare mit einer Einladung daneben. */
@Composable
private fun LeashEnd(empty: Boolean) {
    val p = LocalPalette.current
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Canvas(Modifier.width(LEASH_COLUMN).height(if (empty) 64.dp else 56.dp)) {
            val x = size.width / 2
            leash(listOf(Offset(x, 0f), Offset(x, 18.dp.toPx())) + leashLoop(Offset(x, 34.dp.toPx()), 9.dp.toPx(), -1f).drop(1), p.accent, StrokeCap.Round)
        }
        if (empty) Column(Modifier.padding(top = 20.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(L.t("Noch ganz still hier."), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = p.ink)
            Text(L.t("Schreib was Nettes – oder schick einen Sticker."), fontSize = 15.sp, color = p.ink2)
        }
    }
}

/** Unten: die schwebende Kapsel zum Schreiben, darüber auf Wunsch die Sticker als Raster – ein Tipp schickt ihn gleich. */
@Composable
private fun ThreadInput(draft: String, onDraft: (String) -> Unit, stickers: Boolean, onStickers: (Boolean) -> Unit, onSend: () -> Unit, onSticker: (String) -> Unit) {
    val p = LocalPalette.current
    val ready = draft.isNotBlank()
    Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(horizontal = 12.dp).padding(top = 4.dp, bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        androidx.compose.animation.AnimatedVisibility(stickers) {
            Column(Modifier.fillMaxWidth().shadow(8.dp, RoundedCornerShape(30.dp)).clip(RoundedCornerShape(30.dp)).background(p.surface).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Sticker.ALL.chunked(4).forEachIndexed { row, list ->
                    Row(Modifier.fillMaxWidth()) {
                        list.forEachIndexed { col, s ->
                            val i = row * 4 + col
                            Box(Modifier.weight(1f).heightIn(min = 66.dp).clip(RoundedCornerShape(16.dp))
                                .clickable(role = Role.Button, onClickLabel = L.t("Sticker senden")) { onSticker(s) }, contentAlignment = Alignment.Center) {
                                Box(Modifier.rotate(((i * 7) % 11 - 5).toFloat())) { StickerView(s, 58.dp, peeled = true) }
                            }
                        }
                        repeat(4 - list.size) { Spacer(Modifier.weight(1f)) }
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth().shadow(6.dp, RoundedCornerShape(25.dp)).clip(RoundedCornerShape(25.dp)).background(p.surface).padding(4.dp),
            verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(42.dp).clip(CircleShape).background(if (stickers) p.soft else androidx.compose.ui.graphics.Color.Transparent)
                .clickable(role = Role.Button, onClickLabel = if (stickers) L.t("Sticker schließen") else L.t("Sticker")) { onStickers(!stickers) }
                .semantics { contentDescription = if (stickers) L.t("Sticker schließen") else L.t("Sticker") }, contentAlignment = Alignment.Center) {
                LineIcon(if (stickers) Sym.CLOSE else Sym.PAW, if (stickers) p.accentText else p.ink2, 22.dp)
            }
            Box(Modifier.weight(1f).heightIn(min = 42.dp).padding(vertical = 10.dp), contentAlignment = Alignment.CenterStart) {
                if (draft.isEmpty()) Text(L.t("Schreib etwas Nettes …"), fontSize = 17.sp, color = p.ink3)
                androidx.compose.foundation.text.BasicTextField(draft, onDraft, Modifier.fillMaxWidth().onFocusChanged { if (it.isFocused) onStickers(false) },
                    textStyle = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, color = p.ink), maxLines = 5,
                    cursorBrush = androidx.compose.ui.graphics.SolidColor(p.accent),
                    keyboardOptions = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))
            }
            Box(Modifier.size(42.dp).clip(CircleShape).background(if (ready) p.accent else p.line)
                .clickable(enabled = ready, role = Role.Button, onClickLabel = L.t("Senden"), onClick = onSend)
                .semantics { contentDescription = L.t("Senden") }, contentAlignment = Alignment.Center) {
                LineIcon("senden", if (ready) p.onAccent else p.ink3, 20.dp)
            }
        }
    }
}

@Composable
private fun ThreadHead(who: Author, at: Double) {
    val p = LocalPalette.current
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        AvatarView(who.jpeg, who.name, 40.dp)
        Column {
            Text(who.name, fontWeight = FontWeight.SemiBold, color = p.ink)
            Text(feedWhen(at), fontSize = 13.sp, color = p.ink2)
        }
    }
}

/** „Neu im Rudel“ auf Heute: die letzten drei Einträge anderer, und der Weg in den Feed. */
@Composable
fun FeedTeaser(onAll: () -> Unit) {
    val p = LocalPalette.current
    if (Graph.account.packs.none { it.members.size > 1 }) return
    val list = Feed.items(Graph.dogs.stores, Graph.account.me).filter { it.by != null }.take(3)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(L.t("Neu im Rudel"), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 22.sp, color = p.ink, modifier = Modifier.weight(1f))
            TextLink(L.t("Alle ansehen"), onClick = onAll)
        }
        if (list.isEmpty()) Text(L.t("In letzter Zeit hat niemand sonst etwas eingetragen."), fontSize = 15.sp, color = p.ink3)
        list.forEach { item ->
            val who = feedAuthor(item.by, item.store)
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).clickable { FeedUi.open = item.ref; onAll() }.padding(vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                AvatarView(who.jpeg, who.name, 36.dp)
                Column(Modifier.weight(1f)) {
                    Text(feedLine(item), fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(feedWhen(item.at), fontSize = 14.sp, color = p.ink2)
                }
                if (item.kind == Feed.Kind.REPORT) item.store.reports.firstOrNull { it.id == item.id }?.jpeg?.ifEmpty { null }?.let { b64 ->
                    NotePhoto.bitmap(b64)?.let { Image(it, null, Modifier.size(48.dp).clip(RoundedCornerShape(10.dp)), contentScale = ContentScale.Crop) }
                }
            }
        }
    }
}

// MARK: Nachtragen und Bearbeiten

/**
 * Füttern oder eine Gabe nachtragen: was, wann (bis 14 Tage zurück, nicht in der Zukunft), welche Mahlzeit laut Plan,
 * Notiz. Die Kennung folgt dem Tag – siehe `DogStore.addCare`.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun CareAddSheet(store: DogStore, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val today = Day.today()
    val meds = store.meds.filter { it.times.isNotEmpty() && (Day.parse(it.to)?.let { to -> to >= today.addingDays(-14) } ?: true) }
    var med by remember { mutableStateOf(false) }
    var meal by remember { mutableStateOf("") }
    var medID by remember { mutableStateOf(meds.firstOrNull()?.id ?: "") }
    var slot by remember { mutableStateOf(meds.firstOrNull()?.times?.firstOrNull() ?: "") }
    var date by remember { mutableStateOf(today.iso) }
    var time by remember { mutableStateOf(LocalTime.now().let { "%02d:%02d".format(it.hour, it.minute) }) }
    var note by remember { mutableStateOf("") }
    val day = Day.parse(date.trim())
    val clock = normalizedTime(time)
    val tooOld = day != null && day < today.addingDays(-14)
    val future = day != null && (day > today || clock != null && day == today && app.thisdog.system.Reminders.clock(clock)?.let { (h, m) -> LocalTime.of(h, m) > LocalTime.now() } == true)
    val canSave = day != null && clock != null && !tooOld && !future && (!med || (medID.isNotEmpty() && slot.isNotEmpty()))
    val save = {
        val (h, m) = app.thisdog.system.Reminders.clock(clock!!)!!
        val at = day!!.date.atTime(h, m).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()
        store.addCare(at, if (med) Care.MED else Care.FEED, meal = if (med) "" else meal, med = if (med) medID else "", slot = if (med) slot else "", note = note)
        onDismiss()
    }
    val wache = EntwurfWache(note.isNotBlank(), sichern = { if (canSave) { save(); true } else false }, verwerfen = onDismiss)
    SmallSheet(L.t("Nachtragen"), onDismiss, wache) {
        Text(L.t("Vergessen abzuhaken? Trag ein, wann %1\$s gefüttert wurde oder ein Medikament bekam.", Graph.dogs.name(store)), fontSize = 15.sp, color = p.ink2)
        if (meds.isNotEmpty()) ReiterLeiste(listOf(false to L.t("Futter"), true to L.t("Medikament")), med) { med = it }
        if (!med) {
            val meals = store.handover.sortedMeals
            if (meals.isNotEmpty()) {
                Text(L.t("Mahlzeit"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(meal.isEmpty(), { meal = "" }, { Text(L.t("Zusätzlich")) })
                    meals.forEach { (_, ml) ->
                        FilterChip(meal == ml.time, { meal = ml.time; normalizedTime(ml.time)?.let { time = it } }, { Text(listOf(ml.time, ml.amount).filter(String::isNotBlank).joinToString(" · ")) })
                    }
                }
            }
        } else {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                meds.forEach { m -> FilterChip(medID == m.id, { medID = m.id; slot = m.times.firstOrNull() ?: "" }, { Text(m.title) }) }
            }
            meds.firstOrNull { it.id == medID }?.let { m ->
                Text(L.t("Gabe laut Plan"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    m.times.forEach { t -> FilterChip(slot == t, { slot = t; normalizedTime(t)?.let { time = it } }, { Text(t) }) }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            DateField(date, L.t("Tag"), Modifier.weight(1.4f), notAfterToday = true) { date = it }
            OutlinedTextField(time, { time = it }, label = { Text(L.t("Uhrzeit")) }, singleLine = true, isError = clock == null || future, modifier = Modifier.weight(1f).align(Alignment.Bottom))
        }
        if (future) Text(L.t("Das liegt in der Zukunft."), fontSize = 13.sp, color = p.danger)
        if (tooOld) Text(L.t("Nachtragen geht bis 14 Tage zurück."), fontSize = 13.sp, color = p.danger)
        OutlinedTextField(note, { note = it.take(1000) }, label = { Text(L.t("Notiz")) }, modifier = Modifier.fillMaxWidth(),
            keyboardOptions = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))
        ConfirmButton(L.t("Eintragen"), Modifier.fillMaxWidth(), enabled = canSave, onClick = save)
    }
}

/**
 * Eine gespeicherte Runde nachträglich richten: Beginn, Dauer (zu spät gestartet, vergessen zu beenden), Notiz – bei
 * nachgetragenen auch die Strecke. Bei jedem Hund, der dabei war (wie `EditWalkSheet` auf iOS).
 */
@Composable
fun EditWalkSheet(walk: Walk, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val startAt = Instant.ofEpochMilli(walk.start.toLong()).atZone(ZoneId.systemDefault())
    var date by remember { mutableStateOf(Day(startAt.toLocalDate()).iso) }
    var begin by remember { mutableStateOf("%02d:%02d".format(startAt.hour, startAt.minute)) }
    val oldMinutes = maxOf(1, (walk.seconds / 60).toInt())
    var minutes by remember { mutableStateOf("$oldMinutes") }
    var km by remember { mutableStateOf(if (walk.meters > 0) String.format(L.locale, "%.2f", walk.meters / 1000) else "") }
    var note by remember { mutableStateOf(walk.notes) }
    val day = Day.parse(date.trim())?.takeIf { it <= Day.today() }; val time = normalizedTime(begin); val mins = minutes.trim().toIntOrNull()?.takeIf { it in 1..1440 }
    val dist = if (km.isBlank()) 0.0 else Billing.amount(km)
    val start = if (day != null && time != null) app.thisdog.system.Reminders.clock(time)?.let { (h, m) -> day.date.atTime(h, m).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble() } else null
    val future = start != null && start > System.currentTimeMillis()
    val canSave = start != null && mins != null && !future && (!walk.manual || dist != null)
    val changed = start != walk.start || mins != oldMinutes || note.trim() != walk.notes || (walk.manual && dist != null && dist * 1000 != walk.meters)
    val save = {
        val s = start!!; val secs = mins!! * 60.0
        // Ohne bekannte Pausen rückt das Ende um so viel wie die Dauer.
        val end = maxOf(s + secs * 1000, s + (walk.end - walk.start) + (secs - walk.seconds) * 1000)
        for (store in Graph.dogs.dogs(walk)) {
            val current = store.walks.firstOrNull { it.id == walk.id } ?: continue
            store.save(current.copy(start = s, end = end, seconds = secs, notes = note.trim(), meters = if (walk.manual) (dist ?: 0.0) * 1000 else current.meters))
        }
        onDismiss()
    }
    val wache = EntwurfWache(changed, sichern = { if (canSave) { save(); true } else false }, verwerfen = onDismiss)
    SmallSheet(L.t("Runde bearbeiten"), onDismiss, wache) {
        Text(L.t("Zu spät gestartet oder vergessen zu beenden? Beginn und Dauer lassen sich hier richten."), fontSize = 15.sp, color = p.ink2)
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            DateField(date, L.t("Tag"), Modifier.weight(1.4f), notAfterToday = true) { date = it }
            OutlinedTextField(begin, { begin = it }, label = { Text(L.t("Beginn")) }, singleLine = true, isError = time == null || future, modifier = Modifier.weight(1f).align(Alignment.Bottom))
        }
        if (future) Text(L.t("Die Runde liegt in der Zukunft."), fontSize = 13.sp, color = p.danger)
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(minutes, { minutes = it }, label = { Text(L.t("Dauer (Minuten)")) }, singleLine = true, isError = mins == null,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
            if (walk.manual) OutlinedTextField(km, { km = it }, label = { Text(L.t("Strecke (km, optional)")) }, singleLine = true, isError = dist == null,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.weight(1f))
        }
        if (!walk.manual) Text(L.t("Die Strecke auf der Karte bleibt, wie sie aufgezeichnet wurde."), fontSize = 13.sp, color = p.ink3)
        OutlinedTextField(note, { note = it }, label = { Text(L.t("Notiz")) }, modifier = Modifier.fillMaxWidth())
        ConfirmButton(L.t("Sichern"), Modifier.fillMaxWidth(), enabled = canSave && changed, onClick = save)
    }
}
