package app.thisdog.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.Account
import app.thisdog.data.Api
import app.thisdog.data.Graph
import app.thisdog.data.Member
import app.thisdog.data.NotifyKind
import app.thisdog.i18n.L
import app.thisdog.model.Day
import kotlinx.coroutines.launch

/** „Wer kommt dazu?“ – vor dem Einladen. Hundesitter:innen werden nicht gestört, Besitzer:innen verwalten das Rudel. */
@Composable
fun RoleChoiceDialog(onDismiss: () -> Unit, onChoose: (String) -> Unit) {
    val p = LocalPalette.current
    AppDialog(onDismiss, title = { Text(L.t("Wer kommt dazu?")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(L.t("Hundesitter:innen sehen und tragen Runden, Füttern und Termine ein und bekommen nur Mitteilungen, die sie selbst einschalten. Notfallpass, Hundefreunde und Einladungen bleiben bei den Besitzer:innen."), color = p.ink2)
                Text(L.t("Besitzer:innen bekommen alle Mitteilungen, laden ein und vergeben Rollen."), color = p.ink2)
            }
        }) {
        DialogConfirm(L.t("Hundesitter:in")) { onChoose("sitter") }
        DialogConfirm(L.t("Besitzer:in")) { onChoose("owner") }
        DialogCancel(onClick = onDismiss)
    }
}

/** Nach „Hundesitter:in“: auf Wunsch ein Zeitraum (von/bis). Ohne Zeitraum unbefristet. */
@Composable
fun SitterPeriodDialog(onDismiss: () -> Unit, onInvite: (String?, String?) -> Unit) {
    val p = LocalPalette.current
    val today = Day.today()
    var withPeriod by remember { mutableStateOf(false) }
    var from by remember { mutableStateOf(today.iso) }
    var until by remember { mutableStateOf(today.addingDays(7).iso) }
    val ok = !withPeriod || PeriodCheck.valid(from, until)
    AppDialog(onDismiss, title = { Text(L.t("Hundesitter:in einladen")) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SwitchRow(L.t("Zeitraum"), withPeriod, detail = L.t("Vor Beginn sieht die Person noch nichts, danach ist sie von selbst nicht mehr im Rudel.")) { withPeriod = it }
            if (withPeriod) PeriodFields(from, until, { from = it }, { until = it })
        }
    }) {
        DialogConfirm(L.t("Einladen"), enabled = ok) { if (withPeriod) onInvite(from.trim(), until.trim().ifEmpty { null }) else onInvite(null, null) }
        DialogCancel(onClick = onDismiss)
    }
}

/** Von und bis als ISO-Tag; „bis“ darf leer sein (offen). */
object PeriodCheck {
    fun valid(from: String, until: String): Boolean {
        val a = Day.parse(from.trim()); val b = Day.parse(until.trim())
        if (from.isNotBlank() && a == null) return false
        if (until.isNotBlank() && b == null) return false
        return a == null || b == null || a <= b
    }
}

@Composable
private fun PeriodFields(from: String, until: String, onFrom: (String) -> Unit, onUntil: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        DateField(from, L.t("Von"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("ab sofort"), onChange = onFrom)
        DateField(until, L.t("Bis"), Modifier.fillMaxWidth(), optional = true, emptyText = L.t("offen"),
            error = if (!PeriodCheck.valid(from, until)) L.t("Das Ende liegt vor dem Beginn.") else null, onChange = onUntil)
    }
}

/** „Betreut vom 12. Nov. bis 18. Nov.“, „Betreut bis 18. Nov.“, „Unbefristet“. */
fun periodText(m: Member): String {
    val a = m.fromDay; val b = m.untilDay
    return when {
        a != null && b != null -> L.t("Betreut vom %1\$s bis %2\$s", a.shortText, b.shortText)
        b != null -> L.t("Betreut bis %1\$s", b.shortText)
        a != null -> L.t("Betreut ab %1\$s, unbefristet", a.shortText)
        else -> L.t("Unbefristet")
    }
}

/** Besitzer:innen: Was Hundesitter:innen sehen – alles oder nur das Nötige. */
@Composable
fun SitterScopeSection(limited: Boolean, enabled: Boolean, onChange: (String) -> Unit) {
    val p = LocalPalette.current
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(L.t("Was Hundesitter:innen sehen"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
        ReiterLeiste(listOf("all" to L.t("Alles"), "limited" to L.t("Nur das Nötige")), if (limited) "limited" else "all", Modifier.unavailable(enabled)) { key ->
            if (enabled && (key == "limited") != limited) onChange(key)
        }
        Text(if (limited) L.t("Ohne Tagebuch, Gewicht, Impfungen, Entwurmung, Dokumente und Läufigkeit.") else L.t("Hundesitter:innen sehen alles, was im Rudel steht."), fontSize = 13.sp, color = p.ink2)
    }
}

/** Unter dem Namen in der Mitgliederliste: „Du · Besitzer:in“ oder „Hundesitter:in · seit 24. Aug.“ */
fun memberLine(m: Member, me: Int?): String {
    val since = Day(java.time.Instant.ofEpochSecond(m.joinedAt.toLong()).atZone(java.time.ZoneId.systemDefault()).toLocalDate()).shortText
    val base = if (m.id == me) L.t("Du · %1\$s", m.roleLabel) else L.t("%1\$s · seit %2\$s", m.roleLabel, since)
    return if (!m.isOwner && m.untilDay != null) "$base · " + L.t("bis %1\$s", m.untilDay!!.shortText) else base
}

/**
 * Ein Mitglied: Rolle und Mitteilungen (wie MemberSheet.swift). Besitzer:innen legen für jedes Mitglied fest, welche
 * Mitteilungen es bekommen *darf*, und vergeben Rollen; jedes Mitglied schaltet für sich ein, welche es *will*.
 */
@Composable
fun MemberDialog(memberId: Int, onDismiss: () -> Unit) {
    val p = LocalPalette.current; val a = Graph.account; val scope = rememberCoroutineScope()
    var working by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    var confirmRemove by remember { mutableStateOf(false) }
    var confirmOwner by remember { mutableStateOf(false) }
    val m = a.currentPack?.members?.firstOrNull { it.id == memberId } ?: return
    val isMe = m.id == a.me
    fun run(work: suspend () -> Unit) {
        working = true; message = null
        scope.launch {
            try { work() } catch (e: Exception) {
                message = when ((e as? Api.Failure.Server)?.code) {
                    "last_owner" -> L.t("Ein Rudel braucht mindestens eine Person als Besitzer:in.")
                    "not_owner" -> L.t("Das dürfen nur Besitzer:innen.")
                    "use_leave" -> L.t("Dich selbst nimmst du mit „Rudel verlassen“ heraus.")
                    "not_a_member" -> L.t("Diese Person ist nicht mehr im Rudel.")
                    else -> Account.message(e)
                }
            }
            working = false
        }
    }
    // Der Zeitraum in Bearbeitung: Geändert und nicht gesichert, fragt Schließen (Zurück, daneben tippen) erst.
    var from by remember(m.from) { mutableStateOf(m.from.orEmpty()) }
    var until by remember(m.until) { mutableStateOf(m.until.orEmpty()) }
    val spanPending = a.isOwner && !m.isOwner && (from != m.from.orEmpty() || until != m.until.orEmpty())
    val wache = EntwurfWache(spanPending, EntwurfText.zeitraum, sichern = {
        if (!PeriodCheck.valid(from, until)) false
        else {
            working = true; message = null
            try { a.setAccess(m.id, from.trim().ifEmpty { null }, until.trim().ifEmpty { null }); onDismiss(); true }
            catch (e: Exception) { message = Account.message(e); false }
            finally { working = false }
        }
    }, verwerfen = onDismiss)
    androidx.compose.ui.window.Dialog({ wache.schliessen() }) {
        Column(Modifier.clip(RoundedCornerShape(28.dp)).background(p.paper).verticalScroll(rememberScrollState()).padding(22.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Title(if (isMe) L.t("Du im Rudel") else m.name, 24.sp)
            if (!isMe) Text(app.thisdog.model.PackMembers.lastSeenText(m.lastSeenAt), fontSize = 13.sp, color = p.ink3)
            if (a.isOwner) {
                Text(L.t("Rolle"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                // Besitzer:in werden ist viel (einladen, Rollen vergeben, entfernen): erst nachfragen.
                ReiterLeiste(listOf("owner" to L.t("Besitzer:in"), "sitter" to L.t("Hundesitter:in")), if (m.isOwner) "owner" else "sitter", Modifier.unavailable(!working)) { role ->
                    if (working || (role == "owner") == m.isOwner) return@ReiterLeiste
                    if (role == "owner") confirmOwner = true else run { a.setRole(role, m.id) }
                }
                Text(if (m.isOwner) L.t("Besitzer:innen laden ein, vergeben Rollen und legen fest, wer welche Mitteilungen bekommen darf.")
                    else L.t("Hundesitter:innen sehen alles und tragen ein, bekommen aber nur Mitteilungen, die sie selbst einschalten."), fontSize = 13.sp, color = p.ink2)
            }
            // Hundesitter:innen: der Betreuungszeitraum. Besitzer:innen ändern ihn, „unbefristet“ hebt ihn auf.
            if (!m.isOwner) {
                Text(L.t("Zeitraum"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                Text(periodText(m), color = p.ink)
                if (a.isOwner) {
                    PeriodFields(from, until, { from = it }, { until = it })
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        TextLink(L.t("Zeitraum sichern"), enabled = !working && PeriodCheck.valid(from, until) && (from != m.from.orEmpty() || until != m.until.orEmpty())) {
                            run { a.setAccess(m.id, from.trim().ifEmpty { null }, until.trim().ifEmpty { null }) }
                        }
                        if (m.hasSpan) TextLink(L.t("Unbefristet"), enabled = !working) { run { a.setAccess(m.id, null, null) } }
                    }
                }
            }
            if (isMe) {
                Text(L.t("Meine Mitteilungen"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                NotifyKind.entries.forEach { kind ->
                    val allowed = (m.notifyAllowed ?: emptyList()).contains(kind.key)
                    // Besitzer:innen dürfen sich selbst alles erlauben; Hundesitter:innen nur, was freigegeben ist.
                    val usable = allowed || m.isOwner
                    val on = allowed && (m.notifyWanted ?: emptyList()).contains(kind.key)
                    KindRow(kind.title, if (usable) kind.detail else L.t("Von den Besitzer:innen nicht freigegeben."), on, usable && !working) { now ->
                        val wanted = (m.notifyWanted ?: emptyList()).toMutableSet().apply { if (now) add(kind.key) else remove(kind.key) }
                        val allow = if (now && !allowed && m.isOwner) NotifyKind.keys.filter { (m.notifyAllowed ?: emptyList()).contains(it) || it == kind.key } else null
                        run { a.setNotify(m.id, allowed = allow, wanted = NotifyKind.keys.filter(wanted::contains)) }
                    }
                }
                Text(L.t("Gilt für dieses Rudel. Ob Mitteilungen überhaupt erscheinen, legst du außerdem in den Einstellungen deines Telefons fest."), fontSize = 13.sp, color = p.ink3)
            } else if (a.isOwner) {
                Text(L.t("Darf Mitteilungen bekommen bei"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                NotifyKind.entries.forEach { kind ->
                    val on = (m.notifyAllowed ?: emptyList()).contains(kind.key)
                    KindRow(kind.title, kind.detail, on, !working) { now ->
                        val set = (m.notifyAllowed ?: emptyList()).toMutableSet().apply { if (now) add(kind.key) else remove(kind.key) }
                        run { a.setNotify(m.id, allowed = NotifyKind.keys.filter(set::contains)) }
                    }
                }
                val gets = m.notifies.map { it.title }
                Text(if (gets.isEmpty()) L.t("%1\$s bekommt gerade keine Mitteilungen. Einschalten kann %1\$s sie selbst.", m.name)
                    else L.t("%1\$s bekommt gerade: %2\$s. Was davon, entscheidet %1\$s selbst.", m.name, gets.joinToString(", ")), fontSize = 13.sp, color = p.ink3)
            }
            // Nur Besitzer:innen, nur andere: Sich selbst nimmt man mit „Rudel verlassen“ heraus.
            if (a.isOwner && !isMe) TextLink(L.t("Aus dem Rudel entfernen"), enabled = !working, danger = true) { confirmRemove = true }
            message?.let { Text(it, fontSize = 14.sp, color = p.danger) }
            ConfirmButton(L.t("Fertig"), Modifier.align(Alignment.End)) { wache.schliessen() }
        }
    }
    if (confirmRemove) ConfirmDialog(L.t("%1\$s aus dem Rudel entfernen?", m.name),
        L.t("%1\$s kommt sofort nicht mehr an die gemeinsamen Daten und bekommt keine Änderungen mehr. Was schon auf dem Telefon von %1\$s liegt, bleibt dort.", m.name),
        L.t("Entfernen"), { confirmRemove = false }) { run { a.remove(m.id); onDismiss() } }
    if (confirmOwner) ConfirmDialog(L.t("%1\$s als Besitzer:in eintragen?", m.name),
        L.t("%1\$s kann dann andere einladen und entfernen, Rollen vergeben, den Notfallpass ändern und Hundefreundschaften schließen. Ein Betreuungszeitraum fällt dabei weg.", m.name),
        L.t("Als Besitzer:in eintragen"), { confirmOwner = false }, danger = false) { run { a.setRole("owner", m.id) } }
}

@Composable
private fun KindRow(title: String, detail: String, on: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit) {
    val p = LocalPalette.current
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(p.surface)
        .toggleable(on, enabled = enabled, role = androidx.compose.ui.semantics.Role.Switch, onValueChange = onChange).padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, color = if (enabled) p.ink else p.ink3, fontWeight = FontWeight.SemiBold)
            Text(detail, fontSize = 13.sp, color = p.ink2)
        }
        Spacer(Modifier.width(10.dp))
        Switch(on, null, enabled = enabled, colors = SwitchDefaults.colors(checkedTrackColor = p.accent, checkedThumbColor = p.surface, checkedBorderColor = p.accent))
    }
}
