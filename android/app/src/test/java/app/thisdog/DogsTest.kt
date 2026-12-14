package app.thisdog

import app.thisdog.data.DogStore
import app.thisdog.data.Dogs
import app.thisdog.data.SyncRecord
import app.thisdog.data.ThisDogJson
import app.thisdog.model.Day
import app.thisdog.model.DogEvent
import app.thisdog.model.DogProfile
import app.thisdog.model.EntryKind
import app.thisdog.model.Vaccination
import app.thisdog.model.Walk
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mehrere Hunde auf einem Gerät: eigener Hund und Hund als Hundesitter:in, jeder in seinem Rudel (wie DogsTests.swift). */
class DogsTest {
    private fun folder(): File = Files.createTempDirectory("hunde").toFile()
    private fun named(s: DogStore, name: String) = s.save(DogProfile(name = name))

    @Test fun separateStores() {
        val dir = folder()
        val dogs = Dogs(dir)
        val own = dogs.active
        own.switchPack(1, keepLocal = true)
        named(own, "Bello")
        own.save(DogEvent(id = "evt_bello", title = "Tierarzt", start = "2026-11-20"))
        val sitter = dogs.add(2)
        named(sitter, "Stella")
        sitter.save(DogEvent(id = "evt_stella", title = "Hundeschule", start = "2026-11-21"))

        assertEquals(2, dogs.stores.size)
        assertEquals(listOf("evt_bello"), own.events.map { it.id })
        assertEquals(listOf("evt_stella"), sitter.events.map { it.id })
        // Was hinausgeht, geht nur ins eigene Rudel.
        assertTrue(own.outgoingRecords().none { it.id == "evt_stella" })
        assertTrue(sitter.outgoingRecords().none { it.id == "evt_bello" })

        // Nach einem Neustart sind beide wieder da, jeder mit seinem Rudel.
        val again = Dogs(dir)
        assertEquals(setOf(1, 2), again.stores.mapNotNull { it.packID }.toSet())
        assertEquals(listOf("evt_stella"), again.store(2)?.events?.map { it.id })
    }

    @Test fun calendarShowsAll() {
        val dogs = Dogs(folder())
        named(dogs.active, "Bello")
        dogs.active.save(DogEvent(id = "evt_a", title = "Tierarzt", start = "2026-11-20"))
        val sitter = dogs.add(2)
        named(sitter, "Stella")
        sitter.save(DogEvent(id = "evt_a", title = "Hundeschule", start = "2026-11-20"))

        val mine = dogs.entries(emptyList()).filter { it.eventID == "evt_a" }
        assertEquals(2, mine.size)
        // Gleiche Kennung in zwei Rudeln: im Kalender trotzdem zwei Einträge.
        assertEquals(2, mine.map { it.id }.toSet().size)
        assertEquals(setOf("Bello", "Stella"), mine.map { it.dogName }.toSet())
        // Ein Eintrag führt zum Termin seines Hundes.
        val hit = dogs.event(mine.first { it.dogName == "Stella" })
        assertNotNull(hit)
        assertSame(sitter, hit!!.first)
        assertEquals("Hundeschule", hit.second.title)
    }

    @Test fun singleDogUnchanged() {
        val dogs = Dogs(folder())
        dogs.active.save(DogEvent(id = "evt_a", title = "Tierarzt", start = "2026-11-20"))
        val entries = dogs.entries(emptyList())
        assertTrue(entries.all { it.dogName.isEmpty() })
        assertTrue(entries.any { it.id == "evt_a" })
        assertEquals(listOf("Tierarzt"), dogs.eventsForSystem.map { it.title })
    }

    @Test fun systemEventsNamed() {
        val dogs = Dogs(folder())
        named(dogs.active, "Bello")
        dogs.active.save(DogEvent(id = "evt_a", title = "Tierarzt", start = "2026-11-20"))
        val sitter = dogs.add(2)
        named(sitter, "Stella")
        sitter.save(DogEvent(id = "evt_a", title = "Tierarzt", start = "2026-11-20"))
        val events = dogs.eventsForSystem
        assertEquals(setOf("Bello: Tierarzt", "Stella: Tierarzt"), events.map { it.title }.toSet())
        assertEquals(2, events.map { it.id }.toSet().size)
        // Der erste Hund behält seine Kennungen: Bestehende Einträge im Systemkalender bleiben verknüpft.
        assertTrue(events.any { it.id == "evt_a" })
        // Geburtstage tragen den Hund in der Kennung, Fälligkeiten behalten „due_…“ fürs Abhaken.
        assertTrue(dogs.dogEntriesForSystem.filter { it.kind == EntryKind.HEALTH }.all { it.id.startsWith("due_") })
    }

    @Test fun markDoneFindsDog() {
        val dogs = Dogs(folder())
        val sitter = dogs.add(2)
        sitter.save(Vaccination("vac_stella", "Tollwut", Day.today().addingYears(-1).iso, Day.today().iso))
        assertTrue("due_vac_stella" in dogs.markableDueIds)
        assertTrue(dogs.markDone("due_vac_stella"))
        assertEquals(2, sitter.vaccinations.size)
        assertTrue(dogs.active.vaccinations.isEmpty())
    }

    @Test fun walkWithTwoDogs() {
        val dogs = Dogs(folder())
        val sitter = dogs.add(2)
        val w = Walk("walk_1", 1_000.0, 2_000.0, 1_000.0, 800.0, "")
        dogs.active.save(w)
        sitter.adopt(w)
        assertEquals(1, dogs.walks.size)
        assertEquals(2, dogs.dogs(w).size)
    }

    @Test fun absorbKeepsPackProfile() {
        val dogs = Dogs(folder())
        val here = dogs.active
        named(here, "stella")
        here.save(DogEvent(id = "evt_hier", title = "Krallen schneiden", start = "2026-11-20"))
        val pack = dogs.add(5)
        val profile = ThisDogJson.encodeToJsonElement(DogProfile.serializer(), DogProfile(name = "Stella", chip = "276"))
        pack.applyIncoming(listOf(SyncRecord("profile", "profile", 1.0, payload = profile)), 1, emptyList())

        pack.absorb(here)
        dogs.remove(here)

        assertEquals(1, dogs.stores.size)
        assertSame(pack, dogs.active)
        assertEquals("Stella", pack.profile.name)
        assertEquals("276", pack.profile.chip)
        assertEquals(listOf("evt_hier"), pack.events.map { it.id })
        assertTrue(pack.outgoingRecords().any { it.id == "evt_hier" })
        assertTrue(pack.outgoingRecords().none { it.kind == "profile" })
    }

    @Test fun removeAndActive() {
        val dir = folder()
        val memory = Dogs.Memory.InMemory()
        val dogs = Dogs(dir, memory)
        dogs.remove(dogs.active)
        assertEquals(1, dogs.stores.size)
        named(dogs.active, "Bello")
        val sitter = dogs.add(3)
        dogs.activate(sitter)
        val again = Dogs(dir, memory)
        assertEquals(3, again.active.packID)
        // Ist der erste Hund zusammengeführt und weg, entsteht beim Neustart kein leerer neuer.
        again.remove(again.stores.first { it.packID != 3 })
        assertEquals(1, Dogs(dir, memory).stores.size)
    }

    @Test fun emptiness() {
        val dogs = Dogs(folder())
        assertTrue(dogs.active.isEmpty)
        dogs.active.save(DogEvent(id = "evt", title = "x", start = "2026-01-01"))
        assertFalse(dogs.active.isEmpty)
    }
}
