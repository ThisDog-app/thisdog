package app.thisdog.crypto

import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/**
 * Kurze Einladungslinks (wie InviteSecret.swift, byte-genau gleich): thisdog.app/rudel/#<G> und thisdog.app/freund/#<G>.
 *
 * G sind 16 Zufallsbytes, als Base64url genau 22 Zeichen. Aus G entsteht zweierlei, und beides lässt sich nicht
 * zurückrechnen: die Kennung (`lookup`), unter der der Server die Einladung findet, und ein Schlüssel (`wrapKey`), mit
 * dem der Rudel- bzw. Freundschaftsschlüssel verschlüsselt beim Server liegt. Der Server sieht G nie – es steht nur
 * hinter dem „#“ – und kann den Schlüssel deshalb nicht öffnen. Früher stand der ganze Schlüssel im Link (#k=…, 43
 * Zeichen) neben einem eigenen Geheimnis im Pfad; so ist der Link nur noch halb so lang und passt in einen kleineren QR-Code.
 */
object InviteSecret {
    /** Wofür eine Einladung ist; als AAD gebunden, damit ein Rudel-Schlüssel nie als Freundschaftsschlüssel aufgeht. */
    enum class Kind(val path: String, val aad: String) {
        PACK("rudel", "thisdog/einladung/rudel"),
        FRIEND("freund", "thisdog/einladung/freund"),
    }

    const val LENGTH = 22
    private const val BYTES = 16
    private val pattern = Regex("[A-Za-z0-9_-]{$LENGTH}")
    private val random = SecureRandom()
    private val b64 = Base64.getUrlEncoder().withoutPadding()

    fun new(): String = b64.encodeToString(ByteArray(BYTES).also { random.nextBytes(it) })

    /** Genau 22 Zeichen, die wieder 16 Bytes ergeben – alles andere ist ein abgeschnittener oder fremder Link. */
    fun bytes(secret: String): ByteArray? =
        if (!pattern.matches(secret)) null
        else runCatching { Base64.getUrlDecoder().decode(secret) }.getOrNull()?.takeIf { it.size == BYTES && b64.encodeToString(it) == secret }

    fun isValid(secret: String) = bytes(secret) != null

    /** Die Kennung für den Server: SHA-256 über einen festen Vorsatz und G, Base64url (43 Zeichen). */
    fun lookup(secret: String): String = b64.encodeToString(derive("thisdog/einladung/kennung", secret))

    /** Der AES-256-Schlüssel, der den eigentlichen Schlüssel beim Server einhüllt. */
    fun wrapKey(secret: String): ByteArray = derive("thisdog/einladung/schluessel", secret)

    /** Den 32-Byte-Schlüssel für den Server einhüllen: Nonce ‖ Geheimtext ‖ Prüfsumme, Base64url (80 Zeichen). */
    fun seal(key: ByteArray, secret: String, kind: Kind): String =
        b64.encodeToString(Sealing.sealBytes(key, wrapKey(secret), kind.aad))

    /** Null, wenn G nicht passt oder der Server etwas anderes geschickt hat – dann gibt es keinen Schlüssel. */
    fun open(sealed: String, secret: String, kind: Kind): ByteArray? = runCatching {
        Sealing.openBytes(Base64.getUrlDecoder().decode(sealed), wrapKey(secret), kind.aad)
    }.getOrNull()?.takeIf { it.size == 32 }

    private fun derive(label: String, secret: String): ByteArray {
        val g = bytes(secret) ?: throw IllegalArgumentException("kein Einladungsgeheimnis")
        return MessageDigest.getInstance("SHA-256").run { update(label.toByteArray()); update(g); digest() }
    }

    /** Was ein geöffneter Link ist. Reine Funktion, damit sich die Erkennung ohne Gerät prüfen lässt. */
    sealed interface Link {
        /** Kurz: /rudel/#<G> bzw. /freund/#<G>. */
        data class Short(val kind: Kind, val secret: String) : Link
        /** Alt: /rudel/<Geheimnis>#k=<Schlüssel>; der Schlüssel fehlt, wenn das „#“ unterwegs verloren ging. */
        class Old(val kind: Kind, val secret: String, val key: ByteArray?) : Link
        /** Eine Einladung, aber unvollständig (z. B. G abgeschnitten) – lieber sagen als still nichts tun. */
        data class Broken(val kind: Kind) : Link
        data class SignIn(val secret: String) : Link
    }

    /** `path` wie /rudel/ oder /rudel/<Geheimnis>, `fragment` ohne „#“. Null: kein Link von ThisDog. */
    fun parse(path: String, fragment: String?): Link? {
        val parts = path.trim('/').split('/')
        if (parts[0] == "anmelden") return if (parts.size == 2 && parts[1].isNotEmpty()) Link.SignIn(parts[1]) else null
        val kind = Kind.entries.firstOrNull { it.path == parts[0] } ?: return null
        return when {
            parts.size == 1 -> if (fragment != null && isValid(fragment)) Link.Short(kind, fragment) else Link.Broken(kind)
            parts.size == 2 && parts[1].isNotEmpty() -> Link.Old(kind, parts[1], Sealing.keyFromFragment(fragment))
            else -> null
        }
    }
}
