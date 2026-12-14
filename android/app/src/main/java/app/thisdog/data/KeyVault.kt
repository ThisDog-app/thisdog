package app.thisdog.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Wo die Rudel-Schlüssel liegen. Auf dem Gerät im Android-Keystore verschlüsselt, im Test im Speicher. */
interface KeyVault {
    fun packKey(pack: Int): ByteArray?
    fun setPackKey(key: ByteArray, pack: Int)
    fun removePackKey(pack: Int)

    /**
     * Das Geheimnis der letzten Rudel-Einladung (kurzer Link, „Letzte Einladung wieder zeigen“). Es öffnet den
     * Rudel-Schlüssel beim Server, ist also so viel wert wie dieser und liegt genauso geschützt. Null löscht es.
     */
    fun inviteSecret(): String?
    fun setInviteSecret(secret: String?)

    /**
     * Holt einen Rudel-Schlüssel aus der Sicherung, die eine Neuinstallation übersteht (Block Store), und legt ihn
     * wieder hier ab. Null, wenn es keine gibt. Darf blockieren – nie auf dem Hauptfaden rufen.
     */
    fun restorePackKey(pack: Int): ByteArray? = null

    class Memory : KeyVault {
        private val m = mutableMapOf<Int, ByteArray>()
        private var invite: String? = null
        override fun packKey(pack: Int) = m[pack]
        override fun setPackKey(key: ByteArray, pack: Int) { m[pack] = key }
        override fun removePackKey(pack: Int) { m.remove(pack) }
        override fun inviteSecret() = invite
        override fun setInviteSecret(secret: String?) { invite = secret }
    }
}

/**
 * Die Rudel-Schlüssel müssen sich weitergeben lassen (Einladungslink), ein Keystore-Schlüssel nicht. Deshalb liegt
 * jeder Rudel-Schlüssel mit einem Gerätschlüssel aus dem Android-Keystore verschlüsselt in den Einstellungen – der
 * Gerätschlüssel selbst verlässt die sichere Hardware nie.
 */
class AndroidKeyVault(context: Context) : KeyVault {
    private val prefs = context.getSharedPreferences("rudel-schluessel", Context.MODE_PRIVATE)
    private val alias = "thisdog-geraet"

    private fun deviceKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry(alias, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
        return gen.generateKey()
    }

    private fun read(name: String): ByteArray? {
        val stored = prefs.getString(name, null) ?: return null
        return runCatching {
            val data = Base64.getDecoder().decode(stored)
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, deviceKey(), GCMParameterSpec(128, data, 0, 12))
            c.doFinal(data, 12, data.size - 12)
        }.getOrNull()
    }

    private fun write(name: String, value: ByteArray) {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, deviceKey())
        // Sofort auf die Platte: Stirbt die App gleich danach, wäre der Schlüssel sonst weg und das Rudel nicht mehr lesbar.
        prefs.edit().putString(name, Base64.getEncoder().encodeToString(c.iv + c.doFinal(value))).commit()
    }

    override fun packKey(pack: Int): ByteArray? = read("pack-$pack")?.takeIf { it.size == 32 }
    override fun setPackKey(key: ByteArray, pack: Int) = write("pack-$pack", key)
    override fun removePackKey(pack: Int) { prefs.edit().remove("pack-$pack").apply() }

    override fun inviteSecret(): String? = read("einladung")?.decodeToString()
    override fun setInviteSecret(secret: String?) {
        if (secret == null) prefs.edit().remove("einladung").apply() else write("einladung", secret.toByteArray())
    }
}

/**
 * Die Sicherung der Rudel-Schlüssel außerhalb der App-Daten: auf dem Gerät Google Block Store (ohne Cloud), wie die
 * Sitzung. Ohne sie kam nach einer Neuinstallation zwar das Konto zurück, das eigene Rudel blieb aber unlesbar.
 */
interface PackKeyBackup {
    fun read(): Map<Int, ByteArray>
    fun write(keys: Map<Int, ByteArray>)

    class Memory(var keys: Map<Int, ByteArray> = emptyMap()) : PackKeyBackup {
        override fun read() = keys
        override fun write(keys: Map<Int, ByteArray>) { this.keys = keys }
    }
}

/**
 * Ein Schlüsselspeicher, der jede Änderung zusätzlich sichert. Gelesen wird immer vom Gerät; nur wenn ein Schlüssel
 * fehlt, holt `restorePackKey` ihn aus der Sicherung. Schreiben in die Sicherung geschieht im Hintergrund.
 */
class BackedKeyVault(private val inner: KeyVault, private val backup: PackKeyBackup,
                     private val background: (() -> Unit) -> Unit = { work -> Thread(work).start() }) : KeyVault by inner {
    private val lock = Any()

    override fun setPackKey(key: ByteArray, pack: Int) {
        inner.setPackKey(key, pack)
        background { synchronized(lock) { runCatching { backup.write(backup.read() + (pack to key)) } } }
    }

    override fun removePackKey(pack: Int) {
        inner.removePackKey(pack)
        background { synchronized(lock) { runCatching { val all = backup.read(); if (pack in all) backup.write(all - pack) } } }
    }

    override fun restorePackKey(pack: Int): ByteArray? {
        inner.packKey(pack)?.let { return it }
        val key = synchronized(lock) { runCatching { backup.read()[pack] }.getOrNull() } ?: return null
        if (key.size != 32) return null
        inner.setPackKey(key, pack)
        return key
    }
}
