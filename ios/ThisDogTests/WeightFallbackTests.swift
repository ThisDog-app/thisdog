import Foundation
import Testing
@testable import ThisDog

@Suite("Gewicht für den Futterrechner")
@MainActor
struct WeightFallbackTests {
    @Test("Profil ohne Gewicht: Es gilt das jüngste aus der Gewichtsliste")
    func fallsBackToList() throws {
        let s = DogStore(file: URL.temporaryDirectory.appending(path: "gewicht-\(UUID().uuidString).json"))
        var p = DogProfile(); p.name = "Stella"
        // Das Profil kommt per Abgleich ohne Gewicht, die Gewichte liegen in der Liste.
        s.applyIncoming([SyncRecord(kind: "profile", id: "profile", updatedAt: 5, payload: try JSONValue.from(p)),
                         SyncRecord(kind: "weight", id: "2026-10-01", updatedAt: 1, payload: try JSONValue.from(WeightEntry(d: "2026-10-01", kg: 5.4))),
                         SyncRecord(kind: "weight", id: "2026-11-01", updatedAt: 2, payload: try JSONValue.from(WeightEntry(d: "2026-11-01", kg: 5.9)))],
                        rev: 1, sent: [])
        #expect(s.profile.weightKg == 5.9)
    }

    @Test("Gewicht als Text („12,5“) geht nicht verloren")
    func readsText() throws {
        let p = try JSONDecoder().decode(DogProfile.self, from: Data(#"{"name":"Stella","weightKg":"12,5","targetWeightKg":"11"}"#.utf8))
        #expect(p.weightKg == 12.5 && p.targetWeightKg == 11)
    }
}
