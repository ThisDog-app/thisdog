package app.thisdog.ui

import app.thisdog.i18n.L
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.Account
import app.thisdog.data.DogStore
import app.thisdog.data.Graph
import app.thisdog.model.Avatar
import kotlinx.coroutines.launch

/**
 * Mit mehreren Hunden (eigene, als Hundesitter:in): eine Reihe zum Umschalten (wie DogSwitcher.swift). Der gewählte Hund
 * ist der Hund der Start- und Hundeseite; Kalender und Runden zeigen ohnehin alle. Mit einem Hund unsichtbar.
 */
@Composable
fun DogSwitcher(modifier: Modifier = Modifier) {
    val dogs = Graph.dogs
    if (!dogs.hasSeveral) return
    val p = LocalPalette.current
    // Eigene Hunde zuerst, dann die betreuten – dazwischen ein schmaler Strich.
    val list = dogs.ordered
    val firstSitter = list.indexOfFirst { isSitter(it) }
    Row(modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        list.forEachIndexed { i, s ->
            if (i == firstSitter && i > 0) Box(Modifier.padding(horizontal = 4.dp).width(1.dp).height(26.dp).background(p.ink3.copy(alpha = .5f)))
            val chosen = s === dogs.active
            val name = dogs.name(s)
            val sitter = isSitter(s)
            Row(Modifier.clip(RoundedCornerShape(50)).background(if (chosen) p.ink else p.line)
                .clickable(role = Role.Tab) { dogs.activate(s) }
                .semantics(mergeDescendants = true) { selected = chosen; contentDescription = if (sitter) L.t("%1\$s, als Hundesitter:in", name) else name }
                .padding(start = 4.dp, end = 14.dp, top = 4.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                AvatarView(s.avatars.firstOrNull { it.id == Avatar.DOG }?.jpeg, name, 28.dp, isDog = true)
                Column {
                    Text(name, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, color = if (chosen) p.paper else p.ink, maxLines = 1)
                    if (sitter) Text(L.t("Hundesitter:in"), fontSize = 11.sp, color = (if (chosen) p.paper else p.ink).copy(alpha = .75f), maxLines = 1)
                }
            }
        }
    }
}

private fun isSitter(s: DogStore): Boolean = Graph.account.isSitter(s)

/**
 * Ein Hund auf diesem Gerät könnte derselbe sein wie einer aus einem Rudel. Die App fragt, statt zu raten:
 * Zusammenführen bringt Termine, Runden und Einträge ins Rudel; sonst bleiben es zwei Hunde mit getrennten Daten.
 */
@Composable
fun SameDogDialog(q: Account.SameDogQuestion) {
    val p = LocalPalette.current
    val dogs = Graph.dogs
    val scope = rememberCoroutineScope()
    var working by remember { mutableStateOf(false) }
    val here = dogs.name(q.candidate)
    val answer = { target: DogStore? -> working = true; scope.launch { Graph.account.answerSameDog(q, target) }; Unit }
    AppDialog(onDismissRequest = {},
        title = {
            Text(if (q.targets.size == 1) L.t("Ist %1\$s derselbe Hund wie %2\$s?", here, dogs.name(q.targets[0])) else L.t("Ist %1\$s einer dieser Hunde?", here),
                fontFamily = Display, fontSize = 24.sp, color = p.ink)
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(L.t("%1\$s steht bisher nur auf diesem Telefon. Ist es derselbe Hund, kommen seine Termine, Runden und Einträge ins Rudel. Sonst bleiben es zwei Hunde, deren Daten getrennt bleiben – im Kalender und bei den Runden stehen trotzdem beide.", here),
                    fontSize = 15.sp, color = p.ink2)
            }
        }) {
        q.targets.forEach { t ->
            DialogConfirm(if (q.targets.size == 1) L.t("Ja, derselbe Hund") else L.t("Ja, das ist %1\$s", dogs.name(t)), enabled = !working) { answer(t) }
        }
        QuietButton(L.t("Nein, zwei verschiedene Hunde"), Modifier.fillMaxWidth(), enabled = !working) { answer(null) }
    }
}

/**
 * Bevor eine Einladung eingelöst wird: Wer lädt ein, als was, für welchen Zeitraum? Erst „Beitreten“ tritt bei und
 * nimmt den Schlüssel des Rudels an – ein untergeschobener Link teilt so nichts unbemerkt.
 */
@Composable
fun InviteQuestionDialog(q: Account.InviteQuestion) {
    val p = LocalPalette.current
    val v = q.preview
    val role = if (v?.role == "sitter") L.t("Hundesitter:in") else L.t("Besitzer:in")
    val span = v?.let { listOfNotNull(readableDay(it.from ?: "")?.let { d -> L.t("ab %1\$s", d) }, readableDay(it.until ?: "")?.let { d -> L.t("bis %1\$s", d) }) }.orEmpty()
    AppDialog(onDismissRequest = { Graph.account.declineQuestion() },
        title = { Text(L.t("Einladung ins Rudel"), fontFamily = Display, fontSize = 24.sp, color = p.ink) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(when {
                    v?.invitedBy?.isNotBlank() == true -> L.t("%1\$s lädt dich als %2\$s ein.", v.invitedBy, role)
                    v != null -> L.t("Du wirst als %1\$s eingeladen.", role)
                    else -> L.t("Jemand lädt dich in ein Rudel ein.")
                }, fontSize = 17.sp, color = p.ink)
                if (span.isNotEmpty()) Text(L.t("Betreuung %1\$s.", span.joinToString(" ")), fontSize = 15.sp, color = p.ink2)
                if (v != null && v.members > 0) Text(if (v.members == 1) L.t("Im Rudel ist bisher eine Person.") else L.t("Im Rudel sind bisher %1\$s Personen.", v.members), fontSize = 15.sp, color = p.ink2)
                Text(L.t("Im Rudel seht ihr dieselben Termine und Einträge. Tritt nur bei, wenn du die Person kennst."), fontSize = 15.sp, color = p.ink2)
            }
        },
    ) {
        DialogConfirm(L.t("Beitreten")) { Graph.account.acceptQuestion() }
        DialogCancel { Graph.account.declineQuestion() }
    }
}
