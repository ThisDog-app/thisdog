package app.thisdog.data

import app.thisdog.model.Care
import android.content.Context
import app.thisdog.i18n.L
import app.thisdog.gassi.Friends
import app.thisdog.gassi.WalkRecorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import okhttp3.Cookie
import java.io.File

/** Was die App einmal hält: Speicher, Konto, Inhalte. */
object Graph {
    /** Alle Hunde auf dem Gerät, je Rudel einer. */
    lateinit var dogs: Dogs; private set
    /** Der gewählte Hund: Start-, Hunde- und Rudel-Seite gehören ihm; Kalender und Runden lesen alle aus `dogs`. */
    val store: DogStore get() = dogs.active
    lateinit var account: Account; private set
    lateinit var content: Content; private set
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var ready = false

    fun init(context: Context) {
        if (ready) return
        val app = context.applicationContext
        L.init(app)
        // Fotos von Kamera und Teilen liegen nur kurz im Cache: Was älter als eine Stunde ist, kommt weg (Originale mit Ortsangaben).
        runCatching { java.io.File(app.cacheDir, "fotos").listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 3_600_000 }?.forEach { it.delete() } }
        val chosen = app.getSharedPreferences("hunde", Context.MODE_PRIVATE)
        dogs = Dogs(app.filesDir, object : Dogs.Memory {
            override var active: String?
                get() = chosen.getString("aktiv", null)
                set(v) { chosen.edit().putString("aktiv", v).apply() }
        })
        content = Content(app)
        val prefs = app.getSharedPreferences("sitzung", Context.MODE_PRIVATE)
        val cookies = object : Api.CookieStore {
            override fun load(): List<Cookie> = prefs.getStringSet("cookies", emptySet()).orEmpty().mapNotNull { Cookie.parse(okhttp3.HttpUrl.Builder().scheme("https").host("thisdog.app").build(), it) }
            override fun save(c: List<Cookie>) { prefs.edit().putStringSet("cookies", c.map { it.toString() }.toSet()).apply() }
        }
        // Die Sitzung und die Rudel-Schlüssel zusätzlich in Block Store: Ein Konto ohne E-Mail übersteht so eine
        // Neuinstallation (KONTO.md), und sein Rudel bleibt danach lesbar.
        account = Account(Api(cookies = BackedCookieStore(cookies, BlockStoreBackup(app))), dogs, BackedKeyVault(AndroidKeyVault(app), BlockStoreKeyBackup(app)), scope,
            object : Account.Remembered {
                override var me: Int?
                    get() = prefs.getInt("konto", -1).takeIf { it >= 0 }
                    set(v) { prefs.edit().apply { if (v == null) remove("konto") else putInt("konto", v) }.apply() }
            })
        val friendNotes = app.getSharedPreferences("freunde", Context.MODE_PRIVATE)
        account.friends = Friends(account, scope, object : Friends.Notes {
            override fun get(key: String) = friendNotes.getString(key, null)
            override fun put(key: String, value: String?) { friendNotes.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply() }
        })
        dogs.onLocalChange = { s -> account.scheduleSync(care = s.lastLocalKind == Care.KIND) }
        WalkRecorder.onPoint = { here, started, start -> account.friends.walked(here, started, start) }
        WalkRecorder.onEnd = { account.friends.walkEnded() }
        ready = true
    }
}
