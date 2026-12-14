package app.thisdog.data

import app.thisdog.i18n.L
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.thisdog.crypto.InviteSecret
import app.thisdog.crypto.Sealing
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Anmeldung, Rudel und Abgleich – wie Account.swift. Ein Konto entsteht ohne E-Mail für dieses Telefon, sobald es
 * gebraucht wird (Einladung, Rudel, Notfallpass). Eine Adresse kann man freiwillig hinzufügen – dann geht es per Code
 * oder Link aus der Mail, auch auf einem neuen Telefon.
 * Jeder Datensatz geht Ende-zu-Ende verschlüsselt an den Server; den Schlüssel haben nur die Geräte des Rudels.
 */
class Account(val api: Api, val dogs: Dogs, private val keys: KeyVault, private val scope: CoroutineScope,
              private val remembered: Remembered = Remembered.Memory()) {
    /** Welches Konto zuletzt auf diesem Gerät angemeldet war – daran erkennt die App einen Kontowechsel. */
    interface Remembered {
        var me: Int?
        class Memory(override var me: Int? = null) : Remembered
    }

    /** Der gewählte Hund: Ihm gelten Rudel-Bildschirm, Einladungen, Notfallpass und Hundefreunde. */
    val store: DogStore get() = dogs.active
    sealed interface State {
        object Unknown : State; object SignedOut : State
        data class LinkSent(val email: String) : State
        /** `email` ist null bei einem Konto nur für dieses Telefon. */
        data class SignedIn(val email: String?) : State
    }

    var state by mutableStateOf<State>(State.Unknown); private set
    var packs by mutableStateOf<List<Pack>>(emptyList()); private set
    /** Rudel, in denen die Betreuung noch nicht begonnen hat: Mitglied, aber noch ohne Zugriff. */
    var upcoming by mutableStateOf<List<UpcomingPack>>(emptyList()); private set
    var me by mutableStateOf<Int?>(null); private set
    var syncing by mutableStateOf(false); private set
    var lastSync by mutableStateOf<Long?>(null); private set
    var lastError by mutableStateOf<String?>(null); private set
    /** Rudel, die verschlüsselt sind, für die es auf diesem Gerät aber keinen Schlüssel gibt. */
    var packsMissingKey by mutableStateOf<Set<Int>>(emptySet()); private set
    /** Dem Rudel des gewählten Hundes fehlt hier der Schlüssel. */
    val keyMissing: Boolean get() = store.packID?.let { it in packsMissingKey } ?: false

    /**
     * Ein Hund auf diesem Gerät könnte derselbe sein wie einer aus einem Rudel (beim Einrichten getippt, dann
     * eingeladen). Die App fragt, statt zu raten: zusammenführen oder zwei Hunde.
     */
    class SameDogQuestion(val candidate: DogStore, val targets: List<DogStore>)
    var sameDogQuestion by mutableStateOf<SameDogQuestion?>(null); private set
    var joinMessage by mutableStateOf<String?>(null)

    /**
     * Eine Einladung ist angekommen, aber noch nicht eingelöst: Die App zeigt erst, wer wozu einlädt, und tritt erst nach
     * „Beitreten“ bei. `preview` ist null, wenn der Server keine Vorschau geben kann (ältere Fassung).
     */
    class InviteQuestion(val secret: String, val preview: InvitePreview?)
    var inviteQuestion by mutableStateOf<InviteQuestion?>(null); private set
    /** Zählt hoch, wenn ein Link ankommt; die App zeigt dann das Rudel-Fenster mit Anmeldung oder Ergebnis. */
    var linkArrived by mutableStateOf(0)
    /** Zählt hoch, wenn eine Einladung als Hundefreund ankommt; die App wechselt dann zu Gassi. */
    var friendArrived by mutableStateOf(0)
    /** Eine Einladung wird gerade eingelöst (Konto anlegen, beitreten, abgleichen). */
    var joining by mutableStateOf(false); private set
    /** Angemeldet ohne E-Mail, und eine Adresse ist unterwegs: Der Code aus der Mail hängt sie an dieses Konto. */
    var addingEmail by mutableStateOf<String?>(null)

    private var pendingInvite: String? = null
    private var pendingKey: ByteArray? = null
    /** Kurzer Link: das Geheimnis G, mit dem der Rudel-Schlüssel aus der Antwort des Servers aufgeht. */
    private var pendingSecret: String? = null
    /** Die Hundefreunde dieses Rudels; Graph setzt sie, weil sie eigene Einstellungen brauchen. */
    lateinit var friends: app.thisdog.gassi.Friends
    private val syncLock = Mutex()
    private var pendingSync: Job? = null
    /**
     * Hunde, die ein Rudel übernommen haben: Was das Rudel nach dem ersten vollständigen Abgleich nicht hat
     * (Profil, Hundebild), gehört dann ihm (`DogStore.claimUnanswered`).
     */
    private val unclaimed = mutableSetOf<String>()
    /** Hunde, die seit dem Start vollständig abgeglichen wurden: Ist so einer leer, hat auch sein Rudel nichts. */
    private val synced = mutableSetOf<String>()
    /** Hunde, die nach einem Kontowechsel vom vorigen Konto übrig sind: Sie treten keinem Rudel ohne Frage bei. */
    private val foreign = mutableSetOf<String>()

    /** Das Rudel des gewählten Hundes. Ohne Rudel (noch nicht abgeglichen) und mit nur einem Hund das erste. */
    val currentPack: Pack? get() = packs.firstOrNull { it.id == store.packID } ?: if (dogs.hasSeveral) null else packs.firstOrNull()

    fun pack(of: DogStore): Pack? = if (of === store) currentPack else packs.firstOrNull { it.id == of.packID }
    val signedIn get() = state is State.SignedIn
    /** Angemeldet, aber ohne E-Mail: Abmelden hieße, nie wieder hineinzukommen. */
    val deviceOnly get() = (state as? State.SignedIn)?.email == null && signedIn

    // MARK: Anmelden

    /** Nur zum Ansehen (Debug, Extra `rudeldemo`): ein Rudel mit Alex (Besitzer) und Anna (Hundesitterin), ohne Server. */
    var demo = false; private set
    fun demoPack() {
        demo = true
        val all = NotifyKind.keys
        packs = listOf(Pack(1, listOf(Member(1, "Alex", 1_755_000_000, "owner", all, all), Member(2, "Anna", 1_756_000_000, "sitter", all, listOf("notfall"), lastSeenAt = System.currentTimeMillis() / 1000 - 7200)), true))
        me = 1
        state = State.SignedIn("alex@example.org")
    }

    suspend fun refresh() {
        if (demo) return
        // Ohne Verbindung oder bei einem Fehler des Servers bleibt der Zustand, wie er ist (beim Start: unbekannt) –
        // abgemeldet ist nur, wen der Server nicht kennt. Der nächste Abgleich fragt dann noch einmal.
        try { checkSession() } catch (e: Exception) { return }
        // Während eine Einladung eingelöst wird, nichts dazwischenfunken: Ein Laden der Rudel vor dem Beitritt legte
        // ein leeres eigenes an.
        if (signedIn && !joining) { loadPacks(); sync() }
    }

    /** Fragt den Server, wer angemeldet ist. Wirft bei Netz- und Serverfehlern; nur „nicht angemeldet“ meldet ab. */
    private suspend fun checkSession() {
        val sent = api.session()
        val m = try { ThisDogJson.decodeFromJsonElement(Me.serializer(), api.get("auth.php", mapOf("action" to "me"))) }
            catch (e: Api.Failure.NotSignedIn) { Me(signedIn = false) }
        // Mit Cookie „nicht angemeldet“: Die Sitzung ist auf dem Server tot (abgelaufen, anderswo abgemeldet). Weg damit,
        // samt Sicherung – sonst käme sie nach jeder Neuinstallation wieder. Nur dieselbe, nicht eine inzwischen neue.
        if (!m.signedIn && sent != null) api.forgetSession(sent)
        // Eine Antwort von vor dem Anlegen des Kontos (Einladung) meldete es sonst wieder ab.
        if (m.signedIn) state = State.SignedIn(m.email)
        else if (state !is State.LinkSent && !joining) state = State.SignedOut
    }

    /**
     * Sorgt für ein Konto: Ist niemand angemeldet, legt der Server eines ohne E-Mail für dieses Telefon an.
     * Gibt zurück, ob es neu ist.
     */
    suspend fun ensureAccount(): Boolean {
        // Bleibt offen, ob schon jemand angemeldet ist, kein zweites Konto anlegen – der Fehler geht an den Aufrufer.
        if (state == State.Unknown) checkSession()
        if (signedIn) return false
        val a = api.post("auth.php", mapOf("action" to "start"), JsonObject(emptyMap())).jsonObject
        state = State.SignedIn(a["email"]?.jsonPrimitive?.takeIf { it.isString }?.content)
        return true
    }

    /** Ein eigenes Rudel, bereit zum Einladen: anlegen (falls nötig), alles hochladen, Schlüssel erzeugen. */
    suspend fun ensureOwnPack() {
        val fresh = ensureAccount()
        if (fresh || packs.isEmpty()) {
            loadPacks()
            store.markAllChanged()
            sync()
        }
    }

    suspend fun requestLink(email: String) {
        api.post("auth.php", mapOf("action" to "request"), obj("email" to email, "app" to true, "hasData" to store.events.isNotEmpty()))
        // Mit Konto ohne Adresse bleibt man angemeldet; der Code hängt die Adresse dann an dieses Konto.
        if (signedIn) addingEmail = email else state = State.LinkSent(email)
    }

    suspend fun confirm(secret: String) {
        val a = api.post("auth.php", mapOf("action" to "confirm"), obj("t" to secret)).jsonObject
        state = State.SignedIn(a["email"]?.jsonPrimitive?.content ?: "")
        afterSignIn()
    }

    suspend fun enterCode(code: String) {
        addingEmail?.let { email ->
            api.post("auth.php", mapOf("action" to "code"), obj("email" to email, "code" to code))
            addingEmail = null
            // Gehörte die Adresse schon einem anderen Konto, ist man jetzt dort: Rudel neu laden. Die Hunde des bisherigen
            // Gerätekontos bleiben dabei hier (nichts wird gelöscht) – die App fragt, ob sie einer der Hunde dort sind.
            refresh()
            settleLooseDogs(ask = true)
            return
        }
        val email = (state as? State.LinkSent)?.email ?: return
        api.post("auth.php", mapOf("action" to "code"), obj("email" to email, "code" to code))
        state = State.SignedIn(email)
        afterSignIn()
    }

    /**
     * Abmelden. Android hat (noch) keine Push-Kennung, die auszutragen wäre; der Server trägt ohnehin alle Kennungen
     * aus, die unter dieser Sitzung registriert wurden.
     */
    suspend fun signOut() {
        runCatching { api.post("auth.php", mapOf("action" to "logout"), JsonObject(emptyMap())) }
        // Auch ohne Antwort des Servers: Abgemeldet heißt, die Sitzung kommt auch nach einer Neuinstallation nicht wieder.
        api.forgetSession()
        state = State.SignedOut; packs = emptyList(); packsMissingKey = emptySet(); dogs.stores.forEach { it.resetSync() }; dogs.sitterSpans = emptyMap(); dogs.sitting = emptySet()
    }

    fun startOver() { if (addingEmail != null) addingEmail = null else state = State.SignedOut }

    /**
     * Konto löschen: auf dem Server E-Mail, Anmeldungen, Gerätekennungen und Rudel ohne weitere Mitglieder.
     * `transfer`: je Rudel, in dem nur ich Besitzer:in bin, das Mitglied, das es übernimmt (Rudel-ID → Konto-ID).
     */
    suspend fun deleteAccount(transfer: Map<Int, Int> = emptyMap()) {
        val body = if (transfer.isEmpty()) JsonObject(emptyMap())
            else JsonObject(mapOf("transfer" to JsonObject(transfer.entries.associate { (pack, member) -> "$pack" to JsonPrimitive(member) })))
        api.post("auth.php", mapOf("action" to "delete"), body)
        api.forgetSession()
        remembered.me = null
        packs.forEach { keys.removePackKey(it.id) }
        state = State.SignedOut; packs = emptyList(); packsMissingKey = emptySet(); dogs.stores.forEach { it.resetSync() }; dogs.sitterSpans = emptyMap(); dogs.sitting = emptySet()
    }

    /**
     * Eine gescannte oder eingefügte Adresse wie einen geöffneten Link behandeln – aber nur Einladungen (Rudel,
     * Hundefreund). Ein Anmeldelink aus einem QR-Code meldete das Telefon sonst in ein fremdes Konto um.
     */
    fun open(url: String): Boolean {
        val u = runCatching { java.net.URI(url.trim()) }.getOrNull() ?: return false
        if (u.scheme != "https" || u.host != "thisdog.app") return false
        val path = u.rawPath ?: return false
        if (!isInvitePath(path)) return false
        return open(path, u.rawFragment)
    }

    /**
     * Ein App-Link: thisdog.app/anmelden/<Geheimnis>, kurz /rudel/#<G> und /freund/#<G>, alt /rudel/<Geheimnis>#k=…
     * und /freund/<Geheimnis>#k=… (gelten weiter, solange sie nicht abgelaufen sind).
     */
    fun open(path: String, fragment: String?): Boolean {
        val link = InviteSecret.parse(path, fragment) ?: return false
        val kind = when (link) {
            is InviteSecret.Link.Short -> link.kind
            is InviteSecret.Link.Old -> link.kind
            is InviteSecret.Link.Broken -> link.kind
            is InviteSecret.Link.SignIn -> null
        }
        if (kind == InviteSecret.Kind.FRIEND) { openFriend(link); friendArrived++; return true }
        when (link) {
            is InviteSecret.Link.SignIn -> scope.launch { runCatching { confirm(link.secret) }.onFailure { joinMessage = message(it) } }
            is InviteSecret.Link.Broken -> joinMessage = L.t("Dieser Link ist unvollständig. Bitte um einen neuen.")
            is InviteSecret.Link.Short, is InviteSecret.Link.Old -> {
                // Beim kurzen Link kennt der Server nur die Kennung; der Schlüssel kommt eingehüllt mit der Antwort.
                val secret = if (link is InviteSecret.Link.Short) InviteSecret.lookup(link.secret) else (link as InviteSecret.Link.Old).secret
                pendingKey = (link as? InviteSecret.Link.Old)?.key
                pendingSecret = (link as? InviteSecret.Link.Short)?.secret
                joinMessage = null
                // Erst fragen: Wer lädt ein, für welchen Hund, als was? Beigetreten wird erst nach „Beitreten“.
                scope.launch { askInvite(secret) }
            }
        }
        linkArrived++
        return true
    }

    private fun openFriend(link: InviteSecret.Link) {
        val key = (link as? InviteSecret.Link.Old)?.key
        if (link is InviteSecret.Link.Broken || (link is InviteSecret.Link.Old && key == null)) {
            friends.message = L.t("Dieser Link ist unvollständig. Bitte um einen neuen."); return
        }
        // Hundefreundschaften schließen die Besitzer:innen, nicht die Hundesitter:innen.
        if (signedIn && isSitter()) { friends.message = L.t("Hundefreundschaften schließen die Besitzer:innen von %1\$s.", dogs.name(store)); return }
        scope.launch {
            runCatching {
                if (!signedIn) ensureOwnPack()
                if (link is InviteSecret.Link.Short) friends.acceptShort(link.secret)
                else if (link is InviteSecret.Link.Old && key != null) friends.accept(link.secret, key)
            }.onFailure { friends.message = message(it) }
        }
    }

    private suspend fun askInvite(secret: String) {
        val preview = try {
            ThisDogJson.decodeFromJsonElement(InvitePreview.serializer(), api.post("pack.php", mapOf("action" to "peek"), obj("invite" to secret)))
        } catch (e: Api.Failure.Server) {
            // Die Einladung gilt nicht (mehr): gleich sagen. Kennt der Server `peek` nicht (ältere Fassung), ohne Vorschau fragen.
            if (e.code.startsWith("invite_")) { joinMessage = message(e); pendingKey = null; pendingSecret = null; linkArrived++; return }
            null
        } catch (e: Api.Failure.Offline) { joinMessage = message(e); pendingKey = null; pendingSecret = null; linkArrived++; return }
        catch (e: Exception) { null }
        // Schon Mitglied (eigener Link, zweites Gerät): Es gibt nichts zu entscheiden.
        if (preview?.already == true) { acceptQuestion(InviteQuestion(secret, preview)); return }
        inviteQuestion = InviteQuestion(secret, preview)
    }

    /** „Beitreten“ auf die Frage zur Einladung. Ohne Konto entsteht eins für dieses Telefon – keine E-Mail, kein Code. */
    fun acceptQuestion(question: InviteQuestion? = inviteQuestion) {
        val q = question ?: return
        inviteQuestion = null
        // Beigetreten wird vor dem ersten Laden der Rudel, sonst legte der Server erst noch ein leeres eigenes an.
        joining = true; joinMessage = null
        scope.launch {
            try { ensureAccount(); acceptInvite(q.secret) }
            catch (e: Exception) { joinMessage = message(e); pendingInvite = q.secret }
            finally { joining = false }
        }
    }

    /** „Abbrechen“: Die Einladung bleibt ungenutzt, nichts wird gespeichert. */
    fun declineQuestion() { inviteQuestion = null; pendingKey = null; pendingSecret = null; pendingInvite = null }

    private suspend fun acceptInvite(secret: String) {
        try { join(secret); joinMessage = null } catch (e: Exception) { joinMessage = message(e) }
        pendingInvite = null
    }

    /** Den eigenen Namen im Rudel sichern, auch wenn der Bildschirm gerade schließt. */
    fun saveNameLater(name: String) {
        val mine = currentPack?.members?.firstOrNull { it.id == me }?.name
        if (name.isBlank() || name.trim() == mine) return
        scope.launch { setName(name.trim()) }
    }

    /**
     * Nach dem Anmelden bekommt jedes Rudel des Kontos seinen Hund (`loadPacks`). Was vorher nur hier lag, geht in das
     * eigene Rudel, in dem sonst niemand ist – wie beim Beitreten gelten Profil und Hundebild des Rudels, sonst
     * überschriebe ein neues Gerät mit dem beim Einrichten Getippten alles. Gibt es nur Rudel mit anderen, fragt die
     * App, ob der Hund von hier einer davon ist.
     */
    private suspend fun afterSignIn() {
        pendingInvite?.let { acceptInvite(it) }
        loadPacks()
        sync()
        settleLooseDogs(ask = true)
    }

    /**
     * Hunde ohne Rudel, während man angemeldet ist: Leere verschwinden, wenn es andere gibt. Die anderen bekommen ein
     * eigenes Rudel – oder, mit `ask`, zuerst die Frage, ob sie einer der Hunde aus den Rudeln sind.
     */
    private suspend fun settleLooseDogs(ask: Boolean) {
        if (!signedIn) return
        for (s in dogs.stores.filter { it.packID == null }) {
            if (s.isEmpty && dogs.hasSeveral) { dogs.remove(s); continue }
            val shared = dogs.stores.filter { it.packID != null }
            if (ask && shared.isNotEmpty() && !s.isEmpty) { sameDogQuestion = SameDogQuestion(s, shared); return }
            foreign -= s.id
            giveOwnPack(s)
        }
    }

    /** Ein eigenes Rudel für einen Hund, der noch keins hat. */
    private suspend fun giveOwnPack(s: DogStore) {
        val created = runCatching { api.post("pack.php", mapOf("action" to "create"), JsonObject(emptyMap())).jsonObject["pack"]?.jsonPrimitive?.content?.toIntOrNull() }.getOrNull() ?: return
        syncLock.withLock { s.switchPack(created, keepLocal = true) }
        loadPacks()
        sync()
    }

    /** Die Antwort auf `sameDogQuestion`: `target` ist der Hund aus dem Rudel, der es ist – oder null: ein eigener Hund. */
    suspend fun answerSameDog(q: SameDogQuestion, target: DogStore?) {
        sameDogQuestion = null
        if (target != null) {
            syncLock.withLock { target.absorb(q.candidate) }
            val old = q.candidate.packID
            if (old != null && (packs.firstOrNull { it.id == old }?.members?.size ?: 0) <= 1) {
                // Das alte Rudel hatte nur dieses Konto: Es verschwindet mit dem Verlassen ganz.
                runCatching { api.post("pack.php", mapOf("action" to "leave"), obj("pack" to old)) }
                keys.removePackKey(old)
            }
            syncLock.withLock { dogs.remove(q.candidate) }
            dogs.activate(target)
            loadPacks()
            sync()
        } else if (q.candidate.packID == null) { foreign -= q.candidate.id; giveOwnPack(q.candidate) }
        settleLooseDogs(ask = true)
    }

    // MARK: Rudel

    /** Holt die Rudel des Kontos und bringt die Hunde auf dem Gerät auf denselben Stand: je Rudel ein Hund. */
    suspend fun loadPacks() {
        val list = runCatching { ThisDogJson.decodeFromJsonElement(PackList.serializer(), api.get("pack.php", mapOf("action" to "list"))) }.getOrNull() ?: return
        // Ein anderes Konto als zuletzt (E-Mail hinzugefügt, die schon ein Konto hat; jemand anderes angemeldet).
        val switched = remembered.me.let { it != null && it != list.me }
        packs = list.packs; upcoming = list.upcoming; me = list.me; remembered.me = list.me
        reconcileDogs(switched)
        updateSpans()
    }

    /** Betreuungszeiträume und betreute Hunde für Kalender, Umschalter und Startseite. */
    private fun updateSpans() {
        val spans = mutableMapOf<String, List<Dogs.SitterSpan>>()
        val sitting = mutableSetOf<String>()
        for (p in packs) {
            val s = dogs.store(p.id) ?: continue
            if (p.members.firstOrNull { it.id == me }?.isOwner == false) sitting += s.id
            spans[s.id] = p.members.filter { !it.isOwner && it.hasSpan }.map { Dogs.SitterSpan(it.name, it.fromDay, it.untilDay, it.id == me) }
        }
        for (u in upcoming) { val s = dogs.store(u.id) ?: continue; if (u.role == "sitter") sitting += s.id }
        dogs.sitterSpans = spans
        dogs.sitting = sitting
    }

    /** Mein Eintrag im Rudel eines Hundes. */
    fun myMember(of: DogStore = store): Member? = pack(of)?.members?.firstOrNull { it.id == me }

    /** Ich betreue diesen Hund als Hundesitter:in. */
    fun isSitter(of: DogStore = store): Boolean = myMember(of)?.let { !it.isOwner } ?: (of.id in dogs.sitting)

    /** Ich bin Hundesitter:in, und die Besitzer:innen zeigen Hundesitter:innen nur das Nötige. */
    fun limited(of: DogStore = store): Boolean = isSitter(of) && pack(of)?.limitsSitters == true

    /** Was Hundesitter:innen sehen: „all“ oder „limited“ – nur Besitzer:innen. */
    suspend fun setScope(scope: String) {
        val id = currentPack?.id ?: return
        api.post("pack.php", mapOf("action" to "scope"), obj("pack" to id, "scope" to scope))
        loadPacks()
    }

    /** Betreuungszeitraum eines Mitglieds ändern – nur Besitzer:innen; null = offen (unbefristet). */
    suspend fun setAccess(member: Int, from: String?, until: String?) {
        val id = currentPack?.id ?: return
        api.post("pack.php", mapOf("action" to "access"), JsonObject(mapOf("pack" to JsonPrimitive(id), "member" to JsonPrimitive(member),
            "from" to (from?.let(::JsonPrimitive) ?: kotlinx.serialization.json.JsonNull), "until" to (until?.let(::JsonPrimitive) ?: kotlinx.serialization.json.JsonNull))))
        loadPacks()
    }

    /**
     * Je Rudel ein Hund. Ein Hund, dessen Rudel es für dieses Konto nicht mehr gibt (verlassen, herausgenommen),
     * verschwindet – außer er ist der letzte, dann bleiben seine Daten ohne Rudel hier. Betreute Hunde (Hundesitter:in)
     * nehmen ihre Daten dabei nicht mit: Sie gehören dem Rudel. Nach einem Kontowechsel (`switched`) wird nichts
     * gelöscht – die Hunde des vorigen Kontos bleiben lose hier, und die App fragt, wohin sie gehören.
     * Ein Rudel, in dem nur dieses Konto ist, übernimmt einen eigenen Hund ohne Rudel (neues Gerät, frisch angemeldet);
     * sonst kommt ein neuer Hund dazu. Rudel, deren Betreuung noch nicht begonnen hat, bleiben ebenfalls.
     */
    private fun reconcileDogs(switched: Boolean = false) {
        val ids = packs.map { it.id }.toSet() + upcoming.map { it.id }
        if (switched) foreign += dogs.stores.filter { it.packID == null && !it.isEmpty }.map { it.id }
        for (s in dogs.stores) {
            val p = s.packID ?: continue
            if (p in ids) continue
            when {
                switched -> { s.switchPack(null, keepLocal = true); if (!s.isEmpty) foreign += s.id }
                s.id in dogs.sitting -> if (dogs.hasSeveral) dogs.remove(s) else s.switchPack(null, keepLocal = false)
                dogs.hasSeveral -> dogs.remove(s)
                else -> s.switchPack(null, keepLocal = true)
            }
        }
        for (p in packs) {
            if (dogs.store(p.id) != null) continue
            val loose = dogs.stores.firstOrNull { it.packID == null && it.id !in foreign }
            if (p.members.size <= 1 && loose != null) { loose.joinPack(p.id); unclaimed += loose.id }
            else dogs.add(p.id)
        }
        for (u in upcoming) if (dogs.store(u.id) == null) dogs.add(u.id)
    }

    /** Die Betreuung dieses Hundes beginnt erst noch (Tag), sonst null. */
    fun startsOn(of: DogStore = store): app.thisdog.model.Day? = upcoming.firstOrNull { it.id == of.packID }?.let { app.thisdog.model.Day.parse(it.from) }

    /**
     * Ein kurzer Einladungslink thisdog.app/rudel/#<G>. Der Rudel-Schlüssel liegt beim Server, aber eingehüllt mit einem
     * Schlüssel aus G – und G steht nur hinter dem `#`, erreicht den Server also nie. So kommt der Schlüssel beim neuen
     * Mitglied an, ohne dass der Server ihn lesen kann.
     */
    suspend fun invite(role: String = "owner", from: String? = null, until: String? = null): Invite {
        val id = currentPack?.id ?: throw Api.Failure.NotSignedIn
        val key = packKey(id) ?: throw Api.Failure.Server("key_missing")
        val secret = InviteSecret.new()
        // Ein Betreuungszeitraum nur, wenn es einen gibt: Ältere Server kennen die Felder nicht.
        val body = buildMap<String, kotlinx.serialization.json.JsonElement> {
            put("pack", JsonPrimitive(id)); put("role", JsonPrimitive(role))
            from?.let { put("from", JsonPrimitive(it)) }; until?.let { put("until", JsonPrimitive(it)) }
            put("lookup", JsonPrimitive(InviteSecret.lookup(secret)))
            put("sealedKey", JsonPrimitive(InviteSecret.seal(key, secret, InviteSecret.Kind.PACK)))
        }
        val inv = ThisDogJson.decodeFromJsonElement(Invite.serializer(), api.post("pack.php", mapOf("action" to "invite"), JsonObject(body)))
        // Damit „Einladungslinks ungültig machen“ gleich erscheint (openInvites).
        loadPacks()
        return inv.copy(url = inv.url + "#" + secret, secret = secret)
    }

    /**
     * Mit einem Einladungslink beitreten. Das Rudel kommt als eigener Hund dazu; die Hunde, die schon hier sind, bleiben,
     * wie sie sind. Wer als Besitzer:in eingeladen wird und hier schon einen Hund ohne andere hat (beim Einrichten getippt),
     * wird gefragt, ob es derselbe Hund ist – dann wandern dessen Daten ins Rudel.
     */
    suspend fun join(secret: String) {
        val r = ThisDogJson.decodeFromJsonElement(JoinResult.serializer(), api.post("pack.php", mapOf("action" to "join"), obj("invite" to secret)))
        // Kurzer Link: Der Schlüssel kommt eingehüllt vom Server und geht nur mit G aus dem Link auf.
        val linkKey = pendingKey ?: pendingSecret?.let { g -> r.sealedKey?.let { InviteSecret.open(it, g, InviteSecret.Kind.PACK) } }
        // Ein Schlüssel, der hier schon die Daten öffnet, bleibt: Ein Link mit einem alten Schlüssel überschriebe ihn sonst.
        linkKey?.let { if (keys.packKey(r.pack) == null || r.pack in packsMissingKey) keys.setPackKey(it, r.pack) }
        pendingKey = null; pendingSecret = null
        // Schon dabei (eigener Link, zweites Gerät): nichts verwerfen, nur abgleichen.
        if (r.already) dogs.store(r.pack)?.let { dogs.activate(it); sync(); return }
        // Erst umstellen, wenn ein laufender Abgleich fertig ist – seine Antwort gehört noch zum alten Stand.
        val dog = syncLock.withLock {
            // Ein Hund ohne Daten (gerade installiert, oder ein eigenes Rudel, das abgeglichen und leer ist) wird einfach
            // dieser Hund. Ein nie abgeglichenes eigenes Rudel zählt nicht: Ein anderes eigenes Gerät könnte dort Daten haben.
            val blank = dogs.stores.firstOrNull { it.isEmpty && isAlone(it) && (it.packID == null || it.id in synced) }
            if (blank != null) {
                blank.packID?.let { old -> runCatching { api.post("pack.php", mapOf("action" to "leave"), obj("pack" to old)) }; keys.removePackKey(old) }
                blank.joinPack(r.pack); unclaimed += blank.id; blank
            } else dogs.add(r.pack)
        }
        dogs.activate(dog)
        loadPacks()
        sync()
        val role = r.role ?: packs.firstOrNull { it.id == r.pack }?.members?.firstOrNull { it.id == me }?.role
        // Wer nicht als Hundesitter:in kommt, wird gefragt: Ist es derselbe Hund wie einer, der hier allein ist?
        val candidate = dogs.stores.firstOrNull { it !== dog && !it.isEmpty && isAlone(it) }
        if (role != "sitter" && candidate != null) sameDogQuestion = SameDogQuestion(candidate, listOf(dog))
        else settleLooseDogs(ask = false)
    }

    /** Der Hund hat kein Rudel oder eins, in dem nur dieses Konto ist. */
    private fun isAlone(s: DogStore): Boolean {
        val p = s.packID ?: return true
        return (packs.firstOrNull { it.id == p }?.members?.size ?: 1) <= 1
    }

    /** Ein gemerkter Einladungslink (ohne Schlüssel) wieder mit dem Schlüssel des Rudels. */
    suspend fun withKey(url: String, pack: Int): String? = packKey(pack)?.let { url + "#k=" + Sealing.encodeKey(it) }

    /**
     * „Letzte Einladung wieder zeigen“: G liegt im Schlüsselspeicher, gemerkt ist nur die Adresse ohne „#“. Ein vor dem
     * Umstieg gemerkter alter Link (Geheimnis im Pfad) bekommt wie früher den Schlüssel angehängt.
     */
    suspend fun savedInvite(url: String, pack: Int): String? =
        if (url.endsWith("/")) keys.inviteSecret()?.takeIf(InviteSecret::isValid)?.let { "$url#$it" }
        else withKey(url, pack)

    /** G der zuletzt gezeigten Einladung merken (null: vergessen, etwa nach „Einladungslinks ungültig machen“). */
    fun rememberInvite(secret: String?) = keys.setInviteSecret(secret)

    /** Ich bin Besitzer:in im aktuellen Rudel (ohne Rudel oder auf älteren Servern: ja). */
    val isOwner: Boolean get() = currentPack?.members?.firstOrNull { it.id == me }?.isOwner ?: !isSitter()

    /**
     * Rudel, in denen nur ich Besitzer:in bin und noch andere Mitglieder sind: Gehe ich (Konto löschen, verlassen),
     * bleibt es ohne Besitzer:innen, wenn ich es nicht übertrage.
     */
    fun lastOwnerPacks(): List<Pack> = packs.filter { p -> p.members.size > 1 && p.owners.singleOrNull()?.id == me }

    /** Nur ich bin im Rudel dieses Hundes Besitzer:in, und es sind noch andere da. */
    fun isLastOwner(of: DogStore = store): Boolean = pack(of)?.let { it in lastOwnerPacks() } == true

    /** Rolle eines Mitglieds ändern – nur Besitzer:innen. Wirft `Api.Failure.Server("last_owner" | "not_owner")`. */
    suspend fun setRole(role: String, of: Int) {
        val id = currentPack?.id ?: return
        api.post("pack.php", mapOf("action" to "role"), obj("pack" to id, "member" to of, "role" to role))
        loadPacks()
    }

    /** `allowed` dürfen nur Besitzer:innen setzen, `wanted` nur man selbst; null lässt den Wert, wie er ist. */
    suspend fun setNotify(of: Int, allowed: List<String>? = null, wanted: List<String>? = null) {
        val id = currentPack?.id ?: return
        val body = buildMap<String, kotlinx.serialization.json.JsonElement> {
            put("pack", JsonPrimitive(id)); put("member", JsonPrimitive(of))
            allowed?.let { put("allowed", kotlinx.serialization.json.JsonArray(it.map(::JsonPrimitive))) }
            wanted?.let { put("wanted", kotlinx.serialization.json.JsonArray(it.map(::JsonPrimitive))) }
        }
        api.post("pack.php", mapOf("action" to "notify"), JsonObject(body))
        loadPacks()
    }

    suspend fun setName(name: String) {
        val id = currentPack?.id ?: return
        runCatching { api.post("pack.php", mapOf("action" to "name"), obj("pack" to id, "name" to name)) }
        loadPacks()
    }

    /**
     * Ein anderes Mitglied aus dem Rudel nehmen – nur Besitzer:innen. Es verliert sofort den Zugang; was schon auf seinem
     * Telefon liegt, bleibt dort. Wirft `Api.Failure.Server("not_owner" | "use_leave" | "not_a_member")`.
     */
    suspend fun remove(member: Int) {
        val id = currentPack?.id ?: return
        api.post("pack.php", mapOf("action" to "remove"), obj("pack" to id, "member" to member))
        loadPacks()
    }

    /** Alle offenen Einladungslinks des aktuellen Rudels ungültig machen – nur Besitzer:innen. Gibt zurück, wie viele es waren. */
    suspend fun revokeInvites(): Int {
        val id = currentPack?.id ?: return 0
        val r = api.post("pack.php", mapOf("action" to "revoke_invites"), obj("pack" to id)).jsonObject
        loadPacks()
        return r["revoked"]?.jsonPrimitive?.content?.toIntOrNull() ?: 0
    }

    /** Das Rudel verlassen. `transferTo`: das Mitglied, das vorher Besitzer:in wird (wenn sonst niemand Besitzer:in ist). */
    suspend fun leave(transferTo: Int? = null) {
        val id = currentPack?.id ?: return
        api.post("pack.php", mapOf("action" to "leave"), if (transferTo != null) obj("pack" to id, "transferTo" to transferTo) else obj("pack" to id))
        keys.removePackKey(id)
        // Mit mehreren Hunden geht der Hund dieses Rudels vom Gerät; der letzte bleibt leer zurück.
        syncLock.withLock { val s = store; if (dogs.hasSeveral) dogs.remove(s) else s.switchPack(null, keepLocal = false) }
        loadPacks(); sync()
    }

    /**
     * Wer bei „Wer übernimmt?“ zur Wahl steht: die Mitglieder im Rudel dieses Hundes. Leer, solange niemand sonst darin
     * ist – allein gibt es nichts abzustimmen.
     */
    fun takers(of: DogStore): List<Member> = pack(of)?.members.orEmpty().takeIf { it.size >= 2 }.orEmpty()

    /** `dog`: der Hund, zu dem der Datensatz gehört (ohne Angabe der gewählte). */
    fun name(of: Int?, dog: DogStore? = null): String? = if (of == null || of == me) null else pack(dog ?: store)?.members?.firstOrNull { it.id == of }?.name

    // MARK: Abgleich

    /**
     * Nach einer Änderung kurz warten: Wer drei Felder ändert, löst einen Abgleich aus, nicht drei. Bei Versorgung
     * (`care`) 6 Sekunden statt 2 – so lange steht „Rückgängig“; ein schnelles Rückgängig kommt so gar nicht erst beim
     * Rudel an (keine Mitteilung). Eine spätere andere Änderung verkürzt die Frist nicht.
     */
    fun scheduleSync(care: Boolean = false, now: Long = System.currentTimeMillis()) {
        if (care) careHoldUntil = now + app.thisdog.data.CareCheck.UNDO_MS
        pendingSync?.cancel()
        val wait = syncDelay(now, careHoldUntil)
        pendingSync = scope.launch { delay(wait); sync() }
    }

    /** Bis wann der Abgleich wegen einer Versorgung wartet (Millisekunden seit 1970). */
    private var careHoldUntil = 0L

    /**
     * Der regelmäßige Abgleich (jede Minute bei offener App): Läuft gerade die Frist für „Rückgängig“, wartet er –
     * sonst ginge ein sofort zurückgenommenes Füttern doch als Mitteilung hinaus (L44).
     */
    suspend fun syncWhenIdle(now: Long = System.currentTimeMillis()): Boolean = if (now < careHoldUntil) false else sync()

    /**
     * Der Server hat Einträge abgelehnt und den Stand des Rudels zurückgegeben. Waren es neue Versorgungs-Einträge von
     * Hundesitter:innen (höchstens zwölf je Tag), sagt die App einmal am Tag je Hund, warum – sonst verschwände das Abgehakte
     * stumm. Die Oberfläche zeigt den Hinweis und setzt ihn zurück.
     */
    var careRefused by mutableStateOf(false)
    private var refusedHinted = setOf<String>()

    internal fun noteRefused(refused: kotlinx.serialization.json.JsonElement?, s: DogStore, sent: List<SyncRecord>) {
        if (!SyncResponse.isRefused(refused) || !isSitter(s) || sent.none { it.kind == app.thisdog.model.Care.KIND && it.payload != null }) return
        val key = "${s.id}|${app.thisdog.model.Day.today().iso}"
        if (key in refusedHinted) return
        refusedHinted = refusedHinted + key; careRefused = true
    }

    @Serializable private data class PushBody(val since: Int, val records: List<SyncRecord>)

    /**
     * Der Wiederherstellungsschlüssel des aktuellen Rudels, falls dieses Gerät den Schlüssel hat – nur für Besitzer:innen:
     * Hundesitter:innen brauchen ihn nicht, und wer ihn außerhalb der App aufhebt, behält ihn auch nach dem Ende der Betreuung.
     */
    fun recoveryCode(): String? = if (!isOwner) null else currentPack?.let { keys.packKey(it.id) }?.let(app.thisdog.crypto.RecoveryCode::encode)

    /**
     * Holt den Schlüssel mit dem Wiederherstellungsschlüssel zurück. Geprüft wird an den Daten des Rudels, bevor er
     * gespeichert wird: Mit dem falschen Schlüssel ließe sich sonst nichts mehr abgleichen.
     */
    suspend fun restore(code: String) {
        val pack = currentPack?.id ?: throw Api.Failure.Server("key_missing")
        val key = app.thisdog.crypto.RecoveryCode.decode(code) ?: throw app.thisdog.crypto.RecoveryCode.Failure.Invalid
        // Geprüft wird an etwas Verschlüsseltem (seitenweise, bis sich etwas findet). Gibt es nichts, lässt sich der
        // Schlüssel nicht prüfen – ein falscher würde dann still alles Neue unlesbar für die anderen machen (S-23).
        var since = 0
        while (true) {
            val r = ThisDogJson.decodeFromJsonElement(SyncResponse.serializer(),
                api.post("sync.php", mapOf("action" to "push", "pack" to "$pack"), PushBody(since, emptyList()), PushBody.serializer()))
            if (r.records.any { Sealing.isSealed(it.payload) }) {
                if (!app.thisdog.crypto.RecoveryCode.fits(key, r.records, pack)) throw app.thisdog.crypto.RecoveryCode.Failure.WrongPack
                break
            }
            if (!r.more || r.rev <= since) throw Api.Failure.Server("recovery_unverifiable")
            since = r.rev
        }
        keys.setPackKey(key, pack)
        packsMissingKey = packsMissingKey - pack; lastError = null
        sync()
    }

    /**
     * Gleicht alle Hunde ab, jeden mit seinem Rudel und seinem Schlüssel – nacheinander, nie vermischt. Läuft schon ein
     * Abgleich, wartet dieser und kommt danach – nichts geht verloren. Gibt zurück, ob alle Rudel geantwortet haben und
     * sich alles öffnen ließ.
     */
    suspend fun sync(): Boolean {
        // Beim Start ohne Verbindung blieb offen, ob jemand angemeldet ist: jetzt noch einmal fragen.
        if (state == State.Unknown && !demo) {
            if (runCatching { checkSession() }.isSuccess && signedIn && !joining) loadPacks()
        }
        var again = false
        val result = syncLock.withLock {
            if (!signedIn) return@withLock false
            syncing = true
            var complete = true
            var error: String? = null
            var lost = false
            try {
                for (s in dogs.stores.toList()) {
                    val pack = s.packID ?: continue
                    when (val o = syncLocked(s, pack)) {
                        Outcome.Done -> {
                            synced += s.id
                            // Erst wenn das Rudel geantwortet hat, ist klar, was es nicht hat.
                            if (unclaimed.remove(s.id)) { s.claimUnanswered(); if (s.dirty.isNotEmpty()) again = true }
                        }
                        is Outcome.Incomplete -> { complete = false; if (error == null) error = o.message }
                        Outcome.SignedOut -> { state = State.SignedOut; return@withLock false }
                        Outcome.NotMember -> { complete = false; lost = true }
                    }
                }
            } finally { syncing = false }
            if (lost) loadPacks()
            if (dogs.stores.any { it.packID != null }) lastSync = System.currentTimeMillis()
            lastError = error
            complete
        }
        if (again) return sync()
        return result
    }

    private sealed interface Outcome {
        object Done : Outcome; object SignedOut : Outcome; object NotMember : Outcome
        class Incomplete(val message: String) : Outcome
    }

    private suspend fun syncLocked(s: DogStore, pack: Int): Outcome {
        try {
            val key = packKey(pack)
            // Inzwischen verlassen oder zusammengeführt (packKey lädt die Rudel neu): nichts mehr anwenden.
            if (s.packID != pack) return Outcome.Done
            if (key == null) return Outcome.Incomplete(
                if (pack in packsMissingKey) L.t("Auf diesem Gerät fehlt der Schlüssel des Rudels.") else L.t("Abgleich nicht möglich, die Änderungen bleiben auf dem Gerät."))
            val outgoing = s.outgoingRecords()
            val sealed = outgoing.map { seal(it, pack, key) }
            var r = ThisDogJson.decodeFromJsonElement(SyncResponse.serializer(),
                api.post("sync.php", mapOf("action" to "push", "pack" to "$pack"), PushBody(s.rev, sealed), PushBody.serializer()))
            var sent = outgoing
            var failed = false
            var tooLarge = false
            var overQuota = false
            while (true) {
                // Inzwischen verlassen oder zusammengeführt: Die Antwort gehört zu keinem Hund mehr.
                if (s.packID != pack || dogs.stores.none { it === s }) return Outcome.Done
                noteRefused(r.refused, s, sent)
                val (opened, pageFailed) = open(r.records, pack, key)
                failed = failed || pageFailed
                // Ließ sich etwas nicht öffnen (anderer Schlüssel), bleibt die Revision stehen.
                val unsent = s.applyIncoming(opened, nextRev(s.rev, r.rev, failed), sent, r.rejected, r.adjusted)
                if (unsent.any { it.reason == "too_large" }) tooLarge = true
                if (unsent.any { it.reason == "quota" }) overQuota = true
                sent = emptyList()
                // Eine volle Seite: Der Rest kommt seitenweise nach (ab `r.rev`, auch wenn die Revision hier stehen
                // blieb). Erst danach ist der Abgleich vollständig – vorher schlösse „hat das Rudel nicht“ zu früh.
                if (!r.more || r.rev <= 0) break
                r = ThisDogJson.decodeFromJsonElement(SyncResponse.serializer(),
                    api.post("sync.php", mapOf("action" to "push", "pack" to "$pack"), PushBody(r.rev, emptyList()), PushBody.serializer()))
            }
            return when {
                failed -> Outcome.Incomplete(L.t("Einige Daten im Rudel lassen sich mit dem Schlüssel dieses Geräts nicht öffnen."))
                tooLarge -> Outcome.Incomplete(L.t("Ein Eintrag ist zu lang für das Rudel und bleibt nur auf diesem Gerät. Kürze den Text, dann geht er mit."))
                overQuota -> Outcome.Incomplete(L.t("Das Rudel hat keinen Platz mehr für neue Einträge. Lösche alte Dokumente oder Fotos."))
                else -> Outcome.Done
            }
        } catch (e: Api.Failure.NotSignedIn) {
            return Outcome.SignedOut
        } catch (e: Api.Failure.Server) {
            // Das Rudel gibt es für dieses Konto nicht mehr (verlassen auf einem anderen Gerät, herausgenommen).
            if (e.code == "not_a_member") return Outcome.NotMember
            // Die Betreuung beginnt erst noch: kein Rauswurf, nur noch nichts abzugleichen.
            if (e.code == "not_started") return Outcome.Incomplete(startMessage(e.body?.get("from")?.jsonPrimitive?.content))
            return Outcome.Incomplete(L.t("Abgleich nicht möglich, die Änderungen bleiben auf dem Gerät."))
        } catch (e: Exception) {
            return Outcome.Incomplete(L.t("Abgleich nicht möglich, die Änderungen bleiben auf dem Gerät."))
        }
    }

    /**
     * Der Schlüssel des Rudels – vom Gerät, sonst (einmalig) neu angelegt. Neu angelegt wird nur, solange das Rudel
     * noch nicht verschlüsselt ist; vorher holt das Gerät alles, was im Klartext auf dem Server liegt.
     */
    suspend fun packKey(pack: Int): ByteArray? {
        keys.packKey(pack)?.let { packsMissingKey = packsMissingKey - pack; return it }
        // Nach einer Neuinstallation: aus der Sicherung (Block Store) zurück.
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { keys.restorePackKey(pack) }?.let { packsMissingKey = packsMissingKey - pack; return it }
        if (packs.firstOrNull { it.id == pack }?.sealed == true) { packsMissingKey = packsMissingKey + pack; return null }
        val s = dogs.store(pack) ?: return null
        return try {
            var since = s.rev
            var skipped = false
            // Seitenweise, bis alles Klartext-Vorhandene da ist – danach wird alles mit dem neuen Schlüssel hochgeladen.
            do {
                val r = ThisDogJson.decodeFromJsonElement(SyncResponse.serializer(),
                    api.post("sync.php", mapOf("action" to "push", "pack" to "$pack"), PushBody(since, emptyList()), PushBody.serializer()))
                // Inzwischen gewechselt: Die Antwort gehört nicht mehr zu diesem Hund.
                if (s.packID != pack) return null
                val plain = r.records.filter { !Sealing.isSealed(it.payload) }
                // Fiel Versiegeltes heraus, bleibt die Revision stehen – sonst käme es mit dem Schlüssel nie wieder.
                skipped = skipped || plain.size < r.records.size
                s.applyIncoming(plain, nextRev(s.rev, r.rev, skipped), emptyList())
                since = r.rev
            } while (r.more && r.rev > 0)
            val granted = api.post("pack.php", mapOf("action" to "seal"), obj("pack" to pack)).jsonObject["granted"]?.jsonPrimitive?.boolean == true
            if (!granted) { packsMissingKey = packsMissingKey + pack; return null }
            val key = Sealing.newKey()
            keys.setPackKey(key, pack)
            s.markAllChanged()
            packsMissingKey = packsMissingKey - pack
            loadPacks()
            key
        } catch (e: Exception) { null }
    }

    companion object {
        /** Wie lange der Abgleich nach einer Änderung wartet: 2 Sekunden, nach Versorgung bis zum Ende von „Rückgängig“. */
        fun syncDelay(now: Long, careHoldUntil: Long): Long = maxOf(2000L, careHoldUntil - now)

        /** Die Revision nach einem Abgleich: Fiel etwas heraus (versiegelt, nicht zu öffnen), bleibt die alte. */
        fun nextRev(current: Int, received: Int, skipped: Boolean) = if (skipped) current else received

        fun seal(r: SyncRecord, pack: Int, key: ByteArray): SyncRecord =
            r.payload?.let { r.copy(payload = Sealing.seal(it, key, Sealing.recordContext(pack, r.kind, r.id))) } ?: r

        /** Grabsteine bleiben, wie sie sind; was sich nicht öffnen lässt, fällt heraus; Klartext gilt nicht mehr. */
        fun open(records: List<SyncRecord>, pack: Int, key: ByteArray): Pair<List<SyncRecord>, Boolean> {
            var failed = false
            val out = records.mapNotNull { r ->
                val p = r.payload ?: return@mapNotNull r
                if (!Sealing.isSealed(p)) return@mapNotNull null
                try { r.copy(payload = Sealing.open(p, key, Sealing.recordContext(pack, r.kind, r.id))) } catch (e: Exception) { failed = true; null }
            }
            return out to failed
        }

        /** „Die Betreuung beginnt am 24. Nov.“ */
        fun startMessage(from: String?): String {
            val day = app.thisdog.model.Day.parse(from) ?: return L.t("Die Betreuung hat noch nicht begonnen. Bis dahin gleicht ThisDog nichts ab.")
            val text = java.time.LocalDate.of(day.year, day.month, day.day).format(java.time.format.DateTimeFormatter.ofPattern("d. MMMM", L.locale))
            return L.t("Die Betreuung beginnt am %1\$s. Bis dahin gleicht ThisDog nichts ab.", text)
        }

        /** Rudel- und Freundes-Links – nur die dürfen aus einem QR-Code oder einem Zusatz kommen. */
        fun isInvitePath(path: String) = path.startsWith("/rudel/") || path.startsWith("/freund/")

        fun message(e: Throwable): String = when ((e as? Api.Failure.Server)?.code ?: if (e is Api.Failure.Offline) "offline" else if (e is app.thisdog.crypto.RecoveryCode.Failure.Invalid) "recovery_invalid" else if (e is app.thisdog.crypto.RecoveryCode.Failure.WrongPack) "recovery_pack" else "") {
            "recovery_invalid" -> L.t("Dieser Schlüssel stimmt nicht. Prüf jedes Zeichen noch einmal.")
            "recovery_pack" -> L.t("Dieser Schlüssel gehört zu einem anderen Rudel.")
            "recovery_unverifiable" -> L.t("Im Rudel liegt noch nichts Verschlüsseltes, an dem sich der Schlüssel prüfen ließe. Lass dich von einem Gerät im Rudel neu einladen.")
            "offline" -> L.t("Keine Verbindung. Versuch es gleich noch einmal.")
            "bad_code" -> L.t("Der Code stimmt nicht.")
            "too_many_tries" -> L.t("Zu viele Versuche. Fordere einen neuen Link an.")
            "expired" -> L.t("Der Link ist abgelaufen. Fordere einen neuen an.")
            "rate_limited" -> L.t("Zu viele Anfragen. Warte ein paar Minuten.")
            "invalid_email" -> L.t("Diese Adresse stimmt nicht.")
            "invite_used" -> L.t("Diese Einladung wurde schon benutzt. Bitte um eine neue.")
            "invite_expired" -> L.t("Diese Einladung ist abgelaufen. Bitte um eine neue.")
            "invite_unknown" -> L.t("Diese Einladung gibt es nicht.")
            "invite_revoked" -> L.t("Dieser Link gilt nicht mehr. Bitte um einen neuen.")
            "not_started" -> startMessage((e as? Api.Failure.Server)?.body?.get("from")?.jsonPrimitive?.content)
            "not_sitter" -> L.t("Einen Zeitraum gibt es nur für Hundesitter:innen.")
            "not_a_member" -> L.t("Diese Person ist nicht mehr im Rudel.")
            "bad_name" -> L.t("Dieser Name geht nicht. Versuch einen anderen.")
            "too_large" -> L.t("Das ist zu groß. Versuch es kleiner oder kürzer.")
            "pack_full" -> L.t("Das Rudel ist voll.")
            "key_missing" -> L.t("Auf diesem Gerät fehlt der Schlüssel des Rudels.")
            "not_owner" -> L.t("Das dürfen nur Besitzer:innen.")
            "last_owner" -> L.t("Ein Rudel braucht mindestens eine Person als Besitzer:in.")
            "use_code" -> L.t("Gib den Code aus der Mail hier in der App ein.")
            else -> L.t("Das hat nicht geklappt. Versuch es gleich noch einmal.")
        }

        private fun obj(vararg pairs: Pair<String, Any>) = JsonObject(pairs.associate { (k, v) ->
            k to when (v) { is Boolean -> JsonPrimitive(v); is Number -> JsonPrimitive(v); else -> JsonPrimitive(v.toString()) }
        })
    }
}
