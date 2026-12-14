package app.thisdog.ui

import android.content.Context
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.BuildConfig
import app.thisdog.i18n.L
import app.thisdog.model.Changelog

/**
 * „Was ist neu“ (wie WhatsNew.swift): Abschnitt in den Einstellungen, Hinweis nach einem Update auf der Startseite und
 * die Liste aller Fassungen. Alles nur, solange `beta` in `changelog.json` gilt.
 */
object WhatsNew {
    /** Die installierte Fassung (`versionName`). */
    val installed: String get() = BuildConfig.VERSION_NAME

    /** Wie lange der Hinweis höchstens stehen bleibt, wenn man ihn nicht antippt. */
    private const val HINT_LIFETIME = 3 * 86_400_000L

    private var cached: Changelog? = null
    /** Einmal je Start entschieden, damit der Hinweis beim Wechsel der Reiter nicht wiederkommt oder springt. */
    private var hintPending: Boolean? = null

    fun changelog(context: Context): Changelog? = cached ?: runCatching {
        Changelog.parse(context.assets.open("changelog.json").bufferedReader().use { it.readText() })
    }.getOrNull()?.also { cached = it }

    fun isVisible(context: Context): Boolean = changelog(context)?.let { it.beta && it.androidEntries.isNotEmpty() } == true

    private fun prefs(context: Context) = context.getSharedPreferences("wasIstNeu", Context.MODE_PRIVATE)

    /** Zeigt die Startseite den Hinweis „Neu in dieser Fassung“? Einmal je Fassung, und nur bis zu drei Tage lang. */
    fun shouldHint(context: Context, now: Long = System.currentTimeMillis()): Boolean {
        hintPending?.let { return it }
        val log = changelog(context)
        val prefs = prefs(context)
        var show = log != null && Changelog.needsHint(log, installed, prefs.getString("gesehen", null))
        if (show) {
            // Der Hinweis merkt sich, seit wann er steht; nach drei Tagen gilt die Fassung als gesehen.
            val since = prefs.getString("hinweisSeit", null)?.split(":")
            if (since?.size == 2 && since[0] == installed) {
                if (now - (since[1].toLongOrNull() ?: now) > HINT_LIFETIME) { markSeen(context); show = false }
            } else prefs.edit().putString("hinweisSeit", "$installed:$now").apply()
        }
        hintPending = show
        return show
    }

    fun markSeen(context: Context) {
        hintPending = false
        prefs(context).edit().putString("gesehen", installed).remove("hinweisSeit").apply()
    }
}

/** Abschnitt in den Einstellungen (nur solange Beta). */
@Composable
fun WhatsNewSection() {
    val context = LocalContext.current
    if (!WhatsNew.isVisible(context)) return
    val p = LocalPalette.current
    var open by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Title(L.t("Was ist neu"), 20.sp)
        Text(L.t("ThisDog ist noch in der Beta. Hier steht, was sich mit jeder Fassung geändert hat. Auf diesem Telefon: Fassung %1\$s.", WhatsNew.installed),
            fontSize = 15.sp, color = p.ink2)
        SecondaryButton(L.t("Alle Fassungen ansehen"), icon = Sym.SPARKLE) { open = true }
    }
    if (open) WhatsNewScreen { open = false }
}

/**
 * Der Hinweis auf der Startseite nach einem Update: eine kleine Kapsel unter dem Gruß, mit Schließen daneben.
 * Er erscheint einmal je Fassung und geht nach dem Antippen, dem Schließen oder spätestens nach drei Tagen.
 */
@Composable
fun WhatsNewHint() {
    val context = LocalContext.current
    val p = LocalPalette.current
    var shows by remember { mutableStateOf(WhatsNew.isVisible(context) && WhatsNew.shouldHint(context)) }
    var open by remember { mutableStateOf(false) }
    fun close() { WhatsNew.markSeen(context); shows = false }
    AnimatedVisibility(shows, enter = fadeIn(), exit = fadeOut()) {
        val shape = RoundedCornerShape(50)
        Row(Modifier.clip(shape).background(p.soft).border(1.dp, p.accent.copy(alpha = .35f), shape), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.heightIn(min = 48.dp).clickable(role = Role.Button) { open = true }.padding(start = 14.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LineIcon(Sym.SPARKLE, p.accentText, 18.dp)
                Text(L.t("Neu in dieser Fassung"), fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = p.accentText)
                LineIcon(Sym.RIGHT, p.accentText, 12.dp)
            }
            Box(Modifier.size(width = 44.dp, height = 48.dp).clickable(role = Role.Button) { close() }
                .semantics { contentDescription = L.t("Hinweis ausblenden") }, contentAlignment = Alignment.Center) {
                LineIcon(Sym.CLOSE, p.ink2, 12.dp)
            }
        }
    }
    if (open) WhatsNewScreen { open = false; close() }
}

/** Alle Fassungen untereinander, die neueste oben. Die installierte ist markiert, neuere heißen „In Arbeit“. */
@Composable
fun WhatsNewScreen(onDismiss: () -> Unit) {
    val context = LocalContext.current
    val p = LocalPalette.current
    val entries = remember { WhatsNew.changelog(context)?.androidEntries.orEmpty() }
    val installed = WhatsNew.installed
    val current = remember(entries) { WhatsNew.changelog(context)?.entry(installed)?.version }
    LaunchedEffect(Unit) { WhatsNew.markSeen(context) }
    androidx.compose.ui.window.Dialog(onDismiss, androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogBars()
        Column(Modifier.fillMaxSize().background(p.paper).windowInsetsPadding(WindowInsets.safeDrawing)) {
            Box(Modifier.align(Alignment.End).padding(horizontal = 20.dp)) { SymbolButton(Sym.CLOSE, L.t("Schließen"), outlined = false, onClick = onDismiss) }
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Column(Modifier.widthIn(max = 560.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    Text(L.t("Was ist neu"), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 44.sp, lineHeight = 48.sp, color = p.ink)
                    Text(L.t("ThisDog ist noch in der Beta. Mit jeder Fassung kommt etwas dazu oder wird besser."), fontSize = 17.sp, color = p.ink2)
                    for (e in entries) ReleaseCard(e, isCurrent = e.version == current, isComing = Changelog.compare(e.version, installed) > 0)
                }
            }
        }
    }
}

@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun ReleaseCard(entry: Changelog.Entry, isCurrent: Boolean, isComing: Boolean) {
    val p = LocalPalette.current
    val shape = RoundedCornerShape(20.dp)
    Column(Modifier.fillMaxWidth().clip(shape).background(p.surface)
        .then(if (isCurrent) Modifier.border(1.5.dp, p.accent.copy(alpha = .5f), shape) else Modifier)
        .alpha(if (isComing) .85f else 1f).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            Text(if (isComing) L.t("In Arbeit") else L.t("Fassung %1\$s", entry.version), fontFamily = Display, fontWeight = FontWeight.SemiBold, fontSize = 20.sp, color = p.ink)
            Text(if (isComing) L.t("kommt mit Fassung %1\$s", entry.version)
                else entry.day.date.format(java.time.format.DateTimeFormatter.ofPattern("d. MMMM", L.locale)), fontSize = 15.sp, color = p.ink2)
            if (isCurrent) Text(L.t("Deine Fassung"), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = p.accentText,
                modifier = Modifier.clip(RoundedCornerShape(50)).background(p.soft).padding(horizontal = 10.dp, vertical = 4.dp))
        }
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (item in entry.items) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.padding(top = 8.dp).size(6.dp).clip(CircleShape).background(p.accent))
                Text(item, fontSize = 15.sp, lineHeight = 21.sp, color = p.ink)
            }
        }
    }
}
