import SwiftUI

/// Ein Button in der Leiste. Wie in iOS üblich als Symbol: Abbrechen (`cancel`) ist ein Kreuz links, Übernehmen
/// (`icon: "haken"`) ein Haken rechts in Mandarine, Senden das Senden-Symbol. Ohne Symbol („Melden“, „Einladen“) eine
/// Glaskapsel mit Text. Der Titel bleibt die Beschriftung für VoiceOver.
struct BarTextItem: View {
    let title: String
    var cancel = false
    var role: ButtonRole?
    var disabled = false
    /// Name eines LineIcon statt des Texts; bei `cancel` immer das Kreuz.
    var icon: String? = nil
    let action: () -> Void

    private var symbol: String? { cancel ? "kreuz" : icon }
    /// Übernehmen und Senden stehen getönt da, Abbrechen neutral.
    private var prominent: Bool { !cancel && icon != nil && role != .destructive }

    var body: some View {
        Group {
            if let symbol {
                Button(role: role, action: action) {
                    LineIcon(symbol, size: cancel ? 18 : 20)
                        .foregroundStyle(prominent ? Palette.onAccent : Palette.ink2)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .contentShape(.hoverEffect, Circle())
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
                .glassEffect(prominent ? .regular.tint(Palette.accent).interactive() : .regular.interactive(), in: Circle())
                .accessibilityLabel(title)
            } else {
                Button(role: role, action: action) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .contentShape(Capsule())
                        .contentShape(.hoverEffect, Capsule())
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
                .foregroundStyle(role == .destructive ? Palette.danger : Palette.accentText)
                .glassEffect(.regular, in: Capsule())
            }
        }
        .opacity(disabled ? 0.4 : 1)
        .disabled(disabled)
        .modifier(CancelShortcut(on: cancel))
        .layoutValue(key: BarLeading.self, value: cancel)
    }
}

/// Esc auf dem iPad schließt wie Abbrechen.
private struct CancelShortcut: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.keyboardShortcut(.cancelAction) } else { content }
    }
}

/// Schließen für Sheets, die nur angesehen werden oder von selbst sichern. Auf dem iPhone ist das der Griff oben: Man
/// wischt das Sheet nach unten weg, ein Button wäre doppelt (VoiceOver schließt mit der Zwei-Finger-Geste „Zurück“). Auf
/// dem iPad, oft mit Maus oder Tastatur, ein runder Glas-Button mit Kreuz.
struct BarCloseItem: View {
    @Environment(\.horizontalSizeClass) private var hClass
    let action: () -> Void

    var body: some View {
        if hClass == .regular {
            Button(action: action) {
                LineIcon("kreuz", size: 18)
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .contentShape(.hoverEffect, Circle())
                    .hoverEffect(.highlight)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel(String(localized: "Schließen"))
            .keyboardShortcut(.cancelAction)
            .layoutValue(key: BarLeading.self, value: false)
        } else {
            Color.clear.frame(width: 1, height: 44)
                .presentationDragIndicator(.visible)
                .accessibilityHidden(true)
                .layoutValue(key: BarLeading.self, value: false)
        }
    }
}

/// Der Wechsel zwischen zwei Bereichen (Food-Check, Ratgeber): eine Kapsel, der gewählte Bereich getönt.
struct BarSegments<Value: Hashable>: View {
    let items: [(title: String, value: Value)]
    @Binding var selection: Value

    var body: some View {
        // Beide Hälften gleich breit: Sonst ist die Markierung je nach Seite breiter oder schmaler.
        EqualWidths(spacing: 4) {
            ForEach(items, id: \.value) { item in
                let on = item.value == selection
                Button { withAnimation(.snappy) { selection = item.value } } label: {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(on ? Palette.accentText : Palette.ink)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background { if on { SelectionPill() } }
                        .contentShape(Capsule())
                        .contentShape(.hoverEffect, Capsule())
                        .hoverEffect(.highlight)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(5)
        .glassEffect(.regular, in: Capsule())
    }
}

/// Nebeneinander, jedes so breit wie das breiteste.
private struct EqualWidths: Layout {
    var spacing: CGFloat

    private func cell(_ subviews: Subviews) -> CGSize {
        subviews.reduce(.zero) { s, v in
            let f = v.sizeThatFits(.unspecified)
            return CGSize(width: max(s.width, f.width), height: max(s.height, f.height))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let c = cell(subviews), n = CGFloat(subviews.count)
        return CGSize(width: c.width * n + spacing * max(n - 1, 0), height: c.height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let c = cell(subviews)
        for (i, v) in subviews.enumerated() {
            v.place(at: CGPoint(x: b.minX + CGFloat(i) * (c.width + spacing), y: b.minY),
                    proposal: ProposedViewSize(width: c.width, height: c.height))
        }
    }
}

private struct BarLeading: LayoutValueKey { static let defaultValue = false }
private struct BarTitle: LayoutValueKey { static let defaultValue = false }

/// Legt `cancel`-Einträge nach links und alles andere nach rechts; mehrere rechts stehen nebeneinander. Der Titel
/// steht in der Mitte zwischen den gemessenen Buttons – reicht der Platz in der Mitte nicht, rückt er zwischen die
/// beiden Seiten und darf zweizeilig werden, statt unter einem Button zu verschwinden.
private struct BarRow: Layout {
    var spacing: CGFloat = 8

    private func sides(_ subviews: Subviews) -> (lead: CGFloat, trail: CGFloat) {
        var lead: CGFloat = 0, trail: CGFloat = 0
        for s in subviews where !s[BarTitle.self] {
            let w = s.sizeThatFits(.unspecified).width + spacing
            if s[BarLeading.self] { lead += w } else { trail += w }
        }
        return (lead, trail)
    }

    private func titleFrame(_ width: CGFloat, _ subviews: Subviews) -> (x: CGFloat, width: CGFloat) {
        let (lead, trail) = sides(subviews)
        let centered = width - 2 * max(lead, trail)
        if centered >= 120 { return (max(lead, trail), centered) }
        return (lead, max(width - lead - trail, 40))
    }

    /// Bleibt zwischen den Buttons zu wenig Platz (große Schrift, schmales Telefon), steht der Titel in einer
    /// eigenen Zeile darunter – lieber eine Zeile mehr als ein abgeschnittener Titel.
    private static let minTitle: CGFloat = 96

    private func rowHeight(_ subviews: Subviews) -> CGFloat {
        subviews.filter { !$0[BarTitle.self] }.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var h = rowHeight(subviews)
        if let t = subviews.first(where: { $0[BarTitle.self] }) {
            let f = titleFrame(width, subviews)
            if f.width < Self.minTitle {
                h += spacing + t.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            } else {
                h = max(h, t.sizeThatFits(ProposedViewSize(width: f.width, height: nil)).height)
            }
        }
        return CGSize(width: width, height: h)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let title = subviews.first(where: { $0[BarTitle.self] })
        let f = titleFrame(b.width, subviews)
        let below = title != nil && f.width < Self.minTitle
        let row = rowHeight(subviews)
        let midY = below ? b.minY + row / 2 : b.midY
        var x = b.minX
        for s in subviews where s[BarLeading.self] && !s[BarTitle.self] {
            s.place(at: CGPoint(x: x, y: midY), anchor: .leading, proposal: .unspecified)
            x += s.sizeThatFits(.unspecified).width + spacing
        }
        var r = b.maxX
        for s in subviews.reversed() where !s[BarLeading.self] && !s[BarTitle.self] {
            s.place(at: CGPoint(x: r, y: midY), anchor: .trailing, proposal: .unspecified)
            r -= s.sizeThatFits(.unspecified).width + spacing
        }
        if let t = title {
            if below {
                t.place(at: CGPoint(x: b.midX, y: b.minY + row + spacing), anchor: .top, proposal: ProposedViewSize(width: b.width, height: nil))
            } else {
                t.place(at: CGPoint(x: b.minX + f.x + f.width / 2, y: b.midY), anchor: .center,
                        proposal: ProposedViewSize(width: f.width, height: nil))
            }
        }
    }
}

extension View {
    /// Die Kopfzeile einer Ansicht: Titel in der Mitte, Buttons links und rechts.
    func glassBar<Items: View>(_ title: String? = nil, @ViewBuilder items: () -> Items) -> some View {
        let row = items()
        return toolbar(.hidden, for: .navigationBar)
            .safeAreaBar(edge: .top, spacing: 0) {
                BarRow {
                    if let title {
                        Text(title).font(.headline).foregroundStyle(Palette.ink)
                            .lineLimit(2).minimumScaleFactor(0.8)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                            .layoutValue(key: BarTitle.self, value: true)
                    }
                    row
                }
                // Bei den größten Schriften blieben sonst weder Titel noch Buttons lesbar nebeneinander.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)
            }
    }
}

/// Wo man gerade ist und wie man zurückkommt: „‹ Wohin heute? › Hundezone“.
struct Breadcrumb: View {
    let parent: String
    let current: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: back) {
                HStack(spacing: 4) {
                    LineIcon("chevron-links", size: 16)
                    Text(parent).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                .foregroundStyle(Palette.accentText)
                .frame(minHeight: 44)
                .padding(.horizontal, 8)
                .contentShape(Capsule())
                .contentShape(.hoverEffect, Capsule())
                .hoverEffect(.highlight)
            }
            .buttonStyle(.plain)
            .padding(.leading, -8)
            LineIcon("chevron-rechts", size: 12).foregroundStyle(Palette.ink3)
                .accessibilityHidden(true)
            Text(current).font(.subheadline).foregroundStyle(Palette.ink2).lineLimit(2)
        }
        // Bei den größten Schriften bliebe sonst nur „Run…“ übrig.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Eine eigene Ansicht mit zwei Spalten (Duo, iPad: links Inhalt und Vorschau, rechts bearbeiten, getrennt auf dem
/// Knick); auf dem iPhone stehen beide untereinander.
struct TwoPane<Left: View, Right: View>: View {
    @Environment(\.horizontalSizeClass) private var hClass
    @Environment(\.verticalSizeClass) private var vClass
    let parent: String
    let title: String
    /// Untereinander zuerst die rechte Spalte, wenn dort das Wichtigste steht.
    var rightFirst = false
    let close: () -> Void
    @ViewBuilder var left: Left
    @ViewBuilder var right: Right

    var body: some View {
        Group {
            if hClass == .regular || vClass == .compact {
                FoldSplit {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Breadcrumb(parent: parent, current: title, back: close)
                            left
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 32).padding(.vertical, 16)
                    }
                } trailing: {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) { right }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 32).padding(.top, 76).padding(.bottom, 24)
                    }
                }
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 28) {
                            if rightFirst {
                                Text(title).font(.display(38)).foregroundStyle(Palette.ink)
                                right
                                left
                            } else {
                                left
                                right
                            }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 24)
                    }
                    .glassBar { BarCloseItem(action: close) }
                }
            }
        }
        .background(Palette.paper)
        .tint(Palette.accentText)
        .swipeBack(perform: close)
    }
}

extension View {
    /// Zeigt eine `TwoPane`-Ansicht: auf Duo und iPad bildschirmfüllend, auf dem iPhone als Blatt.
    @ViewBuilder
    func ownView<V: View>(isPresented: Binding<Bool>, regular: Bool, @ViewBuilder content: @escaping () -> V) -> some View {
        if regular {
            fullScreenCover(isPresented: isPresented, content: content)
        } else {
            sheet(isPresented: isPresented, content: content)
        }
    }
}

/// Vom linken Rand nach rechts wischen geht eine Ebene zurück – wie in jeder iOS-App mit Navigation. ThisDog baut seine
/// Ebenen selbst (Breadcrumbs, Kategorien, Schritte, Vollbild auf dem iPad), darum kommt die Geste hier dazu: Die
/// Ansicht folgt dem Finger, ab einem Drittel der Breite oder mit Schwung geht es zurück, sonst federt sie zurück.
private struct SwipeBack: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    /// Liegt diese Ebene in einer anderen mit derselben Geste, zählt nur die innerste (Kategorie im Food-Check, nicht
    /// gleich das ganze Wissen).
    @Environment(\.swipeBackScope) private var outer
    @State private var scope = SwipeBackScope()
    @State private var registered = false
    @State private var frame: CGRect = .zero
    @State private var drag: CGFloat = 0
    @State private var tracking = false

    /// Nur Wischen, das hier beginnt, zählt – sonst kämen sich die Geste und waagrechte Listen, Karten und Regler in die Quere.
    static let edge: CGFloat = 30

    func body(content: Content) -> some View {
        content
            .environment(\.swipeBackScope, scope)
            .offset(x: drag)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onAppear(perform: register)
            .onChange(of: enabled) { register() }
            .onDisappear { if registered { outer?.inner -= 1; registered = false } }
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { v in
                        if !tracking {
                            // Am Rand begonnen und eher waagrecht als senkrecht – und keine Ebene darin will selbst zurück.
                            guard scope.inner == 0, v.startLocation.x - frame.minX < Self.edge,
                                  v.translation.width > abs(v.translation.height) * 1.2 else { return }
                            tracking = true
                        }
                        drag = max(0, v.translation.width)
                    }
                    .onEnded { v in
                        guard tracking else { return }
                        tracking = false
                        let width = max(frame.width, 1)
                        if v.translation.width > width / 3 || v.predictedEndTranslation.width > width * 0.6 {
                            withAnimation(.easeOut(duration: 0.18)) { drag = width } completion: {
                                action()
                                drag = 0
                            }
                        } else {
                            withAnimation(.spring(duration: 0.3, bounce: 0.2)) { drag = 0 }
                        }
                    },
                isEnabled: enabled)
            .sensoryFeedback(.impact(weight: .light), trigger: drag > max(frame.width, 1) / 3) { _, now in now }
    }

    private func register() {
        guard enabled != registered else { return }
        outer?.inner += enabled ? 1 : -1
        registered = enabled
    }
}

/// Wie viele Ebenen darin gerade selbst zurückwischen lassen – gelesen nur beim Beginn einer Geste, darum ohne Beobachtung.
@MainActor final class SwipeBackScope {
    var inner = 0
}

extension EnvironmentValues {
    @Entry fileprivate var swipeBackScope: SwipeBackScope? = nil
}

extension View {
    /// Vom linken Rand nach rechts wischen führt `action` aus (eine Ebene zurück). `enabled: false` schaltet die Geste ab,
    /// etwa auf der obersten Ebene.
    func swipeBack(enabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        modifier(SwipeBack(enabled: enabled, action: action))
    }
}
