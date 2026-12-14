package app.thisdog.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetState
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import app.thisdog.i18n.L
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Offene Bearbeitungen mit ungesicherten Änderungen (wie `Drafts.swift` auf iOS). Tippt man eine Mitteilung an, führt
 * die App sonst gleich zum Ziel – ein halb bearbeiteter Termin ginge verloren. So fragt erst der Editor: sichern,
 * verwerfen oder weiter bearbeiten. Angemeldet wird über [EntwurfWache], solange es etwas zu verlieren gibt.
 *
 * Ablauf: [abfangen] hält das Ziel fest und lässt den obersten Editor fragen ([fragt]). „Sichern“ und „Verwerfen“
 * schließen den Editor; ist er zu ([zu]), steht das Ziel in [frei] und die App führt hin. Scheitert das Sichern oder
 * heißt es „Weiter bearbeiten“, verfällt das Ziel.
 */
class Entwuerfe {
    enum class Wahl { SICHERN, VERWERFEN, WEITER }

    /** Angemeldete Editoren und wann sie sich angemeldet haben: Bei gestapelten Blättern fragt der zuletzt geöffnete. */
    private val eintraege = mutableMapOf<Long, Int>()
    private var zaehler = 0
    /** Das wartende Ziel und der Editor, der es hält. `schliesst`: gesichert oder verworfen, er geht gleich zu. */
    private var wartet: Triple<Long, Ziel, Boolean>? = null

    /** Der Editor, der gerade „Erst sichern?“ zeigen soll. */
    var fragt by mutableStateOf<Long?>(null)
        private set
    /** Ein Ziel, zu dem die App jetzt führen kann (der Editor ist zu); die App setzt es zurück. */
    var frei by mutableStateOf<Ziel?>(null)

    /** Anmelden, solange `geaendert` gilt, sonst abmelden. */
    fun melde(id: Long, geaendert: Boolean) {
        if (!geaendert) { eintraege.remove(id); return }
        if (id !in eintraege) eintraege[id] = ++zaehler
    }

    /** Der Editor, der fragt: im obersten Blatt, also der zuletzt angemeldete. */
    val oben: Long? get() = eintraege.maxByOrNull { it.value }?.key
    val hatEntwuerfe: Boolean get() = eintraege.isNotEmpty()
    val wartetGerade: Boolean get() = wartet != null

    /** Ein Ziel kommt an. `true`: Ein Editor hat ungesicherte Änderungen und fragt erst – die App wartet auf [frei]. */
    fun abfangen(ziel: Ziel): Boolean {
        val id = oben ?: return false
        wartet = Triple(id, ziel, false)
        fragt = id
        return true
    }

    /** Die Antwort im Editor `id`. Bei SICHERN sichert der Editor danach selbst und meldet ein Scheitern mit [gescheitert]. */
    fun waehle(wahl: Wahl, id: Long) {
        val w = wartet ?: return
        if (w.first != id) return
        fragt = null
        wartet = if (wahl == Wahl.WEITER) null else w.copy(third = true)
    }

    /** Das Sichern hat nicht geklappt (Pflichtfeld, keine Verbindung): Der Editor bleibt offen, das Ziel verfällt. */
    fun gescheitert(id: Long) {
        if (wartet?.first != id) return
        wartet = null
        fragt = null
    }

    /** Eine Rückfrage nach dem Sichern (bei Serien: welche Termine?) wurde abgebrochen: Das Ziel verfällt. */
    fun aufgeben() {
        if (wartet?.third == true) wartet = null
    }

    /** Der Editor ist zu. Hielt er ein Ziel, geht es jetzt dorthin – auch wenn er ohne Antwort verschwand. */
    fun zu(id: Long) {
        eintraege.remove(id)
        val w = wartet ?: return
        if (w.first != id) return
        wartet = null
        fragt = null
        frei = w.second
    }

    companion object {
        /** Die Editoren dieser App. */
        val app = Entwuerfe()
        private var naechste = 0L
        fun neueId(): Long = ++naechste
    }
}

/** Wie die Rückfrage heißt – je nachdem, ob der Editor sichert oder etwas abschickt. */
data class EntwurfText(val titel: String, val text: String, val aktion: String) {
    companion object {
        val sichern get() = EntwurfText(L.t("Erst sichern?"), L.t("Deine Änderungen sind noch nicht gesichert."), L.t("Sichern"))
        val senden get() = EntwurfText(L.t("Erst senden?"), L.t("Deine Nachricht ist noch nicht gesendet."), L.t("Senden"))
        val bericht get() = EntwurfText(L.t("Erst schicken?"), L.t("Dein Bericht ist noch nicht geschickt."), L.t("Schicken"))
        val melden get() = EntwurfText(L.t("Erst melden?"), L.t("Die Vermisstmeldung ist noch nicht abgeschickt."), L.t("Melden"))
        val eintragen get() = EntwurfText(L.t("Erst eintragen?"), L.t("Der Ort ist noch nicht eingetragen."), L.t("Eintragen"))
        val kommentar get() = EntwurfText(L.t("Erst senden?"), L.t("Dein Kommentar ist noch nicht gesendet."), L.t("Senden"))
        /** Termin geändert und ein Kommentar angefangen: „Sichern und senden“ tut beides. */
        val sichernUndSenden get() = EntwurfText(L.t("Erst sichern?"), L.t("Deine Änderungen am Termin sind noch nicht gesichert, dein Kommentar ist noch nicht gesendet."), L.t("Sichern und senden"))
        val bewertung get() = EntwurfText(L.t("Erst sichern?"), L.t("Deine Bewertung ist noch nicht gesichert."), L.t("Sichern"))
        val pruefung get() = EntwurfText(L.t("Erst sichern?"), L.t("Deine Prüfung mit den Fotos ist noch nicht gesichert."), L.t("Sichern"))
        val schluessel get() = EntwurfText(L.t("Erst wiederherstellen?"), L.t("Der Wiederherstellungsschlüssel ist eingegeben, aber noch nicht geprüft."), L.t("Wiederherstellen"))
        val zeitraum get() = EntwurfText(L.t("Erst sichern?"), L.t("Der geänderte Zeitraum ist noch nicht gesichert."), L.t("Zeitraum sichern"))

        /** Die Rückfrage im Termin-Editor – wie `EventTalk.wording` auf iOS. */
        fun termin(geaendert: Boolean, kommentar: Boolean) = when {
            geaendert && kommentar -> sichernUndSenden
            kommentar -> this.kommentar
            else -> sichern
        }
    }
}

/**
 * Schließen eines Editors – Abbrechen, Wegwischen, Zurück, Tippen daneben – wie auf iOS: Mit Änderungen geht nichts
 * davon einfach zu, sondern fragt „Erst sichern?“ (Sichern / Verwerfen / Weiter bearbeiten). Ohne Compose, damit es
 * sich prüfen lässt; [EntwurfWache] zeigt die Rückfrage.
 */
class Schliessen(private val geaendert: () -> Boolean, private val zu: () -> Unit) {
    /** Die Rückfrage beim Schließen ist offen. */
    var fragt by mutableStateOf(false)

    /** Abbrechen, Zurück, Tippen daneben. */
    fun schliessen() { if (geaendert()) fragt = true else zu() }

    /** Das Blatt will einen neuen Zustand (Wischen, Tippen daneben). `false`: Es bleibt, wie es ist – erst wird gefragt. */
    fun darf(verborgen: Boolean): Boolean {
        if (!verborgen || !geaendert()) return true
        fragt = true
        return false
    }
}

/** Was [EntwurfWache] zurückgibt: das Schließen für Abbrechen und Zurück, und der Zustand eines Blatts, das nicht weggewischt werden kann, solange es Änderungen gibt. */
@Stable
@OptIn(ExperimentalMaterial3Api::class)
class Wache internal constructor(private val zustand: Schliessen, private val jetzt: () -> Boolean, val blatt: SheetState) {
    /** Gibt es gerade etwas zu verlieren? */
    val geaendert: Boolean get() = jetzt()
    /** Für „Abbrechen“, Zurück und `onDismissRequest`: mit Änderungen erst fragen. */
    fun schliessen() = zustand.schliessen()
}

/**
 * In jeden Editor mit Eingaben: meldet ungesicherte Änderungen an und fragt „Erst sichern?“ – wenn eine Mitteilung
 * angetippt wurde und beim Schließen ([Wache.schliessen], Wegwischen über [Wache.blatt], Zurück in [EntwurfBlatt]).
 * `sichern` ist die normale Sichern-Aktion des Editors mit allen Prüfungen und schließt ihn; `false`, wenn nichts
 * gesichert wurde (der Editor zeigt den Fehler wie sonst). `verwerfen` schließt ohne Sichern.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EntwurfWache(geaendert: Boolean, text: EntwurfText = EntwurfText.sichern, sichern: suspend () -> Boolean, verwerfen: () -> Unit): Wache {
    val e = Entwuerfe.app
    val id = remember { Entwuerfe.neueId() }
    val scope = rememberCoroutineScope()
    val jetzt = rememberUpdatedState(geaendert)
    val weg = rememberUpdatedState(verwerfen)
    val zustand = remember { Schliessen({ jetzt.value }, { weg.value() }) }
    // Ganz offen; Wischen und Tippen daneben fragen mit Änderungen erst. Der Zustand bleibt derselbe, auch wenn sich
    // `geaendert` ändert – ein neuer ließe das Blatt neu aufgehen.
    val blatt = rememberModalBottomSheetState(skipPartiallyExpanded = true, confirmValueChange = remember { { v: SheetValue -> zustand.darf(v == SheetValue.Hidden) } })
    val wache = remember { Wache(zustand, { jetzt.value }, blatt) }
    SideEffect { e.melde(id, geaendert) }
    DisposableEffect(id) { onDispose { e.zu(id) } }
    val mitteilung = e.fragt == id
    // Kommt die Mitteilung, während schon gefragt wird, gilt die offene Rückfrage jetzt auch für sie.
    LaunchedEffect(mitteilung) { if (mitteilung) zustand.fragt = false }
    if (!mitteilung && !zustand.fragt) return wache
    val p = LocalPalette.current
    fun weiter() { if (mitteilung) e.waehle(Entwuerfe.Wahl.WEITER, id); zustand.fragt = false }
    // Sichern bestätigend, Verwerfen zerstörend, Weiter bearbeiten leise – untereinander wie auf iOS.
    AppDialog({ weiter() }, title = { Text(text.titel) }, text = { Text(text.text) }) {
        DialogConfirm(text.aktion) {
            zustand.fragt = false
            if (mitteilung) e.waehle(Entwuerfe.Wahl.SICHERN, id)
            // Erst die Rückfrage zugehen lassen: Eine weitere (bei Serien) käme sonst nicht.
            scope.launch { delay(150); if (!sichern() && mitteilung) e.gescheitert(id) }
        }
        DialogConfirm(L.t("Verwerfen"), danger = true) {
            zustand.fragt = false
            if (mitteilung) e.waehle(Entwuerfe.Wahl.VERWERFEN, id)
            verwerfen()
        }
        DialogCancel(L.t("Weiter bearbeiten")) { weiter() }
    }
    return wache
}

/**
 * Das Blatt eines Editors: Solange es Änderungen gibt, lässt es sich nicht wegwischen, nicht mit Zurück schließen und
 * nicht durch Tippen daneben – stattdessen fragt [EntwurfWache]. Ohne `wache` ein gewöhnliches Blatt.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun EntwurfBlatt(wache: Wache?, onDismiss: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    val p = LocalPalette.current
    if (wache == null) {
        ModalBottomSheet(onDismissRequest = onDismiss, containerColor = p.paper, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), content = content)
        return
    }
    ModalBottomSheet(onDismissRequest = { wache.schliessen() }, containerColor = p.paper, sheetState = wache.blatt) {
        // Später angemeldet als der Rückweg des Blatts selbst: kommt also zuerst dran.
        BackHandler(wache.geaendert) { wache.schliessen() }
        content()
    }
}
