import Foundation
import UIKit

/// Namen und Bilder der Rudelmitglieder für die Mitteilungs-Erweiterung, im gemeinsamen Ordner der App-Gruppe.
///
/// Alles bleibt auf dem Gerät: Die Mitteilung vom Server trägt nur die Kennung, wer etwas geändert hat; den
/// Namen und das Bild holt die Erweiterung von hier, damit iOS die Mitteilung wie die einer Person zeigt.
enum PackDirectory {
    static let group = "group.app.thisDog"

    struct Person: Codable { let id: Int; let name: String }

    private static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appending(path: "rudel", directoryHint: .isDirectory)
    }

    /// `dogs`: der Name des Hundes je Rudel – die Mitteilung sagt damit „war mit Stella unterwegs“. `several`: Es gibt
    /// mehrere Hunde auf dem Gerät; dann steht die Mitteilung zusätzlich wie in einer Gruppe unter dem Hund.
    static func save(people: [Person], images: [Int: Data], dogs: [Int: String] = [:], several: Bool = false) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(dogs).write(to: folder.appending(path: "hunde.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? JSONEncoder().encode(several).write(to: folder.appending(path: "mehrere.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? JSONEncoder().encode(people).write(to: folder.appending(path: "mitglieder.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        for p in people {
            let file = folder.appending(path: "bild-\(p.id).jpg")
            if let data = images[p.id] { try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
            else { try? FileManager.default.removeItem(at: file) }
        }
        // Bilder ehemaliger Mitglieder bleiben nicht liegen.
        let current = Set(people.map { "bild-\($0.id).jpg" })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("bild-") && !current.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    static func person(_ id: Int) -> (name: String, image: Data?)? {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: "mitglieder.json")),
              let people = try? JSONDecoder().decode([Person].self, from: data),
              let p = people.first(where: { $0.id == id }) else { return nil }
        return (p.name, try? Data(contentsOf: folder.appending(path: "bild-\(id).jpg")))
    }

    /// Der Name des Hundes eines Rudels, wenn es auf dem Gerät mehrere Hunde gibt (für die Gruppe in der Mitteilung).
    static func dog(pack: Int) -> String? {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: "mehrere.json")),
              (try? JSONDecoder().decode(Bool.self, from: data)) == true else { return nil }
        return dogName(pack: pack)
    }

    /// Der Name des Hundes eines Rudels – für den Text der Mitteilung.
    static func dogName(pack: Int) -> String? {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: "hunde.json")),
              let names = try? JSONDecoder().decode([Int: String].self, from: data) else { return nil }
        return names[pack].flatMap { $0.isEmpty ? nil : $0 }
    }

    static func clear() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
}
