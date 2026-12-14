import Foundation
import Testing
@testable import ThisDog

/// Mehrere Hunde auf einem Gerät: eigener Hund und Hund als Hundesitter:in, jeder in seinem Rudel.
@Suite("Mehrere Hunde")
@MainActor
struct DogsTests {
    private func folder() -> URL {
        let f = URL.temporaryDirectory.appending(path: "hunde-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    private func defaults() -> UserDefaults {
        let name = "hunde-test-\(UUID().uuidString)"
        return UserDefaults(suiteName: name)!
    }

    private func named(_ s: DogStore, _ name: String) {
        var p = DogProfile(); p.name = name
        s.save(p)
    }

    @Test("Ein neues Rudel ist ein eigener Hund mit eigener Datei; die Daten bleiben getrennt")
    func separateStores() {
        let dir = folder()
        let dogs = Dogs(folder: dir, defaults: defaults())
        let own = dogs.active
        own.switchPack(to: 1, keepLocal: true)
        named(own, "Bello")
        own.save(DogEvent(id: "evt_bello", title: "Tierarzt", start: Day(2026, 11, 20)))

        let sitter = dogs.add(pack: 2)
        named(sitter, "Stella")
        sitter.save(DogEvent(id: "evt_stella", title: "Hundeschule", start: Day(2026, 11, 21)))

        #expect(dogs.stores.count == 2)
        #expect(own.events.map(\.id) == ["evt_bello"])
        #expect(sitter.events.map(\.id) == ["evt_stella"])
        // Was hinausgeht, geht nur ins eigene Rudel.
        #expect(own.outgoingRecords().allSatisfy { $0.id != "evt_stella" })
        #expect(sitter.outgoingRecords().allSatisfy { $0.id != "evt_bello" })

        // Nach einem Neustart sind beide wieder da, jeder mit seinem Rudel.
        let again = Dogs(folder: dir, defaults: defaults())
        #expect(Set(again.stores.compactMap(\.packID)) == [1, 2])
        #expect(again.store(pack: 2)?.events.map(\.id) == ["evt_stella"])
    }

    @Test("Der Kalender zeigt alle Hunde, jeder Eintrag mit seinem Hund")
    func calendarShowsAll() throws {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        named(dogs.active, "Bello")
        dogs.active.save(DogEvent(id: "evt_a", title: "Tierarzt", start: Day(2026, 11, 20)))
        let sitter = dogs.add(pack: 2)
        named(sitter, "Stella")
        sitter.save(DogEvent(id: "evt_a", title: "Hundeschule", start: Day(2026, 11, 20)))

        let mine = dogs.entries.filter { $0.eventID == "evt_a" }
        #expect(mine.count == 2)
        // Gleiche Kennung in zwei Rudeln: im Kalender trotzdem zwei Einträge.
        #expect(Set(mine.map(\.id)).count == 2)
        #expect(Set(mine.map(\.dogName)) == ["Bello", "Stella"])
        // Ein Eintrag führt zum Termin seines Hundes.
        let stella = try #require(mine.first { $0.dogName == "Stella" })
        let hit = try #require(dogs.event(of: stella))
        #expect(hit.store === sitter && hit.event.title == "Hundeschule")
        // Saisonale Hinweise gelten für alle und stehen nur einmal da.
        let seasonal = dogs.entries.filter { $0.kind == .seasonal || $0.kind == .warning }
        #expect(Set(seasonal.map(\.id)).count == seasonal.count)
    }

    @Test("Mit einem Hund ändert sich nichts: keine Kennzeichnung, dieselben Kennungen")
    func singleDogUnchanged() {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        dogs.active.save(DogEvent(id: "evt_a", title: "Tierarzt", start: Day(2026, 11, 20)))
        #expect(dogs.entries.map(\.id) == dogs.active.entries.map(\.id))
        #expect(dogs.entries.allSatisfy { $0.dogName.isEmpty })
        #expect(dogs.eventsForSystem.map(\.title) == ["Tierarzt"])
    }

    @Test("Erinnerungen und Systemkalender: der Hund steht vor dem Titel, Kennungen fallen nicht zusammen")
    func systemEventsNamed() {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        named(dogs.active, "Bello")
        dogs.active.save(DogEvent(id: "evt_a", title: "Tierarzt", start: Day(2026, 11, 20)))
        let sitter = dogs.add(pack: 2)
        named(sitter, "Stella")
        sitter.save(DogEvent(id: "evt_a", title: "Tierarzt", start: Day(2026, 11, 20)))
        let events = dogs.eventsForSystem
        #expect(Set(events.map(\.title)) == ["Bello: Tierarzt", "Stella: Tierarzt"])
        #expect(Set(events.map(\.id)).count == 2)
        // Der erste Hund behält seine Kennungen: Bestehende Einträge im Systemkalender bleiben verknüpft.
        #expect(events.contains { $0.id == "evt_a" })
    }

    @Test("„Erledigt“ an einer Erinnerung hakt beim richtigen Hund ab")
    func markDoneFindsDog() {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        let sitter = dogs.add(pack: 2)
        sitter.save(Vaccination(id: "vac_stella", name: "Tollwut", date: Day.today.adding(years: -1).iso, next: Day.today.iso))
        #expect(dogs.markableDueIDs.contains("due_vac_stella"))
        #expect(dogs.markDone("due_vac_stella"))
        #expect(sitter.vaccinations.count == 2)
        #expect(dogs.active.vaccinations.isEmpty)
    }

    @Test("Eine Runde mit zwei Hunden steht bei beiden und in der Liste nur einmal")
    func walkWithTwoDogs() {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        let sitter = dogs.add(pack: 2)
        let w = Walk(id: Walk.newID(), start: 1_000, end: 2_000, seconds: 1_000, meters: 800, path: "")
        dogs.active.save(w)
        sitter.adopt(w)
        #expect(dogs.walks.count == 1)
        #expect(dogs.dogs(of: w).count == 2)
    }

    @Test("Derselbe Hund: Die Daten von hier kommen ins Rudel, dessen Profil bleibt")
    func absorbKeepsPackProfile() {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        let here = dogs.active
        named(here, "stella")
        here.save(DogEvent(id: "evt_hier", title: "Krallen schneiden", start: Day(2026, 11, 20)))
        let pack = dogs.add(pack: 5)
        var p = DogProfile(); p.name = "Stella"; p.chip = "276"
        pack.applyIncoming([SyncRecord(kind: "profile", id: "profile", updatedAt: 1, payload: try? JSONValue.from(p))], rev: 1, sent: [])

        pack.absorb(here)
        dogs.remove(here)

        #expect(dogs.stores.count == 1 && dogs.active === pack)
        #expect(pack.profile.name == "Stella" && pack.profile.chip == "276")
        #expect(pack.events.map(\.id) == ["evt_hier"])
        #expect(pack.outgoingRecords().contains { $0.id == "evt_hier" })
        #expect(!pack.outgoingRecords().contains { $0.kind == "profile" })
    }

    @Test("Der letzte Hund lässt sich nicht entfernen; der gewählte bleibt über einen Neustart")
    func removeAndActive() {
        let dir = folder(), d = defaults()
        let dogs = Dogs(folder: dir, defaults: d)
        dogs.remove(dogs.active)
        #expect(dogs.stores.count == 1)
        named(dogs.active, "Bello")
        let sitter = dogs.add(pack: 3)
        dogs.activate(sitter)
        let again = Dogs(folder: dir, defaults: d)
        #expect(again.active.packID == 3)
        // Ist der erste Hund zusammengeführt und weg, entsteht beim Neustart kein leerer neuer.
        let home = try! #require(again.stores.first { $0.packID != 3 })
        again.remove(home)
        #expect(Dogs(folder: dir, defaults: d).stores.count == 1)
    }

    @Test("Ein Hund ohne Daten gilt als leer")
    func emptiness() {
        let dogs = Dogs(folder: folder(), defaults: defaults())
        #expect(dogs.active.isEmpty)
        dogs.active.save(DogEvent(id: "evt", title: "x", start: Day(2026, 1, 1)))
        #expect(!dogs.active.isEmpty)
    }
}
