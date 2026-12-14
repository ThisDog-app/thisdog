package app.thisdog

import app.thisdog.data.DogStore
import app.thisdog.data.SyncRecord
import app.thisdog.data.ThisDogJson
import app.thisdog.model.DogProfile
import app.thisdog.model.WeightEntry
import java.io.File
import java.nio.file.Files
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Futter-Rechner: Das Gewicht muss ankommen, auch wenn das Profil ohne oder mit Text-Gewicht kommt. */
class GewichtTest {
    private fun store() = DogStore(File(Files.createTempDirectory("gewicht").toFile(), "thisdog.json"))

    @Test fun profileWithoutWeightTakesLatestFromList() {
        val s = store()
        s.upsert(app.thisdog.data.Kinds.weight, WeightEntry("2026-01-10", 11.0))
        s.upsert(app.thisdog.data.Kinds.weight, WeightEntry("2026-10-01", 12.5))
        s.upsert(app.thisdog.data.Kinds.weight, WeightEntry("2026-05-01", 13.0))
        // Profil kommt per Abgleich ohne Gewicht.
        s.applyIncoming(listOf(SyncRecord("profile", "profile", 5.0, payload = JsonObject(mapOf("name" to JsonPrimitive("Stella"))))), 1, emptyList())
        assertEquals("Stella", s.profile.name)
        assertEquals(12.5, s.profile.weightKg!!, 0.0)
    }

    @Test fun profileWeightWinsOverList() {
        val s = store()
        s.save(DogProfile(name = "Stella", weightKg = 20.0))
        s.upsert(app.thisdog.data.Kinds.weight, WeightEntry("2026-10-01", 12.5))
        assertEquals(20.0, s.profile.weightKg!!, 0.0)
    }

    @Test fun weightAsText() {
        val p = ThisDogJson.decodeFromString(DogProfile.serializer(), """{"name":"Stella","weightKg":"12,5","targetWeightKg":"11.0"}""")
        assertEquals(12.5, p.weightKg!!, 0.0)
        assertEquals(11.0, p.targetWeightKg!!, 0.0)
        val bad = ThisDogJson.decodeFromString(DogProfile.serializer(), """{"name":"Stella","weightKg":"viel","targetWeightKg":null}""")
        assertEquals("Profil bleibt, nur das Gewicht fehlt", "Stella", bad.name)
        assertNull(bad.weightKg); assertNull(bad.targetWeightKg)
        // Zahlen bleiben Zahlen, hin und zurück.
        val again = ThisDogJson.decodeFromJsonElement(DogProfile.serializer(), ThisDogJson.encodeToJsonElement(DogProfile.serializer(), DogProfile(weightKg = 9.5)))
        assertEquals(9.5, again.weightKg!!, 0.0)
    }
}
