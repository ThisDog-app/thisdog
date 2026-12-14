package app.thisdog.ui

import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import app.thisdog.data.Billing
import app.thisdog.data.CareCheck
import app.thisdog.data.DayPlan
import app.thisdog.data.DogStore
import app.thisdog.data.Graph
import app.thisdog.i18n.L
import app.thisdog.model.*
import java.io.File
import java.time.Instant
import java.time.LocalTime
import java.time.YearMonth
import java.time.ZoneId
import java.util.Base64

// MARK: Bilder

/** Fotos für Dokumente und Berichte: verkleinert, JPEG-Qualität 0,6, Base64 unter der Grenze der Art (siehe [ImageFit]). */
object JpegFit {
    fun prepare(context: android.content.Context, uri: Uri, edge: Int, limit: Int): String? =
        runCatching { Pictures.load(context, uri, edge)?.let { prepare(it, edge, limit) } }.getOrNull()

    fun prepare(src: Bitmap, edge: Int, limit: Int): String? = ImageFit.fit(src.width, src.height, edge, limit, { w, h ->
        val b = if (w == src.width && h == src.height) src else Bitmap.createScaledBitmap(src, w, h, true)
        Base64.getEncoder().encodeToString(Pictures.jpeg(b, ImageFit.QUALITY))
    }) { it.length }
}

/** Kamera oder Fotoauswahl, das Ergebnis als fertiges Base64-JPEG. */
@Composable
private fun rememberPhotoPicker(edge: Int, limit: Int, onFailed: () -> Unit, onPhoto: (String) -> Unit): Pair<() -> Unit, () -> Unit> {
    val context = LocalContext.current
    var pending by remember { mutableStateOf<Uri?>(null) }
    val use: (Uri) -> Unit = { uri -> JpegFit.prepare(context, uri, edge, limit)?.let(onPhoto) ?: onFailed() }
    // Danach das Original der Kamera löschen: volle Größe, mit Ort in den Metadaten.
    val camera = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        pending?.let { uri -> if (ok) use(uri); runCatching { context.contentResolver.delete(uri, null, null) } }; pending = null
    }
    val library = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> uri?.let(use) }
    val takePhoto = {
        val dir = File(context.cacheDir, "fotos").apply { mkdirs() }
        val uri = FileProvider.getUriForFile(context, "app.thisdog.fotos", File(dir, "alltag-${System.currentTimeMillis()}.jpg"))
        pending = uri; camera.launch(uri)
    }
    val pick = { library.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }
    return takePhoto to pick
}

@Composable
private fun PhotoButtons(onCamera: () -> Unit, onLibrary: () -> Unit) {
    val p = LocalPalette.current
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        SecondaryButton(L.t("Kamera"), icon = Sym.CAMERA, onClick = onCamera)
        SecondaryButton(L.t("Mediathek"), icon = Sym.GALLERY, onClick = onLibrary)
    }
}

/** Ein Base64-JPEG teilen (als Datei, damit Mail und Messenger es als Bild bekommen). */
fun shareJpeg(context: android.content.Context, b64: String, name: String, subject: String) {
    val dir = File(context.cacheDir, "fotos").apply { mkdirs() }
    val file = File(dir, name.replace(Regex("[^A-Za-z0-9._-]"), "_") + ".jpg")
    runCatching { file.writeBytes(Base64.getDecoder().decode(b64)) }.onFailure { return }
    val uri = FileProvider.getUriForFile(context, "app.thisdog.fotos", file)
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("image/jpeg").putExtra(Intent.EXTRA_STREAM, uri)
        .putExtra(Intent.EXTRA_SUBJECT, subject).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null))
}

// MARK: Wer und wann

/** „07:12“ aus Millisekunden. */
fun clockOf(ms: Double): String = Instant.ofEpochMilli(ms.toLong()).atZone(ZoneId.systemDefault()).toLocalTime().let { "%02d:%02d".format(it.hour, it.minute) }

/** Wer einen Datensatz geschrieben hat: Name und Bild aus dem Rudel; null, wenn ich es war. */
data class Author(val name: String, val jpeg: String?)

fun author(of: Int?, store: DogStore): Author? {
    val name = Graph.account.name(of, store) ?: return null
    return Author(name, store.avatars.firstOrNull { it.id == Avatar.member(of!!) }?.jpeg)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun SmallSheet(title: String, onDismiss: () -> Unit, wache: Wache? = null, content: @Composable ColumnScope.() -> Unit) {
    val p = LocalPalette.current
    EntwurfBlatt(wache, onDismiss) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 30.sp, color = p.ink); content()
        }
    }
}

/** „HH:mm“ prüfen und vereinheitlichen („7:5“ ist es nicht, „7:05“ wird „07:05“). */
fun normalizedTime(s: String): String? = app.thisdog.system.Reminders.clock(s.trim())?.let { (h, m) -> "%02d:%02d".format(h, m) }

/** „Sa 18.11.“ */
fun weekdayDate(d: Day) = "${Day.WEEKDAY_SHORT[d.weekdayFromMonday]} ${d.day}.${d.month}."

// MARK: Startseite

/** Als Hundesitter:in dieses Hundes: wie lange, die Übergabe und ein Bericht an das Rudel. */
@Composable
fun SitterCard(onHandover: () -> Unit, onReport: () -> Unit) {
    val p = LocalPalette.current; val a = Graph.account; val store = Graph.store
    if (!a.isSitter(store)) return
    val name = Graph.dogs.name(store)
    val until = a.myMember(store)?.untilDay
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(p.surface).padding(18.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(if (until != null) L.t("Du betreust %1\$s bis %2\$s", name, weekdayDate(until)) else L.t("Du betreust %1\$s", name),
            fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink)
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SecondaryButton(L.t("Übergabe lesen"), Modifier.weight(1f), onClick = onHandover)
            AccentButton(L.t("Bericht schicken"), Modifier.weight(1f), onClick = onReport)
        }
    }
}

/**
 * „Heute für Stella“: der Tagesplan zum Abhaken. Antippen einer offenen Zeile schreibt die Versorgung (kurzes Haptik-
 * Feedback, danach 6 Sekunden „Rückgängig“); ist sie noch weit hin, fragt die App vorher nach (siehe [CareCheck]).
 * Erledigte Zeilen öffnen das Detailblatt statt zurückzunehmen – ein versehentlicher Tipp löschte sonst, was ein
 * anderer eingetragen hat. Erledigtes zeigt Uhrzeit und wer es war; rechts oben führt „Verlauf“ zu den letzten 14 Tagen.
 */
@Composable
fun TodayPlan(onWalk: () -> Unit, onMeals: () -> Unit, onEvent: (DogStore, String, Day) -> Unit = { _, _, _ -> }) {
    val p = LocalPalette.current; val store = Graph.store
    val haptic = LocalHapticFeedback.current
    val plan = DayPlan(store, me = Graph.account.me)
    val dog = Graph.dogs.name(store)
    var question by remember { mutableStateOf<Pair<String, () -> Unit>?>(null) }
    var detail by remember { mutableStateOf<String?>(null) }
    var feedList by remember { mutableStateOf(false) }
    var history by remember { mutableStateOf(false) }
    val now = { System.currentTimeMillis().toDouble() }
    fun check(c: Care) {
        // Während der Rückfrage kann jemand anderes abgehakt haben – dann nicht überschreiben.
        if (store.care(c.id) != null) return
        haptic.performHapticFeedback(HapticFeedbackType.ToggleOn)
        val done = c.copy(at = now())
        store.save(done); CareUndo.offer(store, done)
    }
    fun ask(text: String?, then: () -> Unit) { if (text == null) then() else question = text to then }
    val feed = {
        val c = Care(Care.extraID(Day.today()), Day.today().iso, Care.FEED)
        ask(CareCheck.extraFeed(plan.fed, plan.meals.size, now(), dog) { careWho(store, it) }) { check(c) }
    }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(L.t("Heute für %1\$s", dog), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 22.sp, color = p.ink, modifier = Modifier.weight(1f))
            TextLink(L.t("Verlauf")) { history = true }
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(p.surface).padding(horizontal = 14.dp, vertical = 4.dp)) {
            plan.rows.forEachIndexed { i, row ->
                PlanRow(row, store, onFeed = feed) {
                    when (row.kind) {
                        DayPlan.Kind.MEAL, DayPlan.Kind.MED -> {
                            val c = row.care
                            if (row.done) detail = row.id
                            else if (c != null) ask(CareCheck.early(c, now(), row.title)) { check(c) }
                        }
                        // Mit Fütterungen öffnet die Zeile ihre Liste, ohne zählt sie die erste.
                        DayPlan.Kind.FEED -> if (row.count > 0) feedList = true else feed()
                        DayPlan.Kind.WALK -> onWalk()
                        DayPlan.Kind.DUE -> {}
                        DayPlan.Kind.TAKE -> { val id = row.eventID; val d = row.occurrence; if (id != null && d != null) onEvent(store, id, d) }
                    }
                }
                if (i < plan.rows.lastIndex) HorizontalDivider(color = p.line, modifier = Modifier.padding(start = 40.dp))
            }
        }
        // Ohne Mahlzeiten-Plan: Besitzer:innen legen ihn in der Übergabe fest.
        if (plan.meals.isEmpty() && !Graph.account.isSitter(store)) TextLink(L.t("Mahlzeiten festlegen"), onClick = onMeals)
    }
    question?.let { (text, then) -> CareQuestion(text, then) { question = null } }
    if (feedList) FeedListSheet(store, { detail = it }) { feedList = false }
    if (history) CareHistorySheet(store, { detail = it }) { history = false }
    detail?.let { id -> CareSheet(store, id) { detail = null } }
}

@Composable
private fun PlanRow(row: DayPlan.Row, store: DogStore, onFeed: () -> Unit, onTap: () -> Unit) {
    val p = LocalPalette.current
    val who = author(row.doneBy, store)
    val state = if (row.done) L.t("erledigt") else L.t("offen")
    // Ein übernommener Termin ist nur ein Hinweis: kein Ankreuzfeld, Antippen öffnet ihn. Erledigtes öffnet Details.
    val isTake = row.kind == DayPlan.Kind.TAKE
    val isFeed = row.kind == DayPlan.Kind.FEED
    // Die Runde wird nicht abgehakt, sondern führt zu Gassi: eine Zeile mit Pfeil, kein Ankreuzfeld.
    val isWalk = row.kind == DayPlan.Kind.WALK
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(enabled = row.kind != DayPlan.Kind.DUE, role = if (isTake || row.done || isFeed || isWalk) Role.Button else Role.Checkbox, onClick = onTap).padding(vertical = 10.dp)
        .semantics(mergeDescendants = !isFeed) { if (!isTake && !isFeed) stateDescription = state },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        when {
            isTake -> Box(Modifier.size(28.dp), contentAlignment = Alignment.Center) { LineIcon(Sym.CALENDAR, p.accent, 22.dp) }
            // Füttern ohne Plan: das Symbol des Napfs, abgehakt wird nur über „Gefüttert“.
            isFeed -> Box(Modifier.size(28.dp), contentAlignment = Alignment.Center) { LineIcon(Sym.DRINK, if (row.count > 0) p.accent else p.ink2, 22.dp) }
            isWalk && !row.done -> Box(Modifier.size(28.dp), contentAlignment = Alignment.Center) { LineIcon(Sym.ROUTE, p.ink2, 22.dp) }
            else -> Box(Modifier.size(28.dp).clip(CircleShape).then(if (row.done) Modifier.background(p.accent) else Modifier.border(1.6.dp, p.ink3, CircleShape)),
                contentAlignment = Alignment.Center) {
                if (row.done) LineIcon(Sym.CHECK, p.onAccent, 18.dp)
            }
        }
        Column(Modifier.weight(1f)) {
            val title = when (row.kind) {
                DayPlan.Kind.MEAL -> listOf(row.title, row.detail).filter(String::isNotBlank).joinToString(" · ")
                DayPlan.Kind.MED -> "${row.detail} · ${row.title}"
                else -> row.title
            }
            Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
            val line = when (row.kind) {
                // Ohne Plan: der Zähler und „zuletzt …“ – Antippen öffnet die Liste der Fütterungen.
                DayPlan.Kind.FEED -> listOfNotNull(row.detail.ifEmpty { null },
                    row.doneAt?.let { L.t("zuletzt %1\$s", listOfNotNull(clockOf(it), who?.name).joinToString(", ")) }).joinToString(" · ")
                DayPlan.Kind.WALK, DayPlan.Kind.DUE -> row.detail
                else -> ""
            }
            if (line.isNotEmpty()) Text(line, fontSize = 14.sp, color = p.ink2)
        }
        when {
            row.kind == DayPlan.Kind.DUE -> row.dueID?.let { id -> DoneChip { if (store.markDone(id)) UndoNote.show(L.t("%1\$s erledigt", row.title)) { store.undoMarkDone() } } }
            isFeed -> Box(Modifier.minimumInteractiveComponentSize().clip(RoundedCornerShape(50)).background(p.soft).clickable(role = Role.Button, onClick = onFeed).padding(horizontal = 12.dp, vertical = 6.dp)) {
                Text(L.t("Gefüttert"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.accentText)
            }
            row.done && row.doneAt != null -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                // Bei Runden das Ende („bis 11:52“) – die Liste unter Gassi zeigt den Beginn.
                val clock = clockOf(row.doneAt)?.let { if (isWalk) L.t("bis %1\$s", it) else it }
                Text(listOfNotNull(clock, who?.name).joinToString(" · "), fontSize = 13.sp, color = p.ink2)
                who?.let { AvatarView(it.jpeg, it.name, 22.dp) }
                if (isWalk) Text("›", fontSize = 22.sp, color = p.ink3)
            }
            isWalk -> Text("›", fontSize = 22.sp, color = p.ink3)
        }
    }
}

/** Mit mehreren Hunden: je Hund eine Zeile mit dem Stand von heute. Antippen wechselt den Hund. */
@Composable
fun AllDogsToday() {
    val dogs = Graph.dogs
    if (!dogs.hasSeveral) return
    val p = LocalPalette.current
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(L.t("Alle Hunde heute"), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 22.sp, color = p.ink, modifier = Modifier.padding(bottom = 6.dp))
        dogs.ordered.forEach { s ->
            val chosen = s === dogs.active
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).clickable { dogs.activate(s) }.padding(vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                AvatarView(s.avatars.firstOrNull { it.id == Avatar.DOG }?.jpeg, dogs.name(s), 40.dp, isDog = true)
                Column(Modifier.weight(1f)) {
                    Text(dogs.name(s), fontWeight = FontWeight.SemiBold, color = if (chosen) p.accentText else p.ink)
                    Text(DayPlan(s).summary, fontSize = 14.sp, color = p.ink2)
                }
            }
        }
    }
}

// MARK: Bericht

/** So lang darf ein Bericht werden: Mit Foto nimmt der Server etwa 19 000 Zeichen Text. */
const val REPORT_LIMIT = 10_000

/** Ein Bericht an das Rudel: Text und, wenn man will, ein Foto. */
@Composable
fun ReportEditor(store: DogStore, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    var text by remember { mutableStateOf("") }
    var photo by remember { mutableStateOf("") }
    var failed by remember { mutableStateOf(false) }
    val (camera, library) = rememberPhotoPicker(ImageFit.REPORT_EDGE, ImageFit.REPORT_LIMIT, { failed = true }) { photo = it; failed = false }
    val send = {
        val now = LocalTime.now()
        store.save(Report(d = Day.today().iso, time = "%02d:%02d".format(now.hour, now.minute), text = text.trim(), jpeg = photo))
        onDismiss()
    }
    val canSend = text.isNotBlank() || photo.isNotEmpty()
    val wache = EntwurfWache(canSend, EntwurfText.bericht, sichern = { if (canSend) { send(); true } else false }, verwerfen = onDismiss)
    SmallSheet(L.t("Bericht schicken"), onDismiss, wache) {
        Text(L.t("Kurz, wie es %1\$s geht. Alle im Rudel sehen es.", Graph.dogs.name(store)), fontSize = 15.sp, color = p.ink2)
        OutlinedTextField(text, { text = it.take(REPORT_LIMIT) }, placeholder = { Text(L.t("Alles gut, hat gut gefressen.")) }, minLines = 3, modifier = Modifier.fillMaxWidth(),
            keyboardOptions = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))
        val bmp = remember(photo) { NotePhoto.bitmap(photo.ifEmpty { null }) }
        if (bmp != null) {
            Image(bmp, L.t("Foto"), Modifier.fillMaxWidth().heightIn(max = 260.dp).clip(RoundedCornerShape(12.dp)), contentScale = ContentScale.Fit)
            TextLink(L.t("Foto entfernen"), danger = true) { photo = "" }
        } else PhotoButtons(camera, library)
        if (failed) Text(L.t("Dieses Foto ließ sich nicht verwenden."), color = p.danger, fontSize = 14.sp)
        ConfirmButton(L.t("Schicken"), Modifier.fillMaxWidth(), enabled = canSend, onClick = send)
    }
}

// MARK: Übergabe

/** Der Übergabe-Steckbrief: Besitzer:innen bearbeiten ihn, Hundesitter:innen lesen. */
@Composable
fun HandoverScreen(store: DogStore, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    val canEdit = !Graph.account.isSitter(store)
    val base = remember { store.handover }
    var h by remember { mutableStateOf(base) }
    var meals by remember { mutableStateOf(base.meals.map { it.time to it.amount }) }
    val mealsOk = meals.all { (t, _) -> normalizedTime(t) != null }
    val save = { store.save(h.copy(meals = meals.map { (t, a) -> Meal(normalizedTime(t) ?: t, a.trim()) })); onDismiss() }
    // Schließen (oben links, Zurück) fragt mit Änderungen erst – wie auf iOS.
    val wache = EntwurfWache(canEdit && (h != base || meals != base.meals.map { it.time to it.amount }),
        sichern = { if (mealsOk) { save(); true } else false }, verwerfen = onDismiss)
    OwnView(Graph.dogs.name(store), L.t("Übergabe"), { wache.schliessen() }, rightFirst = true, left = {
        if (!canEdit) {
            if (h.isEmpty) Text(L.t("Die Besitzer:innen haben noch nichts zur Übergabe eingetragen."), color = p.ink3)
            if (h.meals.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(L.t("Mahlzeiten"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                h.sortedMeals.forEach { (_, m) -> Text(listOf(m.time, m.amount).filter(String::isNotBlank).joinToString(" · "), fontSize = 17.sp, color = p.ink) }
            }
            h.texts.filter { it.second.isNotBlank() }.forEach { (label, text) ->
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                    Text(text, fontSize = 17.sp, color = p.ink)
                }
            }
        } else {
            Text(L.t("Was jemand wissen muss, der %1\$s versorgt. Hundesitter:innen lesen hier mit.", Graph.dogs.name(store)), fontSize = 15.sp, color = p.ink2)
            Text(L.t("Mahlzeiten"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
            meals.forEachIndexed { i, (t, a) ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(t, { v -> meals = meals.toMutableList().also { it[i] = v to a } }, label = { Text(L.t("Uhrzeit")) }, singleLine = true,
                        isError = normalizedTime(t) == null, modifier = Modifier.width(110.dp))
                    OutlinedTextField(a, { v -> meals = meals.toMutableList().also { it[i] = t to v } }, label = { Text(L.t("Menge")) }, singleLine = true, modifier = Modifier.weight(1f))
                    SymbolButton(Sym.CLOSE, L.t("Mahlzeit entfernen"), outlined = false) { meals = meals.toMutableList().also { it.removeAt(i) } }
                }
            }
            TextLink(L.t("Mahlzeit hinzufügen"), icon = Sym.ADD) { meals = meals + ((if (meals.isEmpty()) "07:00" else "18:00") to "") }
        }
    }, right = {
        if (canEdit) {
            // Je Feld höchstens 2000 Zeichen: Die ganze Übergabe muss in einen Datensatz des Rudels passen.
            @Composable fun F(label: String, value: String, set: (String) -> Unit) =
                OutlinedTextField(value, { set(it.take(2000)) }, label = { Text(label) }, minLines = 2, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))
            F(L.t("Futter"), h.food) { h = h.copy(food = it) }
            F(L.t("Leckerli und Verbotenes"), h.treats) { h = h.copy(treats = it) }
            F(L.t("Tagesablauf"), h.routine) { h = h.copy(routine = it) }
            F(L.t("Kommandos"), h.commands) { h = h.copy(commands = it) }
            F(L.t("Eigenheiten und Ängste"), h.quirks) { h = h.copy(quirks = it) }
            F(L.t("Leine und Freilauf"), h.leash) { h = h.copy(leash = it) }
            F(L.t("Wohnung und Schlüssel"), h.home) { h = h.copy(home = it) }
            F(L.t("Weitere Kontakte"), h.contacts) { h = h.copy(contacts = it) }
            F(L.t("Sonstiges"), h.notes) { h = h.copy(notes = it) }
            ConfirmButton(L.t("Sichern"), Modifier.fillMaxWidth(), enabled = mealsOk, onClick = save)
        }
    })
}

// MARK: Dokumente

/** Impfpass, Versicherung, Befunde: ein Raster mit Vorschau, Hinzufügen aus Kamera oder Mediathek, Vollbild mit Zoom. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DocsScreen(store: DogStore, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    var draft by remember { mutableStateOf<DogDoc?>(null) }
    var shown by remember { mutableStateOf<DogDoc?>(null) }
    var failed by remember { mutableStateOf(false) }
    val (camera, library) = rememberPhotoPicker(ImageFit.DOC_EDGE, ImageFit.DOC_LIMIT, { failed = true }) { draft = DogDoc(jpeg = it); failed = false }
    val list = store.docs.sortedWith(compareByDescending<DogDoc> { it.d }.thenBy { it.title })
    OwnView(Graph.dogs.name(store), L.t("Dokumente"), onDismiss, rightFirst = true, left = {
        if (list.isEmpty()) Text(L.t("Impfpass, Versicherung, Befunde: fotografiert und mit dem Rudel geteilt, verschlüsselt."), fontSize = 15.sp, color = p.ink3)
        BoxWithConstraints {
            val cols = if (maxWidth > 500.dp) 4 else 2
            val cell = (maxWidth - 12.dp * (cols - 1)) / cols
            FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp), maxItemsInEachRow = cols) {
                list.forEach { d ->
                    val bmp = remember(d.jpeg) { NotePhoto.bitmap(d.jpeg) }
                    Column(Modifier.width(cell).clickable { shown = d }, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(Modifier.fillMaxWidth().aspectRatio(.75f).clip(RoundedCornerShape(14.dp)).background(p.surface), contentAlignment = Alignment.Center) {
                            bmp?.let { Image(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
                        }
                        Text(d.title.ifEmpty { DogDoc.label(d.category) }, fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(listOfNotNull(DogDoc.label(d.category), Day.parse(d.d)?.shortText).joinToString(", "), fontSize = 13.sp, color = p.ink2, maxLines = 1)
                    }
                }
            }
        }
    }, right = {
        Text(L.t("Dokument hinzufügen"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
        PhotoButtons(camera, library)
        if (failed) Text(L.t("Dieses Foto ließ sich nicht verwenden."), color = p.health, fontSize = 14.sp)
    })
    draft?.let { d -> DocEditor(store, d) { draft = null } }
    shown?.let { d -> DocViewer(store, d) { shown = null } }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DocEditor(store: DogStore, doc: DogDoc, onDismiss: () -> Unit) {
    val p = LocalPalette.current
    var d by remember { mutableStateOf(doc) }
    val isNew = store.docs.none { it.id == doc.id }
    val save = { store.save(d.copy(title = d.title.trim().ifEmpty { DogDoc.label(d.category) })); onDismiss() }
    // Ein neues Dokument (das Foto ist schon da) ginge beim Schließen ganz verloren.
    val wache = EntwurfWache(isNew || d != doc, sichern = { if (Day.parse(d.d) != null) { save(); true } else false }, verwerfen = onDismiss)
    SmallSheet(if (!isNew) L.t("Dokument") else L.t("Neues Dokument"), onDismiss, wache) {
        NotePhoto.bitmap(d.jpeg)?.let { Image(it, null, Modifier.fillMaxWidth().heightIn(max = 220.dp).clip(RoundedCornerShape(12.dp)), contentScale = ContentScale.Fit) }
        OutlinedTextField(d.title, { d = d.copy(title = it) }, label = { Text(L.t("Titel")) }, singleLine = true, modifier = Modifier.fillMaxWidth())
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            DogDoc.CATEGORIES.forEach { (k, label) -> FilterChip(d.category == k, { d = d.copy(category = k) }, { Text(label) }) }
        }
        DateField(d.d, L.t("Datum"), Modifier.fillMaxWidth(), error = if (Day.parse(d.d) == null) L.t("Bitte ein Datum wählen.") else null) { d = d.copy(d = it) }
        ConfirmButton(L.t("Sichern"), Modifier.fillMaxWidth(), enabled = Day.parse(d.d) != null, onClick = save)
    }
}

/** Ein Dokument im Vollbild: Zoomen mit zwei Fingern, Teilen, Bearbeiten, Löschen. */
@Composable
private fun DocViewer(store: DogStore, doc: DogDoc, onDismiss: () -> Unit) {
    val p = LocalPalette.current; val context = LocalContext.current
    var scale by remember { mutableStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    var editing by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    val bmp = remember(doc.jpeg) { NotePhoto.bitmap(doc.jpeg) }
    androidx.compose.ui.window.Dialog(onDismiss, androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogBars()
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            bmp?.let {
                Image(it, doc.title, Modifier.fillMaxSize().pointerInput(Unit) {
                    detectTransformGestures { _, pan, zoom, _ ->
                        scale = (scale * zoom).coerceIn(1f, 6f)
                        offset = if (scale == 1f) Offset.Zero else offset + pan
                    }
                }.graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y }, contentScale = ContentScale.Fit)
            }
            Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().windowInsetsPadding(WindowInsets.safeDrawing).padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                RoundButton(Sym.CLOSE, L.t("Schließen"), 44.dp, Color.White, onDismiss)
                Text(doc.title, color = Color.White, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                RoundButton(Sym.SHARE, L.t("Teilen"), 44.dp, Color.White) { shareJpeg(context, doc.jpeg, doc.title.ifEmpty { "dokument" }, doc.title) }
                if (!Graph.account.limited(store)) {
                    RoundButton(Sym.EDIT, L.t("Bearbeiten"), 44.dp, Color.White) { editing = true }
                    RoundButton(Sym.DELETE, L.t("Löschen"), 44.dp, Color.White) { confirmDelete = true }
                }
            }
        }
    }
    if (editing) DocEditor(store, doc) { editing = false; onDismiss() }
    if (confirmDelete) ConfirmDialog(L.t("Dokument löschen?"), L.t("Es verschwindet für alle im Rudel."), L.t("Löschen"), { confirmDelete = false }) { store.deleteDoc(doc.id); onDismiss() }
}

// MARK: Läufigkeit

/** Gesundheit, nur bei Hündinnen: Läufigkeiten, „Beginnt heute“ / „Ist vorbei“ und die nächste erwartete. */
@Composable
fun HeatSection() {
    val p = LocalPalette.current; val s = Graph.store
    if (!s.tracksHeat || Graph.account.limited(s)) return
    var editing by remember { mutableStateOf<Heat?>(null) }
    val today = Day.today()
    val list = s.heats.sortedByDescending { it.from }
    val running = list.firstOrNull { it.to.isEmpty() && (it.fromDay ?: today) <= today }
    val forecast = HeatForecast.of(s.heats)
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(L.t("Läufigkeit"), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 22.sp, color = p.ink, modifier = Modifier.weight(1f))
            SymbolButton(Sym.ADD, L.t("Läufigkeit eintragen")) { editing = Heat(from = today.iso) }
        }
        if (running != null) {
            Text(L.t("Läuft seit %1\$s, Tag %2\$s", running.fromDay?.shortText ?: "", (running.fromDay?.daysUntil(today) ?: 0) + 1), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = p.ink)
            SecondaryButton(L.t("Ist vorbei")) { s.save(running.copy(to = today.iso)) }
        } else {
            forecast?.let { f -> if (f.start >= today) Text(L.t("Nächste erwartet um den %1\$s", f.start.shortText), fontSize = 15.sp, color = p.ink2) }
            SecondaryButton(L.t("Beginnt heute")) { s.save(Heat(from = today.iso)) }
        }
        if (list.isNotEmpty()) Column(Modifier.clip(RoundedCornerShape(24.dp)).background(p.surface).padding(horizontal = 16.dp, vertical = 4.dp)) {
            list.forEachIndexed { i, h ->
                Row(Modifier.fillMaxWidth().clickable { editing = h }.padding(vertical = 11.dp), verticalAlignment = Alignment.CenterVertically) {
                    val a = h.fromDay; val b = h.toDay
                    Text(if (b == null) L.t("seit %1\$s", a?.shortText ?: "") else "${a?.shortText ?: ""} – ${b.shortText}", fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = p.ink, modifier = Modifier.weight(1f))
                    if (a != null && b != null) Text((a.daysUntil(b) + 1).let { n -> if (n == 1) L.t("1 Tag") else L.t("%1\$s Tage", n) }, fontSize = 14.sp, color = p.ink2)
                }
                if (i < list.lastIndex) HorizontalDivider(color = p.line)
            }
        }
    }
    editing?.let { h ->
        var d by remember(h.id) { mutableStateOf(h) }
        val spanBad = Day.parse(d.to).let { t -> t != null && Day.parse(d.from)?.let { it > t } == true }
        val canSave = Day.parse(d.from) != null && !spanBad
        val save = { s.save(d.copy(from = d.from.trim(), to = d.to.trim())); editing = null }
        val wache = EntwurfWache(d != h, sichern = { if (canSave) { save(); true } else false }, verwerfen = { editing = null })
        SmallSheet(L.t("Läufigkeit"), { editing = null }, wache) {
            var confirmDelete by remember(h.id) { mutableStateOf(false) }
            DateField(d.from, L.t("Beginn"), Modifier.fillMaxWidth(), error = if (Day.parse(d.from) == null) L.t("Bitte ein Datum wählen.") else null) { d = d.copy(from = it) }
            DateField(d.to, L.t("Ende"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("läuft noch"), error = if (spanBad) L.t("Das Ende liegt vor dem Beginn.") else null) { d = d.copy(to = it) }
            OutlinedTextField(d.notes, { d = d.copy(notes = it) }, label = { Text(L.t("Notiz")) }, modifier = Modifier.fillMaxWidth(),
                keyboardOptions = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (s.heats.any { it.id == h.id }) TextLink(L.t("Löschen"), danger = true) { confirmDelete = true }
                Spacer(Modifier.weight(1f))
                ConfirmButton(L.t("Sichern"), enabled = canSave, onClick = save)
            }
            if (confirmDelete) ConfirmDialog(L.t("Läufigkeit löschen?"), L.t("Der Eintrag verschwindet – auch aus der Vorhersage und für alle im Rudel."), L.t("Löschen"), { confirmDelete = false }) {
                s.deleteHeat(h.id); editing = null
            }
        }
    }
}

// MARK: Abrechnung

/** Für Hundesitter:innen: was ich im Monat gemacht habe, mit Sätzen, die nur auf diesem Telefon liegen. Als CSV teilen. */
@Composable
fun BillingScreen(onDismiss: () -> Unit) {
    val p = LocalPalette.current; val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("abrechnung", android.content.Context.MODE_PRIVATE) }
    var month by remember { mutableStateOf(YearMonth.now()) }
    val dogs = Graph.dogs
    val mine = dogs.ordered.filter { Graph.account.isSitter(it) }
    var rates by remember { mutableStateOf(mine.associate { it.id to (prefs.getString("${it.id}.stunde", "")!! to prefs.getString("${it.id}.besuch", "")!!) }) }
    val bills = mine.map { s ->
        val (h, v) = rates[s.id] ?: ("" to "")
        Billing(s, dogs.name(s), month, Graph.account.me, dogs.sitterSpans[s.id].orEmpty(), Billing.amount(h), Billing.amount(v))
    }
    OwnView(L.t("Hund"), L.t("Abrechnung"), onDismiss, rightFirst = true, left = {
        bills.forEachIndexed { i, b ->
            val s = mine[i]
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(b.dog, fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink)
                Text(if (b.walks.size == 1) L.t("1 Runde, %1\$s Min., %2\$s km", b.minutes, WalkText.km(b.km * 1000)) else L.t("%1\$s Runden, %2\$s Min., %3\$s km", b.walks.size, b.minutes, WalkText.km(b.km * 1000)), color = p.ink)
                Text(L.t("%1\$s Versorgungen, %2\$s Betreuungstage", b.cares.size, b.days.size), color = p.ink)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    val (h, v) = rates[s.id] ?: ("" to "")
                    OutlinedTextField(h, { rates = rates + (s.id to (it to v)); prefs.edit().putString("${s.id}.stunde", it).apply() }, label = { Text(L.t("€ je Stunde")) },
                        singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.weight(1f))
                    OutlinedTextField(v, { rates = rates + (s.id to (h to it)); prefs.edit().putString("${s.id}.besuch", it).apply() }, label = { Text(L.t("€ je Besuch")) },
                        singleLine = true, keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.weight(1f))
                }
                Text(L.t("Summe %1\$s", Billing.money(b.total)), fontWeight = FontWeight.Bold, fontSize = 18.sp, color = p.ink)
            }
        }
        if (mine.isEmpty()) Text(L.t("Die Abrechnung gibt es für Hunde, die du als Hundesitter:in betreust."), color = p.ink3)
    }, right = {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SymbolButton(Sym.LEFT, L.t("Monat davor")) { month = month.minusMonths(1) }
            Text("${Day.MONTH[month.monthValue - 1]} ${month.year}", fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink,
                modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            SymbolButton(Sym.RIGHT, L.t("Monat danach")) { month = month.plusMonths(1) }
        }
        Text(L.t("Gezählt wird, was du selbst eingetragen hast. Betreuungstage kommen aus dem Zeitraum, sonst zählt jeder Tag mit Runde oder Versorgung. Die Sätze bleiben auf diesem Telefon."), fontSize = 13.sp, color = p.ink3)
        if (bills.isNotEmpty()) ConfirmButton(L.t("Als CSV teilen"), Modifier.fillMaxWidth(), icon = Sym.SHARE) {
            val csv = app.thisdog.data.BillingCSV.BOM + Billing.csv(bills)
            val dir = File(context.cacheDir, "fotos").apply { mkdirs() }
            val file = File(dir, Billing.fileName(month)).apply { writeText(csv) }
            val uri = FileProvider.getUriForFile(context, "app.thisdog.fotos", file)
            context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/csv").putExtra(Intent.EXTRA_STREAM, uri)
                .putExtra(Intent.EXTRA_SUBJECT, L.t("Abrechnung %1\$s", "${Day.MONTH[month.monthValue - 1]} ${month.year}")).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null))
        }
    })
}

// MARK: Gassi

/** Unterwegs: vier Buttons für Pipi, Kot, Erbrochen, Durchfall – jeder Tipp eine Markierung mit Zeit und Ort. */
@Composable
fun MarkButtons() {
    val p = LocalPalette.current
    val haptic = LocalHapticFeedback.current
    val marks = app.thisdog.gassi.WalkRecorder.marks
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        WalkMark.KINDS.forEach { k ->
            val n = marks.count { it.k == k }
            val label = WalkMark.label(k)
            Column(Modifier.weight(1f).clip(RoundedCornerShape(16.dp)).background(if (WalkMark.isHealth(k)) p.health.copy(alpha = .1f) else p.surface)
                .clickable(role = Role.Button) { haptic.performHapticFeedback(HapticFeedbackType.Confirm); app.thisdog.gassi.WalkRecorder.mark(k) }
                .semantics(mergeDescendants = true) { contentDescription = if (n > 0) L.t("%1\$s, %2\$s-mal", label, n) else label }
                .padding(vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(if (n > 0) "$n" else "+", fontFamily = DisplayNarrow, fontWeight = FontWeight.Bold, fontSize = 20.sp, color = if (WalkMark.isHealth(k)) p.health else p.accentText)
                Text(label, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 1)
            }
        }
    }
}

/**
 * Was unterwegs markiert wurde, je Art mit Uhrzeiten. Bei Erbrochen und Durchfall „Ins Tagebuch“: ein Eintrag mit
 * Stichwort, Tag und Uhrzeit beim Hund, der dabei war (mit mehreren: dem gewählten, wenn er dabei war).
 */
@Composable
fun MarkSummary(walk: Walk) {
    if (walk.marks.isEmpty()) return
    val p = LocalPalette.current
    val dogs = Graph.dogs
    val target = dogs.dogs(walk).let { with -> with.firstOrNull { it === dogs.active } ?: with.firstOrNull() } ?: dogs.active
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(L.t("Unterwegs"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
        WalkMark.KINDS.forEach { k ->
            val list = walk.marks.filter { it.k == k }.sortedBy { it.t }
            if (list.isEmpty()) return@forEach
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Column(Modifier.weight(1f)) {
                    Text("${list.size} × ${WalkMark.label(k)}", fontWeight = FontWeight.SemiBold, color = if (WalkMark.isHealth(k)) p.health else p.ink)
                    Text(list.joinToString(", ") { clockOf(it.t) }, fontSize = 14.sp, color = p.ink2)
                }
                if (WalkMark.isHealth(k) && !Graph.account.limited(target)) {
                    val m = list.last()
                    val day = Day(Instant.ofEpochMilli(m.t.toLong()).atZone(ZoneId.systemDefault()).toLocalDate())
                    val tag = WalkMark.label(k)
                    val done = target.notes.any { it.d == day.iso && it.time == clockOf(m.t) && tag in it.tags }
                    if (done) Text(L.t("Im Tagebuch"), fontSize = 13.sp, color = p.ink2)
                    else Box(Modifier.minimumInteractiveComponentSize().clip(RoundedCornerShape(50)).background(p.soft).clickable {
                        target.save(HealthNote(d = day.iso, time = clockOf(m.t), tags = listOf(tag), text = L.t("Unterwegs bemerkt")))
                    }.padding(horizontal = 12.dp, vertical = 6.dp)) { Text(L.t("Ins Tagebuch"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.accentText) }
                }
            }
        }
    }
}

/** „Runde nachtragen“: Tag, Beginn, Dauer, Strecke (optional), Notiz und – mit mehreren Hunden – wer dabei war. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ManualWalkSheet(onDismiss: () -> Unit) {
    val p = LocalPalette.current; val dogs = Graph.dogs
    var date by remember { mutableStateOf(Day.today().iso) }
    var begin by remember { mutableStateOf(LocalTime.now().minusHours(1).let { "%02d:%02d".format(it.hour, it.minute) }) }
    var minutes by remember { mutableStateOf("30") }
    var km by remember { mutableStateOf("") }
    var note by remember { mutableStateOf("") }
    var along by remember { mutableStateOf(setOf(dogs.active.id)) }
    // Wie auf iOS: 5 bis 600 Minuten, und keine Runde in der Zukunft – sie zählte sonst schon in Tagesplan und Abrechnung.
    val day = Day.parse(date.trim())?.takeIf { it <= Day.today() }; val time = normalizedTime(begin); val mins = minutes.trim().toIntOrNull()?.takeIf { it in 5..600 }
    val future = day != null && time != null && day == Day.today() && app.thisdog.system.Reminders.clock(time)?.let { (h, m) -> LocalTime.of(h, m) > LocalTime.now() } == true
    val dist = if (km.isBlank()) 0.0 else Billing.amount(km)
    val canSave = day != null && time != null && mins != null && dist != null && !future
    val save = {
        val (h, m) = app.thisdog.system.Reminders.clock(time!!)!!
        val start = day!!.date.atTime(h, m).atZone(ZoneId.systemDefault()).toInstant().toEpochMilli().toDouble()
        val w = Walk(Walk.newID(), start, start + mins!! * 60_000.0, mins * 60.0, (dist ?: 0.0) * 1000, "", note.trim(), manual = true)
        dogs.stores.filter { it.id in along }.ifEmpty { listOf(dogs.active) }.forEach { it.save(w) }
        onDismiss()
    }
    val wache = EntwurfWache(km.isNotBlank() || note.isNotBlank() || minutes != "30", sichern = { if (canSave) { save(); true } else false }, verwerfen = onDismiss)
    SmallSheet(L.t("Runde nachtragen"), onDismiss, wache) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            DateField(date, L.t("Tag"), Modifier.weight(1.4f), notAfterToday = true) { date = it }
            OutlinedTextField(begin, { begin = it }, label = { Text(L.t("Beginn")) }, singleLine = true, isError = time == null || future, modifier = Modifier.weight(1f).align(Alignment.Bottom))
        }
        if (future) Text(L.t("Die Runde liegt in der Zukunft."), fontSize = 13.sp, color = p.danger)
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(minutes, { minutes = it }, label = { Text(L.t("Dauer (Minuten)")) }, singleLine = true, isError = mins == null,
                supportingText = if (mins == null) { { Text(L.t("5 bis 600")) } } else null,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.weight(1f))
            OutlinedTextField(km, { km = it }, label = { Text(L.t("Strecke (km, optional)")) }, singleLine = true, isError = dist == null,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal), modifier = Modifier.weight(1f))
        }
        OutlinedTextField(note, { note = it }, label = { Text(L.t("Notiz")) }, modifier = Modifier.fillMaxWidth())
        if (dogs.hasSeveral) {
            Text(L.t("Wer war dabei?"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                dogs.ordered.forEach { s ->
                    val on = s.id in along
                    FilterChip(on, { along = if (on && along.size > 1) along - s.id else along + s.id }, { Text(dogs.name(s)) })
                }
            }
        }
        ConfirmButton(L.t("Sichern"), Modifier.fillMaxWidth(), enabled = canSave, onClick = save)
    }
}
