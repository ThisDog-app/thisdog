import SwiftUI

/// Mit mehreren Hunden (eigene, als Hundesitter:in): eine Reihe zum Umschalten. Der gewählte Hund ist der Hund der
/// Start- und Hundeseite; Kalender und Runden zeigen ohnehin alle. Mit einem Hund unsichtbar.
struct DogSwitcher: View {
    @Environment(Dogs.self) private var dogs
    @Environment(Account.self) private var account
    /// Abstand darunter – nur, wenn die Reihe da ist.
    var spacing: CGFloat = 0

    var body: some View {
        if dogs.hasSeveral {
            ScrollView(.horizontal) {
                // Eigene Hunde zuerst, dann die betreuten – ein feiner Strich trennt sie.
                let own = dogs.stores.filter { !isSitter($0) }, sitting = dogs.stores.filter(isSitter)
                HStack(spacing: 8) {
                    ForEach(own) { s in chip(s) }
                    if !own.isEmpty, !sitting.isEmpty {
                        Capsule().fill(Palette.ink3.opacity(0.5)).frame(width: 1.5, height: 24).padding(.horizontal, 4)
                            .accessibilityHidden(true)
                    }
                    ForEach(sitting) { s in chip(s) }
                }
            }
            .scrollIndicators(.hidden)
            .sensoryFeedback(.selection, trigger: dogs.active.id)
            .padding(.bottom, spacing)
        }
    }

    private func chip(_ s: DogStore) -> some View {
        let chosen = s === dogs.active
        let name = dogs.name(of: s)
        return Button {
            withAnimation(.snappy) { dogs.activate(s) }
        } label: {
            HStack(spacing: 7) {
                AvatarView(image: s.avatarImage(Avatar.dog), name: name, size: 28, isDog: true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.subheadline.weight(.semibold))
                    if isSitter(s) {
                        Text("Hundesitter:in").font(.caption2).opacity(0.75)
                    }
                }
            }
            .lineLimit(1)
            .padding(.leading, 4).padding(.trailing, 14).padding(.vertical, 4)
            .foregroundStyle(chosen ? Palette.paper : Palette.ink)
            .background(chosen ? Palette.ink : Palette.line, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isSitter(s) ? String(localized: "\(name), als Hundesitter:in") : name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func isSitter(_ s: DogStore) -> Bool {
        account.pack(of: s)?.members.first { $0.id == account.me }?.isOwner == false
    }
}

/// Ein Hund auf diesem Gerät könnte derselbe sein wie einer aus einem Rudel. Die App fragt, statt zu raten:
/// Zusammenführen bringt Termine, Runden und Einträge ins Rudel; sonst bleiben es zwei Hunde mit getrennten Daten.
struct SameDogSheet: View {
    let question: Account.SameDogQuestion
    @Environment(Account.self) private var account
    @Environment(Dogs.self) private var dogs
    @State private var working = false

    private var here: String { dogs.name(of: question.candidate) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: -10) {
                AvatarView(image: question.candidate.avatarImage(Avatar.dog), name: here, size: 56, isDog: true)
                ForEach(question.targets) { t in
                    AvatarView(image: t.avatarImage(Avatar.dog), name: dogs.name(of: t), size: 56, isDog: true)
                        .overlay(Circle().stroke(Palette.paper, lineWidth: 3))
                }
            }
            Text(title)
                .font(.display(28)).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(here) steht bisher nur auf diesem Telefon. Ist es derselbe Hund, kommen seine Termine, Runden und Einträge ins Rudel. Sonst bleiben es zwei Hunde, deren Daten getrennt bleiben – im Kalender und bei den Runden stehen trotzdem beide.")
                .font(.subheadline).foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            ForEach(question.targets) { t in
                Button {
                    answer(t)
                } label: {
                    Text(question.targets.count == 1 ? String(localized: "Ja, derselbe Hund") : String(localized: "Ja, das ist \(dogs.name(of: t))"))
                }
                .buttonStyle(.confirm)
            }
            Button {
                answer(nil)
            } label: {
                Text("Nein, zwei verschiedene Hunde")
            }
            .buttonStyle(.quiet)
        }
        .disabled(working)
        .padding(24)
        .background(Palette.paper)
        .interactiveDismissDisabled()
        .presentationDetents([.large])
    }

    private var title: String {
        if question.targets.count == 1 {
            return String(localized: "Ist \(here) derselbe Hund wie \(dogs.name(of: question.targets[0]))?")
        }
        return String(localized: "Ist \(here) einer dieser Hunde?")
    }

    private func answer(_ target: DogStore?) {
        working = true
        Task { await account.answerSameDog(question, target: target) }
    }
}
