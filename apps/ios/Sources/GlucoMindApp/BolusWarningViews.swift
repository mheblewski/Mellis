import GlucoMindCore
import SwiftUI

/// The short sheets before and after a slide (bolus-short-warnings.v1): one layout, readable in a second, the buttons
/// always in the same place.
private enum BolusSheetStyle {
    /// White on it reads at 5:1 in both modes.
    static let main = Color(red: 0.047, green: 0.478, blue: 0.431)
    static let red = Brand.dynamic(light: 0xB3261E, dark: 0xFF8A84)
    static let corner: CGFloat = 18
}

struct BolusShortSheet: View {
    let name: String?
    let heading: String
    let headingSpoken: String
    let line: String?
    let mainTitle: String
    /// The main button only closes the sheet: neutral when nothing better can be done.
    let mainIsNeutral: Bool
    let mainHint: String?
    let redTitle: String?
    let showsBack: Bool
    let why: [String]
    let onMain: () -> Void
    let onRed: () -> Void
    let onBack: () -> Void

    /// The finger that just slid must not land on a button.
    @State private var active = false
    @State private var showsWhy = false
    @State private var textHeight: CGFloat = 120
    @State private var buttonsHeight: CGFloat = 230

    var body: some View {
        VStack(spacing: 0) {
            // Large text or a long "Dlaczego?": the text scrolls, the buttons stay on screen.
            ScrollView {
                text
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            buttons
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
        }
        .presentationDetents([.height(textHeight + buttonsHeight)])
        .presentationDragIndicator(.visible)
        // Opaque: the chart and the slider shining through made the text harder to read at a glance.
        .presentationBackground(Color(uiColor: .secondarySystemBackground))
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            active = true
        }
        .accessibilityAction(.escape, onBack)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(BolusSheetStyle.red)
                    .accessibilityHidden(true)
                if let name { Text("dla: \(name)").foregroundStyle(.secondary) }
            }
            .font(.subheadline)
            Text(heading)
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(headingSpoken)
                .accessibilityAddTraits(.isHeader)
            if let line {
                Text(line)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(BolusWarningSheet.spokenUnits(line))
            }
            if showsWhy {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(why, id: \.self) { sentence in
                        Text(sentence)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(BolusWarningSheet.spokenUnits(sentence))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 26)
        .padding(.bottom, 14)
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button(action: onMain) {
                label(mainTitle)
                    .foregroundStyle(mainIsNeutral ? Color.primary : Color.white)
                    .background(RoundedRectangle(cornerRadius: BolusSheetStyle.corner, style: .continuous)
                        .fill(mainIsNeutral ? Color.primary.opacity(0.12) : BolusSheetStyle.main))
            }
            .accessibilityLabel(BolusWarningSheet.spokenUnits(mainTitle))
            .accessibilityHint(mainHint ?? "")
            .accessibilityIdentifier("bolus.warning.main")
            if let redTitle {
                Button(action: onRed) {
                    label(redTitle)
                        .foregroundStyle(BolusSheetStyle.red)
                        .background(RoundedRectangle(cornerRadius: BolusSheetStyle.corner, style: .continuous).fill(BolusSheetStyle.red.opacity(0.14)))
                }
                .accessibilityLabel([BolusWarningSheet.spokenUnits(redTitle), name.map { "dla: \($0)" }].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("bolus.warning.red")
            }
            if showsBack || !why.isEmpty {
                HStack {
                    if showsBack {
                        Button(action: onBack) { small("Wróć") }
                    }
                    Spacer(minLength: 12)
                    if !why.isEmpty {
                        Button { showsWhy.toggle() } label: { small(showsWhy ? "Ukryj" : "Dlaczego?") }
                            .accessibilityIdentifier("bolus.warning.why")
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .allowsHitTesting(active)
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 54)
            .contentShape(Rectangle())
    }

    private func small(_ title: String) -> some View {
        Text(title)
            .font(.body)
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// Before sending: only the red button gives insulin.
struct BolusWarningSheetView: View {
    let sheet: BolusWarningSheet
    let name: String?
    let onMain: () -> Void
    let onRed: () -> Void
    let onBack: () -> Void

    var body: some View {
        BolusShortSheet(
            name: name,
            heading: sheet.heading,
            headingSpoken: sheet.headingSpoken,
            line: sheet.line,
            mainTitle: sheet.main.title,
            mainIsNeutral: sheet.main == .back,
            mainHint: sheet.main.isBack ? nil : "Zmienia tylko pola. Nic nie wysyła.",
            redTitle: sheet.redTitle,
            showsBack: !sheet.main.isBack,
            why: sheet.why,
            onMain: onMain,
            onRed: onRed,
            onBack: onBack
        )
        // Felt without looking; a refusal has its own "error" pattern.
        .modifier(WarningHaptic())
    }
}

/// The haptic as the sheet opens (sensoryFeedback needs a value that changes).
private struct WarningHaptic: ViewModifier {
    @State private var opened = false

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.warning, trigger: opened)
            .onAppear { opened = true }
    }
}

/// The refusal (bolus-not-sent.v1): nothing went, why in one line, and the way on by the same rules as before a slide.
struct BolusNotSentSheet: View {
    let card: BolusNotSent
    /// The sheet the form would get now, after the check was read again; nil: nothing to ask about.
    let next: BolusWarningSheet?
    let name: String?
    let onMain: (BolusWarningSheet.Main) -> Void
    let close: () -> Void

    private var main: BolusWarningSheet.Main {
        if let next, !next.main.isBack { return next.main }
        return card.offersCarbsFirst ? .carbsFirst(grams: card.carbsG) : .back
    }

    private var why: [String] {
        let full = card.why.flatMap { $0.contains("ostrzeżenie:") ? $0 : nil }
        return [full, card.risk].compactMap { $0 } + (next?.why ?? [])
    }

    var body: some View {
        BolusShortSheet(
            name: name,
            heading: "Nic nie wysłano",
            headingSpoken: "Nic nie wysłano",
            line: card.shortWhy(newWarning: next?.heading),
            mainTitle: main.title,
            mainIsNeutral: main.isBack,
            mainHint: main.isBack ? nil : "Zmienia tylko pola. Nic nie wysyła.",
            redTitle: nil,
            showsBack: !main.isBack,
            why: why,
            onMain: { onMain(main) },
            onRed: {},
            onBack: close
        )
    }
}
