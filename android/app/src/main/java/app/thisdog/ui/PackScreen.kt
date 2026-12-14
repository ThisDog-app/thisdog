package app.thisdog.ui

import app.thisdog.i18n.L
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import androidx.browser.customtabs.CustomTabsIntent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.thisdog.data.Account
import app.thisdog.data.Emergency
import app.thisdog.data.EmergencySnapshot
import app.thisdog.data.EmergencyStatus
import app.thisdog.data.Graph
import app.thisdog.model.Avatar
import app.thisdog.model.PackMembers
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import kotlinx.coroutines.launch

fun openPage(context: android.content.Context, url: String) = CustomTabsIntent.Builder().build().launchUrl(context, Uri.parse(url))

fun share(context: android.content.Context, text: String, subject: String) =
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text).putExtra(Intent.EXTRA_SUBJECT, subject), null))

@Composable
fun LegalLinks() {
    val p = LocalPalette.current; val c = LocalContext.current
    Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
        Text(L.t("Datenschutz"), fontSize = 13.sp, color = p.ink2, modifier = Modifier.heightIn(min = 48.dp).clickable(role = androidx.compose.ui.semantics.Role.Button) { openPage(c, "https://thisdog.app/datenschutz") }.wrapContentHeight())
        Text(L.t("Impressum"), fontSize = 13.sp, color = p.ink2, modifier = Modifier.heightIn(min = 48.dp).clickable(role = androidx.compose.ui.semantics.Role.Button) { openPage(c, "https://thisdog.app/impressum") }.wrapContentHeight())
    }
}

/** Einstellungen: Konto, Support, Datenschutz und Impressum (wie SettingsScreen.swift). */
@Composable
fun SettingsScreen(onDismiss: () -> Unit) {
    val p = LocalPalette.current; val a = Graph.account; val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf<String?>(null) }
    var confirmDelete by remember { mutableStateOf(false) }
    var confirmSignOut by remember { mutableStateOf(false) }
    androidx.compose.ui.window.Dialog(onDismiss, androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        DialogBars()
        Column(Modifier.fillMaxSize().background(p.paper).windowInsetsPadding(WindowInsets.safeDrawing)) {
            Box(Modifier.align(Alignment.End).padding(horizontal = 20.dp)) { SymbolButton(Sym.CLOSE, L.t("Schließen"), outlined = false, onClick = onDismiss) }
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp).padding(bottom = 24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Column(Modifier.widthIn(max = 560.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(28.dp)) {
                    Text(L.t("Einstellungen"), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 44.sp, color = p.ink)
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Title(L.t("Konto"), 20.sp)
                        when (val s = a.state) {
                            Account.State.Unknown -> CircularProgressIndicator(color = p.accentText, modifier = Modifier.semantics { contentDescription = L.t("Lädt") })
                            is Account.State.SignedIn -> Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(p.surface).padding(14.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    if (s.email != null) {
                                        Text(L.t("Angemeldet als"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                                        androidx.compose.foundation.text.selection.SelectionContainer { Text(s.email, color = p.ink) }
                                    } else Text(L.t("Angemeldet auf diesem Telefon"), color = p.ink)
                                }
                                // Ohne Adresse käme man nach dem Abmelden nie wieder hinein: Dann gibt es nur „E-Mail hinzufügen“.
                                if (s.email == null) Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Title(L.t("E-Mail hinzufügen (freiwillig)"), 17.sp)
                                    SignInForm(L.t("Damit kommst du auch von einem neuen Telefon wieder an dein Konto."))
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                                    if (s.email != null) QuietButton(L.t("Abmelden")) { confirmSignOut = true }
                                    TextLink(L.t("Konto löschen"), danger = true) { confirmDelete = true }
                                }
                            }
                            else -> SignInForm(L.t("Mit einem Konto gleicht ThisDog mit dem Rudel ab, und du kannst Orte bewerten und Fotos hochladen."))
                        }
                        message?.let { Text(it, fontSize = 15.sp, color = p.danger) }
                    }
                    WhatsNewSection()
                    HelpSection()
                    LegalLinks()
                }
            }
        }
        if (confirmSignOut) ConfirmDialog(L.t("Abmelden?"),
            L.t("Dieses Telefon gleicht dann nicht mehr mit dem Rudel ab. Was hier liegt, bleibt. Wieder hinein kommst du mit einem Code an %1\$s.", (a.state as? Account.State.SignedIn)?.email ?: ""),
            L.t("Abmelden"), { confirmSignOut = false }) { scope.launch { a.signOut() } }
        if (confirmDelete) {
            // Bin ich irgendwo allein Besitzer:in, darf ich das Rudel vorher übertragen – sonst bleibt es ohne Besitzer:innen.
            val last = a.lastOwnerPacks()
            TransferDialog(
                title = L.t("Konto löschen?"),
                text = L.t("Deine E-Mail-Adresse und deine Anmeldungen verschwinden vom Server, ebenso Rudel, in denen sonst niemand ist, mit allen Daten, Notfallpass und Freundschaften. Die anderen in einem gemeinsamen Rudel behalten die gemeinsamen Daten. Auf diesem Gerät bleibt alles."),
                action = L.t("Konto löschen"), packs = last, onDismiss = { confirmDelete = false }) { transfer ->
                confirmDelete = false; message = null
                scope.launch { try { a.deleteAccount(transfer) } catch (e: Exception) { message = Account.message(e) } }
            }
        }
    }
}

/**
 * Das Rudel: Mitglieder, einladen (QR-Code oder Link), Einladung scannen, eigener Name, verlassen (wie PackScreen.swift).
 * Ein Konto braucht es dafür nicht vorher: Einladen oder Beitreten legt eins für dieses Telefon an.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PackScreen(parent: String? = null, onDismiss: () -> Unit) {
    val p = LocalPalette.current; val a = Graph.account; val scope = rememberCoroutineScope(); val context = LocalContext.current
    var email by remember { mutableStateOf("") }; var code by remember { mutableStateOf("") }
    var message by remember { mutableStateOf<String?>(null) }; var working by remember { mutableStateOf(false) }
    var confirmLeave by remember { mutableStateOf(false) }
    var confirmRevoke by remember { mutableStateOf(false) }
    var removeOlder by remember { mutableStateOf<app.thisdog.data.Member?>(null) }
    fun run(work: suspend () -> Unit) { working = true; message = null; scope.launch { try { work() } catch (e: Exception) { message = Account.message(e) }; working = false } }

    var recoveryInput by remember { mutableStateOf("") }; var recovery by remember { mutableStateOf<String?>(null) }
    val saved = remember { context.getSharedPreferences("start", android.content.Context.MODE_PRIVATE) }
    var recoverySaved by remember(a.currentPack?.id) { mutableStateOf(saved.getBoolean("schluessel-${a.currentPack?.id}", false)) }
    fun markSaved() { saved.edit().putBoolean("schluessel-${a.currentPack?.id}", true).apply(); recoverySaved = true }
    /** Prüft den eingegebenen Wiederherstellungsschlüssel und stellt die Daten wieder her. `false` mit Hinweis, wenn er nicht passt. */
    suspend fun restore(): Boolean {
        if (working) return false
        working = true; message = null
        return try { a.restore(recoveryInput); recoveryInput = ""; markSaved(); true }
        catch (e: Exception) { message = Account.message(e); false }
        finally { working = false }
    }
    // Ein halb eingetippter Schlüssel geht nicht still verloren: Schließen und Mitteilungen fragen erst.
    // „Sichern“ heißt hier: prüfen und wiederherstellen; klappt das nicht, bleibt alles offen.
    val wache = EntwurfWache(a.keyMissing && recoveryInput.isNotBlank(), EntwurfText.schluessel,
        sichern = { restore().also { if (it) onDismiss() } }, verwerfen = onDismiss)
    var inviteUrl by remember { mutableStateOf<String?>(null) }
    var inviteRole by remember { mutableStateOf("sitter") }
    var choosesRole by remember { mutableStateOf(false) }
    var shownMember by remember { mutableStateOf<Int?>(null) }
    var withEmail by remember { mutableStateOf(false) }
    val scan = rememberInviteScanner({ link -> if (!a.open(link)) message = L.t("Das ist keine Einladung von ThisDog.") }, { message = it })
    // Erst fragen, als was jemand dazukommt; dann die Einladung mit dieser Rolle.
    val invite: () -> Unit = { choosesRole = true }
    var asksPeriod by remember { mutableStateOf(false) }
    fun makeInvite(role: String, from: String? = null, until: String? = null) {
        choosesRole = false; asksPeriod = false; inviteRole = role
        run {
            a.ensureOwnPack()
            val inv = a.invite(role, from, until)
            inviteUrl = inv.url
            // Gemerkt, damit der Link wieder da ist, solange er gilt: die Adresse hier, das Geheimnis hinter dem „#“
            // im Schlüsselspeicher – es öffnet den Rudel-Schlüssel und gehört nicht in die einfachen Einstellungen.
            a.currentPack?.id?.let { pack ->
                a.rememberInvite(inv.secret)
                saved.edit().putInt("einladung-rudel", pack).putString("einladung-link", inv.url.substringBefore('#'))
                    .putString("einladung-rolle", role).putLong("einladung-bis", inv.expiresAt.toLong()).apply()
            }
        }
    }
    fun forgetInvite() { inviteUrl = null; a.rememberInvite(null); saved.edit().remove("einladung-link").apply() }
    /** Nach „Einladungslinks ungültig machen“: Der gemerkte Link gilt nicht mehr, also ganz vergessen. */
    fun forgetSavedInvite() {
        inviteUrl = null
        a.rememberInvite(null)
        saved.edit().remove("einladung-rudel").remove("einladung-link").remove("einladung-rolle").remove("einladung-bis").apply()
    }
    // Die Einladung von vorhin ist wieder da, solange sie noch mindestens eine Stunde gilt.
    LaunchedEffect(a.currentPack?.id) {
        // Ein anderer Hund, ein anderes Rudel: Die Einladung des vorigen gilt hier nicht.
        inviteUrl = null
        val pack = a.currentPack?.id ?: return@LaunchedEffect
        val link = saved.getString("einladung-link", null) ?: return@LaunchedEffect
        if (inviteUrl != null || !a.isOwner || saved.getInt("einladung-rudel", -1) != pack) return@LaunchedEffect
        if (saved.getLong("einladung-bis", 0) - System.currentTimeMillis() < 3_600_000) return@LaunchedEffect
        a.savedInvite(link, pack)?.let { inviteUrl = it; inviteRole = saved.getString("einladung-rolle", "sitter") ?: "sitter" }
    }
    @Composable fun InviteButton() = AccentButton(L.t("Rudelmitglied einladen"), Modifier.fillMaxWidth(), enabled = !working, icon = Sym.PERSON_ADD, onClick = invite)
    @Composable fun ScanButton() = SecondaryButton(L.t("Einladung scannen"), Modifier.fillMaxWidth(), enabled = !working && !a.joining, icon = Sym.CAMERA, onClick = scan)
    // „Zurück zu …“ nennt, woher man kam (Heute, Gassi), nicht immer den Hund.
    OwnView(parent ?: Graph.store.profile.name.ifEmpty { "ThisDog" }, L.t("Rudel"), { wache.schliessen() }, left = {
        Text(L.t("Rudel"), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 44.sp, color = p.ink)
        // Mit mehreren Hunden hat jeder sein Rudel: Hier wird das des gewählten verwaltet.
        DogSwitcher()
        when (a.state) {
            Account.State.Unknown -> CircularProgressIndicator(Modifier.semantics { contentDescription = L.t("Lädt") }, color = p.accentText)
            is Account.State.SignedIn -> a.currentPack?.let { pack ->
                        // Derselbe Mensch zweimal im Rudel (altes Telefon, Neuinstallation): Besitzer:innen können das alte Konto
                        // gleich hier herausnehmen, statt es in der Liste zu suchen.
                        if (a.isOwner) PackMembers.duplicates(pack.members, a.me).forEach { d ->
                            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text(L.t("%1\$s steht zweimal im Rudel. Das ältere Konto war %2\$s. Meist ist das ein altes Telefon oder eine Neuinstallation.", d.newer.name, PackMembers.lastSeenText(d.older.lastSeenAt)), fontSize = 15.sp, color = p.ink)
                                TextLink(L.t("Älteres Konto entfernen"), enabled = !working, danger = true) { removeOlder = d.older }
                            }
                        }
                        Column {
                            pack.members.forEach { m ->
                                // Antippen: Rolle und Mitteilungen. Das eigene Mitglied immer, andere nur als Besitzer:in.
                                val opens = m.id == a.me || a.isOwner
                                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).clickable(enabled = opens) { shownMember = m.id }.padding(vertical = 10.dp),
                                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                    if (m.id == a.me) AvatarPicker(Avatar.member(m.id), m.name, 46.dp, false, L.t("Dein Bild im Rudel"))
                                    else AvatarView(Graph.store.avatars.firstOrNull { it.id == Avatar.member(m.id) }?.jpeg, m.name, 46.dp)
                                    Column(Modifier.weight(1f)) {
                                        Text(m.name, fontWeight = FontWeight.SemiBold, color = p.ink); Text(memberLine(m, a.me), fontSize = 14.sp, color = p.ink2)
                                        // Bei anderen: Ein verwaistes Konto (altes Telefon) fällt so auf. Bei einem selbst wäre es immer „gerade“.
                                        if (m.id != a.me) Text(PackMembers.lastSeenText(m.lastSeenAt), fontSize = 12.sp, color = p.ink3)
                                    }
                                    if (opens) {
                                        if (m.notifies.isEmpty()) Text(L.t("keine Mitteilungen"), fontSize = 12.sp, color = p.ink3)
                                        Text("›", fontSize = 22.sp, color = p.ink3)
                                    }
                                }
                            }
                        }
                Text(when { a.syncing -> L.t("Wird abgeglichen …"); a.lastError != null -> a.lastError!!; a.lastSync != null -> L.t("Abgeglichen"); else -> L.t("Noch nicht abgeglichen") }, fontSize = 13.sp, color = p.ink3)
                if (pack.ownerless) Text(L.t("Dieses Rudel hat keine Besitzer:innen mehr. Niemand kann einladen oder Rollen ändern; Hundesitter:innen behalten den Zugang bis zum Ende ihres Zeitraums."), fontSize = 14.sp, color = p.ink2)
            } ?: a.startsOn()?.let { day ->
                Text(Account.startMessage(day.iso), color = p.ink2)
            }
            else -> Text(L.t("Im Rudel habt ihr dieselben Termine und Gesundheitsdaten. Was einer einträgt, haben alle."), color = p.ink2)
        }
    }, right = {
        when (val s = a.state) {
            is Account.State.SignedIn -> {
                if (a.keyMissing) Column(Modifier.clip(RoundedCornerShape(18.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) { LineIcon(Sym.KEY, p.ink, 22.dp); Text(L.t("Schlüssel fehlt"), fontWeight = FontWeight.SemiBold, color = p.ink) }
                    Text(L.t("Die Daten des Rudels sind verschlüsselt, und der Schlüssel liegt nur auf euren Geräten. Tippe auf einem Gerät, das schon dabei ist, auf „Rudelmitglied einladen“ und öffne den Link hier, oder gib euren Wiederherstellungsschlüssel ein."), fontSize = 14.sp, color = p.ink2)
                    OutlinedTextField(recoveryInput, { recoveryInput = it }, label = { Text(L.t("Wiederherstellungsschlüssel")) }, modifier = Modifier.fillMaxWidth(), textStyle = androidx.compose.ui.text.TextStyle(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace))
                    ConfirmButton(L.t("Daten wiederherstellen"), Modifier.fillMaxWidth(), enabled = !working && recoveryInput.isNotBlank()) { scope.launch { restore() } }
                }
                if (a.joining) JoiningNote()
                a.currentPack?.let { pack ->
                        val mine = pack.members.firstOrNull { it.id == a.me }?.name ?: ""
                        var name by remember(pack.id) { mutableStateOf(if (mine == "Rudelmitglied") "" else mine) }
                        // Beim Schließen sichern, nicht nur mit „Sichern“: Wer tippt und geht, hat seinen Namen trotzdem.
                        val latest by rememberUpdatedState(name)
                        DisposableEffect(pack.id) { onDispose { a.saveNameLater(latest) } }
                        // Frisch dazugekommen: Erst der Name, damit die anderen sehen, wer unterwegs war.
                        if (mine == "Rudelmitglied") Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Title(L.t("Wie heißt du?"), 22.sp)
                            Text(L.t("Damit die anderen sehen, wer mit %1\$s unterwegs war.", Graph.store.profile.name.ifEmpty { L.t("dem Hund") }), fontSize = 15.sp, color = p.ink2)
                            OutlinedTextField(name, { name = it }, label = { Text(L.t("Dein Name")) }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                                keyboardOptions = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Words, imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                                keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { scope.launch { a.setName(name) } }))
                            ConfirmButton(L.t("Sichern"), Modifier.fillMaxWidth(), enabled = name.isNotBlank()) { scope.launch { a.setName(name) } }
                        }
                        when {
                            inviteUrl != null -> InviteCard(inviteUrl!!, inviteRole) { forgetInvite() }
                            a.isOwner -> InviteButton()
                            else -> Text(L.t("Neue Mitglieder laden die Besitzer:innen ein."), fontSize = 15.sp, color = p.ink2)
                        }
                        // Ein Link ging an die falsche Person oder liegt noch irgendwo herum: alle offenen auf einmal sperren.
                        if (a.isOwner && pack.openInvites > 0) TextLink(L.t("Einladungslinks ungültig machen"), enabled = !working, danger = true) { confirmRevoke = true }
                        if (a.isOwner) SitterScopeSection(pack.limitsSitters, !working) { scope -> run { a.setScope(scope) } }
                        if (mine != "Rudelmitglied") OutlinedTextField(name, { name = it }, label = { Text(L.t("Dein Name im Rudel")) }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                            trailingIcon = { if (name.trim() != mine) TextLink(L.t("Sichern"), Modifier.padding(end = 12.dp), fontSize = 16.sp) { scope.launch { a.setName(name) } } })
                    a.recoveryCode()?.let { code ->
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(L.t("Falls alle Telefone weg sind"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = p.ink2)
                            Text(if (recoverySaved) L.t("Du hast den Wiederherstellungsschlüssel schon gesichert.") else L.t("Sichere den Wiederherstellungsschlüssel. Ohne ihn sind die Daten deines Hundes dann verloren, auch wir kommen nicht heran."), fontSize = 15.sp, color = if (recoverySaved) p.ink2 else p.ink)
                            TextLink(if (recoverySaved) L.t("Noch einmal ansehen") else L.t("Schlüssel sichern")) { recovery = code }
                        }
                    }
                }
                TextLink(L.t("Einladung für einen weiteren Hund scannen"), enabled = !a.joining, icon = Sym.CAMERA, onClick = scan)
                if ((a.currentPack?.members?.size ?: 0) > 1) TextLink(L.t("Rudel verlassen"), danger = true) { confirmLeave = true }
            }
            Account.State.Unknown -> {}
            else -> {
                // Kein Formular vorweg: Einladen oder Beitreten legt das Konto für dieses Telefon selbst an.
                if (a.joining) JoiningNote()
                InviteButton()
                ScanButton()
                Text(L.t("Oder öffne den Einladungslink, den du bekommen hast."), fontSize = 14.sp, color = p.ink2)
                if (withEmail || a.state is Account.State.LinkSent) SignInForm(L.t("Schon ein Konto mit E-Mail, etwa von einem anderen Telefon? Du bekommst einen Code, ein Passwort brauchst du nicht."))
                else TextLink(L.t("Mit E-Mail anmelden")) { withEmail = true }
            }
        }
            (message ?: a.joinMessage)?.let { Text(it, fontSize = 14.sp, color = p.danger) }
    })
    recovery?.let { code -> RecoveryDialog(code, onSaved = { markSaved() }) { recovery = null } }
    // Hundesitter:in: auf Wunsch mit Zeitraum, danach ist die Person von selbst wieder draußen.
    if (choosesRole) RoleChoiceDialog({ choosesRole = false }) { if (it == "sitter") { choosesRole = false; asksPeriod = true } else makeInvite(it) }
    if (asksPeriod) SitterPeriodDialog({ asksPeriod = false }) { from, until -> makeInvite("sitter", from, until) }
    shownMember?.let { id -> MemberDialog(id) { shownMember = null } }
    removeOlder?.let { m ->
        ConfirmDialog(L.t("Älteres Konto entfernen?"), L.t("%1\$s (%2\$s) wird aus dem Rudel genommen. Seine Einträge bleiben.", m.name, PackMembers.lastSeenText(m.lastSeenAt)),
            L.t("Entfernen"), { removeOlder = null }) { run { a.remove(m.id) } }
    }
    if (confirmRevoke) ConfirmDialog(L.t("Einladungslinks ungültig machen?"),
        L.t("Alle Einladungen, die noch nicht benutzt wurden, funktionieren dann nicht mehr – auch verschickte Links und QR-Codes. Wer schon im Rudel ist, bleibt."),
        L.t("Ungültig machen"), { confirmRevoke = false }) { run { a.revokeInvites(); forgetSavedInvite() } }
    if (confirmLeave) TransferDialog(L.t("Rudel verlassen?"),
        if (Graph.dogs.hasSeveral) L.t("%1\$s verschwindet mit Terminen und Runden von diesem Gerät. Die anderen im Rudel behalten alles.", Graph.dogs.name(Graph.store)) else L.t("Die gemeinsamen Termine verschwinden von diesem Gerät. Die anderen behalten sie."),
        L.t("Verlassen"), listOfNotNull(a.currentPack?.takeIf { a.isLastOwner() }), { confirmLeave = false }) { transfer ->
        confirmLeave = false; run { a.leave(transfer.values.firstOrNull()) }
    }
}

/**
 * Rückfrage vor „Rudel verlassen“ und „Konto löschen“. Bin ich in einem Rudel allein Besitzer:in (`packs`), kann ich es
 * hier an ein anderes Mitglied übertragen – das wird dann Besitzer:in. Ohne Übertragen bleibt das Rudel ohne Besitzer:innen.
 */
@Composable
fun TransferDialog(title: String, text: String, action: String, packs: List<app.thisdog.data.Pack>, onDismiss: () -> Unit, onConfirm: (Map<Int, Int>) -> Unit) {
    val p = LocalPalette.current; val a = Graph.account
    // Vorgewählt: das erste andere Mitglied – Übertragen ist meist gewollt, „Nicht übertragen“ bleibt eine Wahl.
    val chosen = remember { mutableStateMapOf<Int, Int?>().apply { packs.forEach { pack -> put(pack.id, pack.members.firstOrNull { it.id != a.me }?.id) } } }
    AppDialog(onDismiss, title = { Text(title) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(text, color = p.ink2)
            packs.forEach { pack ->
                val dog = (Graph.dogs.store(pack.id) ?: Graph.store.takeIf { pack.id == a.currentPack?.id })?.let { Graph.dogs.name(it) } ?: L.t("dem Hund")
                Text(L.t("Nur du bist Besitzer:in im Rudel von %1\$s. Übertrag es an jemanden – sonst kann dort niemand mehr einladen oder Rollen ändern. Hundesitter:innen behalten den Zugang bis zum Ende ihres Zeitraums.", dog),
                    fontSize = 15.sp, color = p.ink)
                pack.members.filter { it.id != a.me }.forEach { m ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
                        .selectable(chosen[pack.id] == m.id, role = androidx.compose.ui.semantics.Role.RadioButton) { chosen[pack.id] = m.id }.padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        RadioButton(chosen[pack.id] == m.id, null, colors = RadioButtonDefaults.colors(selectedColor = p.accentText))
                        Text(L.t("%1\$s wird Besitzer:in", m.name), color = p.ink)
                    }
                }
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
                    .selectable(chosen[pack.id] == null, role = androidx.compose.ui.semantics.Role.RadioButton) { chosen[pack.id] = null }.padding(horizontal = 4.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    RadioButton(chosen[pack.id] == null, null, colors = RadioButtonDefaults.colors(selectedColor = p.accentText))
                    Text(L.t("Nicht übertragen"), color = p.ink)
                }
            }
        }
    }) {
        DialogConfirm(action, danger = true) { onConfirm(chosen.entries.mapNotNull { (pack, m) -> m?.let { pack to it } }.toMap()) }
        DialogCancel(onClick = onDismiss)
    }
}

/** Während eine Einladung eingelöst wird. */
@Composable
fun JoiningNote() {
    val p = LocalPalette.current
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        CircularProgressIndicator(Modifier.size(22.dp), color = p.accentText, strokeWidth = 2.5.dp)
        Text(L.t("Du kommst ins Rudel …"), color = p.ink)
    }
}

/** `correction`: Einladungen mit Zeichen in der Mitte brauchen „Q“ (bis 25 % ersetzbar), siehe BrandedQr. */
fun qrBitmap(text: String, size: Int = 600, correction: ErrorCorrectionLevel = ErrorCorrectionLevel.L): Bitmap {
    val m = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, size, size,
        mapOf(com.google.zxing.EncodeHintType.MARGIN to 1, com.google.zxing.EncodeHintType.ERROR_CORRECTION to correction))
    return Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888).apply { for (x in 0 until size) for (y in 0 until size) setPixel(x, y, if (m[x, y]) 0xFF000000.toInt() else 0xFFFFFFFF.toInt()) }
}

/** Der Notfallpass: der QR-Code zuerst, dann was Finder:innen sehen (wie EmergencyPassScreen.swift). */
@Composable
fun EmergencyScreen(onDismiss: () -> Unit, onSignIn: () -> Unit, demo: Boolean = false, parent: String? = null) {
    val p = LocalPalette.current; val scope = rememberCoroutineScope(); val context = LocalContext.current
    val e = remember { Emergency(Graph.account, context.getSharedPreferences("notfallpass", android.content.Context.MODE_PRIVATE)) }
    var status by remember { mutableStateOf<EmergencyStatus?>(if (demo) EmergencyStatus(true, "https://thisdog.app/notfall/Beispiel4Dv25Q20hzybK", views = 0) else null) }
    var message by remember { mutableStateOf<String?>(null) }; var confirm by remember { mutableStateOf(false) }
    val signedIn = demo || Graph.account.signedIn
    // Hundesitter:innen dürfen den Pass nicht ändern, freigeben oder sperren – nur melden, dass der Hund vermisst wird.
    val owner = demo || Graph.account.isOwner
    val s = EmergencySnapshot.from(Graph.store)
    LaunchedEffect(Unit) { if (!demo && signedIn) status = runCatching { e.status() }.getOrElse { message = L.t("Der Stand des Passes ließ sich nicht laden. Prüf die Verbindung."); EmergencyStatus(false) } }
    // Direkt bearbeiten: Änderungen werden kurz nach dem letzten Tippen gesichert.
    // `base`: der Stand, von dem `draft` ausging. Gesichert wird nur, was hier geändert wurde – sonst schriebe ein offener
    // Pass einen veralteten Namen zurück, wenn inzwischen das Profil des Rudels angekommen ist.
    var draft by remember { mutableStateOf(Graph.store.profile) }
    var base by remember { mutableStateOf(Graph.store.profile) }
    fun saveDraft() {
        val merged = Graph.store.profile.applying(draft, base)
        if (merged != Graph.store.profile) Graph.store.save(merged)
        base = merged; draft = merged
    }
    // Kommt ein neuer Stand an und hier wurde nichts geändert, zeigt der Pass ihn.
    val current = Graph.store.profile
    LaunchedEffect(current) { if (draft == base) { draft = current; base = current } }
    LaunchedEffect(draft) { kotlinx.coroutines.delay(700); if (draft != base) saveDraft() }
    androidx.compose.runtime.DisposableEffect(Unit) { onDispose { if (draft != base) saveDraft() } }
    var reportsLost by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    // Entlaufen und wieder da: sofort sichern und die Seite neu veröffentlichen (bei Bedarf mit neuem Konto).
    val republish: () -> Unit = {
        scope.launch {
            working = true
            runCatching { if (!Graph.account.signedIn) Graph.account.ensureOwnPack(); status = e.publish() }.onFailure { message = Account.message(it) }
            working = false
        }
    }
    OwnView(parent ?: Graph.store.profile.name.ifEmpty { "ThisDog" }, L.t("Notfallpass"), onDismiss, rightFirst = true, left = {
            // Vorschau: Das Wichtigste auf dieser Seite ist der QR-Code in der anderen Spalte.
            Text(L.t("Ich heiße %1\$s.", s.name), fontFamily = Display, fontWeight = FontWeight.Bold, fontSize = 40.sp, lineHeight = 44.sp, color = p.ink)
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Title(L.t("So sehen es Finder:innen"), 20.sp)
                if (s.ownerPhone.isNotEmpty()) Text("${if (s.ownerName.isEmpty()) L.t("Anrufen") else L.t("%1\$s anrufen", s.ownerName)}  ${s.ownerPhone}", color = p.onAccent, fontWeight = FontWeight.SemiBold,
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(50)).background(p.accent).padding(vertical = 15.dp))
                if (s.important.isNotEmpty() || s.meds.isNotEmpty()) Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(p.health.copy(alpha = .12f)).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (s.important.isNotEmpty()) Finder(L.t("Wichtig"), s.important, true); if (s.meds.isNotEmpty()) Finder(L.t("Medikamente"), s.meds, true)
                }
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Finder(L.t("Chipnummer"), s.chip.ifEmpty { L.t("nicht eingetragen") }); Finder(L.t("Tierarztpraxis"), listOf(s.vetName, s.vetPhone).filter(String::isNotEmpty).joinToString("\n").ifEmpty { L.t("nicht eingetragen") })
                }
            }
    }, right = {
            val st = status
            LostSection(draft, st?.url?.takeIf { st.active }, working, onReport = { reportsLost = true },
                onShare = { st?.url?.let { share(context, app.thisdog.model.LostDog.flyer(EmergencySnapshot.from(Graph.store), it), L.t("%1\$s wird vermisst", draft.name)) } },
                onFound = { draft = draft.copy(lostSince = "", lostWhere = "", lostNote = ""); saveDraft(); republish() })
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(24.dp)).background(p.surface).padding(18.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                when {
                    !signedIn -> {
                        Text(L.t("Damit Finder:innen die Seite öffnen können, liegt sie auf thisdog.app. Dafür legt ThisDog ein Konto für dieses Telefon an, ohne E-Mail und ohne Passwort."), fontSize = 15.sp, color = p.ink2)
                        ConfirmButton(L.t("Weiter"), Modifier.fillMaxWidth()) { scope.launch { runCatching { Graph.account.ensureOwnPack(); status = e.status() }.onFailure { message = Account.message(it) } } }
                    }
                    st == null -> CircularProgressIndicator(Modifier.semantics { contentDescription = L.t("Lädt") }, color = p.accentText)
                    st.active && st.url != null -> {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                            val bmp = remember(st.url) { qrBitmap(st.url).asImageBitmap() }
                            Image(bmp, L.t("QR-Code zum Notfallpass"), Modifier.size(168.dp).clip(RoundedCornerShape(16.dp)).background(androidx.compose.ui.graphics.Color.White).padding(10.dp), filterQuality = FilterQuality.None)
                            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { Text(L.t("Freigegeben"), fontWeight = FontWeight.SemiBold, color = p.ink); Text(if ((st.views ?: 0) > 0) L.t("%1\$s-mal geöffnet.", st.views) else L.t("Noch nicht geöffnet."), fontSize = 15.sp, color = p.ink2) }
                        }
                        // Über die ganze Breite unter QR-Code und Stand: Teilen ist hier das Wichtigste.
                        SecondaryButton(L.t("QR-Code teilen"), Modifier.fillMaxWidth(), icon = Sym.SHARE) { share(context, st.url, L.t("Notfallpass von %1\$s", s.name)) }
                        QuietButton(L.t("Seite ansehen"), Modifier.fillMaxWidth(), icon = Sym.COMPASS) { openPage(context, st.url) }
                        if (owner) TextLink(L.t("Sperren"), danger = true) { confirm = true }
                    }
                    !owner -> Text(L.t("Den Notfallpass geben die Besitzer:innen frei."), fontSize = 15.sp, color = p.ink2)
                    else -> {
                        Text(L.t("Mit einem QR-Code am Halsband sieht jeder, der %1\$s findet, wen er anrufen soll – ohne App, ohne Anmeldung. Wenn jemand den Pass öffnet, bekommt das Rudel eine Mitteilung.", s.name), fontSize = 15.sp, color = p.ink2)
                        ConfirmButton(L.t("Notfallpass freigeben"), Modifier.fillMaxWidth(), enabled = s.ownerPhone.isNotEmpty()) { scope.launch { status = runCatching { e.publish() }.getOrElse { message = Account.message(it); st } } }
                        if (s.ownerPhone.isEmpty()) Text(L.t("Trag zuerst eine Telefonnummer ein, sonst kann dich niemand anrufen."), fontSize = 13.sp, color = p.ink3)
                    }
                }
            }
            message?.let { Text(it, color = p.danger, fontSize = 15.sp) }
            Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
                Title(L.t("Was Finder:innen sehen"), 20.sp)
                if (owner) {
                    PassGroup(L.t("Wen anrufen?")) {
                        SoftField(draft.ownerName, { draft = draft.copy(ownerName = it) }, L.t("Dein Name"), keyboard = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Words))
                        SoftField(draft.ownerPhone, { draft = draft.copy(ownerPhone = it) }, L.t("Deine Telefonnummer"), keyboard = KeyboardOptions(keyboardType = KeyboardType.Phone))
                    }
                    PassGroup(L.t("Wichtig")) { SoftField(draft.allergies, { draft = draft.copy(allergies = it) }, L.t("Allergien, Unverträglichkeiten")) }
                    PassGroup(L.t("Chip")) { SoftField(draft.chip, { draft = draft.copy(chip = it) }, L.t("Chipnummer"), keyboard = KeyboardOptions(keyboardType = KeyboardType.Number)) }
                    PassGroup(L.t("Tierarztpraxis")) {
                        SoftField(draft.vetName, { draft = draft.copy(vetName = it) }, L.t("Praxis"), keyboard = KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Words))
                        SoftField(draft.vetPhone, { draft = draft.copy(vetPhone = it) }, L.t("Telefon der Praxis"), keyboard = KeyboardOptions(keyboardType = KeyboardType.Phone))
                    }
                } else Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(p.surface).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Finder(L.t("Wen anrufen?"), listOf(s.ownerName, s.ownerPhone).filter(String::isNotEmpty).joinToString("  ").ifEmpty { L.t("nicht eingetragen") })
                    Text(L.t("Kontakte und Texte des Passes ändern die Besitzer:innen."), fontSize = 13.sp, color = p.ink2)
                }
            }
            if (owner) Text(L.t("Ändert sich etwas, aktualisiert ThisDog die Seite. Der QR-Code bleibt gleich."), fontSize = 13.sp, color = p.ink3)
    })
    if (reportsLost) LostDogSheet(draft, { reportsLost = false }, askPhone = owner) { whereSeen, note, phone ->
        draft = draft.copy(ownerPhone = if (owner) draft.ownerPhone.ifEmpty { phone } else draft.ownerPhone, lostSince = app.thisdog.model.LostDog.stamp(), lostWhere = whereSeen, lostNote = note)
        saveDraft(); republish()
    }
    // Sperren gilt erst, wenn der Server es bestätigt – sonst zeigte die App „gesperrt“, und gedruckte Codes gingen weiter.
    if (confirm) ConfirmDialog(L.t("Notfallpass sperren?"), L.t("Gedruckte QR-Codes führen dann ins Leere. Gibst du den Pass wieder frei, bekommt er einen neuen Code."),
        L.t("Sperren"), { confirm = false }) {
        scope.launch { runCatching { e.revoke() }.onSuccess { status = EmergencyStatus(false); message = null }.onFailure { message = L.t("Sperren hat nicht geklappt: %1\$s", Account.message(it)) } }
    }
}

@Composable
private fun PassGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = LocalPalette.current.ink2)
        content()
    }
}

@Composable private fun Finder(label: String, value: String, alarm: Boolean = false) {
    val p = LocalPalette.current
    Column { Text(label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (alarm) p.health else p.ink2); Text(value, fontWeight = FontWeight.SemiBold, color = p.ink) }
}
