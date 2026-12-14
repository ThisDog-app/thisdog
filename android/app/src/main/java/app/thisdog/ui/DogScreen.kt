package app.thisdog.ui

import app.thisdog.i18n.L
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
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
import androidx.compose.ui.zIndex
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.Graph
import app.thisdog.data.Kinds
import app.thisdog.model.*
import java.io.ByteArrayOutputStream
import java.util.Base64
import kotlin.math.max
import kotlin.math.min

/**
 * Hunde- und Rudelbild: der gewählte quadratische Ausschnitt (siehe [AvatarCrop]), zuerst 512 px, dann 400 und 320 – je
 * mit sinkender Qualität, bis es unter 60 000 Zeichen Base64 passt. Format wie bisher (JPEG, Base64), ältere Apps lesen es.
 */
object AvatarImage {
    /** Fotos werden für das Zuschneiden höchstens so groß geladen: Bei 4× Zoom bleiben so noch gut 500 px Ausschnitt. */
    const val LOAD_EDGE = 2048

    /** Ohne Blatt (Entwicklerfassung): der Ausschnitt aus der Mitte. */
    fun prepare(bytes: ByteArray): String? = Pictures.load(bytes, LOAD_EDGE)?.let { prepare(it, AvatarCrop.square(it.width, it.height)) }

    fun prepare(src: Bitmap, crop: AvatarCrop.Square): String? {
        val side = Math.round(crop.side).toInt().coerceIn(1, minOf(src.width, src.height))
        val left = Math.round(crop.left).toInt().coerceIn(0, src.width - side)
        val top = Math.round(crop.top).toInt().coerceIn(0, src.height - side)
        val square = Bitmap.createBitmap(src, left, top, side, side)
        return AvatarCrop.fit { edge, q ->
            val scaled = Bitmap.createScaledBitmap(square, edge, edge, true)
            val out = ByteArrayOutputStream(); scaled.compress(Bitmap.CompressFormat.JPEG, q, out)
            Base64.getEncoder().encodeToString(out.toByteArray())
        }
    }
}

/**
 * Ein Avatar, den man antippt, um ein Foto zu wählen (Android-Fotoauswahl: die App sieht nur das eine Foto). Danach
 * kommt das Zuschneiden-Blatt; gespeichert wird erst mit „Übernehmen“.
 */
@Composable
fun AvatarPicker(id: String, name: String = "", size: androidx.compose.ui.unit.Dp, isDog: Boolean, label: String) {
    val p = LocalPalette.current
    val context = LocalContext.current
    val store = Graph.store
    val jpeg = store.avatars.firstOrNull { it.id == id }?.jpeg
    var failed by remember { mutableStateOf(false) }
    var cropping by remember { mutableStateOf<Bitmap?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        runCatching { Pictures.load(context, uri, AvatarImage.LOAD_EDGE) }.getOrNull()?.let { cropping = it } ?: run { failed = true }
    }
    cropping?.let { photo ->
        CropSheet(photo, onCancel = { cropping = null }) { crop ->
            cropping = null
            runCatching { AvatarImage.prepare(photo, crop) }.getOrNull()?.let { store.upsert(Kinds.avatar, Avatar(id, it)) } ?: run { failed = true }
        }
    }
    if (failed) AppDialog(onDismissRequest = { failed = false },
        title = { Text(L.t("Dieses Foto ließ sich nicht verwenden.")) },
        text = { Text(L.t("Versuch es mit einem anderen Foto.")) },
    ) { DialogConfirm(L.t("OK")) { failed = false } }
    Box(Modifier.size(size).clickable { pick.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }.semantics { contentDescription = label }) {
        AvatarView(jpeg, name, size, isDog)
        Box(Modifier.align(Alignment.BottomEnd).size(max(20f, size.value * 0.3f).dp).clip(CircleShape).background(p.accent),
            contentAlignment = Alignment.Center) { LineIcon(if (jpeg == null) Sym.ADD else Sym.CAMERA, p.onAccent, max(14f, size.value * 0.2f).dp) }
    }
}

/** Zum Ansehen (Entwicklerfassung): `--es hundreiter futter` öffnet einen Reiter. */
object DogDemo { var reiter: String? = null }

/** Was die Seite des Hundes zum Schmunzeln sagt, getrennt von der Darstellung. */
object DogFacts {
    /** Die Zeile zum Schmunzeln: der nahe Geburtstag, sonst das Alter in Menschenjahren. */
    fun funFact(p: DogProfile, today: Day = Day.today()): String? {
        val birth = p.birthDay ?: return null
        if (birth > today) return null
        var next = birth
        while (next < today) next = next.addingYears(1)
        val days = today.daysUntil(next)
        if (birth != today && days == 0) return L.t("Heute ist Geburtstag! Alles Gute, %1\$s!", p.name)
        if (birth != today && days == 1) return L.t("Morgen ist Geburtstag. Schon was besorgt?")
        if (birth != today && days <= 60) return L.t("Noch %1\$d Tage bis zum Geburtstag.", days)
        return L.t("In Menschenjahren etwa %1\$d.", humanYears(birth.daysUntil(today) / 30.44, p.weightKg))
    }

    /** Grobe Faustregel: Das erste Jahr zählt 15, das zweite 9, danach je nach Größe 4 bis 7. */
    fun humanYears(months: Double, weightKg: Double?): Int {
        val w = weightKg ?: 15.0
        val perYear = if (w < 11) 4.0 else if (w < 26) 5.0 else 7.0
        val years = months / 12
        val human = if (years <= 1) years * 15 else if (years <= 2) 15 + (years - 1) * 9 else 24 + (years - 2) * perYear
        return Math.round(human).toInt()
    }
}

private enum class DogReiter { STELLA, GESUNDHEIT, FUTTER }

/**
 * Der Hund: wer er ist und was er erlebt hat; darunter drei Reiter für den Überblick, die Gesundheit und das Futter.
 * Breit und quer steht er fest links, rechts laufen die Reiter an ihm vorbei.
 */
@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
fun DogScreen(wide: Boolean, onPack: () -> Unit, onEmergency: () -> Unit, onKnowledge: () -> Unit = {}) {
    val store = Graph.store
    val p = LocalPalette.current
    val quer = isQuer()
    var reiter by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf(DogReiter.entries.firstOrNull { it.name.equals(DogDemo.reiter, true) } ?: DogReiter.STELLA) }
    // Mitteilung angetippt (Tagebuch, Gesundheit, Fälligkeit): der Reiter „Gesundheit“.
    val zeige = ZielAblage.zeige
    LaunchedEffect(zeige) { if (zeige == Ziel.Zeige.Gesundheit) { ZielAblage.zeige = null; reiter = DogReiter.GESUNDHEIT } }
    var editsProfile by remember { mutableStateOf(false) }
    var addsWeight by remember { mutableStateOf(false) }
    var health by remember { mutableStateOf<HealthEdit?>(null) }
    var extra by remember { mutableStateOf<DogExtra?>(null) }
    val limited = Graph.account.limited(store)
    val bottom = dockClearance()
    val leiste: @Composable () -> Unit = {
        ReiterLeiste(listOf(DogReiter.STELLA to store.profile.name, DogReiter.GESUNDHEIT to L.t("Gesundheit"), DogReiter.FUTTER to L.t("Futter")), reiter) { reiter = it }
    }
    val content: @Composable () -> Unit = {
        when (reiter) {
            DogReiter.STELLA -> Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(36.dp)) {
                // Zeigen die Besitzer:innen Hundesitter:innen nur das Nötige, gibt es Gewicht, Tagebuch und Läufigkeit hier nicht.
                DueRings(); if (!limited) Weight(sideBySide = quer) { addsWeight = true }
            }
            DogReiter.GESUNDHEIT -> Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(36.dp)) {
                HealthList(limited) { health = it }; HeatSection(); if (!limited) HealthDiarySection()
            }
            DogReiter.FUTTER -> FeedingSection()
        }
    }
    // Das Rudel gleich unter dem Profil, in jeder Ansicht: Wer mit dem Hund lebt, gehört zu ihm – nicht in die Extras.
    val hero: @Composable () -> Unit = { Column(verticalArrangement = Arrangement.spacedBy(14.dp)) { Hero(quer) { editsProfile = true }; PackBar(onPack) } }
    val extras: @Composable () -> Unit = { Extras(onEmergency, onKnowledge) { extra = it } }
    when {
        !store.hasProfile -> Column(Modifier.fillMaxSize().background(p.paper).statusBarsPadding().padding(28.dp)) {
            DogSwitcher()
            Spacer(Modifier.weight(1f))
            Text(L.t("Wer ist dein Hund?"), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 44.sp, lineHeight = 48.sp, color = p.ink)
            Spacer(Modifier.height(16.dp))
            Text(L.t("Name, Geburtstag und Gewicht genügen für den Anfang. Daraus entstehen Alter, Geburtstag im Kalender und die Futtermenge."), color = p.ink2)
            Spacer(Modifier.height(16.dp))
            PrimaryButton(L.t("Hund anlegen")) { editsProfile = true }
            Spacer(Modifier.weight(1f))
        }
        quer -> Row(Modifier.fillMaxSize().background(p.paper).padding(horizontal = 10.dp), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            Column(Modifier.width(320.dp).fillMaxHeight().verticalScroll(rememberScrollState()).padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) { hero(); extras() }
            Column(Modifier.weight(1f).fillMaxHeight().padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                leiste()
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 10.dp, bottom = 24.dp)) { content() }
            }
        }
        // Links, wer der Hund ist; rechts die Reiter.
        wide -> Row(Modifier.fillMaxSize().background(p.paper).statusBarsPadding()) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 32.dp).padding(top = 24.dp, bottom = bottom), verticalArrangement = Arrangement.spacedBy(18.dp)) { hero(); extras() }
            Column(Modifier.weight(1f).fillMaxHeight().padding(horizontal = 32.dp).padding(top = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                leiste()
                Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(top = 8.dp, bottom = bottom)) { content() }
            }
        }
        else -> androidx.compose.foundation.lazy.LazyColumn(Modifier.fillMaxSize().background(p.paper).statusBarsPadding(), contentPadding = PaddingValues(bottom = bottom)) {
            item { Box(Modifier.padding(horizontal = 20.dp).padding(top = 8.dp, bottom = 12.dp)) { hero() } }
            stickyHeader { Box(Modifier.fillMaxWidth().background(p.paper).padding(horizontal = 20.dp, vertical = 6.dp)) { leiste() } }
            item {
                Column(Modifier.padding(horizontal = 20.dp).padding(top = 12.dp), verticalArrangement = Arrangement.spacedBy(36.dp)) {
                    content()
                    if (reiter == DogReiter.STELLA) extras()
                }
            }
        }
    }
    if (editsProfile) ProfileEditor { editsProfile = false }
    if (addsWeight) WeightEditor { addsWeight = false }
    health?.let { HealthEditor(it) { health = null } }
    when (extra) {
        DogExtra.HANDOVER -> HandoverScreen(store) { extra = null }
        DogExtra.DOCS -> DocsScreen(store) { extra = null }
        DogExtra.BILLING -> BillingScreen { extra = null }
        null -> {}
    }
}

/** Die Zeilen unter dem Notfallpass: Übergabe, Dokumente, für Hundesitter:innen die Abrechnung. Berichte stehen im Feed „Neues“. */
enum class DogExtra { HANDOVER, DOCS, BILLING }

/** Wer der Hund ist, und an der Leine, die an seinem Foto hängt, was er schon erlebt hat. */
@Composable
private fun Hero(quer: Boolean, onEdit: () -> Unit) {
    val p = LocalPalette.current
    val store = Graph.store
    val pr = store.profile
    val who = listOfNotNull(pr.breed.ifEmpty { null }, pr.sexLabel).joinToString(", ")
    val age = listOfNotNull(pr.age(), pr.stage()?.lowercase()).joinToString(", ")
    // Der Spruch ist eine Randnotiz: gleiche Schrift und gleiche Kante wie Rasse und Alter.
    val facts = listOfNotNull(who.ifEmpty { null }, age.ifEmpty { null }, DogFacts.funFact(pr))
    val photo = if (quer) 92.dp else 112.dp
    Column {
        // Mit mehreren Hunden: welcher gerade gewählt ist.
        if (Graph.dogs.hasSeveral) DogSwitcher(Modifier.padding(bottom = 16.dp))
        Box(Modifier.zIndex(1f)) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                AvatarPicker(Avatar.DOG, size = photo, isDog = true, label = L.t("Foto von %1\$s", pr.name))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    // Nur der Name weicht dem Stift aus; darunter steht die volle Breite zur Verfügung.
                    FitText(pr.name, androidx.compose.ui.text.TextStyle(fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = if (quer) 32.sp else 40.sp, color = p.ink), Modifier.padding(end = 44.dp), 20.sp)
                    if (facts.isNotEmpty()) Text(facts.joinToString("\n"), fontSize = 15.sp, lineHeight = 20.sp, color = p.ink2)
                }
            }
            Box(Modifier.align(Alignment.TopEnd)) { SymbolButton(Sym.EDIT, L.t("Profil bearbeiten"), onClick = onEdit) }
        }
        val walks = store.walks.size; val km = Math.round(store.walks.sumOf { it.meters } / 1000).toInt(); val spots = app.thisdog.gassi.Revier(store.checkIns).spots.size
        LeashTally(photo, listOf(walks to (if (walks == 1) L.t("Runde") else L.t("Runden")), km to L.t("Kilometer"), spots to (if (spots == 1) L.t("Ort") else L.t("Orte"))))
    }
}

/**
 * Die Bilanz an einer Leine: Sie hängt am Foto und läuft durch alles, was der Hund schon erlebt hat.
 * Die Zahlen stehen frei auf der Linie und folgen ihrem Auf und Ab. Sie darf ruhig wild sein: So sind die meisten Hunde.
 */
@Composable
private fun LeashTally(photo: androidx.compose.ui.unit.Dp, items: List<Pair<Int, String>>) {
    val p = LocalPalette.current
    // Bei großer Schrift rücken die Zahlen höher, damit sie nicht auf der Leine liegen.
    val grow = androidx.compose.ui.platform.LocalDensity.current.fontScale.coerceIn(1f, 2f)
    BoxWithConstraints(Modifier.fillMaxWidth().height((88 + 37 * (grow - 1)).dp).clearAndSetSemantics { contentDescription = items.joinToString(", ") { "${it.first} ${it.second}" } }) {
        val w = maxWidth.value
        val lift = 37f * (grow - 1)
        val stops = listOf(Offset(w * .09f, 72f + lift), Offset(w * .40f, 54f + lift), Offset(w * .71f, 74f + lift))
        val pts = listOf(
            // Beginnt hinter dem Foto, damit es so aussieht, als hinge die Leine am Halsband.
            Offset(photo.value * .22f, -photo.value * .2f), Offset(6f, 14f), Offset(3f, 42f),
            stops[0], Offset(w * .25f, 78f + lift), stops[1], Offset(w * .56f, 50f + lift), stops[2],
            // Am Ende eine Locke wie im Logo.
            Offset(w * .88f, 72f + lift), Offset(w - 3f, 56f + lift), Offset(w - 8f, 43f + lift),
            Offset(w - 20f, 41f + lift), Offset(w - 25f, 51f + lift), Offset(w - 18f, 56f + lift),
        )
        Canvas(Modifier.matchParentSize()) {
            val d = density
            drawPath(leashCurve(pts.map { Offset(it.x * d, it.y * d) }), p.accent, style = Stroke(2.5.dp.toPx(), cap = StrokeCap.Round, join = androidx.compose.ui.graphics.StrokeJoin.Round))
            pts.last().let { drawCircle(p.accent, 4.5.dp.toPx(), Offset(it.x * d, it.y * d)) }
            stops.forEach { drawCircle(p.accent, 5.5.dp.toPx(), Offset(it.x * d, it.y * d)) }
        }
        items.forEachIndexed { i, (n, label) ->
            Row(Modifier.offset(x = (stops[i].x - 5f).dp, y = (stops[i].y - 37f * grow).dp), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("$n", fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 23.sp, lineHeight = 26.sp, color = p.ink, softWrap = false)
                Text(label, fontSize = 13.sp, fontWeight = FontWeight.Medium, color = p.ink2, softWrap = false, modifier = Modifier.padding(bottom = 3.dp))
            }
        }
    }
}

@Composable
private fun DueRings() {
    val p = LocalPalette.current
    val today = Day.today()
    val upcoming = Graph.store.dues.filter { it.due >= today.addingDays(-60) }.take(3)
    if (upcoming.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Title(L.t("Was ansteht"))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            upcoming.forEach { due ->
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    val overdue = due.due < today
                    val color = if (overdue) p.health else p.accentText
                    val progress = (due.progress() ?: if (overdue) 1.0 else 0.02).toFloat()
                    Box(Modifier.size(64.dp), contentAlignment = Alignment.Center) {
                        Canvas(Modifier.matchParentSize()) {
                            val w = 6.dp.toPx(); val inset = w / 2
                            drawArc(color.copy(alpha = .16f), 0f, 360f, false, Offset(inset, inset), androidx.compose.ui.geometry.Size(size.width - w, size.height - w), style = Stroke(w))
                            drawArc(color, -90f, 360f * progress, false, Offset(inset, inset), androidx.compose.ui.geometry.Size(size.width - w, size.height - w), style = Stroke(w, cap = StrokeCap.Round))
                        }
                        // Lieber kleiner als über den Ring hinaus (große Schrift).
                        val overdue = due.due < Day.today()
                        androidx.compose.foundation.text.BasicText(dueRingText(due.due), Modifier.padding(8.dp)
                            .semantics { contentDescription = if (overdue) L.t("überfällig") else dueRingText(due.due).replace("\n", " ") }, maxLines = 2,
                            style = androidx.compose.ui.text.TextStyle(fontFamily = DisplayNarrow, fontWeight = FontWeight.Bold, fontSize = 14.sp, lineHeight = 15.sp, color = if (overdue) p.danger else p.ink, textAlign = androidx.compose.ui.text.style.TextAlign.Center),
                            autoSize = androidx.compose.foundation.text.TextAutoSize.StepBased(8.sp, 14.sp, .5.sp))
                    }
                    Column { Text(due.title, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 1); Text(due.kind, fontSize = 12.sp, color = p.ink2) }
                    if (Graph.store.canMarkDone(due)) DoneChip {
                        val s = Graph.store
                        if (s.markDone(due.id)) UndoNote.show(L.t("%1\$s erledigt", due.title)) { s.undoMarkDone() }
                    }
                }
            }
            repeat(3 - upcoming.size) { Spacer(Modifier.weight(1f)) }
        }
    }
}

fun kg(v: Double) = if (v % 1.0 == 0.0) "${v.toInt()}" else String.format(app.thisdog.i18n.L.locale, "%.1f", v)

@Composable
private fun Weight(sideBySide: Boolean, onAdd: () -> Unit) {
    val p = LocalPalette.current
    val list = Graph.store.weights.sortedBy { it.d }
    val target = Graph.store.profile.targetWeightKg
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) { Title(L.t("Gewicht")); Spacer(Modifier.weight(1f)); SymbolButton(Sym.ADD, L.t("Gewicht eintragen"), onClick = onAdd) }
        val last = list.lastOrNull()
        if (last == null) { Text(L.t("Noch kein Gewicht eingetragen."), fontSize = 15.sp, color = p.ink3); return }
        val value: @Composable () -> Unit = {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(kg(last.kg), fontFamily = DisplayNarrow, fontWeight = FontWeight.Bold, fontSize = 44.sp, color = p.ink, lineHeight = 46.sp)
                Text("kg", fontFamily = Display, fontWeight = FontWeight.Medium, fontSize = 22.sp, color = p.ink2, modifier = Modifier.padding(bottom = 5.dp))
            }
        }
        val targetLine: @Composable () -> Unit = { target?.let { Text(L.t("Wunschgewicht %1\$s kg", kg(it)), fontSize = 13.sp, color = p.ink3) } }
        if (sideBySide) {
            // Quer: Zahl neben der Kurve, damit beide zugleich auf den niedrigen Bildschirm passen.
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Column(Modifier.width(124.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    value(); trend(list)?.let { Text(it, fontSize = 13.sp, color = p.ink2) }; targetLine()
                }
                if (list.size > 1) WeightChart(list, target, Modifier.weight(1f).height(120.dp))
            }
        } else {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                value(); trend(list)?.let { Text(it, fontSize = 15.sp, color = p.ink2, modifier = Modifier.padding(bottom = 7.dp)) }
            }
            if (list.size > 1) WeightChart(list, target, Modifier.fillMaxWidth().height(160.dp))
            targetLine()
        }
    }
}

/** Die Kurve ohne Rahmen: Wunschgewicht als zarte Bahn, der letzte Wert als Punkt, darunter ein paar Monate. */
@Composable
private fun WeightChart(list: List<WeightEntry>, target: Double?, modifier: Modifier) {
    val p = LocalPalette.current
    val kgs = list.map { it.kg } + listOfNotNull(target)
    val lo = kgs.min() - 0.5; val hi = kgs.max() + 0.5
    val days = list.map { Day.parse(it.d)!! }
    val span = maxOf(1, days.first().daysUntil(days.last()))
    val described = L.t("Gewicht von %1\$s kg bis %2\$s kg, zuletzt %3\$s kg", kg(list.minOf { it.kg }), kg(list.maxOf { it.kg }), kg(list.last().kg))
    Column(modifier.semantics(mergeDescendants = true) { contentDescription = described }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        // Die Werte am Rand: höchstes und niedrigstes Gewicht im Verlauf.
        Row(Modifier.fillMaxWidth().weight(1f)) {
        Column(Modifier.fillMaxHeight().padding(end = 6.dp), verticalArrangement = Arrangement.SpaceBetween) {
            Text(kg(list.maxOf { it.kg }), fontSize = 11.sp, color = p.ink2); Text(kg(list.minOf { it.kg }), fontSize = 11.sp, color = p.ink2)
        }
        Canvas(Modifier.weight(1f).fillMaxHeight()) {
            fun y(v: Double) = (size.height * (1 - (v - lo) / (hi - lo))).toFloat()
            fun x(d: Day) = size.width * days.first().daysUntil(d) / span.toFloat()
            target?.let { drawRect(p.soft, Offset(0f, y(it * 1.03)), androidx.compose.ui.geometry.Size(size.width, y(it * 0.97) - y(it * 1.03))) }
            for (k in 0..3) { val yy = size.height * k / 3f; drawLine(p.line, Offset(0f, yy), Offset(size.width, yy), 1f) }
            drawPath(leashCurve(list.mapIndexed { i, w -> Offset(x(days[i]), y(w.kg)) }), p.accent, style = Stroke(2.5.dp.toPx(), cap = StrokeCap.Round))
            drawCircle(p.accent, 4.dp.toPx(), Offset(x(days.last()), y(list.last().kg)))
            list.dropLast(1).forEachIndexed { i, w -> drawCircle(p.accent, 2.5.dp.toPx(), Offset(x(days[i]), y(w.kg))) }
        }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            (0..3).forEach { i -> val d = days.first().addingDays(span * i / 3); Text(Day.MONTH_SHORT[d.month - 1], fontSize = 11.sp, color = p.ink3) }
        }
    }
}

private fun trend(list: List<WeightEntry>): String? {
    val last = list.lastOrNull() ?: return null
    val ref = list.dropLast(1).lastOrNull { Day.parse(it.d)!! <= Day.today().addingMonths(-1) } ?: list.firstOrNull() ?: return null
    if (ref.d == last.d) return null
    val diff = last.kg - ref.kg
    val since = Day.parse(ref.d)!!.shortText
    return if (kotlin.math.abs(diff) < 0.05) L.t("gleich seit %1\$s", since) else L.t("%1\$s%2\$s kg seit %3\$s", if (diff > 0) "+" else "−", kg(kotlin.math.abs(diff)), since)
}

sealed interface HealthEdit { data class Vac(val v: Vaccination) : HealthEdit; data class Worm(val d: Deworming) : HealthEdit; data class Med(val m: Medication) : HealthEdit }

@Composable
private fun HealthList(limited: Boolean, onOpen: (HealthEdit) -> Unit) {
    val p = LocalPalette.current
    val s = Graph.store
    var menu by remember { mutableStateOf(false) }
    data class Item(val id: String, val sym: String, val title: String, val detail: String, val due: String, val edit: HealthEdit)
    val items = (s.vaccinations.map { Item(it.id, Sym.VACCINE, it.name.ifEmpty { L.t("Impfung") }, listOfNotNull(L.t("Impfung"), if (it.next.isEmpty()) Day.parse(it.date)?.shortText else null).joinToString(", "), it.next, HealthEdit.Vac(it)) } +
        s.dewormings.map { Item(it.id, Sym.PILL, it.product.ifEmpty { L.t("Entwurmung") }, listOfNotNull(L.t("Entwurmung"), if (it.next.isEmpty()) Day.parse(it.date)?.shortText else null).joinToString(", "), it.next, HealthEdit.Worm(it)) } +
        s.meds.map { Item(it.id, Sym.MED, it.name.ifEmpty { L.t("Medikament") }, listOfNotNull(L.t("Medikament"), it.dose.ifEmpty { null }, it.times.sorted().joinToString(", ").ifEmpty { null }).joinToString(", "), it.to, HealthEdit.Med(it)) })
        .sortedWith(compareBy<Item>({ Day.parse(it.due) == null }, { Day.parse(it.due) }, { it.title }))
    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            // Die Überschrift steht schon im Reiter; hier nur, was dazugehört.
            Text(L.t("Impfungen, Entwurmungen, Medikamente"), fontSize = 15.sp, color = p.ink2, modifier = Modifier.weight(1f))
            Box { SymbolButton(Sym.ADD, L.t("Eintragen")) { menu = true }
                DropdownMenu(menu, { menu = false }) {
                    if (!limited) DropdownMenuItem({ Text(L.t("Impfung")) }, { menu = false; onOpen(HealthEdit.Vac(Vaccination(newHealthID("vaccinations")))) }, leadingIcon = { LineIcon(Sym.VACCINE, p.ink, 20.dp) })
                    if (!limited) DropdownMenuItem({ Text(L.t("Entwurmung")) }, { menu = false; onOpen(HealthEdit.Worm(Deworming(newHealthID("deworming")))) }, leadingIcon = { LineIcon(Sym.PILL, p.ink, 20.dp) })
                    DropdownMenuItem({ Text(L.t("Medikament")) }, { menu = false; onOpen(HealthEdit.Med(Medication(newHealthID("meds")))) }, leadingIcon = { LineIcon(Sym.MED, p.ink, 20.dp) })
                }
            }
        }
        if (items.isEmpty()) Text(L.t("Impfungen, Entwurmungen und Medikamente stehen hier, sortiert nach dem, was zuerst fällig wird."), fontSize = 15.sp, color = p.ink3)
        else Column(Modifier.clip(RoundedCornerShape(24.dp)).background(p.surface).padding(horizontal = 16.dp, vertical = 4.dp)) {
            items.forEachIndexed { i, it ->
                Row(Modifier.fillMaxWidth().clickable { onOpen(it.edit) }.padding(vertical = 11.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    LineIcon(it.sym, p.accent, 26.dp)
                    Column(Modifier.weight(1f)) { Text(it.title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = p.ink, maxLines = 1); Text(it.detail, fontSize = 14.sp, color = p.ink2, maxLines = 1) }
                    Day.parse(it.due)?.let { d -> DueChip(d) }
                }
                if (i < items.lastIndex) HorizontalDivider(color = p.line, modifier = Modifier.padding(start = 40.dp))
            }
        }
    }
}

/**
 * Das Rudel als eigene Leiste unter dem Profil: überlappende Bilder der Mitglieder (höchstens vier; allein das
 * Rudel-Symbol), wer dazugehört, und ein Tipp öffnet das Rudel.
 */
@Composable
private fun PackBar(onPack: () -> Unit) {
    val p = LocalPalette.current; val s = Graph.store
    val members = Graph.account.currentPack?.members.orEmpty()
    val together = members.size > 1
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(p.surface).clickable(onClick = onPack).padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        if (together) Row(horizontalArrangement = Arrangement.spacedBy((-12).dp)) {
            members.take(4).forEach { m ->
                // Ein Rand in der Farbe der Leiste trennt die Bilder, wo sie sich überdecken.
                Box(Modifier.clip(CircleShape).background(p.surface).padding(2.dp)) {
                    AvatarView(s.avatars.firstOrNull { it.id == Avatar.member(m.id) }?.jpeg, m.name, 36.dp)
                }
            }
        } else Box(Modifier.size(40.dp).clip(CircleShape).background(p.paper), contentAlignment = Alignment.Center) { LineIcon(Sym.GROUP, p.accent, 24.dp) }
        Column(Modifier.weight(1f)) {
            Text(L.t("Rudel"), fontWeight = FontWeight.Bold, color = p.ink)
            Text(if (together) members.joinToString(", ") { it.name } else L.t("Teile %1\$s mit deinen Menschen", s.profile.name),
                fontSize = 13.sp, color = p.ink2, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        }
        Text("›", fontSize = 22.sp, color = p.ink3)
    }
}

/** Die Wege zu Notfallpass, Übergabe, Dokumenten und Berichten: Zeilen, keine Kacheln. Das Rudel hat seine Leiste oben. */
@Composable
private fun Extras(onEmergency: () -> Unit, onKnowledge: () -> Unit, onExtra: (DogExtra) -> Unit) {
    val s = Graph.store; val a = Graph.account
    val name = s.profile.name
    val sitter = a.isSitter(s)
    Column {
        ExtraRow(Sym.EMERGENCY, L.t("Notfallpass"), L.t("QR-Code fürs Halsband, falls jemand %1\$s findet", name), onEmergency)
        ExtraRow(Sym.KEY, L.t("Übergabe"), if (sitter) L.t("Futter, Ablauf, Kommandos, Schlüssel") else L.t("Was Hundesitter:innen wissen müssen"), { onExtra(DogExtra.HANDOVER) })
        if (!a.limited(s)) ExtraRow(Sym.COPY, L.t("Dokumente"), if (s.docs.isEmpty()) L.t("Impfpass, Versicherung, Befunde") else (if (s.docs.size == 1) L.t("1 Dokument") else L.t("%1\$s Dokumente", s.docs.size)), { onExtra(DogExtra.DOCS) })
        if (sitter) ExtraRow(Sym.PRINT, L.t("Abrechnung"), L.t("Runden und Besuche im Monat"), { onExtra(DogExtra.BILLING) })
        ExtraRow(Sym.BOOK, L.t("Wissen"), L.t("Food-Check und Ratgeber"), onKnowledge)
    }
}

@Composable
private fun ExtraRow(sym: String, title: String, line: String, onClick: () -> Unit) {
    val p = LocalPalette.current
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).clickable(onClick = onClick).padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        LineIcon(sym, p.accent, 26.dp)
        Column(Modifier.weight(1f)) {
            Text(title, fontWeight = FontWeight.SemiBold, color = p.ink)
            Text(line, fontSize = 13.sp, color = p.ink2, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        }
    }
}

// MARK: Bearbeiten

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Sheet(title: String, onDismiss: () -> Unit, wache: Wache? = null, content: @Composable ColumnScope.() -> Unit) {
    val p = LocalPalette.current
    EntwurfBlatt(wache, onDismiss) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 28.dp).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 30.sp, color = p.ink); content()
        }
    }
}

/** Ein Feld im Editor. `error`: Pflichtfeld leer oder Wert ungültig – dann rot mit Hinweis. */
@Composable private fun Field(value: String, label: String, number: Boolean = false, phone: Boolean = false, words: Boolean = false, error: String? = null, onChange: (String) -> Unit) =
    OutlinedTextField(value, onChange, label = { Text(label) }, singleLine = true, modifier = Modifier.fillMaxWidth(), isError = error != null,
        supportingText = error?.let { { Text(it) } },
        keyboardOptions = KeyboardOptions(keyboardType = if (number) KeyboardType.Decimal else if (phone) KeyboardType.Phone else KeyboardType.Text,
            capitalization = if (number || phone) androidx.compose.ui.text.input.KeyboardCapitalization.None else if (words) androidx.compose.ui.text.input.KeyboardCapitalization.Words else androidx.compose.ui.text.input.KeyboardCapitalization.Sentences))

private fun num(s: String) = s.replace(',', '.').toDoubleOrNull()

@Composable
private fun ProfileEditor(onDismiss: () -> Unit) {
    val s = Graph.store
    // Der Stand beim Öffnen: Gesichert wird nur, was hier geändert wurde – kam inzwischen etwas aus dem Rudel,
    // überschriebe das ganze Profil von damals es sonst.
    val base = remember { s.profile }
    val weightBase = remember { base.weightKg?.let(::kg) ?: "" }
    val targetBase = remember { base.targetWeightKg?.let(::kg) ?: "" }
    var pr by remember { mutableStateOf(base) }
    var weight by remember { mutableStateOf(weightBase) }
    var target by remember { mutableStateOf(targetBase) }
    val save = {
        // Unberührte Zahlenfelder bleiben, wie sie sind (die Anzeige rundet).
        val draft = pr.copy(name = pr.name.trim(), targetWeightKg = if (target == targetBase) base.targetWeightKg else num(target),
            weightKg = if (weight == weightBase) base.weightKg else num(weight) ?: base.weightKg)
        s.save(s.profile.applying(draft, base))
        if (weight != weightBase) num(weight)?.let { if (it != s.weights.maxByOrNull { w -> w.d }?.kg) s.saveWeight(it) }
        onDismiss()
    }
    val wache = EntwurfWache(pr != base || weight != weightBase || target != targetBase, sichern = { if (pr.name.isNotBlank()) { save(); true } else false }, verwerfen = onDismiss)
    Sheet(if (s.hasProfile) L.t("Profil") else L.t("Hund anlegen"), onDismiss, wache) {
        Field(pr.name, L.t("Name"), words = true, error = if (pr.name.isBlank()) L.t("Ohne Namen geht es nicht.") else null) { pr = pr.copy(name = it) }
        Field(pr.breed, L.t("Rasse"), words = true) { pr = pr.copy(breed = it) }
        DateField(pr.birthdate, L.t("Geburtstag"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("nicht bekannt")) { pr = pr.copy(birthdate = it) }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf("f" to L.t("Hündin"), "m" to L.t("Rüde"), "" to L.t("Keine Angabe")).forEach { (k, l) -> FilterChip(pr.sex == k, { pr = pr.copy(sex = k) }, { Text(l) }, Modifier.minimumInteractiveComponentSize()) }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.weight(1f)) { Field(weight, L.t("Gewicht (kg)"), true) { weight = it } }
            Box(Modifier.weight(1f)) { Field(target, L.t("Wunschgewicht"), true) { target = it } }
        }
        SwitchRow(L.t("Kastriert"), pr.neutered) { pr = pr.copy(neutered = it) }
        // Was im Notfallpass steht, ändern nur Besitzer:innen (Hundesitter:innen sehen es, ändern es aber nicht).
        val owner = !Graph.account.isSitter(s)
        if (owner) {
            Field(pr.vetName, L.t("Tierarztpraxis"), words = true) { pr = pr.copy(vetName = it) }
            Field(pr.vetPhone, L.t("Telefon der Praxis"), phone = true) { pr = pr.copy(vetPhone = it) }
            Field(pr.ownerName, L.t("Dein Name (Notfallpass)"), words = true) { pr = pr.copy(ownerName = it) }
            Field(pr.ownerPhone, L.t("Deine Nummer (Notfallpass)"), phone = true) { pr = pr.copy(ownerPhone = it) }
            Field(pr.chip, L.t("Chip-Nummer"), number = true) { pr = pr.copy(chip = it) }
            Field(pr.allergies, L.t("Unverträglichkeiten, Vorerkrankungen")) { pr = pr.copy(allergies = it) }
        }
        SwitchRow(L.t("Trägt einen Tracker"), pr.tracker) { pr = pr.copy(tracker = it) }
        ConfirmButton(L.t("Sichern"), Modifier.fillMaxWidth(), enabled = pr.name.isNotBlank(), onClick = save)
    }
}

@Composable
private fun WeightEditor(onDismiss: () -> Unit) {
    val p = LocalPalette.current
    var v by remember { mutableStateOf("") }
    var deleting by remember { mutableStateOf<WeightEntry?>(null) }
    val wache = EntwurfWache(v.isNotBlank(), sichern = { num(v)?.let { Graph.store.saveWeight(it); onDismiss(); true } ?: false }, verwerfen = onDismiss)
    Sheet(L.t("Gewicht"), onDismiss, wache) {
        Field(v, L.t("Kilogramm"), true, error = if (v.isNotBlank() && num(v) == null) L.t("Bitte eine Zahl, z. B. 12,5") else null) { v = it }
        ConfirmButton(L.t("Eintragen"), Modifier.fillMaxWidth(), enabled = num(v) != null) { num(v)?.let { Graph.store.saveWeight(it) }; onDismiss() }
        // Vertippt? Die letzten Einträge lassen sich hier wieder löschen.
        val recent = Graph.store.weights.sortedByDescending { it.d }.take(8)
        if (recent.isNotEmpty()) {
            Text(L.t("Zuletzt eingetragen"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
            recent.forEach { w ->
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("${Day.parse(w.d)?.shortText ?: w.d}: ${kg(w.kg)} kg", color = p.ink, modifier = Modifier.weight(1f))
                    SymbolButton(Sym.DELETE, L.t("Gewicht vom %1\$s löschen", Day.parse(w.d)?.shortText ?: w.d), outlined = false, tint = p.danger) { deleting = w }
                }
            }
        }
    }
    deleting?.let { w ->
        ConfirmDialog(L.t("Gewicht löschen?"), L.t("%1\$s kg vom %2\$s verschwindet aus dem Verlauf – für alle im Rudel.", kg(w.kg), Day.parse(w.d)?.shortText ?: w.d),
            L.t("Löschen"), { deleting = null }) { Graph.store.deleteWeight(w.d) }
    }
}

@Composable
private fun HealthEditor(edit: HealthEdit, onDismiss: () -> Unit) {
    val s = Graph.store
    when (edit) {
        is HealthEdit.Vac -> { var v by remember { mutableStateOf(edit.v) }
            val nextBad = Day.parse(v.next).let { n -> n != null && Day.parse(v.date)?.let { it > n } == true }
            val canSave = v.name.isNotBlank() && Day.parse(v.date) != null && !nextBad
            val wache = EntwurfWache(v != edit.v, sichern = { if (canSave) { s.save(v.copy(name = v.name.trim())); onDismiss(); true } else false }, verwerfen = onDismiss)
            Sheet(L.t("Impfung"), onDismiss, wache) {
                Field(v.name, L.t("Impfung, z. B. Tollwut"), words = true, error = if (v.name.isBlank()) L.t("Wogegen wurde geimpft?") else null) { v = v.copy(name = it) }
                DateField(v.date, L.t("Geimpft am"), Modifier.fillMaxWidth(), error = if (Day.parse(v.date) == null) L.t("Wann war die Impfung?") else null) { v = v.copy(date = it) }
                DateField(v.next, L.t("Nächste fällig"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("keine Auffrischung"),
                    error = if (nextBad) L.t("Liegt vor dem Impftag.") else null) { v = v.copy(next = it) }
                Field(v.notes, L.t("Notiz")) { v = v.copy(notes = it) }
                Actions(isNew = s.vaccinations.none { it.id == v.id }, canSave = canSave,
                    what = L.t("Impfung"), onDelete = { s.remove(Kinds.vaccination, v.id); onDismiss() }) { s.save(v.copy(name = v.name.trim())); onDismiss() }
            } }
        is HealthEdit.Worm -> { var d by remember { mutableStateOf(edit.d) }
            val nextBad = Day.parse(d.next).let { n -> n != null && Day.parse(d.date)?.let { it > n } == true }
            val canSave = d.product.isNotBlank() && Day.parse(d.date) != null && !nextBad
            val wache = EntwurfWache(d != edit.d, sichern = { if (canSave) { s.save(d.copy(product = d.product.trim())); onDismiss(); true } else false }, verwerfen = onDismiss)
            Sheet(L.t("Entwurmung"), onDismiss, wache) {
                Field(d.product, L.t("Mittel, z. B. Milbemax"), words = true, error = if (d.product.isBlank()) L.t("Welches Mittel?") else null) { d = d.copy(product = it) }
                DateField(d.date, L.t("Gegeben am"), Modifier.fillMaxWidth(), error = if (Day.parse(d.date) == null) L.t("Wann wurde entwurmt?") else null) { d = d.copy(date = it) }
                DateField(d.next, L.t("Nächste fällig"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("keine geplant"),
                    error = if (nextBad) L.t("Liegt vor dem Tag der Gabe.") else null) { d = d.copy(next = it) }
                Actions(isNew = s.dewormings.none { it.id == d.id }, canSave = canSave,
                    what = L.t("Entwurmung"), onDelete = { s.remove(Kinds.deworming, d.id); onDismiss() }) { s.save(d.copy(product = d.product.trim())); onDismiss() }
            } }
        is HealthEdit.Med -> { var m by remember { mutableStateOf(edit.m) }
            val spanBad = Day.parse(m.to).let { t -> t != null && Day.parse(m.from)?.let { it > t } == true }
            val canSave = m.name.isNotBlank() && !spanBad
            val wache = EntwurfWache(m != edit.m, sichern = { if (canSave) { s.save(m.copy(name = m.name.trim())); onDismiss(); true } else false }, verwerfen = onDismiss)
            Sheet(L.t("Medikament"), onDismiss, wache) {
                Field(m.name, L.t("Medikament"), words = true, error = if (m.name.isBlank()) L.t("Wie heißt das Medikament?") else null) { m = m.copy(name = it) }; Field(m.dose, L.t("Dosis")) { m = m.copy(dose = it) }
                DateField(m.from, L.t("Ab"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("ab sofort")) { m = m.copy(from = it) }
                DateField(m.to, L.t("Bis"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("laufend"), error = if (spanBad) L.t("Das Ende liegt vor dem Beginn.") else null) { m = m.copy(to = it) }
                MedTimes(m.times) { m = m.copy(times = it) }
                Actions(isNew = s.meds.none { it.id == m.id }, canSave = canSave,
                    what = L.t("Medikament"), onDelete = { s.remove(Kinds.medication, m.id); onDismiss() }) { s.save(m.copy(name = m.name.trim())); onDismiss() }
            } }
    }
}

/** Die Uhrzeiten der Gaben: hinzufügen und entfernen. Mit Uhrzeiten steht das Medikament im Tagesplan und erinnert. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MedTimes(times: List<String>, onChange: (List<String>) -> Unit) {
    val p = LocalPalette.current
    var input by remember { mutableStateOf("") }
    Text(L.t("Uhrzeiten der Gaben"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
    if (times.isNotEmpty()) FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        times.sorted().forEach { t ->
            InputChip(true, { onChange(times - t) }, { Text(t) }, trailingIcon = { LineIcon(Sym.CLOSE, p.ink2, 16.dp) },
                modifier = Modifier.semantics { contentDescription = L.t("%1\$s entfernen", t) })
        }
    }
    val ok = normalizedTime(input)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(input, { input = it }, label = { Text(L.t("Uhrzeit, z. B. 08:00")) }, singleLine = true, modifier = Modifier.weight(1f),
            isError = input.isNotBlank() && ok == null)
        TextLink(L.t("Hinzufügen"), enabled = ok != null) { ok?.let { if (it !in times) onChange(times + it) }; input = "" }
    }
    Text(L.t("Gaben gibt es an jedem Tag von „Ab“ bis „Bis“; ohne „Bis“ laufend."), fontSize = 13.sp, color = p.ink3)
}

/** Sichern (nur mit gültigen Pflichtfeldern) und Löschen – Löschen erst nach Rückfrage, wie auf iOS. */
@Composable
private fun Actions(isNew: Boolean, canSave: Boolean = true, what: String = "", onDelete: () -> Unit, onSave: () -> Unit) {
    var confirm by remember { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (!isNew) TextLink(L.t("Löschen"), danger = true) { confirm = true }
        Spacer(Modifier.weight(1f)); ConfirmButton(L.t("Sichern"), enabled = canSave, onClick = onSave)
    }
    if (confirm) ConfirmDialog(L.t("Eintrag löschen?"), L.t("%1\$s verschwindet mit Erinnerungen und Fälligkeit – für alle im Rudel.", what.ifEmpty { L.t("Der Eintrag") }),
        L.t("Löschen"), { confirm = false }, onConfirm = onDelete)
}

/** Der Text im Ring: „in 12“ über „Tagen“; überfällig, wie lange schon („+18“ über „Tage“) statt eines getrennten „über-fällig“. */
private fun dueRingText(due: Day): String {
    val n = Day.today().daysUntil(due)
    return when {
        n < -59 -> L.t("+%1\$d\nMon.", -n / 30); n == -1 -> L.t("+1\nTag"); n < 0 -> L.t("+%1\$d\nTage", -n); n == 0 -> L.t("heute"); n == 1 -> L.t("morgen")
        n < 45 -> L.t("in %1\$s\nTagen", n); n < 365 -> L.t("in %1\$s\nMon.", n / 30)
        else -> if (n / 365 == 1) L.t("in 1\nJahr") else L.t("in %1\$d\nJahren", n / 365)
    }
}
