package app.thisdog.system

import app.thisdog.i18n.L
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import kotlinx.coroutines.launch
import android.content.Intent
import app.thisdog.MainActivity
import app.thisdog.R
import app.thisdog.data.Graph
import app.thisdog.model.CalendarBuilder
import app.thisdog.model.CalendarEntry
import app.thisdog.model.DogEvent
import app.thisdog.ui.Ziel
import java.time.LocalDateTime
import java.time.ZoneId

/**
 * Erinnerungen an Termine als Mitteilung auf dem Gerät – ohne Server, auch ohne Netz (wie Reminders.swift).
 * Geplant werden die nächsten 60 Vorkommen, neu bei jeder Änderung, bei jedem Start und nach dem Hochfahren.
 * Der Wecker darf ein paar Minuten später klingeln (Android bündelt im Ruhezustand); dafür braucht die App
 * kein Recht auf exakte Wecker.
 */
object Reminders {
    const val LIMIT = 60
    /** Ganztägige Termine: an diesem Tag um diese Uhrzeit. */
    const val ALL_DAY_HOUR = 8
    /** Termine mit Uhrzeit: so viele Minuten vorher. */
    const val LEAD_MINUTES = 60L
    private const val CHANNEL = "erinnerungen"
    private const val PREFS = "erinnerungen"

    fun isEnabled(context: Context) = prefs(context).getBoolean("an", false)
    fun setEnabled(context: Context, on: Boolean) { prefs(context).edit().putBoolean("an", on).apply(); if (!on) cancelAll(context) }
    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** „09:30“ → (9, 30); leer oder ungültig → null. */
    fun clock(s: String): Pair<Int, Int>? {
        val p = s.split(":"); if (p.size != 2) return null
        val h = p[0].toIntOrNull() ?: return null; val m = p[1].toIntOrNull() ?: return null
        return if (h in 0..23 && m in 0..59) h to m else null
    }

    /** Wann an welches Vorkommen erinnert wird, aufsteigend; nur, was noch bevorsteht. */
    fun upcoming(events: List<DogEvent>, extra: List<CalendarEntry>, now: LocalDateTime): List<Pair<LocalDateTime, CalendarEntry>> {
        val today = app.thisdog.model.Day(now.toLocalDate())
        return (CalendarBuilder.expand(events, today) + extra).mapNotNull { e ->
            val at = clock(e.time)?.let { (h, m) -> e.start.date.atTime(h, m).minusMinutes(LEAD_MINUTES) } ?: e.start.date.atTime(ALL_DAY_HOUR, 0)
            if (at.isAfter(now)) at to e else null
        }.sortedBy { it.first }
    }

    /** Mit mehreren Hunden: welcher Hund („Stella: Impfung fällig“). Der Geburtstag nennt ihn schon selbst. */
    fun title(e: CalendarEntry): String = if (e.dogName.isEmpty() || e.kind == app.thisdog.model.EntryKind.BIRTHDAY) e.title else "${e.dogName}: ${e.title}"

    /**
     * Übernimmt jemand anderes das Vorkommen (`taker`), steht es dabei („Um 10:00 Uhr · Übernimmt Andreas“): Die
     * Erinnerung fällt nicht weg – vielleicht hilft man doch, oder bemerkt, dass etwas nicht stimmt.
     */
    fun body(e: CalendarEntry, taker: String? = null): String = (clock(e.time)?.let { (h, m) -> L.t("Um %d:%02d Uhr").format(h, m) }
        ?: if (e.spanDays > 1) L.t("Ab heute, %1\$s Tage", e.spanDays) else L.t("Heute")) + (taker?.let { " · " + app.thisdog.model.EventTalk.reminderLine(it) } ?: "")

    /** Wer das Vorkommen übernimmt, wenn nicht ich: der Name aus dem Rudel des Hundes, dem der Termin gehört. */
    private fun taker(dogs: app.thisdog.data.Dogs, e: CalendarEntry): String? {
        val (store, id) = e.eventID?.let(dogs::systemEvent) ?: return null
        val take = store.take(id, e.occurrenceDay) ?: return null
        return Graph.account.name(take.who, store)
    }

    /**
     * Wohin das Antippen einer Erinnerung führt (wie `Reminders.target` auf iOS): ein Termin (`ref` wie in
     * `eventsForSystem`, `tag` das Vorkommen), eine Fälligkeit oder der Geburtstag (beim Hund, `hund` mit mehreren Hunden).
     */
    fun target(e: CalendarEntry): Map<String, String> = buildMap {
        if (e.eventID != null) { put(Ziel.KIND, Ziel.TERMINE); put(Ziel.REF, e.eventID); put(Ziel.TAG, e.start.iso) }
        else put(Ziel.KIND, if (e.kind == app.thisdog.model.EntryKind.BIRTHDAY) Ziel.GEBURTSTAG else Ziel.FAELLIG)
        if (e.dog.isNotEmpty()) put(Ziel.HUND, e.dog)
    }

    /** Eine Medikamenten-Gabe als Erinnerung: zur Uhrzeit, beim Hund, dem sie gehört. */
    data class Dose(val at: LocalDateTime, val dog: String, val careID: String, val title: String, val text: String)

    /**
     * So viele Tage im Voraus werden Gaben geplant (wie auf iOS); sie gehen den Terminen vor. Jede ausgelöste Erinnerung
     * plant neu – so läuft das Fenster weiter, auch wenn die App tagelang zu bleibt.
     */
    const val DOSE_DAYS = 7

    /**
     * Die Gaben der nächsten Tage aller Hunde, aufsteigend; nur, was noch bevorsteht und nicht gegeben ist.
     * Titel „Stella: Antibiotikum“ bei mehreren Hunden, sonst „Antibiotikum“; Text die Dosis.
     */
    fun doses(dogs: app.thisdog.data.Dogs, now: LocalDateTime): List<Dose> {
        val today = app.thisdog.model.Day(now.toLocalDate())
        return dogs.stores.flatMap { s ->
            app.thisdog.data.DayPlan.doses(s, today, DOSE_DAYS).mapNotNull { d ->
                val (h, m) = clock(d.slot) ?: return@mapNotNull null
                val at = d.day.date.atTime(h, m)
                if (!at.isAfter(now)) return@mapNotNull null
                val name = d.med.name.ifEmpty { L.t("Medikament") }
                Dose(at, s.id, d.careID, if (dogs.hasSeveral) "${dogs.name(s)}: $name" else name, d.med.dose.ifEmpty { L.t("Zeit für die Gabe") })
            }
        }.sortedBy { it.at }
    }

    /** Plant die nächsten Erinnerungen neu: zuerst die Gaben der nächsten Tage, dann Termine, zusammen höchstens LIMIT. */
    fun schedule(context: Context) {
        cancelAll(context)
        if (!isEnabled(context)) return
        // Alle Hunde; mit mehreren steht der Hund vor dem Titel.
        val dogs = Graph.dogs
        val doneable = dogs.markableDueIds
        val am = context.getSystemService(AlarmManager::class.java)
        val now = LocalDateTime.now()
        val doses = doses(dogs, now).take(LIMIT)
        val plan = upcoming(dogs.eventsForSystem, dogs.dogEntriesForSystem, now).take(LIMIT - doses.size)
        fun set(i: Int, at: LocalDateTime, intent: Intent) {
            val pi = PendingIntent.getBroadcast(context, i, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli(), pi)
        }
        doses.forEachIndexed { i, d ->
            set(i, d.at, Intent(context, ReminderReceiver::class.java).putExtra("titel", d.title).putExtra("text", d.text).putExtra("id", d.careID)
                .putExtra("hund", d.dog).putExtra(Ziel.KIND, Ziel.GABE))
        }
        plan.forEachIndexed { j, (at, e) ->
            set(doses.size + j, at, Intent(context, ReminderReceiver::class.java).putExtra("titel", title(e)).putExtra("text", body(e, taker(dogs, e))).putExtra("id", e.id)
                .putExtra("abhaken", e.id in doneable).apply { for ((k, v) in target(e)) putExtra(k, v) })
        }
        prefs(context).edit().putInt("geplant", doses.size + plan.size).apply()
    }

    private fun cancelAll(context: Context) {
        val am = context.getSystemService(AlarmManager::class.java)
        repeat(prefs(context).getInt("geplant", LIMIT)) { i ->
            PendingIntent.getBroadcast(context, i, Intent(context, ReminderReceiver::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE)?.let { am.cancel(it); it.cancel() }
        }
        prefs(context).edit().putInt("geplant", 0).apply()
    }

    fun channel(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) nm.createNotificationChannel(NotificationChannel(CHANNEL, L.t("Erinnerungen an Termine"), NotificationManager.IMPORTANCE_DEFAULT))
    }

    /** `target`: wohin das Antippen führt ([Ziel], dieselben Schlüssel wie auf iOS). */
    fun show(context: Context, id: String, title: String, text: String, doneable: Boolean = false, doseDog: String? = null, target: Map<String, String> = emptyMap()) {
        channel(context)
        val tap = Intent(context, MainActivity::class.java).setAction(Ziel.ACTION).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        for ((k, v) in target) tap.putExtra(k, v)
        // Mit UPDATE_CURRENT: Extras zählen beim Vergleich zweier PendingIntents nicht – sonst bliebe das Ziel einer älteren Erinnerung.
        val open = PendingIntent.getActivity(context, id.hashCode(), tap, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val b = Notification.Builder(context, CHANNEL).setSmallIcon(R.drawable.icon_hund).setColor(0xFFEE6A24.toInt())
            .setContentTitle(title).setContentText(text).setAutoCancel(true).setContentIntent(open).setCategory(Notification.CATEGORY_REMINDER)
            // Auf dem gesperrten Bildschirm nur „Erinnerung“ – Medikamente und Termine stehen erst nach dem Entsperren da.
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(Notification.Builder(context, CHANNEL).setSmallIcon(R.drawable.icon_hund).setColor(0xFFEE6A24.toInt())
                .setContentTitle(L.t("Erinnerung von ThisDog")).build())
        // Impfung und Entwurmung: gleich aus der Mitteilung abhaken, auch auf einer verbundenen Uhr.
        if (doneable) {
            val done = PendingIntent.getBroadcast(context, id.hashCode(), Intent(context, DoneReceiver::class.java).putExtra("id", id),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            b.addAction(Notification.Action.Builder(null, L.t("Erledigt"), done).locked().build())
        }
        // Eine Gabe: „Gegeben“ hakt sie beim richtigen Hund ab.
        if (doseDog != null) {
            val given = PendingIntent.getBroadcast(context, id.hashCode(), Intent(context, GivenReceiver::class.java).putExtra("id", id).putExtra("hund", doseDog),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            b.addAction(Notification.Action.Builder(null, L.t("Gegeben"), given).locked().build())
        }
        context.getSystemService(NotificationManager::class.java).notify("erinnerung", id.hashCode(), b.build())
    }

    /** „Gegeben“ und „Erledigt“ nur am entsperrten Telefon – sonst könnte jeder, der es in der Hand hat, eine Gabe abhaken. */
    private fun Notification.Action.Builder.locked(): Notification.Action.Builder =
        if (android.os.Build.VERSION.SDK_INT >= 31) setAuthenticationRequired(true) else this
}

/** „Erledigt“ an einer Erinnerung: abhaken, ohne die App zu öffnen. */
class DoneReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra("id") ?: return
        Graph.init(context)
        Graph.dogs.markDone(id)
        WeekWidget.refresh(context)
        context.getSystemService(NotificationManager::class.java).cancel("erinnerung", id.hashCode())
        Reminders.schedule(context)
        syncNow(this)
    }
}

/**
 * Nach einer Aktion aus der Mitteilung gleich abgleichen, solange das System den Empfänger noch leben lässt – sonst
 * erführe das Rudel erst beim nächsten Öffnen davon und gäbe vielleicht doppelt (L52).
 */
internal fun syncNow(receiver: BroadcastReceiver) {
    val pending = receiver.goAsync()
    Graph.scope.launch {
        runCatching { kotlinx.coroutines.withTimeout(9_000) { Graph.account.sync() } }
        pending.finish()
    }
}

class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // „hund“ trägt bei Gaben den Hund für „Gegeben“, bei anderen Erinnerungen nur das Ziel (vor dem Ziel geplant: nur Gaben).
        val target = listOf(Ziel.KIND, Ziel.REF, Ziel.TAG, Ziel.HUND).mapNotNull { k -> intent.getStringExtra(k)?.let { k to it } }.toMap()
        Reminders.show(context, intent.getStringExtra("id") ?: return, intent.getStringExtra("titel") ?: return, intent.getStringExtra("text") ?: "",
            intent.getBooleanExtra("abhaken", false), intent.getStringExtra("hund").takeIf { (target[Ziel.KIND] ?: Ziel.GABE) == Ziel.GABE }, target)
        // Das Fenster weiterschieben: Ohne geöffnete App kämen nach DOSE_DAYS sonst keine Erinnerungen mehr.
        runCatching { Graph.init(context); Reminders.schedule(context) }
    }
}

/**
 * „Gegeben“ an einer Medikamenten-Erinnerung: schreibt den care-Datensatz beim Hund, dem das Medikament gehört –
 * dieselbe Kennung wie das Abhaken auf der Startseite, also nie doppelt.
 */
class GivenReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra("id") ?: return
        Graph.init(context)
        val store = Graph.dogs.store(intent.getStringExtra("hund") ?: return) ?: return
        // `<Tag>_med_<Medikament>_<HHmm>`: Tag, Medikament und Uhrzeit stehen in der Kennung.
        val m = Regex("^(\\d{4}-\\d{2}-\\d{2})_med_(.+)_(\\d{2})(\\d{2})$").find(id)
        if (m != null && store.care(id) == null) {
            val (d, med, h, min) = m.destructured
            store.save(app.thisdog.model.Care(id, d, app.thisdog.model.Care.MED, "$h:$min", System.currentTimeMillis().toDouble(), med))
        }
        context.getSystemService(NotificationManager::class.java).cancel("erinnerung", id.hashCode())
        Reminders.schedule(context)
        syncNow(this)
    }
}

/** Nach dem Hochfahren und nach einem Update sind geplante Wecker weg – also neu planen. */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Graph.init(context)
        Reminders.schedule(context)
        // Ein Fehler im Systemkalender darf das Planen der Erinnerungen nicht mitreißen.
        runCatching { SystemCalendar.sync(context) }
    }
}
