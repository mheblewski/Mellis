import Foundation

/// A block or warning of a remote command, with the server's Polish text.
public struct RemoteCommandNotice: Codable, Equatable, Hashable, Sendable {
    public let code: String
    /// Warnings only: the warning and the data it is about; this is what the caregiver acknowledges.
    public let key: String?
    public let message: String
    /// WARNING or DANGER (chat cards, card-advice.v1); absent: an ordinary warning.
    public var severity: String? = nil

    public init(code: String, key: String? = nil, message: String, severity: String? = nil) {
        self.code = code
        self.key = key
        self.message = message
        self.severity = severity
    }

    public var acknowledgementKey: String { key ?? code }
    /// Insulin while glucose is below 70 or a low is near (dose-calculator.v1): sent only after a separate confirmation.
    /// Insulin while low, or insulin after a remote bolus that may have gone (the pump's history checked first): a step
    /// of its own after the slide.
    public var needsSeparateConfirmation: Bool { code == "INSULIN_WHILE_LOW" || code == "UNCONFIRMED_REMOTE_BOLUS" }
    /// A strong warning (a forecast below 54 mg/dL, a high despite insulin): red instead of orange.
    public var isDanger: Bool { severity == "DANGER" }
}

extension [RemoteCommandNotice] {
    /// Insulin while low: the server wants `low_glucose_confirmed`.
    var asksAboutLow: Bool { contains { $0.code == "INSULIN_WHILE_LOW" } }
    /// An earlier remote bolus that may have gone: the server wants `pump_checked`.
    var asksAboutPump: Bool { contains { $0.code == "UNCONFIRMED_REMOTE_BOLUS" } }
    /// One of them was not confirmed in its own words yet.
    func needsStep(lowGlucoseConfirmed: Bool, pumpChecked: Bool) -> Bool {
        (asksAboutLow && !lowGlucoseConfirmed) || (asksAboutPump && !pumpChecked)
    }
}

/// What the caregiver sees before confirming: glucose, the loop and the last bolus behind the checks.
public struct RemoteCommandContextView: Codable, Equatable, Sendable {
    public struct Glucose: Codable, Equatable, Sendable {
        public let value: Double
        public let observed_at: String
        public let delta: Double?
        /// Nightscout direction of the reading (Flat, FortyFiveUp, …); nil from servers before it was sent.
        public var direction: String? = nil
    }

    public struct Loop: Codable, Equatable, Sendable {
        public let iob_units: Double?
        public let cob_grams: Double?
        public let observed_at: String
    }

    public struct Bolus: Codable, Equatable, Sendable {
        public let at: String
        public let units: Double
    }

    public let now: String
    public let glucose: Glucose?
    public let loop: Loop?
    public let last_bolus: Bolus?
    /// The ICR at `carbs_at` when the meal is eaten later, else now.
    public let icr_g_per_u: Double?
    /// When the carbs would be dated in Trio ("+15 min"); nil: now (and from servers before it was sent).
    public var carbs_at: String? = nil
}

/// GET /v1/patients/{id}/remote-commands/preview
public struct RemoteCommandPreview: Codable, Equatable, Sendable {
    public let carbs_g: Int
    public let insulin_u: Double
    public let icr_g_per_u: Double?
    public let icr_insulin_u: Double?
    public let context: RemoteCommandContextView
    public let blocks: [RemoteCommandNotice]
    public let warnings: [RemoteCommandNotice]
    /// The step the server rounded to and checks against; absent on older servers.
    public var bolus_step: Double? = nil
    /// PUMP (Trio reports the pump's step) or SETTINGS (this phone's setting).
    public var bolus_step_source: String? = nil
    /// The chart above the form (bolus-forecast.v1); absent on older servers and without a fresh reading.
    public var forecast: BolusForecastChart? = nil
    /// The loop-style calculator for these carbs, lowering only (dose-calculator.v1); absent on older servers.
    public var dose_calculation: DoseCalculation? = nil
    /// A meal's part still to give (review 2026-11-10), so a dose here is not given on top of it unseen.
    public var open_part: OpenMealPart? = nil
    /// Scenario D1: the same meal had a bolus (the same name in the last 90 min, the same carbs in 20 min), so the form starts from 0 j.
    public var same_meal_zero: Bool? = nil

    public struct OpenMealPart: Codable, Equatable, Sendable {
        public let planned_bolus_id: String
        public let meal_record_id: String
        public let carbs_g: Int
        public let due_at: String
        public let meal_description: String?

        /// "Do posiłku „Zupa i podwieczorek” czeka kolejna dawka: 4 g o 12:09. Jeśli podajesz ją tutaj, pomiń ją potem
        /// na stronie posiłku, żeby nie podać jej dwa razy."
        public var line: String {
            let name = meal_description.map { $0.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
            let meal = name.map { "Do posiłku „\($0.count > 40 ? String($0.prefix(39)) + "…" : $0)” czeka" } ?? "Do posiłku czeka"
            let time = ServerDate.parse(due_at).map { " o \(LoopFormat.clock($0))" } ?? ""
            let grams = carbs_g > 0 ? ": \(carbs_g) g\(time)" : time.isEmpty ? "" : ":\(time)"
            return "\(meal) kolejna dawka\(grams). Jeśli podajesz ją tutaj, pomiń ją potem na stronie posiłku, żeby nie podać jej dwa razy."
        }
    }
    /// The Bolus tab's chart, its past 3 hours; absent on older servers (the tab then reads the dashboard).
    public var chart_readings: [DashboardReading]? = nil
    /// How long the server took; absent on older servers.
    public var server_ms: Int? = nil
    /// The profile's ICR across the day (the Bolus tab's own form; absent on older servers): the phone counts carbs / ICR
    /// itself the moment carbs are typed, also after a break (owner 2026-11-13).
    public var icr_schedule: IcrSchedule? = nil

    /// The pump's own step when Trio reports it: it wins over this phone's setting.
    public var pumpBolusStep: Decimal? {
        guard bolus_step_source == "PUMP", let bolus_step, bolus_step > 0 else { return nil }
        return Decimal(string: String(format: "%.3f", bolus_step), locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// Where the dose comes from (dose-calculator.v1): carbs / ICR lowered by the loop-style calculator (IOB, glucose and
/// its trend, a drop; 0 while carbs come first), never raised. `summary` is the line under the dose.
public struct DoseCalculation: Codable, Equatable, Sendable {
    public let default_u: Double
    public let icr_dose_u: Double?
    public let calculator_u: Double?
    /// ICR, CALCULATOR, DROP or CARBS_FIRST: what set the default.
    public let limited_by: String
    public let summary: String
    public var calculated: Bool? = nil
    public var fallback_reason: String? = nil
    /// The line under the dose: how much and why it differs from carbs / ICR ("↓ 0,3 j mniej niż z przelicznika (3,85 j):
    /// aktywna insulina"), else "Z przelicznika"; absent on older servers: `summary`.
    public var short_summary: String? = nil
    /// Why it is lowered (ACTIVE_INSULIN, FALLING, BELOW_TARGET, LOW_CARBS_FIRST, LOOP_FORECAST_LOW); nil: not lowered.
    public var reason_code: String? = nil
    public var lowered_by_u: Double? = nil
    /// The calculator spelled out, behind the info button; absent when not used or on older servers.
    public var formula: String? = nil
    /// dose-calculator.v2: the opt-in higher dose behind the ± button (carbs / ICR, or nothing at 0 g, plus half a
    /// correction, rounded down); nil when not offered or from an older server.
    public var higher_u: Double? = nil
    /// CORRECTION_ONLY (0 g) or MEAL_TOP_UP.
    public var higher_reason_code: String? = nil
    /// The higher dose's reasoning, first behind the info button ("Korekta: +0,2 j (połowa wyliczenia: glukoza …,
    /// aktywna insulina …)"); the line under the dose is the app's own short one.
    public var higher_summary: String? = nil
    /// The higher dose spelled out, behind the info button.
    public var higher_formula: String? = nil
    public var higher_breakdown: HigherDoseBreakdown? = nil

    public init(default_u: Double, icr_dose_u: Double?, calculator_u: Double?, limited_by: String, summary: String, calculated: Bool? = nil, fallback_reason: String? = nil, short_summary: String? = nil, formula: String? = nil) {
        self.short_summary = short_summary
        self.formula = formula
        self.default_u = default_u
        self.icr_dose_u = icr_dose_u
        self.calculator_u = calculator_u
        self.limited_by = limited_by
        self.summary = summary
        self.calculated = calculated
        self.fallback_reason = fallback_reason
    }

    /// The default is below carbs / ICR (the line then says why in orange).
    public var lowersDose: Bool { limited_by != "ICR" }
    /// Glucose below 70 or a low near: insulin waits, carbs first.
    public var carbsFirst: Bool { limited_by == "CARBS_FIRST" }
    /// The line under the dose: short enough for 2 lines on a narrow phone.
    public var line: String { short_summary.flatMap { $0.isEmpty ? nil : $0 } ?? summary }
    /// Everything behind the line (the info popover): the whole explanation and the formula; nil when the line says it all.
    public var details: String? {
        let parts = [summary, formula.map { "Wzór: \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }
        let text = parts.joined(separator: "\n\n")
        return text.isEmpty || text == line ? nil : text
    }

    /// The opt-in higher dose is offered (dose-calculator.v2): above the default by at least something.
    public var offersHigher: Bool {
        guard let higher_u, higher_u > default_u + 1e-9, limited_by == "ICR" else { return false }
        return true
    }

    /// What the higher dose adds to the default.
    public var higherExtraU: Double? {
        guard offersHigher, let higher_u else { return nil }
        return ((higher_u - default_u) * 100).rounded() / 100
    }

    /// Behind the info button in the higher mode: the reasoning (glucose, trend, IOB), the formula and why only half.
    public var higherDetails: String? {
        guard offersHigher else { return nil }
        let parts = [
            higher_summary,
            higher_formula.map { "Wzór: \($0)" },
            "Połowa wyliczonej korekty, najwyżej 1\u{00A0}j, zaokrąglona w dół do kroku pompy. Mellis proponuje ją tylko, gdy glukoza jest wysoka i nie spada, w ostatnich 90 min nie było bolusa, a pętla nie prognozuje niskiej glukozy.",
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.joined(separator: "\n\n")
    }
}

/// How the opt-in higher dose was computed (dose-calculator.v2).
public struct HigherDoseBreakdown: Codable, Equatable, Sendable {
    public let base_u: Double
    public let glucose_mgdl: Double
    public let trend_mgdl: Double?
    public let target_mgdl: Double
    public let isf_mgdl_per_u: Double
    public let iob_subtracted_u: Double
    public let full_correction_u: Double
    public let fraction: Double
    public let half_u: Double
    public let cap_u: Double
    public let capped: Bool
    public let extra_u: Double
}

/// The glucose 3 hours ahead without and with the dose on the form (bolus-forecast.v1): one value per step from `start`
/// (the newest reading). Without the dose: the loop's own forecast, or the CGM trend when Trio's is not fresh. By
/// default (bolus-forecast.v7, `dose_line` LOOP_ONLY) there is no line with the dose: the loop's forecast does not
/// include a dose not yet given, so the chart labels it with the loop's name (the ⓘ says "bez tej dawki") and `total_with_dose` checks the dose.
public struct BolusForecastChart: Codable, Equatable, Sendable {
    public let start: String
    /// When the loop computed the forecast the line follows (nil: no fresh loop forecast, or an older server). After a
    /// bolus the tab waits for this, not for `start`: a new reading does not mean the loop counted the bolus.
    public var loop_computed_at: String? = nil
    public let step_minutes: Int
    /// LOOP, CGM_TREND or FLAT.
    public let baseline_source: String
    public let baseline: [Int]
    /// Nil when nothing is typed or the ISF is unknown.
    public let with_dose: [Int]?
    /// Half-width of the uncertainty band around the line shown, mg/dL.
    public let band: [Int]
    /// The first point of `with_dose` below 70 mg/dL, and whether the line without the dose stays above it.
    public let low_at: String?
    public let low_from_dose: Bool
    public let carbs_g: Double
    public let insulin_u: Double
    /// When the carbs are eaten, minutes after the bolus (bolus-forecast.v3; absent before, when it was 10).
    public var meal_in_minutes: Int? = nil
    /// MODEL (a line with the dose may be drawn, FORECAST_CALIBRATION=fitted-v1) or LOOP_ONLY (bolus-forecast.v7);
    /// absent from older servers (MODEL).
    public var dose_line: String? = nil
    /// The line without the dose at its end plus the dose's full effect (carbs × ISF / ICR − insulin × ISF), mg/dL.
    public var total_with_dose: Int? = nil
    /// The dashed "z tą dawką" line's model ("excess-insulin.v1"); absent from servers before it (then no dashed line
    /// and the warning is the old full-effect arithmetic, `total_with_dose`).
    public var excess_policy: String? = nil
    /// Dose − carbs / ICR (the calculator's rounding), U; nil when not known.
    public var excess_insulin_u: Double? = nil
    /// The pump step the difference is held against.
    public var excess_step_u: Double? = nil
    /// The loop's line minus the excess insulin's effect over time (the insulin curve × ISF), one value per step.
    public var with_excess: [Int]? = nil
    /// The lowest point of `with_excess`: the warning's "Po tej dawce ok. X".
    public var with_excess_min: Int? = nil
    /// The insulin curve's peak, minutes (insulin-curve.v1; absent from older servers: 75 was used).
    public var insulin_peak_min: Int? = nil
    /// The curve's name as oref / Loop call it: rapid-acting, rapid-acting-child, ultra-rapid, bilinear, afrezza.
    public var insulin_curve: String? = nil
    /// TRIO_PREFERENCES, LOOP_INSULIN_TYPE or DEFAULT (no setting in the loop's data).
    public var insulin_curve_source: String? = nil
    /// Loop's insulin brand behind the curve ("Fiasp").
    public var insulin_type: String? = nil
    /// The DIA the curve uses, hours.
    public var insulin_dia_hours: Double? = nil

    /// Only the loop's own forecast is drawn (the dose is not on the chart).
    public var isLoopOnly: Bool { dose_line == "LOOP_ONLY" }

    /// The server computes the dose by its excess insulin (excess-insulin.v1).
    public var hasExcessModel: Bool { excess_policy != nil }

    /// The dashed line, when it is drawn: only next to the loop's own line, with a dose on the form that differs from
    /// the ICR dose by at least one pump step, or carbs with the dose field empty (excess-insulin.v2: the line rises by
    /// the carbs). Nothing typed, or the ICR dose itself: one line, as before.
    public var excessLine: [Int]? {
        guard isLoopOnly, insulin_u > 0 || carbs_g > 0, let line = with_excess, line.count >= 2, let excess = excess_insulin_u else { return nil }
        let step = excess_step_u ?? 0.05
        guard abs(excess) >= step - 1e-6 else { return nil }
        return line
    }

    /// The dashed line is the carbs alone (no dose typed): its legend is "z węglami", never a warning.
    public var excessLineIsCarbsOnly: Bool { excessLine != nil && insulin_u <= 0 && carbs_g > 0 }

    /// The dashed line's legend, short enough for one line next to "— Trio" (1.0.9); the ⓘ explains it.
    public var excessLegend: String? {
        guard excessLine != nil else { return nil }
        return excessLineIsCarbsOnly ? "z węglami" : "z tą dawką"
    }

    /// The ⓘ's line about the insulin curve: "Krzywa insuliny: ultra-rapid (szczyt 55 min), DIA 6 h", "… (szczyt 75 min,
    /// domyślnie)" when the loop's data has no setting. Nil from older servers.
    public var insulinCurveDescription: String? {
        guard let peak = insulin_peak_min, let curve = insulin_curve else { return nil }
        let name: String
        switch curve {
        case "rapid-acting-child": name = "rapid-acting (dzieci)"
        default: name = curve
        }
        let brand = insulin_type.map { " · \($0)" } ?? ""
        let defaulted = insulin_curve_source == "DEFAULT" ? ", domyślnie" : ""
        let dia = insulin_dia_hours.map { ", DIA \(Self.hoursText($0)) h" } ?? ""
        return "Krzywa insuliny: \(name)\(brand) (szczyt \(peak) min\(defaulted))\(dia)"
    }

    /// "6", "6,5": hours as the app writes numbers (a decimal comma).
    private static func hoursText(_ hours: Double) -> String {
        let tenths = (hours * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(format: "%.1f", tenths).replacingOccurrences(of: ".", with: ",")
    }

    /// The one red marker (the owner's 2026-10-30 report: two unexplained dots): the lowest point below 70 of the line
    /// that matters — the dashed line when drawn, else the line with the dose (MODEL), else the loop's — at its first
    /// time. Nil when that line stays at or above 70.
    public var lowMarker: Point? {
        let series: [Int]
        if let excess = excessLine {
            series = excess
        } else if !isLoopOnly, let withDose = with_dose {
            series = withDose
        } else {
            series = baseline
        }
        guard let lowest = series.enumerated().min(by: { $0.element < $1.element }), lowest.element < 70 else { return nil }
        let dated = points(series)
        return dated.indices.contains(lowest.offset) ? dated[lowest.offset] : nil
    }

    /// The marker's label on the chart, "52 · 21:15".
    public static func lowMarkerLabel(_ point: Point) -> String {
        "\(point.value) · \(RemoteCommandFormat.time(point.date))"
    }

    /// VoiceOver's words for the marker, "najniżej 52 mg/dL o 21:15".
    public static func lowMarkerSpoken(_ point: Point) -> String {
        "najniżej \(point.value) mg/dL o \(RemoteCommandFormat.time(point.date))"
    }

    /// The dashed line's lowest point (the value the warning says).
    public var excessLineMin: Int? {
        guard let line = excessLine else { return nil }
        return with_excess_min ?? line.min()
    }

    /// "Po tej dawce ok. X": the dose takes the forecast below 70 mg/dL. With excess-insulin.v1 the dashed line's lowest
    /// point (the same number the chart draws), only for insulin above the carbs; from an older server the loop's end
    /// value plus the dose's full effect.
    public var totalLowWithoutLine: Int? {
        guard isLoopOnly, insulin_u > 0 else { return nil }
        if hasExcessModel {
            guard let excess = excess_insulin_u, excess > 0, let low = excessLineMin, low < 70 else { return nil }
            return low
        }
        guard let total = total_with_dose, total < 70 else { return nil }
        return total
    }

    public init(start: String, step_minutes: Int, baseline_source: String, baseline: [Int], with_dose: [Int]?, band: [Int], low_at: String?, low_from_dose: Bool, carbs_g: Double, insulin_u: Double) {
        self.start = start
        self.step_minutes = step_minutes
        self.baseline_source = baseline_source
        self.baseline = baseline
        self.with_dose = with_dose
        self.band = band
        self.low_at = low_at
        self.low_from_dose = low_from_dose
        self.carbs_g = carbs_g
        self.insulin_u = insulin_u
    }

    public struct Point: Equatable, Sendable {
        public let date: Date
        public let value: Int
        public let band: Int
    }

    /// A series as dated points (empty when the start cannot be read).
    public func points(_ values: [Int]) -> [Point] {
        guard let startDate = ServerDate.parse(start) else { return [] }
        return values.enumerated().map { index, value in
            Point(date: startDate.addingTimeInterval(Double(index * step_minutes) * 60), value: value, band: index < band.count ? band[index] : 0)
        }
    }

    public var lowDate: Date? { low_at.flatMap(ServerDate.parse) }
}

extension BolusForecastChart {
    /// The dose on the form is carbs / ICR's own (no excess): its dashed line is the loop's line itself, drawn so a dose
    /// on the form always has its line (review 2026-11-14).
    public var drawsDoseLineOverLoop: Bool {
        isLoopOnly && excessLine == nil && baseline_source == "LOOP" && insulin_u > 0 && carbs_g > 0 && baseline.count >= 2
    }
}

/// The meal a command's carbs are for; GlucoMind creates it once Trio's carb entry is in Nightscout.
public struct RemoteCommandMeal: Codable, Equatable {
    public struct Macros: Codable, Equatable, Sendable {
        public let carbs_g: Double?
        public let protein_g: Double?
        public let fat_g: Double?

        public init(carbs_g: Double?, protein_g: Double?, fat_g: Double?) {
            self.carbs_g = carbs_g
            self.protein_g = protein_g
            self.fat_g = fat_g
        }
    }

    public let description: String?
    public let items: [MealChatProposalItem]?
    public let macros: Macros?

    public init(description: String?, items: [MealChatProposalItem]?, macros: Macros?) {
        self.description = description
        self.items = items
        self.macros = macros
    }
}

public enum RemoteCommandSource: String, Codable, Sendable {
    case bolusScreen = "BOLUS_SCREEN"
    case chatCard = "CHAT_CARD"
    case newMeal = "NEW_MEAL"
    /// The WBT window: the carbs-equivalent and bolus are the meal's WBT.
    case wbtScreen = "WBT_SCREEN"
    /// The planned second part of a split meal bolus.
    case plannedBolus = "PLANNED_BOLUS"
    /// Rescue carbs for a low (a hypo treatment in Trio: carbs alone, no meal).
    case rescueCarbs = "RESCUE_CARBS"
}

/// A reminder set with a Bolus tab bolus ("Przypomnij"). It only reminds: no dose is computed or sent with it.
public enum BolusReminder: Equatable, Hashable, Sendable, Encodable {
    /// The meal's WBT, 2,5 h after the bolus.
    case wbt
    /// A second dose once glucose has risen for 10 min (watched for at most an hour).
    case secondDoseWhenRising
    /// A second dose this many minutes after the bolus.
    case secondDoseAfter(minutes: Int)
    /// rest-later.v1: a second dose once glucose has stopped falling (at the latest 3 h on).
    case secondDoseWhenStoppedFalling
    /// meal-time.v1: with "Za 15 min", "Pora na posiłek" when the carbs fall due.
    case mealTime

    private enum CodingKeys: String, CodingKey { case kind, trigger, minutes }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .wbt:
            try container.encode("WBT", forKey: .kind)
        case .secondDoseWhenRising:
            try container.encode("SECOND_DOSE", forKey: .kind)
            try container.encode("GLUCOSE_RISING", forKey: .trigger)
        case let .secondDoseAfter(minutes):
            try container.encode("SECOND_DOSE", forKey: .kind)
            try container.encode("AFTER_MINUTES", forKey: .trigger)
            try container.encode(minutes, forKey: .minutes)
        case .secondDoseWhenStoppedFalling:
            try container.encode("SECOND_DOSE", forKey: .kind)
            try container.encode("GLUCOSE_STOPPED_FALLING", forKey: .trigger)
        case .mealTime:
            try container.encode("MEAL_TIME", forKey: .kind)
        }
    }
}

/// POST /v1/patients/{id}/remote-commands
public struct RemoteCommandAuthorizeRequest: Encodable, Equatable {
    public let source: RemoteCommandSource
    public let carbs_g: Int
    public let insulin_u: Decimal
    public let bolus_step: Decimal
    public let device_id: String
    public let conversation_id: String?
    public let proposal_id: String?
    public let follows_command_id: String?
    public let meal: RemoteCommandMeal?
    /// The WBT window's meal (source WBT_SCREEN).
    public let wbt_meal_id: String?
    /// The planned second part of a split meal bolus (source PLANNED_BOLUS).
    public let planned_bolus_id: String?
    /// Rescue carbs (source RESCUE_CARBS): the alert or the chat card they answer.
    public var rescue_alert_id: String? = nil
    public var rescue_proposal_id: String? = nil
    /// "Przypomnij" (source BOLUS_SCREEN only); nil: none, the key is left out.
    public var reminders: [BolusReminder]? = nil
    /// "+15 min" (source BOLUS_SCREEN, with carbs): the meal is eaten this many minutes from now; the server checks the
    /// dose with the ICR of that time and answers with the carbs' date for Trio (`carbs_at`).
    public var meal_in_minutes: Int? = nil
    /// "Zapisz jako posiłek" (source BOLUS_SCREEN, with carbs): the dose becomes a meal of the Meals journal; nil: left out.
    public var create_meal: Bool? = nil
    public let acknowledged_warnings: [String]
    /// A chat card's confirmation previewed with its proposal_id, so the card's own warnings were in it and acknowledged.
    public var card_warnings_shown: Bool? = nil
    /// How this phone sends it: TRIO or LOOP (the server refuses a driver that does not fit the patient's loop).
    public var driver: String? = nil
    /// Device mode: the bolus key's signature over what the person confirmed (Face ID); nil: the key is left out.
    public var device_authorization: DeviceAuthorizationEnvelope? = nil
    /// Insulin while glucose is below 70 or a low is near: true only after the separate low-glucose alert (the server
    /// refuses such insulin without it, dose-calculator.v1 review H1); nil: the key is left out.
    public var low_glucose_confirmed: Bool? = nil
    /// The separate "Sprawdziłem w pompie" step after an unconfirmed remote bolus (scenario D22, 2026-11-10).
    public var pump_checked: Bool? = nil

    public init(source: RemoteCommandSource, carbs_g: Int, insulin_u: Decimal, bolus_step: Decimal, device_id: String, conversation_id: String?, proposal_id: String?, follows_command_id: String? = nil, meal: RemoteCommandMeal?, wbt_meal_id: String? = nil, planned_bolus_id: String? = nil, acknowledged_warnings: [String]) {
        self.follows_command_id = follows_command_id
        self.wbt_meal_id = wbt_meal_id
        self.planned_bolus_id = planned_bolus_id
        self.source = source
        self.carbs_g = carbs_g
        self.insulin_u = insulin_u
        self.bolus_step = bolus_step
        self.device_id = device_id
        self.conversation_id = conversation_id
        self.proposal_id = proposal_id
        self.meal = meal
        self.acknowledged_warnings = acknowledged_warnings
    }
}

/// A command as the server records it (both caregivers see it).
public struct RemoteCommand: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    /// Whose command it is (absent on older servers).
    public var patient_id: String? = nil
    /// AUTHORIZED, EXPIRED, SENT, SEND_FAILED, TRIO_ACCEPTED, SUCCEEDED, PARTIAL, REJECTED, NO_REPLY
    public let status: String
    public let status_message: String?
    public let source: String
    public let carbs_g: Int
    public let insulin_u: Double
    public let icr_g_per_u: Double?
    public let meal_description: String?
    public let conversation_id: String?
    public let proposal_id: String?
    /// A retry of this refused command (absent on older servers).
    public var follows_command_id: String? = nil
    /// WBT (from the WBT window) or nil.
    public var purpose: String? = nil
    public let sent_by_me: Bool
    public let authorized_at: String
    public let send_deadline: String
    public let sent_at: String?
    public let answered_at: String?
    public let meal_record_id: String?
    public let loop_action_id: String?
    public let warnings: [RemoteCommandNotice]
    /// The carbs' date in Trio for a meal eaten later (sent as Trio's `scheduled_time`); nil: now.
    public var carbs_at: String? = nil

    public var isWaitingForTrio: Bool {
        ["AUTHORIZED", "SENT", "TRIO_ACCEPTED"].contains(status)
    }

    public var isSuccess: Bool {
        status == "SUCCEEDED"
    }

    public var isFailure: Bool {
        ["SEND_FAILED", "REJECTED", "EXPIRED", "PARTIAL"].contains(status)
    }

    /// The pump's answer was garbled ("Bolus mógł się nie udać"): the loop records such a dose as given, so it is never
    /// offered again. Its bolus in Nightscout settles it as given; without one it stays "not known whether given".
    public var isUncertain: Bool {
        status == "UNCERTAIN"
    }

    /// How long the app says "Sprawdzam" after such an answer before "Nie wiadomo" (the bolus reached the server 4–9 s
    /// after the answer in every case up to 2026-11-10).
    public static let uncertainCheckSeconds: TimeInterval = 30

    /// Still checking whether the uncertain bolus reached Nightscout.
    public func isCheckingUncertain(now: Date = Date()) -> Bool {
        guard isUncertain else { return false }
        // The server sets answered_at with the answer; an older row falls back to the send, so the check always ends.
        guard let answered = ServerDate.parse(answered_at ?? sent_at ?? authorized_at) else { return false }
        return now.timeIntervalSince(answered) < Self.uncertainCheckSeconds
    }

    /// Given after the pump's garbled answer: the server found the loop's bolus in Nightscout.
    public var givenAfterUncertainAnswer: Bool {
        isSuccess && (status_message?.hasPrefix(Self.givenAfterUncertainPrefix) ?? false)
    }

    /// The server's text for such a command (remote-command-matching.ts UNCERTAIN_SETTLED_MESSAGE).
    public static let givenAfterUncertainPrefix = "Bolus podany: pompa odpowiedziała niewyraźnie"

    /// Trio's final answer is known (or the command never left): this phone no longer waits for it.
    public var isSettled: Bool {
        ["SUCCEEDED", "PARTIAL", "REJECTED", "SEND_FAILED", "EXPIRED"].contains(status)
    }
}

public struct RemoteCommandResponse: Codable, Equatable, Sendable {
    public let command: RemoteCommand
}

public struct RemoteCommandListResponse: Codable, Equatable, Sendable {
    public let patient_id: String
    public let items: [RemoteCommand]
}

struct RemoteCommandSentReport: Encodable {
    let accepted: Bool
    let message: String?
}

struct RemoteCommandReplyReport: Encodable {
    let success: Bool
    let message: String
    /// Loop's answers: which push (carbs or bolus) it answers; nil for Trio's.
    var step: LoopCommandStep? = nil
    /// Loop: the meal's bolus was not sent (Loop did not confirm its carbs).
    var withheld: Bool? = nil
}

/// The phone's report on its previous check, sent along with the next one (bolus_tab_timing in the server's log).
public struct RemoteCommandPreviewTiming: Equatable, Sendable {
    /// From the first try to the answer, retries included.
    public let clientMs: Int
    public let serverMs: Int?
    public let attempts: Int

    public init(clientMs: Int, serverMs: Int?, attempts: Int) {
        self.clientMs = clientMs
        self.serverMs = serverMs
        self.attempts = attempts
    }
}

public protocol RemoteCommandsAPI {
    /// `mealInMinutes`: when the carbs will be eaten, for the chart only (bolus-forecast.v3; nil: the usual pre-bolus).
    /// The command is unchanged.
    /// `proposalID`: a chat card's confirmation; the server adds the card's own warnings while the amounts are the card's.
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?) async throws -> RemoteCommandPreview
    /// The same check naming the screen it is for (dose-calculator.v1: the same-meal check needs it).
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?, source: RemoteCommandSource?) async throws -> RemoteCommandPreview
    /// The same check for a planned part (its id): held against the server's own estimate for the part.
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?, source: RemoteCommandSource?, plannedBolusID: String?) async throws -> RemoteCommandPreview
    /// The Bolus tab's check, with the report on the previous one.
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?, source: RemoteCommandSource?, plannedBolusID: String?, timing: RemoteCommandPreviewTiming?) async throws -> RemoteCommandPreview
    func authorizeRemoteCommand(patientID: String, request: RemoteCommandAuthorizeRequest) async throws -> RemoteCommand
    func reportRemoteCommandSent(patientID: String, commandID: String, accepted: Bool, message: String?) async throws -> RemoteCommand
    func reportRemoteCommandReply(patientID: String, commandID: String, success: Bool, message: String) async throws -> RemoteCommand
    func listRemoteCommands(patientID: String, limit: Int) async throws -> [RemoteCommand]
    func getRemoteCommand(patientID: String, commandID: String) async throws -> RemoteCommand
    func getTrioRemoteTarget(patientID: String) async throws -> TrioRemoteTargetResponse
    /// Loop (loop-support-plan.md, stage 3): its address, and its answers, one per push.
    func getLoopRemoteTarget(patientID: String) async throws -> LoopRemoteTargetResponse
    func reportRemoteCommandReply(patientID: String, commandID: String, success: Bool, message: String, step: LoopCommandStep) async throws -> RemoteCommand
    /// Loop: this phone did not send the meal's bolus (no confirmation of its carbs).
    func reportLoopBolusWithheld(patientID: String, commandID: String, message: String) async throws -> RemoteCommand
}

extension APIClient: RemoteCommandsAPI {}

public extension RemoteCommandsAPI {
    /// APIs that do not name the screen (tests, previews) check without it.
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?, source: RemoteCommandSource?) async throws -> RemoteCommandPreview {
        try await previewRemoteCommand(patientID: patientID, carbsG: carbsG, insulinU: insulinU, bolusStep: bolusStep, mealInMinutes: mealInMinutes, proposalID: proposalID)
    }

    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?, source: RemoteCommandSource?, plannedBolusID: String?) async throws -> RemoteCommandPreview {
        try await previewRemoteCommand(patientID: patientID, carbsG: carbsG, insulinU: insulinU, bolusStep: bolusStep, mealInMinutes: mealInMinutes, proposalID: proposalID, source: source)
    }

    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?, proposalID: String?, source: RemoteCommandSource?, plannedBolusID: String?, timing: RemoteCommandPreviewTiming?) async throws -> RemoteCommandPreview {
        try await previewRemoteCommand(patientID: patientID, carbsG: carbsG, insulinU: insulinU, bolusStep: bolusStep, mealInMinutes: mealInMinutes, proposalID: proposalID, source: source, plannedBolusID: plannedBolusID)
    }

    func reportLoopBolusWithheld(patientID: String, commandID: String, message: String) async throws -> RemoteCommand {
        throw TrioRemoteError.invalidTarget("LOOP_UNSUPPORTED")
    }

    /// Stand-ins for an API that knows only Trio (offline doubles): nothing about Loop can be read or reported.
    func getLoopRemoteTarget(patientID: String) async throws -> LoopRemoteTargetResponse {
        throw TrioRemoteError.invalidTarget("LOOP_UNSUPPORTED")
    }

    func reportRemoteCommandReply(patientID: String, commandID: String, success: Bool, message: String, step: LoopCommandStep) async throws -> RemoteCommand {
        throw TrioRemoteError.invalidTarget("LOOP_UNSUPPORTED")
    }

    /// The check of a command about to be sent: its chart has the meal at the usual time.
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal) async throws -> RemoteCommandPreview {
        try await previewRemoteCommand(patientID: patientID, carbsG: carbsG, insulinU: insulinU, bolusStep: bolusStep, mealInMinutes: nil, proposalID: nil)
    }

    /// Not a chat card's confirmation.
    func previewRemoteCommand(patientID: String, carbsG: Int, insulinU: Decimal?, bolusStep: Decimal, mealInMinutes: Int?) async throws -> RemoteCommandPreview {
        try await previewRemoteCommand(patientID: patientID, carbsG: carbsG, insulinU: insulinU, bolusStep: bolusStep, mealInMinutes: mealInMinutes, proposalID: nil)
    }
}

public extension Error {
    /// The server refused a chat card past its validity (409 "PROPOSAL_EXPIRED: …").
    var isProposalExpired: Bool {
        guard case let .conflict(problem)? = self as? APIClientError, let problem else { return false }
        return problem.code == "PROPOSAL_EXPIRED" || problem.title.hasPrefix("PROPOSAL_EXPIRED")
    }

    /// The server refused because the warnings got worse since the slide (bolus-not-sent.v1).
    var isWarningsChanged: Bool {
        guard case let .conflict(problem)? = self as? APIClientError, let problem else { return false }
        return problem.code == "REMOTE_COMMAND_WARNINGS_CHANGED" || problem.title.hasPrefix("REMOTE_COMMAND_WARNINGS_CHANGED")
    }

    /// The server's reason for refusing a remote command (blocked, warnings changed, another command in flight).
    var remoteCommandRefusal: String? {
        guard let error = self as? APIClientError else { return nil }
        let problem: ProblemDetails?
        switch error {
        case let .conflict(details), let .forbidden(details), let .validation(details):
            problem = details
        default:
            return nil
        }
        // Device auth refusals have English titles: the app's own words for them.
        if let code = problem?.code, ["BOLUS_KEY_REQUIRED", "REMOTE_BOLUS_NOT_PERMITTED", "REMOTE_COMMAND_SIGNATURE_INVALID", "REMOTE_COMMAND_SIGNATURE_REQUIRED"].contains(code) {
            return DeviceAuthErrorText.message(for: error)
        }
        guard let title = problem?.title else { return nil }
        // "REMOTE_COMMAND_BLOCKED: Glukoza …" → "Glukoza …"
        if let range = title.range(of: #"^[A-Z_]+: "#, options: .regularExpression) {
            return String(title[range.upperBound...])
        }
        return title
    }
}

/// Where meal cards and the Bolus tab take the dose from (dose-basis.v1, owner 2026-11-10): carbs / ICR by default,
/// the calculator (carbs / ICR lowered for insulin on board, trend and forecast) when the caregiver chooses it. Per
/// caregiver on the server (me/dose-basis); this phone keeps the last known choice for the Bolus tab's first dose.
public struct UserDoseBasis: Codable, Equatable, Sendable {
    public let dose_basis: String

    public init(dose_basis: String) {
        self.dose_basis = dose_basis
    }

    public var byCalculator: Bool { dose_basis == "CALCULATOR" }
}

public enum DoseBasisPreference {
    public static let defaultsKey = "mellis.doseBasis"

    /// The calculator unless the caregiver chose carbs / ICR (also before the server was ever asked; owner 2026-11-14,
    /// before that ICR was the default).
    public static var prefersICR: Bool {
        UserDefaults.standard.string(forKey: defaultsKey) == "ICR"
    }

    /// What the Bolus check starts an empty dose from (`dose_default`): the server answers with the dose the form will
    /// show, so one check is enough. An older server reads "ICR" as carbs / ICR without the low rule: the form's own
    /// `defaultDose` then differs and checks once more.
    public static var previewDefault: String { prefersICR ? "ICR" : "CALCULATOR" }

    public static func remember(_ basis: UserDoseBasis) {
        UserDefaults.standard.set(basis.dose_basis, forKey: defaultsKey)
    }
}


/// The profile's ICR across the day, as the server reads it (scheduleValueAt): each entry holds from its time to the next.
public struct IcrSchedule: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// "HH:MM" in `time_zone`.
        public let from: String
        public let gramsPerUnit: Double

        public init(from: String, gramsPerUnit: Double) {
            self.from = from
            self.gramsPerUnit = gramsPerUnit
        }

        // The server sends ["09:30", 8.3].
        public init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            from = try container.decode(String.self)
            gramsPerUnit = try container.decode(Double.self)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.unkeyedContainer()
            try container.encode(from)
            try container.encode(gramsPerUnit)
        }

        var minutes: Int {
            let parts = from.split(separator: ":").map { Int($0) ?? 0 }
            return (parts.first ?? 0) * 60 + (parts.count > 1 ? parts[1] : 0)
        }
    }

    public let time_zone: String
    public let entries: [Entry]

    public init(time_zone: String, entries: [Entry]) {
        self.time_zone = time_zone
        self.entries = entries
    }

    /// The ICR at `date` (the server's rule: the last entry at or before the minute of the day, else the latest entry);
    /// nil without entries or with a zone this phone does not know.
    public func gramsPerUnit(at date: Date) -> Double? {
        guard !entries.isEmpty, let zone = TimeZone(identifier: time_zone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let sorted = entries.sorted { $0.minutes < $1.minutes }
        var value = sorted[sorted.count - 1].gramsPerUnit
        for entry in sorted where entry.minutes <= minute { value = entry.gramsPerUnit }
        return value > 0 ? value : nil
    }
}

/// The last ICR schedule (and the pump's step) a check brought, kept on this phone per patient: the Bolus tab counts the
/// dose from it before its first check answers.
public protocol IcrScheduleStoring: AnyObject {
    func load(patientID: String) -> IcrScheduleStore.Saved?
    func save(_ saved: IcrScheduleStore.Saved, patientID: String)
}

public final class IcrScheduleStore: IcrScheduleStoring {
    public struct Saved: Codable, Equatable, Sendable {
        public let schedule: IcrSchedule
        /// The pump's step Trio reports (nil: this phone's setting).
        public let pumpBolusStep: Decimal?
        public let savedAt: Date

        public init(schedule: IcrSchedule, pumpBolusStep: Decimal?, savedAt: Date) {
            self.schedule = schedule
            self.pumpBolusStep = pumpBolusStep
            self.savedAt = savedAt
        }
    }

    public static let shared = IcrScheduleStore(defaults: .standard)
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private func key(_ patientID: String) -> String { "mellis.icrSchedule.\(patientID.lowercased())" }

    public func load(patientID: String) -> Saved? {
        defaults.data(forKey: key(patientID)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    public func save(_ saved: Saved, patientID: String) {
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data, forKey: key(patientID))
    }
}

/// In memory (tests, previews).
public final class InMemoryIcrScheduleStore: IcrScheduleStoring {
    private var saved: [String: IcrScheduleStore.Saved] = [:]
    public init() {}
    public func load(patientID: String) -> IcrScheduleStore.Saved? { saved[patientID.lowercased()] }
    public func save(_ saved: IcrScheduleStore.Saved, patientID: String) { self.saved[patientID.lowercased()] = saved }
}

/// After "Podano" on the Bolus tab: the chart's forecast is from before the bolus until the loop recalculates.
/// 2026-11-24 (owner: "najczęściej nie przelicza po bolusie"): the tab waited for a reading newer than the bolus, which
/// is not the loop's recalculation (a new reading with the pump not answering still showed the line from before) and
/// takes up to 5 min; Trio recalculates right after a bolus, so its computation time ends the wait.
public enum LoopAfterBolus {
    /// The wait ends by itself this long after the bolus.
    public static let window: TimeInterval = 15 * 60
    /// From here the status line says the loop has not sent a new forecast (no loader).
    public static let late: TimeInterval = 6 * 60

    /// Whether the chart still waits for the loop to count the bolus given at `givenAt`.
    public static func waiting(forecast: BolusForecastChart?, givenAt: Date, now: Date) -> Bool {
        guard now.timeIntervalSince(givenAt) < window else { return false }
        guard let forecast, let start = ServerDate.parse(forecast.start) else { return true }
        // No fresh loop forecast (the line follows the CGM trend) or an older server: a newer reading is all there is.
        let computed = forecast.loop_computed_at.flatMap(ServerDate.parse) ?? start
        return computed < givenAt
    }

    /// The wait has gone on past `late`.
    public static func isLate(givenAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(givenAt) > late
    }
}
