import SwiftUI

/// Die Abrechnung für Hundesitter:innen: je betreutem Hund, was ich im Monat gelaufen bin und versorgt habe, mit
/// eigenen Sätzen. Bleibt auf diesem Gerät – die Besitzer:innen sehen weder Sätze noch Summen.
struct BillingScreen: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var month = Day.today.firstOfMonth
    @State private var rates: [String: Billing.Rates] = [:]
    @State private var csvFile: URL?
    /// Was gerade getippt wird – „12,“ soll stehen bleiben dürfen, bis die Zahl fertig ist.
    @State private var typing: [String: String] = [:]

    /// Die Hunde, die ich betreue – der gewählte zuerst.
    private var sitting: [DogStore] {
        let all = dogs.stores.filter { !account.isOwner(of: $0) }
        return all.filter { $0 === dogs.active } + all.filter { $0 !== dogs.active }
    }

    private func billing(_ s: DogStore) -> Billing {
        let span = dogs.mySpan(of: s).map { (from: $0.from, until: $0.until) }
        return Billing.make(dogName: dogs.name(of: s), walks: s.walks, cares: s.cares, mine: { item in
            // `nil`: niemand aus dem Rudel hat es geändert, also ich. `0` heißt „Konto gelöscht“ – nie mitzählen.
            let by = s.changedBy["\(type(of: item).kind):\(item.id)"]
            return by == nil || (by != 0 && by == account.me)
        }, month: month, span: span, rates: rates[s.id] ?? Billing.Rates.load(s.id))
    }

    var body: some View {
        let list = sitting.map { ($0, billing($0)) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Abrechnung").font(.display(34)).foregroundStyle(Palette.ink)
                    monthPicker
                    if list.isEmpty {
                        Text("Hier rechnest du ab, wenn du einen Hund als Hundesitter:in betreust.")
                            .font(.subheadline).foregroundStyle(Palette.ink2)
                    }
                    ForEach(list, id: \.0.id) { s, b in card(s, b) }
                    if list.count > 1 {
                        HStack {
                            Text("Summe").font(.headline).foregroundStyle(Palette.ink)
                            Spacer()
                            Text(Self.money(list.reduce(0) { $0 + $1.1.total })).font(.display(24, weight: .bold)).foregroundStyle(Palette.ink)
                        }
                    }
                    if let csvFile, !list.isEmpty {
                        ShareLink(item: csvFile) {
                            Label("Als Tabelle teilen", icon: "teilen")
                        }
                        .buttonStyle(.confirm)
                    }
                    Text("Gezählt wird nur, was du selbst gelaufen bist und versorgt hast. Ein Besuch ist ein Betreuungstag: aus deinem Zeitraum im Rudel, sonst jeder Tag mit einer Runde oder Versorgung von dir. Sätze und Summen bleiben auf diesem Telefon.")
                        .font(.footnote).foregroundStyle(Palette.ink3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.paper)
            .glassBar(String(localized: "Abrechnung")) {
                BarTextItem(title: String(localized: "Fertig")) { dismiss() }
            }
            .task(id: Billing.csv(list.map(\.1))) { writeCSV(Billing.csv(list.map(\.1))) }
            // Namen und Beträge sollen nicht im temporären Ordner liegen bleiben.
            .onDisappear { removeCSV() }
        }
        .tint(Palette.accentText)
    }

    private var monthPicker: some View {
        HStack {
            Button { month = month.adding(months: -1) } label: {
                LineIcon("chevron-links", size: 18).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Monat davor")
            Text("\(month.monthName) \(String(month.year))").font(.display(20, weight: .semibold)).foregroundStyle(Palette.ink)
                .frame(maxWidth: .infinity)
            Button { month = month.adding(months: 1) } label: {
                LineIcon("chevron-rechts", size: 18).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Monat danach")
            .disabled(month >= Day.today.firstOfMonth)
        }
        .padding(4)
        .background(Palette.surface, in: Capsule())
    }

    private func card(_ s: DogStore, _ b: Billing) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AvatarView(image: s.avatarImage(Avatar.dog), name: b.dogName, size: 36, isDog: true)
                Text(b.dogName).font(.headline).foregroundStyle(Palette.ink)
                Spacer()
                Text(Self.money(b.total)).font(.display(22, weight: .bold)).foregroundStyle(Palette.ink)
            }
            VStack(alignment: .leading, spacing: 4) {
                fact(String(localized: "Runden"), b.walks == 0 ? "–" : String(localized: "\(b.walks), \(b.minutes) Min., \(WalkText.distance(b.meters))"))
                fact(String(localized: "Versorgungen"), "\(b.cares)")
                fact(String(localized: "Betreuungstage"), "\(b.days)")
            }
            Divider().overlay(Palette.line)
            rateField(String(localized: "Stundensatz"), s, \.hourly)
            rateField(String(localized: "Satz je Besuch"), s, \.perVisit)
        }
        .padding(16)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundStyle(Palette.ink2)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink).monospacedDigit()
        }
    }

    private func rateField(_ label: String, _ s: DogStore, _ key: WritableKeyPath<Billing.Rates, Double?>) -> some View {
        LabeledContent(label) {
            let field = "\(s.id)|\(label)"
            TextField("€", text: Binding(get: {
                typing[field] ?? (rates[s.id] ?? Billing.Rates.load(s.id))[keyPath: key].map { Billing.number($0) } ?? ""
            }, set: { text in
                typing[field] = text
                var r = rates[s.id] ?? Billing.Rates.load(s.id)
                r[keyPath: key] = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
                rates[s.id] = r
                r.save(s.id)
            }))
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 110)
        }
        .font(.subheadline)
    }

    static func money(_ v: Double) -> String { v.formatted(.currency(code: "EUR").locale(Locale(identifier: "de_AT"))) }

    private func removeCSV() {
        if let csvFile { try? FileManager.default.removeItem(at: csvFile) }
        csvFile = nil
    }

    private func writeCSV(_ text: String) {
        if let csvFile { try? FileManager.default.removeItem(at: csvFile) }
        let url = URL.temporaryDirectory.appending(path: String(format: "Abrechnung-%04d-%02d.csv", month.year, month.month))
        do { try Data((BillingCSV.bom + text).utf8).write(to: url, options: .atomic); csvFile = url } catch { csvFile = nil }
    }
}
