package app.thisdog

import app.thisdog.crypto.InviteSecret
import app.thisdog.crypto.InviteSecret.Kind
import app.thisdog.crypto.InviteSecret.Link
import app.thisdog.crypto.Sealing
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Kurze Einladungslinks: dieselbe Ableitung wie auf iOS (Test-Vektor aus KURZLINK.md) und die Erkennung der Links. */
class InviteSecretTest {
    private val vector = Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(16) { it.toByte() })

    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }

    @Test fun matchesTheSharedVector() {
        assertEquals("AAECAwQFBgcICQoLDA0ODw", vector)
        assertEquals("RmMxe53BDheII8p3poVGjMAQasMnnV6cnanylX9uu_g", InviteSecret.lookup(vector))
        assertEquals("94e0c12a5e8f4b8ad01ef1c65fa7fb4036d84e4c94ea77835273d50969ca843c", hex(InviteSecret.wrapKey(vector)))
    }

    @Test fun newSecretsHaveTheRightShape() {
        val a = InviteSecret.new(); val b = InviteSecret.new()
        assertEquals(22, a.length)
        assertTrue(InviteSecret.isValid(a) && a != b)
        assertEquals(43, InviteSecret.lookup(a).length)
    }

    @Test fun sealsAndOpens() {
        val key = Sealing.newKey(); val g = InviteSecret.new()
        val sealed = InviteSecret.seal(key, g, Kind.PACK)
        assertEquals("Nonce, Geheimtext, Prüfsumme: 60 Bytes", 80, sealed.length)
        assertTrue(sealed.matches(Regex("[A-Za-z0-9_-]+")))
        assertArrayEquals(key, InviteSecret.open(sealed, g, Kind.PACK))
    }

    @Test fun wrongSecretOrKindDoesNotOpen() {
        val key = Sealing.newKey(); val g = InviteSecret.new()
        val sealed = InviteSecret.seal(key, g, Kind.PACK)
        assertNull(InviteSecret.open(sealed, InviteSecret.new(), Kind.PACK))
        assertNull("Ein Rudel-Schlüssel geht nicht als Freundschaftsschlüssel auf", InviteSecret.open(sealed, g, Kind.FRIEND))
        assertNull(InviteSecret.open("kaputt", g, Kind.PACK))
    }

    @Test fun recognisesShortOldAndBrokenLinks() {
        assertEquals(Link.Short(Kind.PACK, vector), InviteSecret.parse("/rudel/", vector))
        assertEquals(Link.Short(Kind.FRIEND, vector), InviteSecret.parse("/freund", vector))

        val key = Sealing.newKey()
        val old = InviteSecret.parse("/rudel/abcdefghijklmnopqrstuvwxyz012345", "k=" + Sealing.encodeKey(key)) as Link.Old
        assertEquals(Kind.PACK, old.kind); assertEquals("abcdefghijklmnopqrstuvwxyz012345", old.secret); assertArrayEquals(key, old.key)
        val oldFriend = InviteSecret.parse("/freund/abcdefghijklmnopqrstuvwx", "k=" + Sealing.encodeKey(key)) as Link.Old
        assertEquals(Kind.FRIEND, oldFriend.kind)
        assertNull("alter Link ohne #: Beitreten geht, nur ohne Schlüssel", (InviteSecret.parse("/rudel/abcdefghijklmnopqrstuvwx", null) as Link.Old).key)

        assertEquals("21 Zeichen: abgeschnitten", Link.Broken(Kind.PACK), InviteSecret.parse("/rudel/", vector.dropLast(1)))
        assertEquals(Link.Broken(Kind.FRIEND), InviteSecret.parse("/freund/", vector + "A"))
        assertEquals(Link.Broken(Kind.PACK), InviteSecret.parse("/rudel/", null))
        assertEquals(Link.Broken(Kind.PACK), InviteSecret.parse("/rudel/", "k=" + Sealing.encodeKey(key)))
        // 22 Zeichen, die nicht genau 16 Bytes ergeben (das letzte Zeichen trägt überzählige Bits).
        assertEquals(Link.Broken(Kind.PACK), InviteSecret.parse("/rudel/", vector.dropLast(1) + "x"))

        assertEquals(Link.SignIn("abc"), InviteSecret.parse("/anmelden/abc", null))
        assertNull(InviteSecret.parse("/wissen/", vector))
        assertNull(InviteSecret.parse("/rudel/a/b", null))
    }
}
