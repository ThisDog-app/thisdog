package app.thisdog.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.CareCheck
import app.thisdog.data.DogStore
import app.thisdog.data.Graph
import app.thisdog.i18n.L
import app.thisdog.model.Care
import app.thisdog.model.Day
import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.delay

/**
 * Nach jedem Abhaken steht 6 Sekunden lang unten „Gefüttert · Rückgängig“. Rückgängig löscht den Datensatz sofort; weil
 * der Abgleich bei Versorgung genauso lange wartet, erfährt das Rudel von einem schnellen Rückgängig nichts.
 */
object CareUndo {
    data class Entry(val store: DogStore, val id: String, val med: Boolean, val token: Long, val stamp: Double = 0.0)

    var current by mutableStateOf<Entry?>(null); private set

    fun offer(store: DogStore, care: Care) { current = Entry(store, care.id, care.isMed, System.nanoTime(), store.care(care.id)?.u ?: 0.0) }

    /**
     * Nur löschen, was noch mein unveränderter Eintrag ist: Hat inzwischen jemand anderes dieselbe Mahlzeit abgehakt
     * (gleiche Kennung), bleibt seiner stehen (L43).
     */
    fun undo() {
        current?.let { e ->
            val c = e.store.care(e.id)
            val by = e.store.changer(Care.KIND, e.id)
            if (c != null && c.u == e.stamp && (by == null || by == Graph.account.me)) e.store.deleteCare(e.id)
        }
        current = null
    }

    fun expire(token: Long) { if (current?.token == token) current = null }
}

/** Die Leiste zu [CareUndo], unten über der Tab-Leiste. */
@Composable
fun CareUndoBar(modifier: Modifier = Modifier) {
    val p = LocalPalette.current
    val e = CareUndo.current
    LaunchedEffect(e?.token) { val t = e?.token ?: return@LaunchedEffect; delay(CareCheck.UNDO_MS); CareUndo.expire(t) }
    AnimatedVisibility(e != null, modifier, enter = slideInVertically { it } + fadeIn(), exit = slideOutVertically { it } + fadeOut()) {
        // Beim Ausblenden ist `e` schon null: die letzte Beschriftung halten, damit nichts springt.
        var last by remember { mutableStateOf(false) }
        if (e != null) last = e.med
        Row(Modifier.padding(horizontal = 16.dp).widthIn(max = 480.dp).fillMaxWidth().shadow(12.dp, RoundedCornerShape(18.dp)).clip(RoundedCornerShape(18.dp))
            .background(p.ink).padding(start = 18.dp, end = 6.dp, top = 4.dp, bottom = 4.dp)
            .semantics { liveRegion = LiveRegionMode.Polite },
            verticalAlignment = Alignment.CenterVertically) {
            Text(if (last) L.t("Gegeben") else L.t("Gefüttert"), color = p.paper, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            // Auf der dunklen (im Dunkelmodus hellen) Leiste die Markenschrift der jeweils anderen Seite: 4,5:1.
            TextButton({ CareUndo.undo() }, Modifier.heightIn(min = 48.dp)) { Text(L.t("Rückgängig"), color = if (p === DarkPalette) LightPalette.accentText else DarkPalette.accentText, fontWeight = FontWeight.SemiBold) }
        }
    }
}

/** Wer einen Versorgungs-Eintrag geschrieben hat: ein anderer mit Namen, ich – oder, allein ohne Rudel, niemand Genanntes. */
fun careWho(store: DogStore, c: Care): CareCheck.Who {
    val a = Graph.account
    val by = store.changer(Care.KIND, c.id)
    // `by` 0: ein inzwischen gelöschtes Konto – nicht ich.
    if (by != null && by != a.me) (a.name(by, store) ?: L.t("Jemand").takeIf { by == 0 })?.let { return CareCheck.Who.Other(it) }
    return if (a.takers(store).isNotEmpty()) CareCheck.Who.Me else CareCheck.Who.Nobody
}

/** Was in Listen steht: „Gefüttert“ oder „Rimadyl 1 Tablette gegeben“. */
private fun careWhat(store: DogStore, c: Care): String =
    if (c.isMed) L.t("%1\$s gegeben", store.meds.firstOrNull { it.id == c.medID }?.title ?: L.t("Medikament")) else L.t("Gefüttert")

/** „Heute · laut Plan 18:00“, „Gestern · zusätzlich“ */
private fun careSubtitle(c: Care): String {
    val today = Day.today()
    val day = Day.parse(c.d)?.let { when (it) { today -> L.t("Heute"); today.addingDays(-1) -> L.t("Gestern"); else -> weekdayDate(it) } }
    val plan = if (c.slot.isEmpty()) (if (!c.isMed) L.t("zusätzlich") else null) else L.t("laut Plan %1\$s", c.slot)
    return listOfNotNull(day, plan).joinToString(" · ")
}

/**
 * Das Detailblatt eines Versorgungs-Eintrags: wann und von wem, Menge oder Dosis, Notiz. Eigene Einträge lassen sich
 * immer ändern, fremde nur von Besitzer:innen – Hundesitter:innen sehen sie nur. Ist der Eintrag weg (gelöscht, auch von anderen),
 * schließt das Blatt.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CareSheet(store: DogStore, id: String, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val c = store.care(id)
    if (c == null) { LaunchedEffect(id) { onDismiss() }; return }
    val by = store.changer(Care.KIND, c.id)
    val canEdit = CareCheck.canEdit(by, Graph.account.me, !Graph.account.isSitter(store))
    var note by remember(id) { mutableStateOf(c.note) }
    var pickTime by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val close = {
        val now = store.care(id)
        if (canEdit && now != null && note.trim() != now.note) store.save(now.copy(note = note.trim()))
        onDismiss()
    }
    // Eine geänderte Notiz: Wischen, Zurück und Mitteilungen fragen erst – wie auf iOS.
    val wache = EntwurfWache(canEdit && note.trim() != c.note, sichern = { close(); true }, verwerfen = onDismiss)
    CareSmallSheet(CareCheck.headline(c, careWho(store, c)), onDismiss, wache) {
        Text(careSubtitle(c), fontSize = 15.sp, color = p.ink2)
        val amount = CareCheck.amount(c, store)
        if (amount.isNotBlank()) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(if (c.isMed) L.t("Dosis") else L.t("Menge"), fontSize = 17.sp, color = p.ink2)
            Text(amount, fontSize = 17.sp, color = p.ink)
        }
        if (canEdit) {
            // Ein anderer Tag (am falschen Tag abgehakt, spät nachgetragen): neuer Datensatz für den Tag, das Blatt schließt.
            DateField(c.d, L.t("Tag"), notAfterToday = true) { iso ->
                val d = Day.parse(iso) ?: return@DateField
                if (d.iso == c.d) return@DateField
                val t = Instant.ofEpochMilli(c.at.toLong()).atZone(ZoneId.systemDefault()).toLocalTime()
                store.move(c, d.date.atTime(t.hour, t.minute).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble(), note.trim())
                onDismiss()
            }
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp)).clickable(role = androidx.compose.ui.semantics.Role.Button) { pickTime = true }.padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LineIcon(Sym.CALENDAR, p.accent, 22.dp)
                Text(L.t("Uhrzeit ändern"), color = p.accentText, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                Text(CareCheck.clock(c.at), color = p.ink2)
            }
            OutlinedTextField(note, { note = it.take(1000) }, label = { Text(L.t("Notiz")) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
                keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))
            if (note.trim() != c.note) TextLink(L.t("Notiz sichern")) { store.save(c.copy(note = note.trim())) }
            TextLink(L.t("Eintrag löschen"), danger = true) { confirmDelete = true }
        } else {
            if (c.note.isNotBlank()) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(L.t("Notiz"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                Text(c.note, fontSize = 17.sp, color = p.ink)
            }
            Text(L.t("Einträge anderer können nur Besitzer:innen ändern."), fontSize = 14.sp, color = p.ink3)
        }
    }
    if (pickTime) {
        val t = Instant.ofEpochMilli(c.at.toLong()).atZone(ZoneId.systemDefault()).toLocalTime()
        val state = rememberTimePickerState(t.hour, t.minute, is24Hour = true)
        AppDialog({ pickTime = false }, wide = true, text = { TimePicker(state) }) {
            DialogConfirm(L.t("Fertig")) { store.save(CareCheck.retimed(c.copy(note = note.trim()), state.hour, state.minute)); pickTime = false }
            DialogCancel { pickTime = false }
        }
    }
    if (confirmDelete) AppDialog({ confirmDelete = false }, title = { Text(L.t("Eintrag löschen?")) },
        text = { Text(L.t("Er verschwindet für alle im Rudel.")) }) {
        DialogConfirm(L.t("Löschen"), danger = true) { confirmDelete = false; store.deleteCare(id); onDismiss() }
        DialogCancel { confirmDelete = false }
    }
}

/** Eine Zeile in den Listen: was, darunter Uhrzeit, wer und Notiz. Antippen öffnet das Detailblatt. */
@Composable
private fun CareLine(store: DogStore, c: Care, onOpen: () -> Unit) {
    val p = LocalPalette.current
    val who = when (val w = careWho(store, c)) { is CareCheck.Who.Other -> w.name; CareCheck.Who.Me -> L.t("du"); CareCheck.Who.Nobody -> null }
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(onClick = onOpen).padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(36.dp).clip(CircleShape).background(p.soft), contentAlignment = Alignment.Center) {
            LineIcon(if (c.isMed) Sym.PILL else Sym.DRINK, p.accent, 18.dp)
        }
        Column(Modifier.weight(1f)) {
            Text(careWhat(store, c), fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 1)
            Text(listOfNotNull(CareCheck.clock(c.at), who, c.note.ifBlank { null }).joinToString(" · "), fontSize = 14.sp, color = p.ink2, maxLines = 2)
        }
        LineIcon(Sym.RIGHT, p.ink3, 16.dp)
    }
}

/** „Füttern ohne Plan“: alle Fütterungen von heute; daneben bleibt der Button „Gefüttert“ im Tagesplan. */
@Composable
fun FeedListSheet(store: DogStore, onOpen: (String) -> Unit, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val today = Day.today().iso
    val list = store.cares.filter { it.d == today && !it.isMed }.sortedBy { it.at }
    CareSmallSheet(L.t("Heute gefüttert"), onDismiss) {
        if (list.isEmpty()) Text(L.t("Heute noch nicht gefüttert."), color = p.ink3)
        list.forEach { c -> CareLine(store, c) { onOpen(c.id) } }
    }
}

/** Der Verlauf: Versorgung der letzten 14 Tage, nach Tagen gruppiert; jeder Eintrag öffnet das Detailblatt. */
@Composable
fun CareHistorySheet(store: DogStore, onOpen: (String) -> Unit, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val days = CareCheck.history(store.cares)
    val today = Day.today()
    var adds by remember { mutableStateOf(false) }
    if (adds) CareAddSheet(store) { adds = false }
    CareSmallSheet(L.t("Verlauf"), onDismiss) {
        TextLink(L.t("Füttern oder Gabe nachtragen"), icon = Sym.ADD) { adds = true }
        if (days.isEmpty()) Text(L.t("In den letzten 14 Tagen ist nichts eingetragen."), color = p.ink3)
        days.forEach { (d, list) ->
            Text(when (d) { today -> L.t("Heute"); today.addingDays(-1) -> L.t("Gestern"); else -> weekdayDate(d) },
                fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2, modifier = Modifier.padding(top = 6.dp))
            list.forEach { c -> CareLine(store, c) { onOpen(c.id) } }
        }
    }
}

/** Wie SmallSheet im Alltag: ein Blatt von unten mit großer Überschrift. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CareSmallSheet(title: String, onDismiss: () -> Unit, wache: Wache? = null, content: @Composable ColumnScope.() -> Unit) {
    val p = LocalPalette.current
    EntwurfBlatt(wache, onDismiss) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(title, fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 26.sp, color = p.ink); content()
        }
    }
}

/** Eine Rückfrage vor dem Abhaken („Schon jetzt eintragen?“): Eintragen oder Abbrechen. */
@Composable
fun CareQuestion(text: String, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    AppDialog(onDismiss, text = { Text(text, fontSize = 17.sp, color = p.ink) }) {
        DialogConfirm(L.t("Eintragen")) { onDismiss(); onConfirm() }
        DialogCancel(onClick = onDismiss)
    }
}

/** Der Hinweis, wenn der Server neue Versorgung ablehnt (einmal am Tag je Hund, siehe Account.careRefused). */
@Composable
fun CareRefusedNote() {
    val p = LocalPalette.current
    val a = Graph.account
    if (!a.careRefused) return
    AppDialog({ a.careRefused = false }, title = { Text(L.t("Nicht eingetragen")) },
        text = { Text(L.t("Heute sind schon sehr viele Einträge da. Wenn etwas fehlt, sag den Besitzer:innen Bescheid."), fontSize = 17.sp, color = p.ink) },
    ) { DialogConfirm(L.t("OK")) { a.careRefused = false } }
}
