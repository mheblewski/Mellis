import XCTest
@testable import GlucoMindCore

/// bolus-short-warnings.v1: the texts and the order agreed in docs/product/bolus-short-warnings-review.md.
final class BolusWarningSheetTests: XCTestCase {
    private typealias Sheet = BolusWarningSheet
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func notice(_ code: String, _ key: String? = nil, _ message: String = "", danger: Bool = true) -> RemoteCommandNotice {
        RemoteCommandNotice(code: code, key: key ?? code, message: message, severity: danger ? "DANGER" : nil)
    }
    private func low(_ level: String = "BELOW_70", _ value: Int = 64) -> RemoteCommandNotice { notice("INSULIN_WHILE_LOW", "INSULIN_WHILE_LOW:\(level):\(value)") }
    private var double: RemoteCommandNotice { notice("UNCONFIRMED_REMOTE_BOLUS", nil, "Zdalny bolus 1,2 j sprzed 8 min nie ma potwierdzenia z Trio i MÓGŁ zostać podany. Podaj kolejny tylko, jeśli wiesz, że tamten nie dotarł.", danger: false) }
    private var same: RemoteCommandNotice { notice("ALREADY_SENT_FOR_MEAL", nil, "8 min temu wysłano z rozmowy 10 g i 1,2 j (Makaron). Jeśli to ten sam posiłek, ta dawka poda insulinę drugi raz.") }
    private var recent: RemoteCommandNotice { notice("RECENT_INSULIN", nil, "W ostatnich 120 min podano 3,8 j (w tym 1 j SMB). Bez aktualnego IOB dawki nie da się sprawdzić.") }
    private var high: RemoteCommandNotice { notice("DOSE_ABOVE_PROPOSALS", nil, "4 j to 2 j więcej niż propozycja.") }
    private func glucose(_ value: Double, _ direction: String? = "FortyFiveDown", _ delta: Double = -8) -> RemoteCommandContextView.Glucose {
        .init(value: value, observed_at: "2026-12-29T14:00:00Z", delta: delta, direction: direction)
    }

    private func sheet(_ insulin: Double = 2.4, _ carbs: Int = 10, _ warnings: [RemoteCommandNotice] = [], calculator: Double? = nil, forecast: Bool = false, loopLow: Bool = true, doseLow: Bool = true, glucose: RemoteCommandContextView.Glucose? = nil, icr: Double? = nil, edit: (inout Sheet.Input) -> Void = { _ in }) -> Sheet? {
        var input = Sheet.Input(insulinU: insulin, carbsG: carbs, warnings: warnings, glucose: glucose, loopLowAt: forecast && loopLow ? at : nil, loopGenitive: "Trio", withDoseIsLow: forecast && doseLow, asksForecast: forecast, calculatorU: calculator, icrU: icr)
        edit(&input)
        return Sheet.make(input, time: { _ in "15:24" })
    }

    /// Non-breaking spaces read as plain ones.
    private func plain(_ text: String?) -> String? { text?.replacingOccurrences(of: "\u{00A0}", with: " ") }
    private func check(_ sheet: Sheet?, _ heading: String, _ line: String?, _ main: String, _ red: String, file: StaticString = #filePath, line at: UInt = #line) {
        XCTAssertEqual(plain(sheet?.heading), heading, file: file, line: at)
        XCTAssertEqual(plain(sheet?.line), line, file: file, line: at)
        XCTAssertEqual(plain(sheet?.main.title), main, file: file, line: at)
        XCTAssertEqual(plain(sheet?.redTitle), red, file: file, line: at)
    }

    func testNothingToAskAbout() {
        XCTAssertNil(sheet())
        XCTAssertNil(sheet(0, 10, [low()], forecast: true), "carbs alone are never asked about")
        XCTAssertNil(sheet(2.4, 10, [notice("RECENT_BOLUS", nil, "Bolus 1,2 j podano 10 min temu.", danger: false)]))
    }

    func testLowGlucose() {
        check(sheet(2.4, 10, [low()], calculator: 0, glucose: glucose(64)), "Glukoza 64 ↘", "Insulina teraz jeszcze ją obniży.", "Najpierw 10 g, insulina później", "Podaj 2,4 j i 10 g mimo 64")
        check(sheet(2.4, 0, [low()], calculator: 0, glucose: glucose(64)), "Glukoza 64 ↘", "Insulina teraz jeszcze ją obniży.", "Wpisz węglowodany", "Podaj 2,4 j mimo 64")
        // Below 54 the red button stays and names the number (owner 2026-12-29).
        check(sheet(2.4, 10, [low("URGENT_LOW", 52)], calculator: 0, glucose: glucose(52)), "Glukoza 52 ↘", "Insulina teraz jeszcze ją obniży.", "Najpierw 10 g, insulina później", "Podaj 2,4 j i 10 g mimo 52")
    }

    func testLowSoonAndAnOldReading() {
        check(sheet(2.4, 10, [low("PREDICTED_LOW", 78)], calculator: 0, glucose: glucose(78)), "Glukoza 78 i spada", "Insulina teraz jeszcze ją obniży.", "Najpierw 10 g, insulina później", "Podaj 2,4 j i 10 g mimo spadku")
        // Not falling: it does not say it is.
        check(sheet(2.4, 0, [low("PREDICTED_LOW", 78)], calculator: 0, glucose: glucose(78, "Flat", 0)), "Glukoza 78, prognoza poniżej 70", "Insulina teraz jeszcze ją obniży.", "Wpisz węglowodany", "Podaj 2,4 j mimo prognozy")
        let old = sheet(2.4, 10, [low("STALE_LOW", 64)], glucose: glucose(64)) { $0.glucoseAgeMinutes = 25 }
        check(old, "Ostatnia glukoza: 64", "Odczyt sprzed 25 min. Insulina teraz jeszcze ją obniży.", "Najpierw 10 g, insulina później", "Podaj 2,4 j i 10 g mimo 64")
    }

    func testForecastBelow70() {
        check(sheet(calculator: 1, forecast: true), "Prognoza poniżej 70", "Także z tym posiłkiem. Kalkulator: 1 j.", "Zmień na 1 j", "Podaj 2,4 j i 10 g")
        check(sheet(calculator: 0, forecast: true), "Prognoza poniżej 70", "Także z tym posiłkiem. Kalkulator: 0 j.", "Najpierw 10 g, insulina później", "Podaj 2,4 j i 10 g")
        check(sheet(calculator: 2.4, forecast: true), "Prognoza poniżej 70", "Także z tym posiłkiem i dawką.", "Wróć", "Podaj 2,4 j i 10 g")
        check(sheet(2.4, 0, calculator: 0, forecast: true), "Prognoza poniżej 70", "Kalkulator: 0 j.", "Nie podawaj teraz", "Podaj 2,4 j")
        check(sheet(2.4, 0, calculator: 1, forecast: true), "Prognoza poniżej 70", "Kalkulator: 1 j.", "Zmień na 1 j", "Podaj 2,4 j")
        // No line with the meal: it does not claim one.
        check(sheet(calculator: 0, forecast: true, doseLow: false), "Prognoza poniżej 70", "Bez posiłku ok. 15:24. Kalkulator: 0 j.", "Najpierw 10 g, insulina później", "Podaj 2,4 j i 10 g")
        // Only the dose takes it down.
        check(sheet(calculator: 1, forecast: true, loopLow: false), "Prognoza poniżej 70", "Przy tej dawce. Kalkulator: 1 j.", "Zmień na 1 j", "Podaj 2,4 j i 10 g")
        check(sheet(2.4, 0, forecast: true), "Prognoza poniżej 70", "Insulina teraz jeszcze ją obniży.", "Wróć", "Podaj 2,4 j")
    }

    func testAHighDoseThatEndsLowIsAboutTheForecast() {
        let both = sheet(4, 10, [high], calculator: 1) { $0.withDoseIsLow = true }
        check(both, "Prognoza poniżej 70", "Przy tej dawce. Kalkulator: 1 j.", "Zmień na 1 j", "Podaj 4 j i 10 g")
        XCTAssertEqual(both?.reasons, [.forecastLow, .doseHigh])
    }

    func testPossibleDoubleBolus() {
        check(sheet(2.4, 10, [double], calculator: 1), "Możliwy podwójny bolus", "1,2 j, 8 min temu. Sprawdź w pompie.", "Wróć, sprawdzę w pompie", "Nie ma go w pompie, podaj 2,4 j i 10 g")
        // With a low the red button names both.
        let both = sheet(2.4, 10, [double, low()], calculator: 0, glucose: glucose(64))
        check(both, "Glukoza 64 ↘", "Poprzedni bolus 1,2 j mógł zostać podany.", "Najpierw 10 g, insulina później", "Nie ma go w pompie, podaj 2,4 j i 10 g mimo 64")
        XCTAssertEqual(both?.confirmsLow, true)
        XCTAssertEqual(both?.confirmsPump, true)
        // The garbled pump answer's own words.
        let garbled = notice("UNCONFIRMED_REMOTE_BOLUS", nil, "Nie wiadomo, czy bolus 1,2 j sprzed 8 min został podany: pompa odpowiedziała niewyraźnie.", danger: false)
        XCTAssertEqual(plain(sheet(2.4, 10, [garbled])?.line), "1,2 j, 8 min temu. Sprawdź w pompie.")
    }

    func testTheOtherReasons() {
        check(sheet(2.4, 10, [same], calculator: 1), "Ten posiłek mógł już być wysłany", "Sprawdź historię bolusów.", "Wróć, sprawdzę historię", "Podaj 2,4 j i 10 g")
        check(sheet(4, 10, [high], calculator: 2), "4 j zamiast 2 j", "Kalkulator proponuje 2 j.", "Zmień na 2 j", "Podaj 4 j i 10 g")
        check(sheet(4, 0, [high], calculator: 0), "4 j zamiast 0 j", "Kalkulator proponuje 0 j.", "Zmień na 0 j", "Podaj 4 j")
        // The calculator could not count: the number is carbs / ICR's and says so.
        check(sheet(4, 20, [high], icr: 2), "4 j zamiast 2 j", "Z przelicznika: 2 j.", "Zmień na 2 j", "Podaj 4 j i 20 g")
        check(sheet(2.4, 10, [recent], calculator: 2.4), "3,8 j w ostatnich 2 godzinach", "Sprawdź, czy to nie ta sama dawka.", "Wróć", "Podaj 2,4 j i 10 g")
        check(sheet(2.4, 10, [notice("NEW_CODE", nil, "Coś nowego.")]), "Ostrzeżenie", "Coś nowego.", "Wróć", "Podaj 2,4 j i 10 g")
    }

    func testASecondReasonTakesTheLineAndTheRestIsBehindWhy() {
        let two = sheet(2.4, 10, [recent], calculator: 1, forecast: true)
        check(two, "Prognoza poniżej 70", "W ostatnich 2 godzinach: 3,8 j.", "Zmień na 1 j", "Podaj 2,4 j i 10 g")
        let meal = sheet(2.4, 10, [same, recent, low()], calculator: 0, glucose: glucose(64))
        XCTAssertEqual(meal?.reasons, [.low, .sameMeal, .recentTotal])
        XCTAssertEqual(meal?.line, "Ten posiłek mógł już być wysłany.")
        XCTAssertEqual(meal?.why.map { plain($0)! }, [
            "8 min temu wysłano z rozmowy 10 g i 1,2 j (Makaron).",
            "Kalkulator proponuje 0 j.",
            "W ostatnich 2 godzinach podano 3,8 j.",
        ])
    }

    func testOnlyAShownReasonIsConfirmedForTheServer() {
        let forecast = sheet(calculator: 1, forecast: true)!
        XCTAssertFalse(forecast.confirmsLow)
        XCTAssertFalse(forecast.confirmsPump)
        XCTAssertEqual(sheet(2.4, 10, [double])?.confirmsLow, false)
    }

    func testANewReasonOrALowerGlucoseIsShownBeforeSending() {
        let shown = sheet(calculator: 1, forecast: true, glucose: glucose(97))!
        XCTAssertTrue(shown.covers(nil))
        XCTAssertTrue(shown.covers(sheet(calculator: 1, forecast: true, glucose: glucose(93))))
        XCTAssertFalse(shown.covers(sheet(calculator: 1, forecast: true, glucose: glucose(92))))
        XCTAssertFalse(shown.covers(sheet(2.4, 10, [low()], calculator: 0, forecast: true, glucose: glucose(97))))
    }

    func testAChangedDoseIsNotAskedAboutAgainUnlessItGotWorse() {
        let first = sheet(2.4, 10, [recent], calculator: 1, forecast: true, glucose: glucose(97))!
        let accepted = BolusAcceptedChange(sheet: first, units: 1, at: at)
        let now = at.addingTimeInterval(20)
        XCTAssertTrue(accepted.silences(sheet(1, 10, calculator: 1, forecast: true, glucose: glucose(97))!, now: now))
        XCTAssertFalse(accepted.silences(sheet(1.2, 10, calculator: 1, forecast: true, glucose: glucose(97))!, now: now), "the dose rose")
        XCTAssertFalse(accepted.silences(sheet(1, 5, calculator: 1, forecast: true, glucose: glucose(97))!, now: now), "other carbs")
        XCTAssertFalse(accepted.silences(sheet(1, 10, calculator: 1, forecast: true, glucose: glucose(90))!, now: now), "glucose fell")
        XCTAssertFalse(accepted.silences(sheet(1, 10, [same], calculator: 1, forecast: true, glucose: glucose(97))!, now: now), "a new reason")
        XCTAssertFalse(accepted.silences(sheet(1, 10, [low()], calculator: 0, glucose: glucose(97))!, now: now), "a low is always asked about")
        XCTAssertFalse(accepted.silences(sheet(1, 10, calculator: 1, forecast: true, glucose: glucose(97))!, now: at.addingTimeInterval(601)))
    }

    func testInTheChatConfirmationItOnlyGoesBackOrGives() {
        XCTAssertEqual(sheet(2.4, 10, [low()], glucose: glucose(64)) { $0.canChangeForm = false }?.main, .back)
        // A retry whose carbs are already in Trio has none to give first.
        XCTAssertEqual(sheet(2.4, 0, [low()], glucose: glucose(64)) { $0.carbsAlreadySent = true }?.main, .noInsulin)
    }

    func testUnitsAreReadInWords() {
        XCTAssertEqual(Sheet.spokenUnits("Podaj 2,4\u{00A0}j i\u{00A0}10\u{00A0}g mimo\u{00A0}64"), "Podaj 2,4 jednostki i\u{00A0}10 gramów mimo\u{00A0}64")
        XCTAssertEqual(Sheet.spokenUnits("Zmień na 1\u{00A0}j"), "Zmień na 1 jednostkę")
        XCTAssertEqual(Sheet.spokenUnits("5 j, 22 g, 8 min temu ok. 15:24"), "5 jednostek, 22 gramy, 8 minut temu około 15:24")
    }

    func testTheRefusalsLineIsShort() {
        func card(_ why: String?) -> BolusNotSent { BolusNotSent(id: UUID(), insulinU: 2, carbsG: 10, why: why, risk: nil, glucoseObservedAt: nil, offersCarbsFirst: false, dataChanged: true) }
        XCTAssertEqual(card("W trakcie wysyłania glukoza wyraźnie spadła z 97 do 90 mg/dL.").shortWhy(newWarning: nil), "Glukoza spadła z 97 do 90.")
        XCTAssertEqual(card("W trakcie wysyłania Trio podało 1,2 j o 11:41.").shortWhy(newWarning: nil), "Trio podało 1,2 j o 11:41.")
        XCTAssertEqual(card("Pojawiło się nowe ostrzeżenie: długi tekst.").shortWhy(newWarning: "Możliwy podwójny bolus"), "Możliwy podwójny bolus.")
        XCTAssertNil(card(nil).shortWhy(newWarning: nil))
    }
}
