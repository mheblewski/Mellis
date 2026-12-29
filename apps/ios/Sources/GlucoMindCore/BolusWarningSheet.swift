import Foundation

/// The one short sheet after the slide (bolus-short-warnings.v1, owner 2026-12-29: the alerts were a wall of text nobody
/// read while a meal waits): a few words of heading, one line, a green way out, a red button that names what it gives.
/// Everything else is behind "Dlaczego?". The texts and their order: docs/product/bolus-short-warnings-review.md.
/// Only the red button gives insulin; what the server checks and what is acknowledged stays the same.
public struct BolusWarningSheet: Equatable, Identifiable, Sendable {
    /// In the order they take the heading.
    public enum Reason: String, CaseIterable, Sendable {
        case low, doubleBolus, sameMeal, forecastLow, doseHigh, recentTotal, other
    }

    /// The large button: it changes the form or closes the sheet, it never sends.
    public enum Main: Equatable, Sendable {
        /// The carbs now, the insulin after a reminder.
        case carbsFirst(grams: Int)
        /// No carbs on the form: insulin 0, the cursor in the carbs.
        case typeCarbs
        case checkPump
        case checkHistory
        case change(units: Double)
        /// No carbs and the calculator gives 0: the insulin goes off the form.
        case noInsulin
        case back

        /// It only closes the sheet: the small "Wróć" is then not drawn a second time.
        public var isBack: Bool { self == .back || self == .checkPump || self == .checkHistory }

        public var title: String {
            switch self {
            case let .carbsFirst(grams): return "Najpierw \(grams)\u{00A0}g, insulina później"
            case .typeCarbs: return "Wpisz węglowodany"
            case .checkPump: return "Wróć, sprawdzę w pompie"
            case .checkHistory: return "Wróć, sprawdzę historię"
            case let .change(units): return "Zmień na \(RemoteCommandFormat.units(units))\u{00A0}j"
            case .noInsulin: return "Nie podawaj teraz"
            case .back: return "Wróć"
            }
        }

        /// The diagnostic log's word for the button.
        public var code: String {
            switch self {
            case .carbsFirst: return "carbs_first"
            case .typeCarbs: return "type_carbs"
            case .checkPump: return "check_pump"
            case .checkHistory: return "check_history"
            case .change: return "change"
            case .noInsulin: return "no_insulin"
            case .back: return "back"
            }
        }
    }

    /// What the sheet is built from: the form and the check that is for it.
    public struct Input: Sendable {
        public var insulinU: Double
        public var carbsG: Int
        public var warnings: [RemoteCommandNotice]
        public var glucose: RemoteCommandContextView.Glucose?
        /// The glucose reading's age, minutes.
        public var glucoseAgeMinutes: Int?
        /// The loop's own line (without the meal and dose) goes below 70 then.
        public var loopLowAt: Date?
        public var loopGenitive: String?
        /// The line with the form's meal and dose goes below 70: its lowest point.
        public var withDoseLow: BolusForecastChart.Point?
        /// The line with the form's meal and dose goes below 70, wherever its point is.
        public var withDoseIsLow: Bool
        /// The checks' row asks about the forecast before sending (BolusCheckSummary's "forecast-…" confirmations).
        public var asksForecast: Bool
        /// The calculator's dose for the form; nil: not calculated.
        public var calculatorU: Double?
        /// Why it is lowered, in the calculator line's words.
        public var calculatorWhy: String?
        /// Carbs / ICR, when the calculator could not count.
        public var icrU: Double?
        /// The form's amounts may be changed from here (not in the chat card's confirmation).
        public var canChangeForm: Bool
        /// A retry whose carbs are already in the loop: nothing to give first.
        public var carbsAlreadySent: Bool

        public init(insulinU: Double, carbsG: Int, warnings: [RemoteCommandNotice], glucose: RemoteCommandContextView.Glucose? = nil, glucoseAgeMinutes: Int? = nil, loopLowAt: Date? = nil, loopGenitive: String? = nil, withDoseLow: BolusForecastChart.Point? = nil, withDoseIsLow: Bool = false, asksForecast: Bool = false, calculatorU: Double? = nil, calculatorWhy: String? = nil, icrU: Double? = nil, canChangeForm: Bool = true, carbsAlreadySent: Bool = false) {
            self.insulinU = insulinU
            self.carbsG = carbsG
            self.warnings = warnings
            self.glucose = glucose
            self.glucoseAgeMinutes = glucoseAgeMinutes
            self.loopLowAt = loopLowAt
            self.loopGenitive = loopGenitive
            self.withDoseLow = withDoseLow
            self.withDoseIsLow = withDoseIsLow
            self.asksForecast = asksForecast
            self.calculatorU = calculatorU
            self.calculatorWhy = calculatorWhy
            self.icrU = icrU
            self.canChangeForm = canChangeForm
            self.carbsAlreadySent = carbsAlreadySent
        }
    }

    public let id: UUID
    /// The heading's reason first.
    public let reasons: [Reason]
    public let heading: String
    /// The heading for VoiceOver: units in words, no arrow.
    public let headingSpoken: String
    public let line: String?
    public let main: Main
    public let redTitle: String
    /// "Dlaczego?": one short sentence for each reason.
    public let why: [String]
    /// INSULIN_WHILE_LOW was on this sheet: only then the red button confirms it for the server.
    public let confirmsLow: Bool
    /// UNCONFIRMED_REMOTE_BOLUS was on this sheet and the red button says it is not in the pump.
    public let confirmsPump: Bool
    public let insulinU: Double
    public let carbsG: Int
    let glucoseValue: Double?
    let lineMin: Int?

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    /// Nil: nothing to ask about.
    public static func make(_ input: Input, time: (Date) -> String = { RemoteCommandFormat.time($0) }) -> BolusWarningSheet? {
        guard input.insulinU > 0 else { return nil }
        let warning = { (code: String) in input.warnings.first { $0.code == code } }
        let low = warning("INSULIN_WHILE_LOW")
        let double = warning("UNCONFIRMED_REMOTE_BOLUS")
        let dangers = input.warnings.filter { $0.isDanger && !$0.needsSeparateConfirmation }
        let same = dangers.first { $0.code == "ALREADY_SENT_FOR_MEAL" }
        let recent = dangers.first { $0.code == "RECENT_INSULIN" }
        let high = dangers.first { doseHighCodes.contains($0.code) }
        let withDoseIsLow = input.withDoseIsLow || dangers.contains { $0.code == "DOSE_LINE_LOW" }
        let other = dangers.first { !knownCodes.contains($0.code) }

        var reasons: [Reason] = []
        if low != nil { reasons.append(.low) }
        if double != nil { reasons.append(.doubleBolus) }
        if same != nil { reasons.append(.sameMeal) }
        // The dose's own warning swallows the forecast's question in the checks' row: the low still takes the heading.
        if input.asksForecast || dangers.contains(where: { $0.code == "DOSE_LINE_LOW" }) || (high != nil && withDoseIsLow) { reasons.append(.forecastLow) }
        if high != nil { reasons.append(.doseHigh) }
        if recent != nil { reasons.append(.recentTotal) }
        if other != nil { reasons.append(.other) }
        guard let first = reasons.first else { return nil }

        let units = "\(RemoteCommandFormat.units(input.insulinU))\u{00A0}j"
        let amounts = input.carbsG > 0 ? "\(units) i\u{00A0}\(input.carbsG)\u{00A0}g" : units
        // Lower than the dose on the form; nil: not known, or not lower.
        let calculator = input.calculatorU.flatMap { $0 < input.insulinU - 1e-6 ? max(0, $0) : nil }
        let calculatorText = calculator.map { "Kalkulator: \(RemoteCommandFormat.units($0))\u{00A0}j." }
        let lowFacts = low.map { LowFacts(key: $0.acknowledgementKey, glucose: input.glucose, ageMinutes: input.glucoseAgeMinutes) }

        // Heading and its own line.
        let heading: String
        var spoken: String?
        var line: String?
        switch first {
        case .low:
            heading = lowFacts?.heading ?? "Glukoza jest niska"
            spoken = lowFacts?.spoken
            line = [lowFacts?.age, "Insulina teraz jeszcze ją obniży."].compactMap { $0 }.joined(separator: " ")
        case .doubleBolus:
            heading = "Możliwy podwójny bolus"
            line = [double.flatMap { bolusFacts($0.message) }, "Sprawdź w pompie."].compactMap { $0 }.joined(separator: " ")
        case .sameMeal:
            heading = "Ten posiłek mógł już być wysłany"
            line = "Sprawdź historię bolusów."
        case .forecastLow:
            heading = "Prognoza poniżej 70"
            line = forecastLine(input, withDoseIsLow: withDoseIsLow, calculatorText: calculatorText, time: time)
        case .doseHigh:
            if let calculator {
                let lower = RemoteCommandFormat.units(calculator)
                heading = "\(units) zamiast \(lower)\u{00A0}j"
                line = "Kalkulator proponuje \(lower)\u{00A0}j."
            } else if input.calculatorU == nil, let icr = input.icrU, icr > 0, icr < input.insulinU - 1e-6 {
                let lower = RemoteCommandFormat.units(icr)
                heading = "\(units) zamiast \(lower)\u{00A0}j"
                line = "Z przelicznika: \(lower)\u{00A0}j."
            } else {
                heading = "Dawka jest wysoka"
                line = nil
            }
        case .recentTotal:
            heading = recent.flatMap { recentFacts($0.message) }.map { "\($0.units)\u{00A0}j w ostatnich \($0.window)" } ?? "Niedawno podana insulina"
            line = "Sprawdź, czy to nie ta sama dawka."
        case .other:
            heading = "Ostrzeżenie"
            line = other?.message
        }
        // One line only: a second reason takes the usual line's place, the rest is behind "Dlaczego?".
        let recentLine = recent.flatMap { recentFacts($0.message) }.map { "W ostatnich \($0.window): \($0.units)\u{00A0}j." }
        if first != .doubleBolus, let double {
            line = unitsIn(double.message).map { "Poprzedni bolus \($0)\u{00A0}j mógł zostać podany." } ?? "Poprzedni bolus mógł zostać podany."
        } else if first != .sameMeal, first != .doubleBolus, same != nil {
            line = "Ten posiłek mógł już być wysłany."
        } else if first != .recentTotal, first != .doubleBolus, let recentLine {
            line = recentLine
        }

        let main: Main
        if !input.canChangeForm {
            main = first == .doubleBolus ? .checkPump : .back
        } else if low != nil {
            main = input.carbsG > 0 ? .carbsFirst(grams: input.carbsG) : input.carbsAlreadySent ? .noInsulin : .typeCarbs
        } else if double != nil {
            main = .checkPump
        } else if same != nil {
            main = .checkHistory
        } else if let calculator, calculator > 0 {
            main = .change(units: calculator)
        } else if calculator != nil, reasons.contains(.forecastLow) {
            main = input.carbsG > 0 ? .carbsFirst(grams: input.carbsG) : .noInsulin
        } else if calculator != nil {
            main = .change(units: 0)
        } else if first == .doseHigh, input.calculatorU == nil, let icr = input.icrU, icr > 0, icr < input.insulinU - 1e-6 {
            main = .change(units: icr)
        } else {
            main = .back
        }

        let past = lowFacts.map { " mimo\u{00A0}\($0.past)" } ?? ""
        let redTitle = double != nil ? "Nie ma go w pompie, podaj \(amounts)\(past)" : "Podaj \(amounts)\(past)"

        // One sentence for each reason, never the server's paragraph.
        var why: [String] = []
        if let double {
            why.append("Nie wiadomo, czy poprzedni bolus\(unitsIn(double.message).map { " \($0)\u{00A0}j" } ?? "") został podany.")
        }
        if let same { why.append(firstPart(of: same.message)) }
        if let loopLow = input.loopLowAt {
            why.append("Bez posiłku i\u{00A0}dawki prognoza\(input.loopGenitive.map { " \($0)" } ?? "") spada poniżej 70 ok.\u{00A0}\(time(loopLow)).")
        }
        if withDoseIsLow {
            let what = input.carbsG > 0 ? "Z\u{00A0}posiłkiem i\u{00A0}dawką" : "Z\u{00A0}tą dawką"
            why.append("\(what) prognoza spada poniżej 70\(input.withDoseLow.map { ", najniżej ok.\u{00A0}\(time($0.date))" } ?? "").")
        }
        if let calculator {
            why.append("Kalkulator proponuje \(RemoteCommandFormat.units(calculator))\u{00A0}j\(input.calculatorWhy.map { " (\($0))" } ?? "").")
        }
        // The two-hour total also comes inside the dose's own warning.
        if let facts = input.warnings.lazy.compactMap({ recentFacts($0.message) }).first {
            why.append("W ostatnich \(facts.window) podano \(facts.units)\u{00A0}j.")
        }
        if let other, first != .other { why.append(other.message) }

        return BolusWarningSheet(
            id: UUID(),
            reasons: reasons,
            heading: heading,
            headingSpoken: spokenUnits(spoken ?? heading),
            line: line,
            main: main,
            redTitle: redTitle,
            why: why,
            confirmsLow: low != nil,
            confirmsPump: double != nil,
            insulinU: input.insulinU,
            carbsG: input.carbsG,
            glucoseValue: input.glucose?.value,
            lineMin: input.withDoseLow?.value
        )
    }

    /// The newest check asks about nothing this sheet did not show, and glucose is not 5 mg/dL lower (the server's own
    /// threshold): the red button may send. Otherwise the new sheet is shown instead.
    public func covers(_ current: BolusWarningSheet?) -> Bool {
        guard let current else { return true }
        return current.insulinU <= insulinU + 1e-6 && current.carbsG == carbsG
            && Set(current.reasons).isSubset(of: reasons) && !Self.worse(from: self, to: current)
    }

    static func worse(from: BolusWarningSheet, to: BolusWarningSheet) -> Bool {
        if let before = from.glucoseValue, let after = to.glucoseValue, before - after >= 5 { return true }
        if let before = from.lineMin, let after = to.lineMin, before - after >= 5 { return true }
        return false
    }

    // MARK: Texts

    private static let doseHighCodes: Set<String> = ["DOSE_ABOVE_PROPOSALS", "DOSE_ABOVE_CALCULATOR", "DOSE_ABOVE_FORMULA", "DOSE_DIFFERS_FROM_ICR"]
    private static let knownCodes: Set<String> = doseHighCodes.union(["ALREADY_SENT_FOR_MEAL", "RECENT_INSULIN", "DOSE_LINE_LOW"])

    /// "Także z tym posiłkiem" only when the line with the meal and dose really goes below 70 as the loop's own does.
    private static func forecastLine(_ input: Input, withDoseIsLow: Bool, calculatorText: String?, time: (Date) -> String) -> String {
        let withCarbs = input.carbsG > 0
        let lead: String?
        if input.loopLowAt != nil {
            if withDoseIsLow {
                lead = withCarbs ? (calculatorText == nil ? "Także z tym posiłkiem i\u{00A0}dawką." : "Także z tym posiłkiem.") : nil
            } else {
                lead = withCarbs ? input.loopLowAt.map { "Bez posiłku ok.\u{00A0}\(time($0))." } : nil
            }
        } else {
            lead = "Przy tej dawce."
        }
        let text = [lead, calculatorText].compactMap { $0 }.joined(separator: " ")
        return text.isEmpty ? "Insulina teraz jeszcze ją obniży." : text
    }

    /// INSULIN_WHILE_LOW's key says which low it is and at what glucose: "INSULIN_WHILE_LOW:BELOW_70:64".
    private struct LowFacts {
        let heading: String
        let spoken: String
        /// After "mimo" on the red button.
        let past: String
        let age: String?

        init(key: String, glucose: RemoteCommandContextView.Glucose?, ageMinutes: Int?) {
            let parts = key.split(separator: ":").map(String.init)
            let level = parts.count > 1 ? parts[1] : ""
            guard let value = parts.count > 2 ? Int(parts[2]) : glucose.map({ Int($0.value.rounded()) }) else {
                (heading, spoken, past, age) = ("Glukoza jest niska", "Glukoza jest niska", "niskiej glukozy", nil)
                return
            }
            let falling = (glucose?.delta ?? 0) < 0 || ["FortyFiveDown", "SingleDown", "DoubleDown"].contains(glucose?.direction ?? "")
            if level == "STALE_LOW" {
                heading = "Ostatnia glukoza: \(value)"
                spoken = "Ostatnia glukoza: \(value) mg/dL"
                past = "\(value)"
                age = ageMinutes.map { "Odczyt sprzed \($0)\u{00A0}min." } ?? "Odczyt jest stary."
            } else if level == "PREDICTED_LOW", value >= 70 {
                heading = falling ? "Glukoza \(value) i\u{00A0}spada" : "Glukoza \(value), prognoza poniżej 70"
                spoken = falling ? "Glukoza \(value) mg/dL i spada" : "Glukoza \(value) mg/dL, prognoza poniżej 70"
                past = falling ? "spadku" : "prognozy"
                age = nil
            } else {
                heading = "Glukoza \(value)\(GlucoseTrend.arrowCharacter(glucose?.direction).map { "\u{00A0}\($0)" } ?? "")"
                spoken = "Glukoza \(value) mg/dL\(falling ? " i spada" : "")"
                past = "\(value)"
                age = nil
            }
        }
    }

    /// "1,2 j, 8 min temu." from either of the server's texts about an unconfirmed bolus.
    static func bolusFacts(_ message: String) -> String? {
        guard let units = unitsIn(message) else { return nil }
        guard let minutes = capture(#"sprzed ([0-9]+) min"#, in: message) else { return "\(units)\u{00A0}j." }
        return "\(units)\u{00A0}j, \(minutes)\u{00A0}min temu."
    }

    static func unitsIn(_ message: String) -> String? { capture(#"bolus ([0-9]+(?:,[0-9]+)?) j"#, in: message) }

    static func recentFacts(_ message: String) -> (units: String, window: String)? {
        guard let minutes = capture(#"W ostatnich ([0-9]+) min"#, in: message),
              let units = capture(#"W ostatnich [0-9]+ min podano ([0-9]+(?:,[0-9]+)?) j"#, in: message) else { return nil }
        return (units, minutes == "120" ? "2\u{00A0}godzinach" : "\(minutes)\u{00A0}min")
    }

    /// "8 min temu wysłano z rozmowy 10 g i 1,2 j (Makaron)." without the advice after it.
    private static func firstPart(of message: String) -> String {
        message.range(of: " Jeśli to ten sam posiłek").map { String(message[..<$0.lowerBound]) } ?? message
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let range = text.range(of: pattern, options: .regularExpression),
              let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(range, in: text)),
              let group = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[group])
    }

    /// "2,4 j i 10 g" read as "2,4 jednostki i 10 gramów".
    public static func spokenUnits(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "ok.", with: "około")
        for (unit, one, few, many) in [("j", "jednostkę", "jednostki", "jednostek"), ("g", "gram", "gramy", "gramów"), ("min", "minutę", "minuty", "minut")] {
            guard let regex = try? NSRegularExpression(pattern: "([0-9]+)(,[0-9]+)?[\u{00A0} ]\(unit)(?![\\p{L}])") else { continue }
            for match in regex.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed() {
                guard let whole = Range(match.range, in: out), let number = Range(match.range(at: 1), in: out) else { continue }
                let fraction = Range(match.range(at: 2), in: out).map { String(out[$0]) } ?? ""
                let count = Int(out[number]) ?? 0
                let word: String
                if !fraction.isEmpty { word = unit == "g" ? "grama" : few }
                else if count == 1 { word = one }
                else if (2...4).contains(count % 10), !(12...14).contains(count % 100) { word = few }
                else { word = many }
                out.replaceSubrange(whole, with: "\(count)\(fraction) \(word)")
            }
        }
        return out
    }
}

/// "Zmień na X j" was tapped: the question about the same data does not come back for that dose (owner 2026-12-29),
/// unless the dose rose, the data got worse, there is a new reason, or ten minutes passed.
public struct BolusAcceptedChange: Sendable {
    static let validFor: TimeInterval = 10 * 60
    let sheet: BolusWarningSheet
    let units: Double
    let at: Date

    public init(sheet: BolusWarningSheet, units: Double, at: Date) {
        self.sheet = sheet
        self.units = units
        self.at = at
    }

    public func silences(_ current: BolusWarningSheet, now: Date) -> Bool {
        now.timeIntervalSince(at) <= Self.validFor
            && !current.confirmsLow && !current.confirmsPump
            && current.insulinU <= units + 1e-6
            && current.carbsG == sheet.carbsG
            && Set(current.reasons).isSubset(of: sheet.reasons)
            && !BolusWarningSheet.worse(from: sheet, to: current)
    }
}
