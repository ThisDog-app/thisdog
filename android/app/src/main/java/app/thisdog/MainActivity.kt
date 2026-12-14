package app.thisdog

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import app.thisdog.data.Graph
import app.thisdog.ui.AppTab
import app.thisdog.ui.ThisDogApp

class MainActivity : ComponentActivity() {
    /**
     * Die App läuft in der Sprache, für die es Texte gibt (`L.locale`) – auch Material-Bausteine wie Datumswähler und
     * „Blatt schließen“, die sonst der Systemsprache folgten.
     */
    override fun attachBaseContext(base: android.content.Context) {
        app.thisdog.i18n.L.init(base)
        val config = android.content.res.Configuration(base.resources.configuration).apply { setLocale(app.thisdog.i18n.L.locale) }
        super.attachBaseContext(base.createConfigurationContext(config))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Graph.init(this)
        app.thisdog.gassi.WalkRecorder.init(this)
        if (BuildConfig.DEBUG && intent.getBooleanExtra("beispiel", false)) Beispiel.seed(Graph.store)
        if (BuildConfig.DEBUG) {
            if (intent.getBooleanExtra("revier", false)) Beispiel.seedCheckIns(Graph.store)
            if (intent.getBooleanExtra("vermisst", false)) Beispiel.seedLost(Graph.store)
            app.thisdog.ui.GassiDemo.rudel = intent.getBooleanExtra("rudel", false)
            if (intent.getBooleanExtra("rudeldemo", false)) Graph.account.demoPack()
            app.thisdog.ui.GassiDemo.bewertet = intent.getBooleanExtra("bewertet", false)
            app.thisdog.ui.GassiDemo.orte = intent.getBooleanExtra("orte", false)
            app.thisdog.ui.GassiDemo.ortseite = intent.getBooleanExtra("ortseite", false)
            app.thisdog.ui.GassiDemo.revierAnsicht = intent.getBooleanExtra("revieransicht", false)
            app.thisdog.ui.GassiDemo.erkunder = intent.getBooleanExtra("erkunder", false)
            app.thisdog.ui.GassiDemo.adressen = intent.getBooleanExtra("adressen", false)
            // Zum Ansehen: Gassi mit bestimmtem Reiter und Blatt, eine eben beendete oder angetippte Runde.
            intent.getStringExtra("reiter")?.let { app.thisdog.ui.GassiDemo.reiter = it }
            intent.getStringExtra("stufe")?.let { app.thisdog.ui.GassiDemo.stufe = it }
            app.thisdog.ui.GassiDemo.fertig = intent.getBooleanExtra("fertig", false)
            intent.getStringExtra("hitze")?.toDoubleOrNull()?.let { app.thisdog.gassi.Heat.demo(it) }
            app.thisdog.ui.GassiDemo.rundekarte = intent.getBooleanExtra("rundekarte", false)
            // Wie auf iOS `-runde`: eine laufende Runde, die Ortung kommt aus dem Emulator (Berechtigung vorher mit adb erteilen).
            if (intent.getBooleanExtra("runde", false) && app.thisdog.gassi.WalkRecorder.phase == app.thisdog.gassi.WalkRecorder.Phase.IDLE && app.thisdog.gassi.WalkRecorder.hasPermission(this)) app.thisdog.gassi.WalkRecorder.start(this)
            intent.getStringExtra("hundreiter")?.let { app.thisdog.ui.DogDemo.reiter = it }
            app.thisdog.ui.KnowledgeDemo.ratgeber = intent.getBooleanExtra("ratgeber", false)
            intent.getStringExtra("suche")?.let { app.thisdog.ui.KnowledgeDemo.suche = it }
            app.thisdog.ui.HomeDemo.stupsen = intent.getBooleanExtra("stupsen", false)
            app.thisdog.ui.CalendarDemo.termin = intent.getStringExtra("termin") ?: ""
            app.thisdog.ui.CalendarDemo.serienfrage = intent.getStringExtra("serienfrage") ?: ""
            app.thisdog.ui.OnboardingDemo.name = intent.getStringExtra("hundname") ?: ""
        }
        // Für Bildschirmfotos: ein Foto aus dem eigenen Ordner der App als Bild des Hundes (`--es hundefoto <Dateiname>`).
        if (BuildConfig.DEBUG) intent.getStringExtra("hundefoto")?.let { name ->
            java.io.File(getExternalFilesDir(null), name).takeIf { it.exists() }?.readBytes()?.let(app.thisdog.ui.AvatarImage::prepare)
                ?.let { Graph.store.upsert(app.thisdog.data.Kinds.avatar, app.thisdog.model.Avatar(app.thisdog.model.Avatar.DOG, it)) }
        }
        // Zum Ansehen: die Teilen-Bilder der Einladungen als JPEG in den eigenen Ordner der App (`--ez teilbild true`),
        // mit dem Bild des aktuellen Hundes und ohne, mit kurzem und langem Namen.
        if (BuildConfig.DEBUG && intent.getBooleanExtra("teilbild", false)) {
            val dir = java.io.File(getExternalFilesDir(null), "teilbild").apply { mkdirs() }
            val photo = Graph.store.avatars.firstOrNull { it.id == app.thisdog.model.Avatar.DOG }?.jpeg
            val long = "Bella-Marie von Wolkenstein"
            for (kind in app.thisdog.ui.InviteImage.Kind.entries) for ((tag, name, jpeg) in listOf(Triple("foto", "Stella", photo),
                    Triple("kachel", "Max", null), Triple("lang-foto", long, photo), Triple("lang-kachel", long, null), Triple("ohne-name", "", null))) {
                val bmp = app.thisdog.ui.InviteImageRenderer.render(this, kind, name, jpeg)
                java.io.File(dir, "${kind.name.lowercase()}-$tag.jpg").outputStream().use { bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, it) }
            }
        }
        val tab = intent.getStringExtra("tab")?.let { t -> AppTab.entries.firstOrNull { it.name.equals(t, true) } }             // Läuft noch eine Runde, geht es dort weiter.
            ?: if (app.thisdog.gassi.WalkRecorder.phase != app.thisdog.gassi.WalkRecorder.Phase.IDLE) AppTab.GASSI else AppTab.HEUTE
        val demoEmergency = BuildConfig.DEBUG && intent.getBooleanExtra("notfall", false)
        val demoFriends = BuildConfig.DEBUG && intent.getBooleanExtra("freunde", false)
        val forceOnboarding = BuildConfig.DEBUG && intent.getBooleanExtra("onboarding", false)
        val step = intent.getIntExtra("schritt", 0)
        val demoSettings = BuildConfig.DEBUG && intent.getBooleanExtra("einstellungen", false)
        setContent { ThisDogApp(tab, demoEmergency, demoFriends, forceOnboarding, step, demoSettings) }
        // Nur beim ersten Start: Nach Drehen oder Wiederherstellen und beim Öffnen aus den letzten Apps trüge das alte
        // Intent den Link noch einmal herein – eine Einladung würde dann ein zweites Mal eingelöst.
        val fromHistory = intent.flags and android.content.Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !fromHistory) { handleLink(intent); handleTarget(intent) }
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        handleLink(intent)
        handleTarget(intent)
    }

    /**
     * Eine angetippte Mitteilung: das Ziel für die Oberfläche ablegen, die es aufnimmt, sobald sie steht – auch beim
     * Start über die Mitteilung. Ein Ziel öffnet nur Ansichten in der App, ändert nichts.
     */
    private fun handleTarget(intent: android.content.Intent?) {
        if (intent?.action != app.thisdog.ui.Ziel.ACTION) return
        app.thisdog.ui.Ziel.aus({ intent.getStringExtra(it) })?.let { app.thisdog.ui.ZielAblage.ziel = it }
    }

    /**
     * thisdog.app/anmelden/…, kurz /rudel/#<G> und /freund/#<G>, alt /rudel/…#k=… und /freund/…#k=… – was hinter dem #
     * steht, erreicht den Server nie. Die Activity ist exportiert (App Links), also kann jede App sie aufrufen: Es zählt
     * nur ein `VIEW` mit `https://thisdog.app/…`. Zusätze („e“/„k“ vom Button auf thisdog.app/rudel über intent://)
     * kommen nur an, wenn der Aufruf aus einem Browser stammt (Kategorie BROWSABLE) und nur für Einladungen – nie für
     * Anmeldelinks. Eingelöst wird ohnehin erst nach einer Rückfrage in der App.
     */
    private fun handleLink(intent: android.content.Intent?) {
        if (intent?.action != android.content.Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        if (uri.scheme != "https" || uri.host != "thisdog.app") return
        val path = uri.path ?: return
        val browser = intent.hasCategory(android.content.Intent.CATEGORY_BROWSABLE)
        val invitePath = path.startsWith("/rudel/") || path.startsWith("/freund/")
        val fragment = uri.fragment ?: if (!browser || !invitePath) null else
            intent.getStringExtra("e")?.takeIf(app.thisdog.crypto.InviteSecret::isValid)
                ?: intent.getStringExtra("k")?.takeIf { it.matches(Regex("[A-Za-z0-9_-]{20,64}")) }?.let { "k=$it" }
        Graph.account.open(path, fragment)
    }
}
