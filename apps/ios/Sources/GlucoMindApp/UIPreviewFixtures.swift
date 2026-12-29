#if DEBUG
import Foundation
import GlucoMindCore

/// GLUCOMIND_UI_FIXTURES_DOCS=1: screenshots for the public user documentation. Every fixture answer, live event, the
/// Live Activity fixture and the device-mode debug scenes use fictional names instead of the family's (patient "Zosia",
/// second patient "Kuba", caregivers "Tomek" and "Ania") and drop the "(podgląd)" suffix. Debug builds only.
enum DocsScreenshotNames {
    static let environmentKey = "GLUCOMIND_UI_FIXTURES_DOCS"

    static var isActive: Bool { ProcessInfo.processInfo.environment[environmentKey] == "1" }

    /// Order matters: the fixtures' patient "Ania" becomes "Zosia" before caregiver "Ewa" takes the name "Ania".
    private static let replacements: [(pattern: String, with: String)] = [
        (#"\bAnia \(podgląd\)"#, "Zosia"),
        (#"\bKuba \(podgląd\)"#, "Kuba"),
        (#"\bJanek\b"#, "Zosia"),
        (#"\bPiotr\b"#, "Tomek"),
        (#"\bEwa\b"#, "Ania"),
        // The patient is a girl in the docs: the fixtures' masculine verbs follow.
        (#"\bzjadł\b"#, "zjadła"),
        (#"\bBył godzinę\b"#, "Była godzinę"),
        // The card A chat asks about the patient on screen, not the second one.
        (#"\bKuba je pizzę\b"#, "Zosia je pizzę"),
    ]

    static func apply(_ text: String) -> String {
        guard isActive else { return text }
        return replacements.reduce(text) { text, rule in
            text.replacingOccurrences(of: rule.pattern, with: rule.with, options: .regularExpression)
        }
    }
}

/// Debug-only, network-free API stand-in for visual checks in the simulator. Enabled only with
/// AUTH_MODE=disabled (local debug builds) plus GLUCOMIND_UI_FIXTURES=1 in the launch environment; every request
/// is answered from the fixtures below and nothing leaves the device.
final class UIPreviewFixtureHTTPClient: HTTPClient, @unchecked Sendable {
    static let environmentKey = "GLUCOMIND_UI_FIXTURES"

    private let lock = NSLock()
    private var cancelled = false
    /// Names and pins changed from the history list (PATCH), seeded with one AI name and one pinned conversation.
    private var names: [String: String] = ["conv-long": "Podsumowanie dnia", "conv-error": "Nocne niskie cukry"]
    private var pinnedAt: [String: TimeInterval] = ["conv-error": -3_600]
    /// "Wyłącz tę część" on the burger's split bolus.
    private var burgerPartSkipped = false
    /// Messages sent in "conv-long", "conv-hypo", "conv-meal", "conv-rescue" and the meal chat, by conversation or meal; each gets its answer three
    /// seconds later.
    private var sentMessages: [String: [(content: String, photoIDs: [String], sentAt: Date)]] = [:]
    /// Photos uploaded to a conversation (POST photos), served back by id.
    private var conversationPhotos: [String: Data] = [:]
    /// The dashboard reads so far (GLUCOMIND_UI_FIXTURES_REFRESH).
    private var dashboardReads = 0
    private let now = Date()

    private static let patientID = "11111111-1111-4111-8111-111111111111"
    private static let secondPatientID = "22222222-2222-4222-8222-222222222222"
    private static let predictionSplit = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PREDICTION_SPLIT"]
    private static let twoLoops = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_TWO_LOOPS"]
    /// Pushes need UUIDs (xcrun simctl push in the simulator): these stand for the named conversations below.
    static let pushConversationAliases = [
        "c0000000-0000-4000-8000-000000000001": "conv-hypo",
        "c0000000-0000-4000-8000-000000000002": "conv-rescue",
        "c0000000-0000-4000-8000-000000000003": "conv-long",
        "c0000000-0000-4000-8000-000000000004": "conv-meal",
        "c0000000-0000-4000-8000-000000000005": "conv-plan",
    ]

    // MARK: Answers (stored after 3 s, streamed as live drafts before that)

    static let longAnswer = """
    ## Podsumowanie dnia
    Glikemia była przez większość dnia w zakresie docelowym (**86% czasu** między 70 a 180 mg/dL).

    - Rano: stabilnie, ok. 110 mg/dL.
    - Po obiedzie: wzrost do 182 mg/dL około 14:30, powrót do zakresu po ok. 90 minutach.
    - Wieczorem: łagodny spadek do 78 mg/dL bez hipoglikemii.

    Możliwe, że posiłek o 13:45 zawierał więcej węglowodanów niż wpisane 45 g — brakuje jednak opisu posiłku, więc to tylko hipoteza.

    ```
    TIR 08:00–20:00   86%
    średnia           128 mg/dL
    CV                24%
    ```

    Nie mam danych o aktywności fizycznej, więc jej wpływu nie oceniam.
    """
    static let wbtAnswer = "Glukoza 160 mg/dL, ale od pół godziny powoli spada, a w pętli jest jeszcze 0,8 j IOB. Proponuję 0,5 j zamiast standardowych 0,85 j. Podasz ją kartą poniżej."

    static let hypoAnswer = """
    Spadek zaczął się około 2,5 godziny po posiłku, gdy insulina z bolusa działała już najmocniej. Możliwe, że dawka była trochę za duża względem tego, co zostało zjedzone — to jednak tylko jedno z wyjaśnień.

    - Najniżej: 57 mg/dL, po ok. 35 minutach glikemia wróciła powyżej 70.
    - Zapisano 10 g węglowodanów na podniesienie cukru.
    - Po leczeniu glikemia wzrosła do ok. 150 mg/dL, co może oznaczać trochę za dużo węglowodanów na hipo.

    Jeśli podobny spadek powtórzy się po tym samym posiłku, warto omówić z diabetologiem przelicznik na ten posiłek.
    """
    static let emptyAnswer = "Dziś glikemia była w zakresie przez 86% czasu, bez hipoglikemii."
    static let mealChatReply = "Uwzględniłem sok. Razem wychodzi ok. 84 g węglowodanów, 21 g białka i 24 g tłuszczu."

    /// Open live event streams (live-updates.v1), fed by the scenarios below.
    private var streams: [UUID: AsyncThrowingStream<String, Error>.Continuation] = [:]
    /// Meal edits: description overrides and caregiver content revisions by meal id (both caregivers' saves).
    private var mealDescriptions: [String: String] = [:]
    private var mealRevisions: [String: Int] = [:]
    /// Meals the other caregiver confirmed (values saved) in the scenario below.
    private var mealsConfirmed: Set<String> = []
    /// Meals written about in their chat: "Do posiłku" fixtures report them as described ("Opisz posiłek" goes).
    private var mealsChatted: Set<String> = []
    /// Meals whose chat proposal was accepted ("Zatwierdź"): their values are the proposal's.
    private var mealsAccepted: Set<String> = []
    /// Reminders switched off on a meal's page.
    private var mealRemindersOff: Set<String> = []
    /// "Scal" with GLUCOMIND_UI_FIXTURES_MERGE=simple: the merged-away meals leave the journal, the target grows.
    private var mergedAway: Set<String> = []
    private var mergedInto: [String: (carbs: Double, insulin: Double)] = [:]
    private static var carbsMerge: Bool { ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_MERGE"] == "carbs" }
    private static var simpleMerge: Bool { carbsMerge || ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_MERGE"] == "simple" }
    private var otherCaregiverScheduled = false
    /// The meal change card of "conv-meal" (Zatwierdź / Odrzuć / Cofnij), and the values saved with "Popraw".
    private var mealActionStatus = "PROPOSED"
    /// GLUCOMIND_UI_FIXTURES_CARD_A=1: card A in "conv-meal"; the variant chosen on each card (card-variants.v1).
    private static var cardA: Bool { ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_CARD_A"] != nil }
    /// "Do posiłku: Obiad" was tapped (GLUCOMIND_UI_FIXTURES_ATTACH=planned).
    private var plannedGivenMeal = false
    private var cardAVariants: [String: String] = [:]
    /// rest-later.v1: the rest chosen on a card (nil value: no reminder; no key: the card's own).
    private var restChoices: [String: (String, Int?)?] = [:]
    private var mealActionEdit: [String: Any]?
    private var mealPlanAccepted = false
    private var mealPlanDoseAnswer: String?
    private var mealPlanEatenAnswer: String?
    private var mealPlanRuleRemembered = false
    private var planChatAccepted = false
    private var planPlates: [String: String] = [:]
    private var foodNoteConfirmed = false
    /// "Buraczki" starts remembered, to see a suggestion.
    private var foodNotes = ["Buraczki"]
    /// The rescue carbs logged in "conv-rescue" (POST rescue-carbs), echoed back as the alert's treatment.
    private var rescueTreatment: (grams: Double, givenAt: String, proposalID: String?)?
    /// "Nie podaję" in "conv-rescue" (POST rescue-carbs/decline).
    private var rescueDeclinedAt: String?
    /// "Ostrzeżenia o możliwym hipo" in Settings (PUT notification-settings); off by default, as on the server.
    private var rescueAlertsEnabled = false
    /// "Gotowa odpowiedź" in Settings; on by default, as on the server.
    private var answerReadyPushEnabled = true
    /// "Zbiornik insuliny" in Settings; on by default, as on the server.
    private var reservoirPushEnabled = true
    /// "Powiadomienia o glikemii" in Settings; off by default, as on the server.
    private var glucoseAlertsEnabled = false
    private var batteryPushEnabled = true
    /// "Godziny ciszy" (PUT quiet-hours); off by default, as on the server.
    private var quietHours: [String: Any] = ["enabled": ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_QUIET_ON"] == "1", "start_minute": 1320, "end_minute": 420, "time_zone": "Europe/Warsaw", "low_warnings": true]
    private var sitePushEnabled = true
    /// "Podano" on Teraz in the fixtures.
    private var situationGiven: (grams: Int, at: Date)?
    private var glucoseAlertKindsOff: [String] = []
    private var glucoseAlertLowRepeatMinutes = 15
    private var glucoseAlertRepeatMinutes = 30
    /// "Rok urodzenia" by patient (PUT birth-year); Ania has one, Kuba is asked for it.
    /// GLUCOMIND_UI_FIXTURES_NO_BIRTH_YEAR=1 leaves Ania without one too (the screen that asks for it).
    private var birthYears: [String: Int] = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_NO_BIRTH_YEAR"] == "1" ? [:] : [UIPreviewFixtureHTTPClient.patientID: 2016, UIPreviewFixtureHTTPClient.secondPatientID: 2019]
    /// "Instrukcje dla Mellis" (GET/PUT /v1/me/ai-preferences); starts as a parent without own text.
    private let patterns = UIPreviewPatternsFixture()
    /// GLUCOMIND_UI_FIXTURES_NO_AI_PREFERENCES=1 answers 404, as a server without it (Settings shows no row).
    private var aiPreferences = UserAiPreferences(role: .parent, instructions: "")

    /// GLUCOMIND_UI_FIXTURES_SELF_GRANT=owner | owner-awaiting | member: Zdalny bolus in device mode for a person without
    /// remote bolus yet (an owner who turns it on for themself, a grant waiting for Face ID, a member). Settings build
    /// the device-mode sharing model for it; nothing is signed or sent to a loop.
    static var selfGrantRole: String? { ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SELF_GRANT"] }
    /// off | awaiting | on
    private var selfGrantState = UIPreviewFixtureHTTPClient.selfGrantRole == "owner-awaiting" ? "awaiting" : "off"

    private func selfGrantYou() -> String {
        let owner = Self.selfGrantRole != "member"
        let state = lock.withLock { selfGrantState }
        let grant: String
        switch state {
        case "awaiting": grant = #"{"granted_by":"preview-user","granted_at":"2026-10-30T08:00:00.000Z","confirmed_at":null,"effective":false}"#
        case "on": grant = #"{"granted_by":"preview-user","granted_at":"2026-10-30T08:00:00.000Z","confirmed_at":"2026-10-30T08:00:10.000Z","effective":true}"#
        default: grant = #"{"granted_by":null,"granted_at":null,"confirmed_at":null,"effective":false}"#
        }
        return #"{"user_id":"preview-user","display_name":"Piotr","is_owner":\#(owner),"permissions":{"glucose_alerts":true,"ai_chat_meals":true,"manage_sharing":\#(owner),"remote_commands":\#(state == "on")},"remote_bolus":\#(grant),"is_you":true,"devices":[]}"#
    }

    private func selfGrantPeople() -> String {
        let owner = Self.selfGrantRole != "member"
        return #"{"patient_id":"\#(Self.patientID)","you_are_owner":\#(owner),"people":[\#(selfGrantYou())],"invitations":[]}"#
    }

    func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // A conversation opened from a simulated push uses its UUID alias; its actions answer as the named fixture.
        let path = Self.pushConversationAliases.reduce(request.url?.path ?? "") { path, alias in
            path.replacingOccurrences(of: "/conversations/\(alias.key)/", with: "/conversations/\(alias.value)/")
        }
        let method = request.httpMethod ?? "GET"
        // Sending takes as long as it does on the server, so the pending message stays visible for a moment.
        // GLUCOMIND_UI_FIXTURES_LATENCY_MS=<ms>: every answer that late (a slow server, as over mobile data).
        let latency = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_LATENCY_MS"].flatMap(Int.init) ?? 250
        do {
            try await Task.sleep(for: .milliseconds(method == "POST" && path.hasSuffix("/messages") ? 1_500 : latency))
        } catch {
            // As URLSession: a request whose task is cancelled fails with URLError.cancelled, not CancellationError.
            throw URLError(.cancelled)
        }
        // GLUCOMIND_UI_FIXTURES_SLOW_OPEN=<seconds>: the dashboard and the Bolus form's check answer that late (opening).
        if path.hasSuffix("/remote-commands/preview") || path.hasSuffix("/dashboard"),
           let seconds = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SLOW_OPEN"].flatMap(Double.init) {
            try await Task.sleep(for: .seconds(seconds))
        }
        // GLUCOMIND_UI_FIXTURES_SLOW_PART=<seconds>: a meal's next part answers that late (its loader with the line).
        if path.hasSuffix("/planned-bolus"), let seconds = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SLOW_PART"].flatMap(Double.init) {
            try await Task.sleep(for: .seconds(seconds))
        }
        if Self.predictionSplit == "slow", path == "/v1/patients/\(Self.patientID)/prediction" || path == "/v1/patients/\(Self.patientID)/capabilities" {
            try await Task.sleep(for: .seconds(3))
        }
        if path == "/v1/patients/\(Self.secondPatientID)/capabilities", Self.twoLoops == "slow" {
            try await Task.sleep(for: .seconds(6))
        }
        // GLUCOMIND_UI_FIXTURES_REFRESH=slow or fail (stale-ui.v1): the dashboard's first read answers at once, every
        // later one takes 8 s (the refresh after a return: dimmed glucose and its spinner), 20 s (past the 15 s timeout)
        // or fails ("nie udało się odświeżyć").
        if path.hasSuffix("/dashboard"), let refresh = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_REFRESH"] {
            let read = lock.withLock { () -> Int in
                dashboardReads += 1
                return dashboardReads
            }
            if read > 1 {
                if refresh == "fail" { throw APIClientError.transport("fixture: offline") }
                try await Task.sleep(for: .seconds(refresh == "timeout" ? 20 : 8))
            }
        }
        // GLUCOMIND_UI_FIXTURES_SLOW_PREVIEW=<seconds>: the Bolus form's check with carbs answers that late (its loader);
        // with GLUCOMIND_UI_FIXTURES_SLOW_PREVIEW_ALL=1 also the first one, without carbs (the saved glucose).
        if path.hasSuffix("/remote-commands/preview"), let seconds = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SLOW_PREVIEW"].flatMap(Double.init),
           ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SLOW_PREVIEW_ALL"] == "1"
            || (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "carbs_g" }?.value ?? "0") != "0" {
            try await Task.sleep(for: .seconds(seconds))
        }
        if method == "GET", path.contains("/conversations/") || path.contains("/meal-plan/entries/"), let range = path.range(of: "/photos/") {
            let photo = lock.withLock { conversationPhotos[String(path[range.upperBound...])] }
            let response = HTTPURLResponse(url: request.url!, statusCode: photo == nil ? 404 : 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!
            return (photo ?? Data(), response)
        }
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let (status, body) = path.hasSuffix("/remote-commands/preview")
            ? (200, remoteCommandPreview(query: query))
            : path.hasSuffix("/dashboard/time-in-range")
            ? try await timeInRange(days: query.first { $0.name == "days" }?.value.flatMap(Int.init) ?? 1)
            : route(path: path, method: method, body: request.httpBody)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        return (Data(DocsScreenshotNames.apply(body).utf8), response)
    }

    private func route(path: String, method: String, body: Data?) -> (Int, String) {
        let base = "/v1/patients/\(Self.patientID)"
        if method == "PATCH", path.hasPrefix("\(base)/conversations/") {
            let id = String(path.dropFirst("\(base)/conversations/".count))
            let changes = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            lock.withLock {
                if let title = changes["title"] as? String { names[id] = title }
                if let pinned = changes["pinned"] as? Bool { pinnedAt[id] = pinned ? now.timeIntervalSinceNow : nil }
            }
            return (204, "")
        }
        switch (method, path) {
        case ("GET", "/v1/app-config"):
            // GLUCOMIND_UI_FIXTURES_OLD_APP=1 shows the update banner (minimum build above any real build).
            let minBuild = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_OLD_APP"] == "1" ? 1_000_000 : 0
            // GLUCOMIND_UI_FIXTURES_NEW_RELEASE=1 (or =safety): a newer release than this app and the server ("Jest nowa wersja").
            let newRelease = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_NEW_RELEASE"]
            let release = newRelease.map { #","server":{"version":"1.0.0"},"latest_release":{"version":"99.0.0","notes_url":"https://github.com/mheblewski/Mellis/releases","safety":\#($0 == "safety")}"# } ?? ""
            return (200, #"{"ios":{"min_build":\#(minBuild),"update_message":"Ta wersja aplikacji jest nieaktualna. Zainstaluj nową wersję, żeby korzystać z nowych ekranów (np. hipo)."}\#(release)}"#)
        case ("GET", "/v1/me/patients"):
            // GLUCOMIND_UI_FIXTURES_PATIENTS_ERROR=1 (or =dialog, "Odłącz ten telefon" asked): the server does not
            // answer ("Brak listy pacjentów", 1.0.5).
            if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PATIENTS_ERROR"] != nil {
                return (503, #"{"title":"Service Unavailable","status":503}"#)
            }
            // GLUCOMIND_UI_FIXTURES_LONG_NAME=1 gives the first patient a name too long for the top bar.
            let name = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_LONG_NAME"] == "1" ? "Aleksandra Wiśniewska-Kowalczyk (podgląd)" : "Ania (podgląd)"
            // GLUCOMIND_UI_FIXTURES_ONE_PATIENT=1 leaves only the first patient (no patient list, no chevron).
            let years = lock.withLock { birthYears }
            let year = { (id: String) in years[id].map(String.init) ?? "null" }
            let kuba = Self.secondPatientID
            let other = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_ONE_PATIENT"] == "1" ? "" : #",{"patient_id":"\#(kuba)","display_name":"Kuba (podgląd)","birth_year":\#(year(kuba))}"#
            return (200, #"{"user_id":"preview-user","user_display_name":"Piotr","patients":[{"patient_id":"\#(Self.patientID)","display_name":"\#(name)","birth_year":\#(year(Self.patientID)),"is_owner":true}\#(other)]}"#)
        case ("GET", "/v1/me/diagnostic-report"):
            // GLUCOMIND_UI_FIXTURES_REPORT=not_owner: a caregiver who is not an owner gets the phone's half alone.
            if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_REPORT"] == "not_owner" {
                return (403, #"{"title":"Only an owner gets the server report","status":403,"code":"NOT_AN_OWNER"}"#)
            }
            return (200, #"{"text":"RAPORT SERWERA (2026-11-07T10:00:00.000Z)\n\nSERWER\n  Wersja: 1.0.34 · ostatnia migracja: 109_diagnostic_events\n\nPRZEBIEG\n  2026-11-07T09:50:00.000Z worker warn record_rejected reason=BAD_DATE ×3\n"}"#)
        // "Dawka na kartach" (dose-basis.v1): the calculator until a PUT changes it (the server's default since 2026-11-14).
        case ("GET", "/v1/me/dose-basis"), ("PUT", "/v1/me/dose-basis"):
            if method == "PUT", let chosen = body.flatMap({ try? JSONDecoder().decode(UserDoseBasis.self, from: $0) }) {
                UserDefaults.standard.set(chosen.dose_basis, forKey: "fixtures.doseBasis")
            }
            return (200, #"{"dose_basis":"\#(UserDefaults.standard.string(forKey: "fixtures.doseBasis") ?? "CALCULATOR")"}"#)
        case ("GET", "/v1/me/ai-preferences"), ("PUT", "/v1/me/ai-preferences"):
            if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_NO_AI_PREFERENCES"] == "1" {
                return (404, #"{"title":"Not Found","status":404}"#)
            }
            if method == "PUT" {
                guard let edited = body.flatMap({ try? JSONDecoder().decode(UserAiPreferences.self, from: $0) }), !edited.isInstructionsTooLong else {
                    return (400, #"{"title":"Validation failed","status":400}"#)
                }
                lock.withLock { aiPreferences = UserAiPreferences(role: edited.role, instructions: edited.instructions.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            let stored = lock.withLock { aiPreferences }
            return (200, String(decoding: (try? JSONEncoder().encode(stored)) ?? Data("{}".utf8), as: UTF8.self))
        case ("GET", "\(base)/people") where Self.selfGrantRole != nil:
            return (200, selfGrantPeople())
        case ("PUT", "\(base)/people/preview-user") where Self.selfGrantRole != nil:
            // "Włącz zdalny bolus dla siebie": the owner's own grant, waiting for the Face ID confirmation.
            lock.withLock { selfGrantState = "awaiting" }
            return (200, #"{"member":\#(selfGrantYou())}"#)
        // GLUCOMIND_UI_FIXTURES_PATTERNS=1: Wzorce for an owner on Trio.
        case ("GET", "\(base)/capabilities") where UIPreviewPatternsFixture.isOn:
            return (200, patterns.capabilities(patientID: Self.patientID))
        case (_, _) where UIPreviewPatternsFixture.isOn && path.hasPrefix("\(base)/patterns"):
            return patterns.route(path: path, method: method, body: body, patientID: Self.patientID) ?? (404, #"{"title":"Not Found","status":404}"#)
        // GLUCOMIND_UI_FIXTURES_PREDICTION + _SPLIT=1 or slow: "Prognoza glukozy" on for Ania, off for Kuba, to swipe between them.
        // With slow, her line and her answer come 3 s late, as on a poor connection.
        case ("GET", "\(base)/capabilities") where Self.predictionSplit != nil:
            return (200, #"{"patient_id":"\#(Self.patientID)","remote_commands":{"enabled":true,"reason":"ENABLED"},"prediction_experiment":{"available":true,"enabled":true,"can_change":true}}"#)
        case ("GET", "/v1/patients/\(Self.secondPatientID)/capabilities") where Self.predictionSplit != nil:
            return (200, #"{"patient_id":"\#(Self.secondPatientID)","remote_commands":{"enabled":true,"reason":"ENABLED"}}"#)
        // GLUCOMIND_UI_FIXTURES_TWO_LOOPS=1 or slow: Ania on Trio beside Kuba on Loop, both loops silent, so the carousel
        // shows the row naming each one's own loop; with slow, Kuba's answer comes after 6 s.
        case ("GET", "\(base)/capabilities") where Self.twoLoops != nil:
            return (200, #"{"patient_id":"\#(Self.patientID)","loop_system":{"kind":"TRIO","version":"0.5.1"},"remote_commands":{"enabled":false,"reason":"CAREGIVER_NOT_PERMITTED"}}"#)
        case ("GET", "/v1/patients/\(Self.secondPatientID)/capabilities") where Self.twoLoops != nil:
            return (200, #"{"patient_id":"\#(Self.secondPatientID)","loop_system":{"kind":"LOOP","version":"3.14.11"},"remote_commands":{"enabled":false,"reason":"CAREGIVER_NOT_PERMITTED"}}"#)
        case ("GET", "\(base)/capabilities") where Self.selfGrantRole != nil:
            let enabled = lock.withLock { selfGrantState } == "on"
            return (200, #"{"patient_id":"\#(Self.patientID)","loop_system":{"kind":"TRIO","version":"0.5.1"},"remote_commands":{"enabled":\#(enabled),"reason":"\#(enabled ? "ENABLED" : "CAREGIVER_NOT_PERMITTED")","driver":"TRIO"}}"#)
        case ("GET", "\(base)/capabilities") where ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_LOOP"] == "1":
            // GLUCOMIND_UI_FIXTURES_LOOP=1: a patient on Loop, its commands through Loop's driver (texts name Loop).
            return (200, #"{"patient_id":"\#(Self.patientID)","loop_system":{"kind":"LOOP","version":"3.14.11"},"remote_commands":{"enabled":true,"reason":"ENABLED","driver":"LOOP"}}"#)
        case ("GET", "\(base)/remote-control/loop") where ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_LOOP"] == "1":
            return (200, #"{"patient_id":"\#(Self.patientID)","loop":{"status":"READY","device_token":"\#(String(repeating: "cd", count: 32))","bundle_id":"com.ABCDE12345.loopkit.Loop","team_id":"ABCDE12345","apns_environment":"production","profile_uploaded_at":null,"max_bolus_u":5},"pump_bolus_step":0.05}"#)
        case ("GET", "\(base)/remote-control/trio") where ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_REMOTE"] == "1":
            // Trio's address as a Nightscout profile shows it (made-up token and team), for "Zdalne sterowanie Trio".
            return (200, #"{"patient_id":"\#(Self.patientID)","trio":{"status":"READY","device_token":"\#(String(repeating: "ab", count: 32))","bundle_id":"org.nightscout.ABCDE12345.trio","team_id":"ABCDE12345","apns_environment":"production","profile_uploaded_at":"\#(iso(-20 * 60))","remote_commands":["bolus","meal"],"build_expires_at":null},"pump_bolus_step":0.05}"#)
        case ("GET", "\(base)/prediction") where ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PREDICTION"] != nil:
            return (200, Self.predictionAnswer(patientID: Self.patientID))
        case ("GET", "\(base)/capabilities") where ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_REMOTE"] == "1":
            // GLUCOMIND_UI_FIXTURES_REMOTE=1 shows "Zdalne sterowanie Trio" in Settings (nothing is ever sent from fixtures).
            // GLUCOMIND_UI_FIXTURES_PREDICTION: with "Prognoza glukozy" on.
            // GLUCOMIND_UI_FIXTURES_LOW_COMPARISON=ready|collecting adds the comparison of the two ways of warning under the switch.
            let comparisonKind = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_LOW_COMPARISON"]
            let comparison = comparisonKind == "ready"
                ? #","low_comparison":{"days":21.4,"lows":34,"model":{"lows_warned":21,"alerts_per_day":4.1,"alerts_without_low_per_day":2.3},"rules":{"lows_warned":17,"alerts_per_day":5.2,"alerts_without_low_per_day":3.6},"live_source":"RULES","ready":true}"#
                : comparisonKind == "collecting"
                ? #","low_comparison":{"days":5.2,"lows":8,"model":{"lows_warned":5,"alerts_per_day":4.0,"alerts_without_low_per_day":2.1},"rules":{"lows_warned":4,"alerts_per_day":5.0,"alerts_without_low_per_day":3.3},"live_source":"RULES","ready":false}"#
                : ""
            let prediction = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PREDICTION"] == nil ? "" : #","prediction_line":{"available":true},"prediction_experiment":{"available":true,"enabled":true,"can_change":true\#(comparison)}"#
            return (200, #"{"patient_id":"\#(Self.patientID)","remote_commands":{"enabled":true,"reason":"ENABLED"}\#(prediction)}"#)
        case ("GET", "\(base)/remote-commands") where ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_REMOTE"] == "1":
            // Commands "sent" with GLUCOMIND_UI_FIXTURES_SEND, as Trio answers them (UIPreviewFixtureSender).
            let items = UIPreviewFixtureSender.commands.items(patientID: Self.patientID)
            let encoded = String(decoding: (try? JSONEncoder().encode(items)) ?? Data("[]".utf8), as: UTF8.self)
            return (200, #"{"patient_id":"\#(Self.patientID)","items":\#(encoded)}"#)
        case ("GET", "\(base)/pending-investigation"):
            return (200, #"{"patient_id":"\#(Self.patientID)","pending_investigation":null}"#)
        case ("GET", "\(base)/pending-questions"):
            // No question cards wait for an answer.
            return (200, #"{"patient_id":"\#(Self.patientID)","items":[]}"#)
        case ("GET", "\(base)/conversations"):
            return (200, conversationList())
        case ("POST", "\(base)/conversations"):
            // "Nowa rozmowa" opens the empty conversation (its starter cards).
            return (200, #"{"conversation":\#(emptyConversation())}"#)
        case ("GET", "\(base)/notifications"):
            return (200, notificationHistory())
        case ("GET", "\(base)/dashboard"):
            return (200, dashboard())
        // glucose-first.v1: only the newest reading, the same as the dashboard's, at the fixtures' usual latency (not
        // GLUCOMIND_UI_FIXTURES_SLOW_OPEN's), so a slow dashboard shows the number first.
        case ("GET", "\(base)/dashboard/glucose"):
            return (200, Self.glucoseOnly(patientID: Self.patientID, dashboard: dashboard()))
        // The second patient's dashboard (the carousel shows it beside the first): the yellow variant, or the one
        // GLUCOMIND_UI_FIXTURES_SECOND_DASHBOARD names ("low": below 70 now, "alarm": below 70 with an old reading).
        case ("GET", "/v1/patients/\(Self.secondPatientID)/dashboard"):
            return (200, dashboard(variant: ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SECOND_DASHBOARD"] ?? "warning"))
        case ("GET", "\(base)/meals/journal"):
            return (200, #"{"patient_id":"\#(Self.patientID)","items":[\#(journalItems().joined(separator: ","))],"next_before":null}"#)
        case ("GET", "\(base)/meal-plan"):
            let (snackChanged, plates) = lock.withLock { (planChatAccepted, planPlates) }
            return (200, Self.mealPlanJSON(iso: iso, dose: mealPlanDoseFields(), snackChanged: snackChanged, plates: plates))
        case ("PUT", let path) where path.hasPrefix("\(base)/meal-plan/entries/") && path.hasSuffix("/status"):
            let id = path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            return (200, #"{"patient_id":"\#(Self.patientID)","entry":\#(Self.mealPlanEntryJSON(id: id, kind: "MEAL", title: "Obiad", plannedAt: iso(20 * 60), items: "[]"))}"#)
        case ("GET", "\(base)/meals/journal/days"):
            let offsets: [TimeInterval] = [-10 * 60, -5 * 3_600, -26 * 3_600, -4 * 86_400, -5 * 86_400, -6 * 86_400, -7 * 86_400, -8 * 86_400, -9 * 86_400, -10 * 86_400]
            let starts = offsets.map { offset -> String in "\"" + iso(offset) + "\"" }.joined(separator: ",")
            return (200, #"{"patient_id":"\#(Self.patientID)","starts":[\#(starts)]}"#)
        case ("GET", "\(base)/meals/search"):
            return (200, #"{"patient_id":"\#(Self.patientID)","query":"pizza","items":[\#(journalItem("meal-pizza", title: "Pizza margherita, 2 kawałki", minutesAgo: 300, carbs: 60, insulin: 7.2, source: "CHAT", reminders: "", extra: #","glucose_peak_mgdl":212,"glucose_min_mgdl":118"#))]}"#)
        case ("GET", "\(base)/meals/meal-burger/attach-target"):
            // The joined meal (the dose was moved to it): described, nothing bigger before it.
            return (200, #"{"patient_id":"\#(Self.patientID)","described":true,"target":null}"#)
        case ("GET", let attachPath) where attachPath.hasPrefix("\(base)/meals/meal-bolus") && attachPath.hasSuffix("/attach-target"):
            // "Do posiłku: …" on the given card: GLUCOMIND_UI_FIXTURES_ATTACH=name (the AI's short name), time (a meal
            // without one), none (no bigger meal); unset: name.
            let attach = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_ATTACH"] ?? "name"
            let bolusMeal = String(attachPath.dropFirst("\(base)/meals/".count).dropLast("/attach-target".count))
            let described = lock.withLock { mealsChatted.contains(bolusMeal) }
            let mealName = described ? #""Lody waniliowe""# : "null"
            // =planned: a planned meal near the dose ("Do posiłku: Obiad", "Opisz posiłek" as a link under it).
            if attach == "planned" {
                let named = lock.withLock { plannedGivenMeal }
                return (200, named ? #"{"patient_id":"\#(Self.patientID)","described":true,"meal_name":"Obiad","target":null}"# : #"{"patient_id":"\#(Self.patientID)","described":false,"meal_name":null,"target":null,"planned_meal":{"entry_id":"66666666-6666-4666-8666-666666666661","title":"Obiad"}}"#)
            }
            if attach == "none" || described { return (200, #"{"patient_id":"\#(Self.patientID)","described":\#(described),"meal_name":\#(mealName),"target":null}"#) }
            let name = attach == "time" ? "null" : #""Burger wołowy""#
            // =carbs: the meal has its own carbs, the card asks; =larger: and the dose has more than the meal.
            let carbs = attach == "carbs" ? #","carbs":{"kept_g":32,"added_g":10,"loop_g":20}"# : attach == "larger" ? #","carbs":{"kept_g":8,"added_g":10,"loop_g":null}"# : ""
            return (200, #"{"patient_id":"\#(Self.patientID)","described":\#(described),"target":{"meal_id":"meal-burger","started_at":"\#(iso(-50 * 60))","short_name":\#(name),"carbs_g":36,"insulin_total_u":3.6,"split":false\#(carbs)}}"#)
        case ("DELETE", _) where path.hasPrefix("\(base)/meals/"):
            let mealID = String(path.dropFirst("\(base)/meals/".count))
            _ = lock.withLock { mergedAway.insert(mealID) }
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_id":"\#(mealID)"}"#)
        case ("POST", "\(base)/meals/merge/preview") where Self.simpleMerge:
            // GLUCOMIND_UI_FIXTURES_MERGE=simple: the described meal is kept, nothing to ask (the merge animation).
            // =carbs: and the carbs question.
            let ids = mergeIDs(body)
            let carbs = Self.carbsMerge ? #","carbs":{"kept_g":32,"added_g":10,"loop_g":20}"# : ""
            return (200, #"{"patient_id":"\#(Self.patientID)","merge":{"ok":true,"meal_id":"\#(mergeTarget(ids))","content":"KEPT","split":false\#(carbs)}}"#)
        case ("POST", "\(base)/meals/merge") where Self.simpleMerge:
            let ids = mergeIDs(body)
            let target = mergeTarget(ids)
            let all = journalItemValues()
            let carbs = ids.reduce(0) { $0 + (all[$1]?.carbs ?? 0) }
            let insulin = ids.reduce(0) { $0 + (all[$1]?.insulin ?? 0) }
            lock.withLock {
                for id in ids where id != target { mergedAway.insert(id) }
                mergedInto[target] = (carbs, insulin)
            }
            let item = journalItems().first { $0.contains(#""meal_id":"\#(target)""#) } ?? "null"
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_id":"\#(target)","item":\#(item)}"#)
        case ("POST", "\(base)/meals/merge") where mergeIDs(body).contains("meal-bolus") && !Self.simpleMerge:
            // "Do posiłku": the dose's meal joins the other one, and its command is linked to that meal (as the server does).
            let target = mergeIDs(body).first { $0 != "meal-bolus" } ?? Self.burgerMeal
            UIPreviewSimulatedCommands.bolusMealJoinedTo = target
            // As the server: the command row changed (its meal), the phone reads the history again.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                emit("change", ["kind": "remote_command", "id": "joined"])
            }
            let item = journalItem(target, title: "Burger wołowy z frytkami", minutesAgo: 50, carbs: 51, insulin: 5.45, source: "CHAT", reminders: "")
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_id":"\#(target)","item":\#(item)}"#)
        case ("POST", "\(base)/meals/merge/preview"):
            // "Scal": several descriptions (reset asked) and one split meal (keep or a new split asked).
            return (200, #"{"patient_id":"\#(Self.patientID)","merge":{"ok":true,"meal_id":"meal-pizza","content":"RESET","split":true}}"#)
        case ("POST", "\(base)/meals/merge"):
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_id":"meal-pizza","item":\#(journalItem("meal-pizza", title: nil, minutesAgo: 300, carbs: 75, insulin: 8.7, source: "CHAT", reminders: ""))}"#)
        case ("PUT", _) where path.hasPrefix("\(base)/meals/") && path.contains("/reminders/"):
            let id = String(path.split(separator: "/").last ?? "")
            let enabled = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["enabled"] as? Bool ?? true
            lock.withLock { if enabled { mealRemindersOff.remove(id) } else { mealRemindersOff.insert(id) } }
            let mealID = path.components(separatedBy: "/meals/").last?.components(separatedBy: "/").first ?? ""
            let item = journalItems().first { $0.contains(#""meal_id":"\#(mealID)""#) } ?? "null"
            return (200, #"{"patient_id":"\#(Self.patientID)","item":\#(item)}"#)
        case ("GET", "\(base)/meals/meal-bolus/overview"):
            return (200, mealOverview("meal-bolus"))
        case ("GET", "\(base)/meals/meal-pizza/overview"):
            return (200, mealOverview("meal-pizza"))
        case ("GET", "\(base)/meals/\(Self.burgerMeal)/overview"):
            return (200, burgerOverview())
        case ("POST", "\(base)/devices"):
            return (200, "{}")
        default:
            break
        }

        if method == "POST", path.hasPrefix("\(base)/conversations/conv-processing/messages/"), path.hasSuffix("/cancel") {
            lock.withLock { cancelled = true }
            return (200, #"{"result":"CANCELLED","message_id":"msg-processing","conversation":\#(processingConversation())}"#)
        }

        if method == "POST", path.hasPrefix("\(base)/conversations/") || path.hasPrefix("\(base)/meal-plan/entries/"), path.hasSuffix("/photos") {
            let payload = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            guard let data = (payload["data_base64"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
                return (400, #"{"title":"Validation failed","status":400}"#)
            }
            let photoID = "photo-\(UUID().uuidString.lowercased())"
            lock.withLock { conversationPhotos[photoID] = data }
            return (200, #"{"patient_id":"\#(Self.patientID)","photo_id":"\#(photoID)"}"#)
        }

        // The meal's WBT screen and its conversation (wbt-chat.v1): the pizza's proposal, then a chat that offers less.
        if path.hasPrefix("\(base)/meals/"), path.hasSuffix("/wbt-suggestion") {
            let mealID = String(path.dropFirst("\(base)/meals/".count).dropLast("/wbt-suggestion".count))
            return (200, wbtSuggestion(mealID: mealID))
        }
        if method == "POST", path.hasPrefix("\(base)/meals/"), path.hasSuffix("/wbt-conversation") {
            let mealID = String(path.dropFirst("\(base)/meals/".count).dropLast("/wbt-conversation".count))
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_id":"\#(mealID)","conversation_id":"conv-wbt"}"#)
        }

        for conversationID in ["conv-long", "conv-hypo", "conv-empty", "conv-wbt", "conv-meal", "conv-rescue"] where method == "POST" && path == "\(base)/conversations/\(conversationID)/messages" {
            let index = recordSent(body, in: conversationID)
            let answer = conversationID == "conv-long" ? Self.longAnswer : conversationID == "conv-hypo" ? Self.hypoAnswer : conversationID == "conv-wbt" ? Self.wbtAnswer : conversationID == "conv-meal" ? Self.longAnswer : Self.emptyAnswer
            streamAnswer(thread: "conversation", id: conversationID, replyTo: "sent-\(index)", text: answer, changeKind: "conversation")
            let sent = message("sent-\(index)", role: "USER", type: "USER_MESSAGE", content: sentContent(body), secondsAgo: 0, extra: sentMessageExtra(photoIDs: sentPhotoIDs(body)))
            let conversation = conversationID == "conv-long" ? longAnswerConversation() : conversationID == "conv-hypo" ? hypoConversation() : conversationID == "conv-wbt" ? wbtConversation() : conversationID == "conv-meal" ? mealChangeConversation() : conversationID == "conv-rescue" ? rescueConversation() : emptyConversation()
            return (200, #"{"message":\#(sent),"conversation":\#(conversation),"decision":"DIRECT_RESPONSE"}"#)
        }

        // GLUCOMIND_UI_FIXTURES_PLAN_CARD=falling|normal: the planned meal's card A (falling: fast carbs first, the meal's
        // dose when glucose stops falling); unset: no card, the page shows the preview's dose as before.
        if method == "POST", path.hasPrefix("\(base)/meal-plan/entries/"), path.hasSuffix("/given-meal") {
            lock.withLock { plannedGivenMeal = true }
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_name":"Obiad"}"#)
        }

        if method == "POST", path.hasPrefix("\(base)/meal-plan/entries/"), path.contains("/bolus-card") {
            guard let mode = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PLAN_CARD"] else { return (404, #"{"message":"Not found"}"#) }
            if path.hasSuffix("/variant") {
                let kind = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["kind"] as? String ?? ""
                lock.withLock { cardAVariants[mode == "falling" ? "bp-falling" : "bp-pizza"] = kind == "RECOMMENDED" ? nil : kind }
            }
            let card = mode == "falling" ? fallingCardA() : pizzaCardA()
            let fast = mode == "falling" && lock.withLock({ cardAVariants["bp-falling"] }) == nil
                ? card.replacingOccurrences(of: #""variants":"#, with: #""fast_carbs_first":{"carbs_g":10,"level":"PREDICTED_LOW","glucose_mgdl":83,"minutes_to_low":20},"variants":"#)
                : card
            return (200, #"{"proposal":\#(withRestOffer(fast, proposalID: "bp-falling").replacingOccurrences(of: "Makaron z sosem", with: "Obiad"))}"#)
        }

        // One way to change any card (owner 2026-11-10): /bolus-cards/{id}/change, a variant or the rest's reminder.
        if method == "POST", path.hasPrefix("\(base)/bolus-cards/"), path.hasSuffix("/change") {
            let parts = path.split(separator: "/")
            let proposalID = parts.count >= 2 ? String(parts[parts.count - 2]) : ""
            let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let kind = json?["kind"] as? String ?? ""
            let falling = proposalID.hasPrefix("bp-falling")
            if kind == "REST_LATER" {
                let rest = json?["rest"] as? [String: Any]
                lock.withLock { restChoices[proposalID] = rest.map { ($0["trigger"] as? String ?? "", $0["minutes"] as? Int) } }
            } else {
                lock.withLock { cardAVariants[proposalID] = kind == "RECOMMENDED" ? nil : kind }
            }
            return (200, #"{"proposal":\#(withRestOffer(falling ? fallingCardA() : pizzaCardA(), proposalID: proposalID))}"#)
        }

        if method == "POST", path.hasPrefix("\(base)/conversations/"), path.contains("/bolus-proposals/"), path.hasSuffix("/variant") {
            let parts = path.split(separator: "/")
            let proposalID = parts.count >= 2 ? String(parts[parts.count - 2]) : ""
            let kind = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["kind"] as? String ?? ""
            lock.withLock { cardAVariants[proposalID] = kind == "RECOMMENDED" ? nil : kind }
            return (200, #"{"proposal":\#(proposalID.hasPrefix("bp-falling") ? fallingCardA() : pizzaCardA())}"#)
        }

        if method == "POST", path.hasPrefix("\(base)/meals/"), path.hasSuffix("/accept"), path.contains("/chat/") {
            let mealID = String(path.dropFirst("\(base)/meals/".count).split(separator: "/").first ?? "")
            lock.withLock {
                _ = mealsAccepted.insert(mealID)
                mealRevisions[mealID] = (mealRevisions[mealID] ?? 1) + 1
            }
            return (200, mealChat(mealID: mealID))
        }

        if path.hasPrefix("\(base)/meals/"), path.hasSuffix("/chat") {
            if method == "POST" {
                let index = recordSent(body, in: "meal-chat")
                let mealID = String(path.dropFirst("\(base)/meals/".count).dropLast("/chat".count))
                lock.withLock { _ = mealsChatted.insert(mealID) }
                streamAnswer(thread: "meal_chat", id: mealID, replyTo: "mc-sent-\(index)", text: Self.mealChatReply, changeKind: "meal_chat")
            }
            return (200, mealChat(mealID: String(path.dropFirst("\(base)/meals/".count).dropLast("/chat".count))))
        }

        if path.hasPrefix("\(base)/meals/"), (method == "PUT" && path.hasSuffix("/description")) || (method == "POST" && path.hasSuffix("/correct")) {
            let mealID = String(path.dropFirst("\(base)/meals/".count).split(separator: "/").first ?? "")
            let input = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let current = lock.withLock { mealRevisions[mealID] ?? 1 }
            if let expected = input["expected_revision"] as? Int, expected != current {
                return (409, #"{"type":"https://mellis.invalid/problems/stale_write","title":"MEAL_CHANGED","status":409,"code":"STALE_WRITE"}"#)
            }
            lock.withLock {
                if let description = input["description"] as? String { mealDescriptions[mealID] = description }
                mealRevisions[mealID] = current + 1
            }
            return (200, #"{"patient_id":"\#(Self.patientID)","meal":\#(currentMealJSON(mealID))}"#)
        }

        if method == "GET", path.hasPrefix("\(base)/conversations/") {
            let requested = String(path.dropFirst("\(base)/conversations/".count))
            switch Self.pushConversationAliases[requested] ?? requested {
            case "conv-long": return (200, longAnswerConversation())
            case "conv-processing": return (200, processingConversation())
            case "conv-failed": return (200, failedConversation())
            case "conv-empty": return (200, emptyConversation())
            case "conv-hypo": return (200, hypoConversation())
            case "conv-wbt": return (200, wbtConversation())
            case "conv-meal": return (200, mealChangeConversation())
            case "conv-rescue": return (200, rescueConversation())
            case "conv-plan": return (200, mealPlanConversation())
            // GLUCOMIND_UI_FIXTURES_CONVERSATION=conv-therapy | conv-therapy-at | conv-therapy-states: the therapy settings cards.
            // "conv-therapy-at:2": only that board, so it is in view without scrolling.
            case let id where id.hasPrefix("conv-therapy"): return (200, therapySettingsConversation(id: id))
            case "conv-error": return (503, #"{"title":"Service Unavailable","status":503}"#)
            default: return (404, #"{"title":"Not Found","status":404}"#)
            }
        }

        if path == "\(base)/notes", method == "GET" { return (200, patientNotesJSON()) }
        // The planned meal's chat: "Podwieczorek" answers each message after 3 s with a change of the kisiel.
        if path.hasPrefix("\(base)/meal-plan/entries/"), path.contains("/chat") {
            let entryID = String(path.dropFirst("\(base)/meal-plan/entries/".count).split(separator: "/").first ?? "")
            if method == "POST", path.hasSuffix("/accept") {
                lock.withLock { planChatAccepted = true; planPlates[entryID] = "{}" }
            } else if method == "POST", path.hasSuffix("/chat") {
                _ = recordSent(body, in: "plan-chat")
            }
            return (200, planChat(entryID: entryID))
        }
        if method == "PUT", path.hasPrefix("\(base)/meal-plan/entries/"), path.hasSuffix("/plate") {
            let entryID = String(path.dropFirst("\(base)/meal-plan/entries/".count).split(separator: "/").first ?? "")
            let plate = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["plate"]
            let raw = plate.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
            lock.withLock { planPlates[entryID] = raw }
            return (200, #"{"patient_id":"\#(Self.patientID)","entry":\#(planEntryJSON(entryID))}"#)
        }
        if path.hasPrefix("\(base)/notes/"), path.hasSuffix("/confirm"), method == "POST" {
            lock.withLock { foodNoteConfirmed = true }
            return (200, patientNotesJSON())
        }
        if path == "\(base)/meal-plan/pause" || path == "\(base)/meal-plan/resume", method == "POST" {
            return (200, #"{"patient_id":"\#(Self.patientID)","paused":3,"resumed":3}"#)
        }
        if method == "PUT", path.hasPrefix("\(base)/meal-plan/entries/"), path.hasSuffix("/time") {
            let input = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let at = input["planned_at"] as? String ?? iso(20 * 60)
            return (200, #"{"patient_id":"\#(Self.patientID)","entry":\#(Self.mealPlanEntryJSON(id: "66666666-6666-4666-8666-666666666661", kind: "MEAL", title: "Obiad", plannedAt: at, items: #"[{"name":"Zupa ogórkowa","carbs_g":12,"protein_g":null,"fat_g":null}]"#))}"#)
        }
        if path == "\(base)/notes/food", method == "POST" {
            let input = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if let name = input["food_name"] as? String { lock.withLock { foodNotes.append(name) } }
            return (200, patientNotesJSON())
        }
        if path.hasPrefix("\(base)/notes/"), method == "DELETE" {
            lock.withLock {
                if path.hasSuffix("777777777771") { mealPlanRuleRemembered = false } else { foodNotes.removeAll() }
            }
            return (200, patientNotesJSON())
        }
        if method == "PUT", path.hasPrefix("\(base)/meal-plan/entries/"), path.hasSuffix("/dose-answer") || path.hasSuffix("/eaten-answer") {
            let input = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let answer = input["answer"] as? String
            lock.withLock {
                if path.hasSuffix("/dose-answer") { mealPlanDoseAnswer = answer } else { mealPlanEatenAnswer = answer }
            }
            let lunch = #"[{"name":"Zupa ogórkowa","carbs_g":12,"protein_g":null,"fat_g":null}]"#
            return (200, #"{"patient_id":"\#(Self.patientID)","entry":\#(Self.mealPlanEntryJSON(id: "66666666-6666-4666-8666-666666666661", kind: "MEAL", title: "Obiad", plannedAt: iso(20 * 60), items: lunch, dose: mealPlanDoseFields()))}"#)
        }
        if method == "POST", path.hasPrefix("\(base)/conversations/conv-plan/meal-plan-proposals/"), path.hasSuffix("/remember") {
            lock.withLock { mealPlanRuleRemembered = true }
            return (200, #"{"proposal":\#(mealPlanCard())}"#)
        }
        if method == "POST", path.hasPrefix("\(base)/conversations/conv-plan/meal-plan-proposals/") {
            lock.withLock { mealPlanAccepted = true }
            return (200, #"{"proposal":\#(mealPlanCard())}"#)
        }

        if method == "POST", path == "\(base)/conversations/conv-rescue/rescue-carbs/decline" {
            if lock.withLock({ rescueTreatment != nil }) {
                return (409, #"{"type":"https://mellis.invalid/problems/rescue_already_logged","title":"Dosłodzenie już wpisane (Piotr)","status":409,"code":"RESCUE_ALREADY_LOGGED"}"#)
            }
            lock.withLock { if rescueDeclinedAt == nil { rescueDeclinedAt = iso(0) } }
            emit("change", ["kind": "conversation", "id": "conv-rescue"])
            return (200, #"{"rescue_carbs":\#(rescueCarbsBlock())}"#)
        }

        if method == "POST", path == "\(base)/situation-conversations" {
            return (200, #"{"conversation":{"id":"c0000000-0000-4000-8000-000000000003"}}"#)
        }
        if method == "POST", path == "\(base)/rescue-carbs" {
            let input = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let grams = (input["carbs_g"] as? NSNumber)?.intValue ?? 0
            lock.withLock { situationGiven = (grams, Date()) }
            return (200, #"{"status":"LOGGED","event_id":"fixture-given"}"#)
        }
        if method == "DELETE", path == "\(base)/rescue-carbs/fixture-given" {
            lock.withLock { situationGiven = nil }
            return (200, #"{"status":"UNDONE"}"#)
        }
        if method == "POST", path == "\(base)/conversations/conv-rescue/rescue-carbs" {
            let input = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let already = lock.withLock { rescueTreatment != nil }
            if already {
                return (409, #"{"type":"https://mellis.invalid/problems/rescue_already_logged","title":"Dosłodzenie już wpisane (Piotr)","status":409,"code":"RESCUE_ALREADY_LOGGED"}"#)
            }
            guard let grams = (input["carbs_g"] as? NSNumber)?.doubleValue, grams >= 1, grams <= 50 else {
                return (422, #"{"type":"https://mellis.invalid/problems/validation_error","title":"carbs_g","status":422,"code":"VALIDATION_ERROR"}"#)
            }
            lock.withLock { rescueTreatment = (grams, input["given_at"] as? String ?? iso(0), input["proposal_id"] as? String) }
            emit("change", ["kind": "conversation", "id": "conv-rescue"])
            emit("change", ["kind": "meals", "id": NSNull()])
            return (200, #"{"rescue_carbs":\#(rescueCarbsBlock())}"#)
        }

        if method == "PUT", path.hasPrefix("/v1/patients/"), path.hasSuffix("/birth-year"),
           let input = body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }), let year = input["birth_year"] as? Int {
            let patientID = String(path.dropFirst("/v1/patients/".count).dropLast("/birth-year".count))
            lock.withLock { birthYears[patientID] = year }
            return (200, #"{"patient_id":"\#(patientID)","birth_year":\#(year)}"#)
        }

        if path.hasPrefix("\(base)/devices/"), path.hasSuffix("/notification-settings") {
            let deviceID = String(path.dropFirst("\(base)/devices/".count).dropLast("/notification-settings".count))
            if method == "PUT", let input = body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
                lock.withLock {
                    if let enabled = input["rescue_carb_alerts_enabled"] as? Bool { rescueAlertsEnabled = enabled }
                    if let enabled = input["answer_ready_push_enabled"] as? Bool { answerReadyPushEnabled = enabled }
                    if let enabled = input["reservoir_push_enabled"] as? Bool { reservoirPushEnabled = enabled }
                    if let enabled = input["glucose_alerts_enabled"] as? Bool { glucoseAlertsEnabled = enabled }
                    if let enabled = input["battery_push_enabled"] as? Bool { batteryPushEnabled = enabled }
                    if let enabled = input["site_push_enabled"] as? Bool { sitePushEnabled = enabled }
                    if let kinds = input["glucose_alert_kinds_off"] as? [String] { glucoseAlertKindsOff = kinds }
                    if let minutes = input["glucose_alert_low_repeat_minutes"] as? Int { glucoseAlertLowRepeatMinutes = minutes }
                    if let minutes = input["glucose_alert_repeat_minutes"] as? Int { glucoseAlertRepeatMinutes = minutes }
                }
            }
            let (alerts, answerReady, reservoir, glucose, kindsOff, lowRepeat, repeatMinutes, battery, site) = lock.withLock {
                (rescueAlertsEnabled, answerReadyPushEnabled, reservoirPushEnabled, glucoseAlertsEnabled, glucoseAlertKindsOff, glucoseAlertLowRepeatMinutes, glucoseAlertRepeatMinutes, batteryPushEnabled, sitePushEnabled)
            }
            let kindsJSON = "[" + kindsOff.map { "\"\($0)\"" }.joined(separator: ",") + "]"
            return (200, #"{"device_id":"\#(deviceID)","rescue_carb_alerts_enabled":\#(alerts),"answer_ready_push_enabled":\#(answerReady),"meal_plan_push_enabled":true,"reservoir_push_enabled":\#(reservoir),"battery_push_enabled":\#(battery),"site_push_enabled":\#(site),"glucose_alerts_enabled":\#(glucose),"glucose_alert_kinds_off":\#(kindsJSON),"glucose_alert_low_repeat_minutes":\#(lowRepeat),"glucose_alert_repeat_minutes":\#(repeatMinutes)}"#)
        }

        if path.hasPrefix("\(base)/devices/"), path.hasSuffix("/quiet-hours") {
            if method == "PUT", let input = body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) {
                lock.withLock {
                    for key in ["enabled", "low_warnings", "time_zone"] { if let value = input[key] { quietHours[key] = value } }
                    if let start = input["start"] as? Int { quietHours["start_minute"] = start }
                    if let end = input["end"] as? Int { quietHours["end_minute"] = end }
                }
            }
            let current = lock.withLock { quietHours }
            let data = (try? JSONSerialization.data(withJSONObject: current)) ?? Data("{}".utf8)
            return (200, String(decoding: data, as: UTF8.self))
        }

        if method == "POST", path.hasPrefix("\(base)/conversations/conv-meal/meal-actions/meal-action-1/") {
            let verb = path.split(separator: "/").last.map(String.init) ?? ""
            let edited = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["edited"] as? [String: Any]
            lock.withLock {
                switch (verb, mealActionStatus) {
                case ("apply", "PROPOSED"):
                    mealActionStatus = "APPLIED"
                    mealActionEdit = edited
                case ("reject", "PROPOSED"):
                    mealActionStatus = "REJECTED"
                case ("undo", "APPLIED"):
                    mealActionStatus = "UNDONE"
                default:
                    break
                }
            }
            return (200, #"{"patient_id":"\#(Self.patientID)","meal_action":\#(mealActionCard())}"#)
        }

        // A meal notification opens the meal first (GET), then its page.
        if method == "GET", [Self.pizzaMeal, Self.lunchMeal].contains(where: { path == "\(base)/meals/\($0)" }) {
            return (200, #"{"patient_id":"\#(Self.patientID)","meal":\#(currentMealJSON(String(path.dropFirst("\(base)/meals/".count))))}"#)
        }
        if method == "GET", path == "\(base)/meals/\(Self.burgerMeal)" {
            return (200, #"{"patient_id":"\#(Self.patientID)","meal":\#(burgerMealJSON())}"#)
        }

        if path == "\(base)/meals/\(Self.burgerMeal)/planned-bolus" {
            return (200, burgerPlannedBolus())
        }
        if method == "POST", path == "\(base)/meals/\(Self.burgerMeal)/planned-bolus/skip" {
            lock.withLock { burgerPartSkipped = true }
            return (200, burgerPlannedBolus())
        }
        if method == "POST", path.hasSuffix("/messages") {
            return (503, #"{"title":"Service Unavailable","status":503}"#)
        }

        return (404, #"{"title":"Not Found","status":404}"#)
    }

    /// GLUCOMIND_UI_FIXTURES_SITUATION=<state>: Teraz in that state.
    private var situationFixture: SituationFixture? {
        guard var base = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SITUATION"].flatMap({ SituationFixture.table[$0] }) else { return nil }
        // GLUCOMIND_UI_FIXTURES_READING_AGE=<minutes>: how old the reading is, to see a very old one.
        if let age = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_READING_AGE"].flatMap(Double.init) { base.ageMinutes = age }
        guard let given = lock.withLock({ situationGiven }) else { return base }
        return SituationFixture.afterGiven(grams: given.grams, secondsAgo: Date().timeIntervalSince(given.at), base: base)
    }

    // MARK: - Fixtures

    /// GLUCOMIND_UI_FIXTURES_STALE_ALERT=<minutes>: the rescue alert's conversation ("conv-rescue") happened that long
    /// ago (stale-alerts.v1: its badge and the buttons it turns off).
    private var rescueShift: TimeInterval {
        (ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_STALE_ALERT"].flatMap(Double.init) ?? 0) * 60
    }

    private func rescueISO(_ offsetSeconds: TimeInterval) -> String {
        iso(offsetSeconds - rescueShift)
    }

    private func iso(_ offsetSeconds: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(offsetSeconds))
    }

    private func conversationList() -> String {
        let (isCancelled, names, pinnedAt) = lock.withLock { (cancelled, self.names, self.pinnedAt) }
        func item(_ id: String, minutesAgo: Double, status: String, title: String? = nil, origin: String = "USER", type: String = "USER_INITIATED", trigger: String = "null") -> String {
            let titleJSON = title.map { #""\#($0)""# } ?? "null"
            let nameJSON = names[id].map { #""\#($0)""# } ?? "null"
            let pinnedJSON = pinnedAt[id].map { #""\#(iso($0))""# } ?? "null"
            return #"{"id":"\#(id)","title":\#(nameJSON),"pinned_at":\#(pinnedJSON),"title_preview":\#(titleJSON),"patient_id":"\#(Self.patientID)","episode_id":null,"trigger_id":null,"origin":"\#(origin)","trigger_type":\#(trigger),"thread_state_version":"conv-v1","awaiting_user_answer":false,"conversation_type":"\#(type)","workflow_status":"ACTIVE","analysis_id":null,"recommendation_id":null,"created_at":"\#(iso(-minutesAgo * 60))","updated_at":"\#(iso(-minutesAgo * 60 + 30))","activity_status":"\#(status)","activity_checked_at":"\#(iso(0))"}"#
        }
        let items = [
            item("conv-long", minutesAgo: 2, status: "COMPLETED", title: "Jak minął dzisiejszy dzień?"),
            item("conv-processing", minutesAgo: 5, status: isCancelled ? "CANCELLED" : "PROCESSING", title: "Dlaczego po obiedzie cukier tak wzrósł?"),
            item("conv-failed", minutesAgo: 40, status: "FAILED", title: "Porównaj ten tydzień z poprzednim."),
            item("conv-meal", minutesAgo: 1, status: "COMPLETED", title: "Zamiast zupy zjadł naleśniki"),
            item("conv-rescue", minutesAgo: 0.5 + rescueShift / 60, status: "COMPLETED", title: "Możliwe niedocukrzenie", origin: "SYSTEM", type: "TRIGGER_INITIATED", trigger: #""RESCUE_CARBS""#),
            item("conv-hypo", minutesAgo: 180, status: "NONE", title: "Hipo", origin: "SYSTEM", type: "TRIGGER_INITIATED", trigger: #""HYPO_DETECTED""#),
            item("conv-empty", minutesAgo: 60 * 26, status: "EMPTY"),
            item("conv-error", minutesAgo: 60 * 72, status: "COMPLETED", title: "Czy w nocy były niskie cukry?"),
        ]
        return #"{"patient_id":"\#(Self.patientID)","items":[\#(items.joined(separator: ","))],"next_cursor":null}"#
    }

    /// The fixture's ICR: 8, or the owner's 7,1 with GLUCOMIND_UI_FIXTURES_DOSE=owner_t4b (dose-calculator.v3's case).
    static var fixtureICR: Double { ["owner_t4b", "owner_range"].contains(ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_DOSE"] ?? "") ? 7.1 : 8 }

    /// The Bolus form's check with its chart (ISF 100, ICR 8, DIA 8 h), for the default dashboard's 124 mg/dL with
    /// 1.85 U IOB and 23 g COB. By default as the server draws it without FORECAST_CALIBRATION (bolus-forecast.v7: only
    /// the loop's line, the dose checked by its full effect); GLUCOMIND_UI_FIXTURES_FORECAST=model draws the line with
    /// the dose (fitted-v1's maths); GLUCOMIND_UI_FIXTURES_FORECAST=flat: the loop's line flat at 111 mg/dL with DIA 6 h
    /// (the owner's 2026-10-30 case: 1 g and 1 j typed). With a dose ≥ one step off carbs / ICR the dashed "z tą dawką"
    /// line (excess-insulin.v1) as the server draws it; carbs with the dose emptied (GLUCOMIND_UI_FIXTURES_INSULIN="")
    /// draw it rising by carbs × ISF / ICR (excess-insulin.v2). GLUCOMIND_UI_FIXTURES_DOSE=owner_low: the owner's
    /// 2026-10-30 marker case (78 ↘ −8, IOB 1,41, the loop's line down to ~50 and staying; 10 g + 0,3 j typed: the dashed
    /// line dips then rises, one red marker at its lowest point). GLUCOMIND_UI_FIXTURES_CURVE=fiasp: Loop's Fiasp
    /// (ultra-rapid, peak 55 min) instead of the default rapid-acting 75 min.
    private func remoteCommandPreview(query: [URLQueryItem]) -> String {
        let value = { (name: String) in query.first { $0.name == name }?.value.flatMap(Double.init) }
        let carbs = Int(value("carbs_g") ?? 0)
        // GLUCOMIND_UI_FIXTURES_DOSE=normal|high_iob|falling: the calculator's scenario (dose-calculator.v1).
        let dose = doseFixture(carbs: carbs)
        let insulin = value("insulin_u") ?? (dose.flatMap { $0.defaultU } ?? ((Double(carbs) / Self.fixtureICR / 0.05).rounded(.down) * 5).rounded() / 100)
        let flat = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_FORECAST"] == "flat"
        let ownerLow = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_DOSE"] == "owner_low"
        // GLUCOMIND_UI_FIXTURES_DOSE=owner_range: the owner's 2026-10-31 case (dose-range.v1): 211 ↗, IOB 1,45 j, 10 g,
        // calculator 1 j, carbs / ICR 1,4 j, the loop's line easing to ~190; the warnings as the server's range rule.
        let ownerRange = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_DOSE"] == "owner_range"
        let fiasp = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_CURVE"] == "fiasp"
        let (isf, icr, dia, peak, start) = (100.0, Self.fixtureICR, flat || ownerLow ? 360.0 : 480.0, fiasp ? 55.0 : 75.0, -3.0 * 60)
        let tau = peak * (1 - peak / dia) / (1 - 2 * peak / dia), a = 2 * tau / dia, s = 1 / (1 - a + (1 + a) * exp(-dia / tau))
        let onBoard = { (t: Double) -> Double in t <= 0 ? 1 : t >= dia ? 0 : 1 - s * (1 - a) * ((t * t / (tau * dia * (1 - a)) - t / tau - 1) * exp(-t / tau) + 1) }
        let mealIn = value("meal_in_minutes") ?? 10
        let absorbed = { (t: Double) -> Double in let eaten = t - mealIn; return eaten <= 0 ? 0 : 1 - (1 + eaten / 40) * exp(-eaten / 40) }
        let minutes = stride(from: 0.0, through: 180, by: 5).map { $0 }
        let (g0, fall) = (dose?.glucose ?? 124, dose?.per5 ?? 0)
        let baseline = ownerRange ? minutes.map { t in Int((211 - 22 * (1 - exp(-t / 60))).rounded()) } : ownerLow ? minutes.map { t in Int((50 + 28 * exp(-t / 17.5)).rounded()) } : flat ? minutes.map { _ in 111 } : minutes.map { t in Int((g0 + 12 * (1 - exp(-t / 60)) - 0.06 * t + (fall < 0 ? fall / 5 * min(t, 40) : 0)).rounded()) }
        let withDose = minutes.enumerated().map { index, t in
            Int((Double(baseline[index]) + 0.7 * Double(carbs) * isf / icr * absorbed(t - 3) - insulin * isf * (1 - onBoard(t - 3))).rounded())
        }
        let band = minutes.map { Int(((ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_FORECAST"] == "model" ? 21.9 : 25.4) * ($0 / 30).squareRoot()).rounded()) }
        let model = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_FORECAST"] == "model"
        let lowLine = model ? withDose : baseline
        let lowIndex = lowLine.indices.first { $0 > 0 && lowLine[$0] < 70 }
        let typed = carbs > 0 || insulin > 0
        let total = typed ? String(max(39, Int((Double(baseline.last ?? 124) + Double(carbs) * isf / icr - insulin * isf).rounded()))) : "null"
        let ints = { (values: [Int]) in "[" + values.map(String.init).joined(separator: ",") + "]" }
        // excess-insulin.v1: the dose above the calculator's carbs / ICR (rounded down to 0,05 j), over the insulin curve.
        let icrDoseU = carbs > 0 ? ((Double(carbs) / icr / 0.05) + 1e-9).rounded(.down) * 5 / 100 : 0
        // v2: carbs with no dose: the whole carbs / ICR, unrounded.
        let excess = insulin == 0 && carbs > 0 ? -Double(carbs) / icr : ((insulin - icrDoseU) * 100).rounded() / 100
        let drawsExcess = !model && (insulin > 0 || carbs > 0) && abs(excess) >= 0.05 - 1e-6
        let withExcess = minutes.enumerated().map { index, t in max(39, Int((Double(baseline[index]) - excess * isf * (1 - onBoard(t - 3))).rounded())) }
        let excessJSON = #","excess_policy":"excess-insulin.v2","excess_insulin_u":\#((excess * 100).rounded() / 100),"excess_step_u":0.05,"with_excess":\#(drawsExcess ? ints(withExcess) : "null"),"with_excess_min":\#(drawsExcess ? String(withExcess.min() ?? 0) : "null"),"insulin_peak_min":\#(Int(peak)),"insulin_curve":"\#(fiasp ? "ultra-rapid" : "rapid-acting")","insulin_curve_source":"\#(fiasp ? "LOOP_INSULIN_TYPE" : "DEFAULT")","insulin_type":\#(fiasp ? #""Fiasp""# : "null"),"insulin_dia_hours":\#(dia / 60)"#
        // GLUCOMIND_UI_FIXTURES_WARNINGS=owner: the owner's 2026-10-30 case (a dose above the calculator while falling):
        // the loop's line below 70, the glucose and its trend, a bolus 10 min ago and the dose above the data.
        let ownerCase = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_WARNINGS"] == "owner" && insulin > 0
        let lowAt = ownerCase ? #""\#(iso(38 * 60))""# : lowIndex.map { #""\#(iso(start + Double($0) * 300))""# } ?? "null"
        let insulinText = RemoteCommandFormat.units(insulin)
        let warnings = ownerCase ? [
            #"{"code":"GLUCOSE_FALLING_OR_LOW","key":"GLUCOSE_FALLING_OR_LOW:fixture","message":"Glukoza 180 mg/dL, zmiana -19 na 5 min."}"#,
            #"{"code":"RECENT_BOLUS","key":"RECENT_BOLUS:fixture","message":"Bolus 1,2 j podano 10 min temu."}"#,
            #"{"code":"DOSE_ABOVE_CALCULATOR","key":"DOSE_ABOVE_CALCULATOR:fixture","severity":"DANGER","message":"\#(insulinText) j to o \#(insulinText) j więcej, niż wychodzi z danych (dawka obniżona na spadek glukozy: 0 j (prognoza ok. 65 mg/dL)). W ostatnich 120 min podano 3,8 j. Większa dawka grozi niedocukrzeniem."}"#,
        ].joined(separator: ",") : ownerRange && insulin > 0 ? Self.ownerRangeWarning(insulin: insulin, lineMin: drawsExcess ? withExcess.min() : nil) : ""
        // GLUCOMIND_UI_FIXTURES_SHEET=low,soon,double,meal,recent: the reasons of the short sheet after the slide.
        let sheetWarnings = insulin > 0 ? Self.sheetWarnings(insulin: insulinText) : []
        let allWarnings = ([warnings] + sheetWarnings).filter { !$0.isEmpty }.joined(separator: ",")
        let forecast = #"{"policy_version":"bolus-forecast.v7","start":"\#(iso(start))","step_minutes":5,"baseline_source":"LOOP","dose_line":"\#(model ? "MODEL" : "LOOP_ONLY")","baseline":\#(ints(baseline)),"with_dose":\#(typed && model ? ints(withDose) : "null"),"total_with_dose":\#(total),"band":\#(ints(band)),"low_at":\#(lowAt),"low_from_dose":\#(model && lowIndex != nil),"carbs_g":\#(carbs),"insulin_u":\#(insulin),"meal_in_minutes":\#(Int(mealIn))\#(excessJSON)}"#
        let glucoseJSON = dose.map { #"{"value":\#(Int($0.glucose)),"observed_at":"\#(iso(start))","delta":\#(Int($0.per5)),"direction":"\#($0.direction)"}"# } ?? #"{"value":\#(flat ? 111 : 124),"observed_at":"\#(iso(start))","delta":\#(flat ? 0 : 1),"direction":"Flat"}"#
        let context = #"{"now":"\#(iso(0))","glucose":\#(glucoseJSON),"lowest_recent_glucose":121,"loop":{"iob_units":\#(dose?.iob ?? 1.85),"cob_grams":\#(dose == nil ? 23 : 0),"observed_at":"\#(iso(-120))"},"last_bolus":null,"bolus_history_known":true,"recent_remote_bolus":null,"icr_g_per_u":\#(Self.fixtureICR),"in_flight_command_id":null}"#
        let icrInsulin = carbs > 0 ? String(((Double(carbs) / Self.fixtureICR / 0.05).rounded(.down) * 5).rounded() / 100) : "null"
        let calculation = dose.map { #","dose_calculation":\#($0.json)"# } ?? ""
        return #"{"carbs_g":\#(carbs),"insulin_u":\#(insulin),"icr_g_per_u":\#(Self.fixtureICR),"icr_insulin_u":\#(icrInsulin),"context":\#(context),"blocks":[],"warnings":[\#(allWarnings)],"bolus_step":0.05,"bolus_step_source":"SETTINGS","forecast":\#(forecast)\#(calculation),"icr_schedule":{"time_zone":"\#(TimeZone.current.identifier)","entries":[["00:00",\#(Self.fixtureICR)]]}}"#
    }

    private static func sheetWarnings(insulin: String) -> [String] {
        let asked = (ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_SHEET"] ?? "").split(separator: ",").map(String.init)
        return asked.compactMap { reason in
            switch reason {
            case "low": return #"{"code":"INSULIN_WHILE_LOW","key":"INSULIN_WHILE_LOW:BELOW_70:64","severity":"DANGER","message":"Glukoza 64 mg/dL: najpierw węglowodany. Insulina teraz (\#(insulin) j) pogłębi niedocukrzenie; podaj ją tylko, jeśli na pewno tego chcesz."}"#
            case "soon": return #"{"code":"INSULIN_WHILE_LOW","key":"INSULIN_WHILE_LOW:PREDICTED_LOW:78","severity":"DANGER","message":"Za chwilę niedocukrzenie: najpierw węglowodany."}"#
            case "double": return #"{"code":"UNCONFIRMED_REMOTE_BOLUS","key":"UNCONFIRMED_REMOTE_BOLUS:fixture","message":"Zdalny bolus 1,2 j sprzed 8 min nie ma potwierdzenia z Trio i MÓGŁ zostać podany. Podaj kolejny tylko, jeśli wiesz, że tamten nie dotarł."}"#
            case "meal": return #"{"code":"ALREADY_SENT_FOR_MEAL","key":"ALREADY_SENT_FOR_MEAL:fixture","severity":"DANGER","message":"8 min temu wysłano z rozmowy 10 g i 1,2 j (Makaron). Jeśli to ten sam posiłek, ta dawka poda insulinę drugi raz."}"#
            case "recent": return #"{"code":"RECENT_INSULIN","key":"RECENT_INSULIN:fixture:3.8","severity":"DANGER","message":"W ostatnich 120 min podano 3,8 j. Bez aktualnego IOB dawki nie da się sprawdzić z insuliną aktywną: sprawdź, czy ta dawka nie powtarza już podanej."}"#
            default: return nil
            }
        }
    }

    /// dose-range.v1 as the server says it for the owner_range fixture: proposals 1 j (calculator) and 1,4 j (carbs /
    /// ICR); above 1,4 j the backstop from 2,4 j, else the dashed line below 100, else nothing.
    private static func ownerRangeWarning(insulin: Double, lineMin: Int?) -> String {
        let high = 1.4
        let extra = ((insulin - high) * 100).rounded() / 100
        guard extra > 1e-6 else { return "" }
        let units = { (value: Double) in RemoteCommandFormat.units(value) }
        let above = "\(units(insulin)) j to \(units(extra)) j więcej niż wyższa z propozycji (przelicznik 1,4 j; kalkulator 1 j)."
        let recent = " W ostatnich 120 min podano 1,3 j (SMB)."
        let lineText = lineMin.map { " Z tą dawką prognoza schodzi do ok. \($0) mg/dL (linia przerywana; zakłada, że pętla nic więcej nie zmieni)." } ?? ""
        if extra >= max(1, 0.5 * high) - 1e-6 || (lineMin == nil && extra >= max(0.5, 0.25 * high) - 1e-6) {
            return #"{"code":"DOSE_ABOVE_PROPOSALS","key":"DOSE_ABOVE_PROPOSALS:\#(insulin):1.4","severity":"DANGER","message":"\#(above)\#(lineText)\#(recent) Większa dawka grozi niedocukrzeniem."}"#
        }
        if let line = lineMin, line < 100 {
            return #"{"code":"DOSE_LINE_LOW","key":"DOSE_LINE_LOW:\#(insulin):1.4","severity":"\#(line < 70 ? "DANGER" : "WARNING")","message":"Po tej dawce ok. \#(line) mg/dL: z tą dawką prognoza schodzi do ok. \#(line) mg/dL (linia przerywana; zakłada, że pętla nic więcej nie zmieni). \#(above)\#(recent) Rozważ mniejszą dawkę."}"#
        }
        return ""
    }

    /// The calculator of the server (dose-calculator.v2) for the fixture's ICR 8 and ISF 100, target 100: normal (IOB
    /// 0,1 j, carbs / ICR stays), high_iob (IOB 1,85 j), falling (98 mg/dL, −9 per 5 min, a drop of 10 g) or high (210
    /// mg/dL rising +4 per 5 min, IOB 0,6 j: the opt-in correction behind ±, at 0 g and on top of a meal).
    private func doseFixture(carbs: Int) -> (glucose: Double, per5: Double, direction: String, iob: Double, defaultU: Double?, json: String)? {
        guard let scenario = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_DOSE"] else { return nil }
        let floor5 = { (units: Double) in max(0, ((units / 0.05) + 1e-6).rounded(.down) * 5 / 100) }
        let comma = { (units: Double) in RemoteCommandFormat.units(units) }
        let (glucose, per5, direction, iob): (Double, Double, String, Double) = scenario == "high_iob" ? (124, 1, "Flat", 1.85) : scenario == "falling" ? (98, -9, "SingleDown", 0.4) : scenario == "owner_low" ? (78, -8, "FortyFiveDown", 1.41) : scenario == "owner_t4b" ? (90, 8, "FortyFiveUp", 1.1) : scenario == "owner_range" ? (211, 4, "FortyFiveUp", 1.45) : scenario == "high" ? (210, 4, "FortyFiveUp", 0.6) : (124, 1, "Flat", 0.1)
        // dose-calculator.v2's higher dose: half of (glucose [+ trend at 0 g] − 100) / 100 − IOB, at most 1 j.
        let higher = { (base: Double, withTrend: Bool) -> String in
            guard scenario == "high" else { return "" }
            let trend = withTrend ? per5 * 3 : 0
            let full = (glucose + trend - 100) / 100 - iob
            let half = 0.5 * max(0, full)
            let extra = floor5(min(1, half))
            let iobText = ", aktywna insulina \(comma(iob))\u{00A0}j"
            let summary = withTrend
                ? "Korekta: +\(comma(extra))\u{00A0}j (połowa wyliczenia: glukoza \(Int(glucose)) i rośnie\(iobText))"
                : "+\(comma(extra))\u{00A0}j korekty do przelicznika (glukoza \(Int(glucose))\(iobText))"
            let trendText = withTrend ? " + \(Int(trend))" : ""
            let correction = "0,5 × ((\(Int(glucose))\(trendText) − 100) / 100 − IOB \(comma(iob)) j) = \(comma((half * 100).rounded() / 100)) j → \(comma(extra)) j"
            let formula = withTrend ? "Korekta: \(correction)" : "\(carbs) g / ICR 8 = \(comma(base)) j; korekta: \(correction); razem \(comma(base + extra)) j"
            return #","higher_u":\#(((base + extra) * 100).rounded() / 100),"higher_reason_code":"\#(withTrend ? "CORRECTION_ONLY" : "MEAL_TOP_UP")","higher_summary":"\#(summary)","higher_formula":"\#(formula)""#
        }
        guard carbs > 0 else {
            return (glucose, per5, direction, iob, nil, #"{"default_u":0,"icr_dose_u":null,"calculator_u":0,"limited_by":"ICR","summary":"","calculated":true\#(higher(0, true))}"#)
        }
        let icrDose = floor5(Double(carbs) / Self.fixtureICR)
        let trend = per5 * 3
        let calculator = floor5(Double(carbs) / Self.fixtureICR + (glucose + trend - 100) / 100 - iob)
        var defaultU = min(icrDose, calculator)
        var limited = calculator < icrDose ? "CALCULATOR" : "ICR"
        let said = trend <= -10 ? " i spada" : ""
        var summary = limited == "ICR"
            ? "Z przelicznika \(comma(icrDose)) j · kalkulator pętli \(comma(calculator)) j (IOB \(comma(iob)) j, glukoza \(Int(glucose))\(said))."
            : "Kalkulator pętli: \(comma(calculator)) j zamiast \(comma(icrDose)) j z przelicznika — IOB \(comma(iob)) j, glukoza \(Int(glucose))\(said)."
        var short = limited == "ICR"
            ? "Z przelicznika"
            : "↓ \(comma(((icrDose - calculator) * 100).rounded() / 100))\u{00A0}j mniej niż z przelicznika (\(comma(icrDose))\u{00A0}j): aktywna insulina"
        if scenario == "falling" {
            let drop = floor5(Double(max(0, carbs - 10)) / 8)
            if drop < defaultU {
                defaultU = drop
                limited = "DROP"
                summary = "Mniej na spadek: \(comma(drop)) j zamiast \(comma(icrDose)) j z przelicznika — prognoza ok. 78 mg/dL (cel 100)."
                short = "↓ \(comma(((icrDose - drop) * 100).rounded() / 100))\u{00A0}j mniej niż z przelicznika (\(comma(icrDose))\u{00A0}j): glukoza spada"
            }
        }
        // dose-calculator.v3 (T4b): the owner's 2026-10-30 case as the server computes it (its own spec): v1 0,3 j,
        // halfway to the dose whose dashed line stays at or above the target: 0,6 j.
        if scenario == "owner_t4b" {
            let summary = "0,6 j zamiast \(comma(icrDose)) j z przelicznika: połowa drogi od kalkulatora pętli (0,3 j — IOB 1,1 j, glukoza 90 i rośnie) do 1 j, przy której prognoza pętli z tą dawką nie schodzi poniżej 90 mg/dL."
            let short = "↓ \(comma(((icrDose - 0.6) * 100).rounded() / 100))\u{00A0}j mniej niż z przelicznika (\(comma(icrDose))\u{00A0}j): IOB i prognoza pętli"
            return (glucose, per5, direction, iob, 0.6, #"{"reason_code":"ACTIVE_INSULIN","default_u":0.6,"icr_dose_u":\#(icrDose),"calculator_u":0.3,"limited_by":"FORECAST","summary":"\#(summary)","short_summary":"\#(short)","formula":"10 g / ICR 7,1 + (90 + 24 − 110) / 120 − IOB 1,1 j = 0,3 j","calculated":true}"#)
        }
        // dose-range.v1: the owner's 2026-10-31 case, the calculator as the server's screenshot showed it.
        if scenario == "owner_range" {
            return (glucose, per5, direction, iob, 1, #"{"reason_code":"ACTIVE_INSULIN","default_u":1,"icr_dose_u":1.4,"calculator_u":1,"limited_by":"CALCULATOR","summary":"Kalkulator pętli: 1 j zamiast 1,4 j z przelicznika — IOB 1,45 j, glukoza 211.","short_summary":"↓ 0,4\#u{00A0}j mniej niż z przelicznika (1,4\#u{00A0}j): aktywna insulina","formula":"10 g / ICR 7,1 + (211 + 11 − 110) / 100 − IOB 1,45 j = 1 j","calculated":true,"reference_u":1}"#)
        }
        let trendText = trend == 0 ? "" : " \(trend > 0 ? "+" : "−") \(Int(abs(trend)))"
        let formula = "\(carbs) g / ICR \(RemoteCommandFormat.units(Self.fixtureICR)) + (\(Int(glucose))\(trendText) − 100) / 100 − IOB \(comma(iob)) j = \(comma(calculator)) j"
        let reason = limited == "DROP" ? #""FALLING""# : limited == "CALCULATOR" ? #""ACTIVE_INSULIN""# : "null"
        let json = #"{"reason_code":\#(reason),"default_u":\#(defaultU),"icr_dose_u":\#(icrDose),"calculator_u":\#(calculator),"limited_by":"\#(limited)","summary":"\#(summary)","short_summary":"\#(short)","formula":"\#(formula)","calculated":true\#(limited == "ICR" ? higher(icrDose, false) : "")}"#
        return (glucose, per5, direction, iob, defaultU, json)
    }

    /// The breakdown's 7 and 14 days, after a second (its loader). GLUCOMIND_UI_FIXTURES_TIR=fail fails them.
    private func timeInRange(days: Int) async throws -> (Int, String) {
        try await Task.sleep(for: .seconds(1))
        if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_TIR"] == "fail" {
            return (503, #"{"title":"Service Unavailable","status":503}"#)
        }
        let (counts, coverage) = days == 14 ? ("[22,61,2510,820,190]", 91) : ("[9,25,1380,420,95]", 64)
        let values = counts.dropFirst().dropLast().split(separator: ",").map { Int($0)! }
        return (200, #"{"patient_id":"\#(Self.patientID)","days":\#(days),"from":"\#(iso(-Double(days) * 86_400))","to":"\#(iso(0))","readings_count":\#(values.reduce(0, +)),"counts":{"very_low":\#(values[0]),"low":\#(values[1]),"in_range":\#(values[2]),"high":\#(values[3]),"very_high":\#(values[4])},"sensor_coverage_percent":\#(coverage)}"#)
    }

    /// The dashboard. GLUCOMIND_UI_FIXTURES_DASHBOARD=warning or alarm shows the yellow or red thresholds.
    private func dashboard(variant: String? = nil) -> String {
        let variant = variant ?? ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_DASHBOARD"] ?? "normal"
        let curve: [Double]
        let (readingAgo, direction, pumpAgo, battery, reservoirDefault, siteHours, sensorHours, tir): (Double, String, Double, Int, Double, Double, Double, (Int, Int, Int))
        switch variant {
        case "warning":
            curve = [112, 131, 168, 196, 209, 198, 175, 152, 136, 128, 125, 130, 136, 131, 121, 115, 119, 132, 156, 179, 192, 196, 200, 203]
            (readingAgo, direction, pumpAgo, battery, reservoirDefault, siteHours, sensorHours, tir) = (12, "FortyFiveUp", 8, 27, 18, 57, 222, (4, 64, 32))
        case "low":
            curve = [180, 221, 258, 262, 231, 190, 156, 140, 136, 142, 150, 149, 141, 133, 131, 137, 150, 181, 220, 241, 226, 185, 141, 106, 81, 66, 60, 58]
            (readingAgo, direction, pumpAgo, battery, reservoirDefault, siteHours, sensorHours, tir) = (2, "SingleDown", 2, 15, 6, 77, 243, (9, 45, 46))
        case "alarm":
            // Ends below 54 (the chart's darker red) with a reading 17 min old (its newest ring grey).
            curve = [180, 221, 258, 262, 231, 190, 156, 140, 136, 142, 150, 149, 141, 133, 131, 137, 150, 181, 220, 241, 226, 185, 141, 106, 81, 66, 58, 51]
            (readingAgo, direction, pumpAgo, battery, reservoirDefault, siteHours, sensorHours, tir) = (17, "DoubleDown", 21, 15, 6, 77, 243, (9, 45, 46))
        case "silent":
            // No reading and no loop for 9.5 h: IOB and COB show "—", TIR stands on about 14 h of readings.
            curve = [150, 171, 176, 168, 151, 137, 130, 127, 124, 121, 122, 124, 123, 122, 124, 125, 123, 122, 122, 110]
            (readingAgo, direction, pumpAgo, battery, reservoirDefault, siteHours, sensorHours, tir) = (570, "Flat", 571, 68, 112, 28, 122, (0, 100, 0))
        default:
            curve = [150, 171, 176, 168, 151, 137, 130, 127, 124, 121, 122, 124, 123, 122, 124, 125, 123, 122, 122, 124]
            (readingAgo, direction, pumpAgo, battery, reservoirDefault, siteHours, sensorHours, tir) = (3, "Flat", 2, 68, 112, 28, 122, (2, 81, 17))
        }
        // A reading every 5 minutes for 24 h, like Nightscout: the curve's points interpolated, with a little CGM noise.
        let latest = -readingAgo * 60
        var readings: [(TimeInterval, Double)] = []
        for step in 0..<288 {
            let position = Double(step) / 287 * Double(curve.count - 1)
            let index = min(Int(position), curve.count - 2)
            let fraction = position - Double(index)
            let value = curve[index] + (curve[index + 1] - curve[index]) * fraction + (step == 287 ? 0 : sin(Double(step) * 1.7) * 2)
            readings.append((latest - Double(287 - step) * 300, value))
        }
        // GLUCOMIND_UI_FIXTURES_GAPS=1: readings missing in the last 3 h: four in a row (25 min, dotted), seven in a row
        // (40 min, a grey band) and one (10 min, dotted).
        if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_GAPS"] == "1" {
            let missing: Set<Int> = [254, 255, 256, 257, 262, 263, 264, 265, 266, 267, 268, 270]
            readings = readings.enumerated().filter { !missing.contains($0.offset) }.map(\.element)
        }
        // GLUCOMIND_UI_FIXTURES_PEAK=1: an example morning, boluses at a peak right under the chart's top
        // (their labels must stay in view), carbs and boluses of those hours only.
        let peak = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PEAK"] == "1"
        if peak {
            let shape: [Double] = [116, 118, 123, 133, 151, 171, 183, 193, 193, 192, 179, 181, 191, 203, 207, 208, 207, 233, 243, 235, 223, 214, 213, 212, 208, 194, 183, 168, 149, 130, 117]
            for index in readings.indices {
                let ago = (latest - readings[index].0) / 60
                if ago <= 150 { readings[index].1 = shape[min(Int(((150 - ago) / 5).rounded()), shape.count - 1)] }
            }
        }
        let last = peak ? 117 : curve.last ?? 120
        let readingsJSON = readings.map { #"{"at":"\#(iso($0.0))","value":\#(Int($0.1.rounded()))}"# }.joined(separator: ",")
        let delta = Int((readings[readings.count - 1].1 - readings[readings.count - 2].1).rounded())
        let glucose = situationFixture?.glucoseJSON(iso: iso) ?? #"{"value":\#(Int(last)),"unit":"mg/dL","direction":"\#(direction)","observed_at":"\#(iso(latest))","delta":\#(delta)}"#
        let tirJSON = #"{"hours":24,"readings_count":288,"low_percent":\#(tir.0),"in_range_percent":\#(tir.1),"high_percent":\#(tir.2)}"#
        // GLUCOMIND_UI_FIXTURES_RESERVOIR=<units>: another reservoir level (55 U lasts ~44 h: "1 dzień i 20 godz.").
        let reservoir = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_RESERVOIR"].flatMap(Double.init) ?? reservoirDefault
        // How long the reservoir lasts at 30 U a day, and its level, as the server computes them (reservoir-level.v1).
        let hoursLeft = (reservoir / (30.0 / 24) * 10).rounded() / 10
        let reservoirLevel = hoursLeft < 8 ? "alarm" : hoursLeft < 24 ? "warning" : "normal"
        let pump = #"{"battery_percent":\#(battery),"reservoir_units":\#(reservoir),"reservoir_full_units":160,"reservoir_hours_left":\#(hoursLeft),"reservoir_level":"\#(reservoirLevel)","last_read_at":"\#(iso(-pumpAgo * 60))"}"#
        let (iob, cob) = variant == "warning" ? (3.4, 41) : variant == "alarm" ? (0.15, 0) : (1.85, 23)
        let loop = #"{"iob_units":\#(iob),"cob_grams":\#(cob),"observed_at":"\#(iso(-(Self.twoLoops == nil ? pumpAgo : 40) * 60))"}"#
        // Insulin of the last 24 h: a meal bolus with SMBs after it every few hours, basal with suspends and highs.
        var boluses: [String] = []
        var smbs: [String] = []
        for (hoursAgo, units) in [(23.0, 5.0), (15.5, 3.0), (9.0, 4.5), (2.6, 3.5)] where !(peak && hoursAgo < 3) {
            boluses.append(#"{"at":"\#(iso(-hoursAgo * 3_600))","units":\#(units)}"#)
            // A correction and a second part shortly after (summed on 12 h and 24 h).
            if hoursAgo == 15.5 || hoursAgo == 9.0 {
                boluses.append(#"{"at":"\#(iso(-(hoursAgo - 0.3) * 3_600))","units":0.6}"#)
                boluses.append(#"{"at":"\#(iso(-(hoursAgo - 0.6) * 3_600))","units":1.2}"#)
            }
            for (step, smb) in [0.4, 0.3, 0.3, 0.2, 0.1].enumerated() {
                smbs.append(#"{"at":"\#(iso(-hoursAgo * 3_600 + Double(step + 1) * 1_500))","units":\#(smb)}"#)
            }
        }
        // A small child's basal: a plan of 0.2–0.3 U/h, the loop above it, under it and at zero.
        var basal: [String] = []
        var basalPlan: [String] = []
        let plans = [0.2, 0.2, 0.25, 0.25, 0.3, 0.3, 0.25, 0.25, 0.2, 0.2, 0.25, 0.25]
        let rates = [0.2, 0.35, 0.0, 0.25, 0.6, 0.15, 0.25, 0.0, 0.0, 0.2, 0.5, 0.1]
        for (index, rate) in rates.enumerated() {
            let from = -24 * 3_600 + Double(index) * 7_200
            basal.append(#"{"start":"\#(iso(from))","end":"\#(iso(from + 7_200))","rate":\#(rate)}"#)
            basalPlan.append(#"{"start":"\#(iso(from))","end":"\#(iso(from + 7_200))","rate":\#(plans[index])}"#)
        }
        // Meals with the boluses and a few grams of rescue carbs an hour ago.
        // GLUCOMIND_UI_FIXTURES_CROWDED=1: small boluses and snacks minutes apart, as a real afternoon (label layout).
        if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_CROWDED"] == "1" {
            for (minutesAgo, units) in [(100.0, 0.6), (96.0, 0.3), (80.0, 0.3), (62.0, 0.3), (58.0, 0.6), (20.0, 1.2)] {
                boluses.append(#"{"at":"\#(iso(-minutesAgo * 60))","units":\#(units)}"#)
            }
        }
        if peak {
            for (minutesAgo, units) in [(138.0, 1.0), (87.0, 1.8), (73.0, 0.6), (61.0, 0.6)] {
                boluses.append(#"{"at":"\#(iso(latest - minutesAgo * 60))","units":\#(units)}"#)
            }
        }
        var crowdedCarbs: [(Double, Int)] = []
        if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_CROWDED"] == "1" {
            crowdedCarbs = [(1.683, 5), (1.617, 3), (1.05, 3), (0.983, 5), (0.317, 10)]
        }
        let baseCarbs: [(Double, Int)] = [(23.0, 60), (15.5, 30), (9.0, 45), (2.6, 35), (1.0, 15)]
        // GLUCOMIND_UI_FIXTURES_GAPS=1 also adds a rescue of 8 g logged only in Mellis 40 min ago (an empty ring).
        let mellisOnlyCarbs = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_GAPS"] == "1"
            ? [#"{"at":"\#(iso(-40 * 60))","grams":8,"mellis_only":true}"#] : []
        let peakCarbs: [(Double, Int)] = peak ? [(138.0, 5), (73.0, 20), (65.0, 5)].map { ((-latest + $0.0 * 60) / 3_600, $0.1) } : []
        let carbs = (baseCarbs.filter { !(peak && $0.0 < 3) } + crowdedCarbs + peakCarbs).map { #"{"at":"\#(iso(-$0.0 * 3_600))","grams":\#($0.1)}"# } + mellisOnlyCarbs
        let insulin = #"{"boluses":[\#(boluses.joined(separator: ","))],"smbs":[\#(smbs.joined(separator: ","))],"basal":[\#(basal.joined(separator: ","))],"basal_plan":[\#(basalPlan.joined(separator: ","))],"basal_now":\#(basalNow),"carbs":[\#(carbs.joined(separator: ","))]}"#
        return #"{"patient_id":"\#(Self.patientID)","generated_at":"\#(iso(0))","glucose":\#(glucose),"readings":[\#(readingsJSON)],"time_in_range":\#(tirJSON),"pump":\#(pump),"loop":\#(loop),"insulin":\#(insulin),"site_changed_at":"\#(iso(-siteHours * 3_600))","sensor_started_at":"\#(iso(-sensorHours * 3_600))"\#(historyImport)\#(situationFixture?.responseField(iso: iso) ?? "")}"#
    }

    /// The basal capsule: the loop's 0.6 U/h as planned; GLUCOMIND_UI_FIXTURES_BASAL=zero|high|override|suspended for
    /// the other states.
    private var basalNow: String {
        let since = iso(-2 * 3_600)
        switch ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_BASAL"] {
        case "zero": return #"{"rate":0,"source":"TEMP","since":"\#(iso(-70 * 60))","plan_rate":0.6,"profile_rate":0.6,"override":null,"smb_last_hour_units":0.6}"#
        case "high": return #"{"rate":1.25,"source":"TEMP","since":"\#(iso(-25 * 60))","plan_rate":0.85,"profile_rate":0.85,"override":null,"smb_last_hour_units":0}"#
        case "override": return #"{"rate":0.48,"source":"TEMP","since":"\#(since)","plan_rate":0.48,"profile_rate":0.6,"override":{"name":"Aktywność","percentage":80},"smb_last_hour_units":0}"#
        case "suspended": return #"{"rate":0,"source":"SUSPENDED","since":"\#(iso(-40 * 60))","plan_rate":0.6,"profile_rate":0.6,"override":null,"smb_last_hour_units":0}"#
        default: return #"{"rate":0.6,"source":"PROFILE","since":"\#(since)","plan_rate":0.6,"profile_rate":0.6,"override":null,"smb_last_hour_units":0}"#
        }
    }

    /// The dashboard's own "glucose", as GET …/dashboard/glucose answers.
    static func glucoseOnly(patientID: String, dashboard: String) -> String {
        let object = (try? JSONSerialization.jsonObject(with: Data(dashboard.utf8))) as? [String: Any]
        let glucose = (object?["glucose"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        return #"{"patient_id":"\#(patientID)","generated_at":"\#(ISO8601DateFormatter().string(from: Date()))","glucose":\#(glucose)}"#
    }

    /// GLUCOMIND_UI_FIXTURES_HISTORY_IMPORT=<percent>: the server is still reading the Nightscout history (1.0.5).
    private var historyImport: String {
        guard let raw = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_HISTORY_IMPORT"], let percent = Int(raw) else { return "" }
        return #","nightscout_history":{"status":"LOADING","progress_percent":\#(percent)}"#
    }

    // MARK: Meals: a meal to describe, a described one and a split bolus.

    /// A plan around now: a meal in 20 minutes, one later today, a movement, and days ahead (meal-plan.v1).
    static func mealPlanEntryJSON(id: String, kind: String, title: String, plannedAt: String, items: String, dose: String = "") -> String {
        #"{"id":"\#(id)","plan_id":"66666666-6666-4666-8666-666666666660","patient_id":"\#(patientID)","kind":"\#(kind)","title":"\#(title)","planned_at":"\#(plannedAt)","items":\#(items),"status":"PLANNED","lead_minutes":20,"reminder_sent_at":null,"missed_sent_at":null\#(dose)}"#
    }

    /// GLUCOMIND_UI_FIXTURES_PLAN_DOSE=1: a bolus near "Obiad", to see "Czy to było do tego posiłku?" and what follows.
    private func mealPlanDoseFields() -> String {
        guard ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PLAN_DOSE"] != nil else { return "" }
        let (dose, eaten) = lock.withLock { (mealPlanDoseAnswer, mealPlanEatenAnswer) }
        return #","given":{"insulin_u":4.2,"at":"\#(iso(-15 * 60))"},"dose_answer":\#(dose.map { "\"\($0)\"" } ?? "null"),"eaten_asked_at":"\#(iso(-60))","eaten_answer":\#(eaten.map { "\"\($0)\"" } ?? "null")"#
    }

    private func patientNotesJSON() -> String {
        let (food, ruleKept) = lock.withLock { (foodNotes, mealPlanRuleRemembered) }
        let rule = ruleKept ? [#"{"id":"77777777-7777-4777-8777-777777777771","kind":"PLAN_RULE","text":"Podwieczorek jest zaraz po zupie, więc to jeden posiłek.","food_name":null,"portion":null,"created_by_name":"Piotr","created_at":"\#(iso(-3600))"}"#] : []
        let notes = food.enumerated().map { index, name in
            #"{"id":"77777777-7777-4777-8777-77777777778\#(index)","kind":"FOOD","text":"Zwykle zostaje na talerzu: \#(name)","food_name":"\#(name)","portion":"NONE","created_by_name":"Piotr","created_at":"\#(iso(-7200))"}"#
        }
        return #"{"patient_id":"\#(Self.patientID)","notes":[\#((rule + notes).joined(separator: ","))]}"#
    }

    static let snackID = "66666666-6666-4666-8666-666666666662"
    static let snackItems = #"[{"name":"Kisiel","carbs_g":22},{"name":"Herbatniki","carbs_g":12}]"#
    static let changedSnackItems = #"[{"name":"Batonik zbożowy 25 g","carbs_g":17,"protein_g":1.5,"fat_g":4},{"name":"Herbatniki","carbs_g":12,"protein_g":null,"fat_g":null}]"#

    static func mealPlanJSON(iso: (TimeInterval) -> String, dose: String = "", snackChanged: Bool = false, plates: [String: String] = [:]) -> String {
        let lunch = #"[{"name":"Zupa ogórkowa","carbs_g":12,"protein_g":3,"fat_g":5},{"name":"Kotlet z kurczaka","carbs_g":12,"protein_g":21,"fat_g":10},{"name":"Ziemniaki","carbs_g":26,"protein_g":4,"fat_g":0},{"name":"Buraczki","carbs_g":7,"protein_g":1,"fat_g":2},{"name":"Kompot","carbs_g":16,"protein_g":0,"fat_g":0}]"#
        let plate = { (id: String) in plates[id].map { #","plate":\#($0)"# } ?? "" }
        let entries = [
            mealPlanEntryJSON(id: "66666666-6666-4666-8666-666666666661", kind: "MEAL", title: "Obiad", plannedAt: iso(20 * 60), items: lunch, dose: dose + plate("66666666-6666-4666-8666-666666666661")),
            mealPlanEntryJSON(id: snackID, kind: "MEAL", title: "Podwieczorek", plannedAt: iso(3 * 3_600), items: snackChanged ? changedSnackItems : snackItems, dose: plate(snackID) + (snackChanged ? #","menu_changed":true"# : "")),
            mealPlanEntryJSON(id: "66666666-6666-4666-8666-666666666663", kind: "MOVEMENT", title: "WF", plannedAt: iso(2.5 * 3_600), items: "[]"),
            mealPlanEntryJSON(id: "66666666-6666-4666-8666-666666666664", kind: "MEAL", title: "Obiad", plannedAt: iso(86_400), items: lunch),
            mealPlanEntryJSON(id: "66666666-6666-4666-8666-666666666665", kind: "MEAL", title: "Śniadanie", plannedAt: iso(2 * 86_400), items: "[]"),
        ].joined(separator: ",")
        return #"{"patient_id":"\#(patientID)","entries":[\#(entries)]}"#
    }

    private static let pizzaMeal = "55555555-5555-4555-8555-555555555551"
    private static let lunchMeal = "55555555-5555-4555-8555-555555555552"
    /// A split bolus: 60% given 50 min ago, the second part due in 40 min, the WBT reminder after it.
    static let burgerMeal = "55555555-5555-4555-8555-555555555553"

    /// rest-later.v1 in fixtures: the falling card (0 j now) offers its rest; the choice made on it comes back.
    private func withRestOffer(_ card: String, proposalID: String) -> String {
        guard proposalID.hasPrefix("bp-falling") else { return card }
        let choice = lock.withLock { restChoices[proposalID] ?? ("GLUCOSE_STOPPED_FALLING", nil) }
        let current = choice.map { trigger, minutes in #"{"trigger":"\#(trigger)","minutes":\#(minutes.map(String.init) ?? "null")}"# } ?? "null"
        return card.replacingOccurrences(of: #""variants":"#, with: #""rest_offer":{"rest_u":2.7,"rest_carbs_g":40,"falling":true,"current":\#(current)},"variants":"#)
    }
    private static let burgerPlan = "77777777-7777-4777-8777-777777777771"

    private func burgerMealJSON() -> String {
        let wbt = #"{"fat_protein_units":5.3,"auto_threshold_met":true,"reminder":{"enabled":true,"source":"AUTO","remind_at":"\#(iso(100 * 60))","status":"SCHEDULED"}}"#
        let macros = #"{"carbs":{"grams":60,"origin":"CAREGIVER"},"protein":{"grams":32,"origin":"CAREGIVER"},"fat":{"grams":44,"origin":"CAREGIVER"}}"#
        return #"{"meal_id":"\#(Self.burgerMeal)","content_revision":1,"status":"CORRECTED","started_at":"\#(iso(-50 * 60))","source_carbs_g":36,"description":"Burger wołowy z frytkami","has_photo":false,"macros":\#(macros),"pending_proposal_id":null,"proposal_in_progress":false,"proposal_failed":false,"trusted":true,"wbt":\#(wbt)}"#
    }

    /// GLUCOMIND_UI_FIXTURES_PART_COMMAND=SENT|SUCCEEDED|NO_REPLY|...: the part's dose on its way, to see its steps.
    private func burgerPartCommand() -> String {
        guard let status = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PART_COMMAND"] else { return "null" }
        return #"{"id":"66666666-6666-4666-8666-666666666670","status":"\#(status)","carbs_g":0,"insulin_u":2.6,"sent_by_me":true,"status_message":null,"meal_record_id":null,"meal_state":"NONE","authorized_at":"\#(iso(-30))","updated_at":"\#(iso(0))"}"#
    }

    private func burgerPlannedBolus() -> String {
        let skipped = lock.withLock { burgerPartSkipped }
        let estimate = #"{"as_of":"\#(iso(0))","icr_g_per_u":8,"insulin_for_carbs_u":3,"loop_extra_u":0.4,"smb_u":0.4,"temp_basal_extra_u":0,"insulin_u":2.6}"#
        let plan = #"{"id":"\#(Self.burgerPlan)","status":"\#(skipped ? "SKIPPED" : "NOTIFIED")","due_at":"\#(iso(40 * 60))","delay_minutes":90,"now_percent":60,"carbs_g":24,"planned_insulin_u":2.4,"first_carbs_g":36,"first_insulin_u":3.6,"resolved_at":\#(skipped ? #""\#(iso(0))""# : "null"),"resolved_by_name":\#(skipped ? #""Piotr""# : "null"),"given_insulin_u":null,"sending":false,"meal_started_at":"\#(iso(-50 * 60))","icr_at_plan":10,"estimate":\#(skipped ? "null" : estimate),"command":\#(burgerPartCommand())}"#
        return #"{"patient_id":"\#(Self.patientID)","meal":\#(burgerMealJSON()),"planned_bolus":\#(plan)}"#
    }

    private func mealJSON(id: String, minutesAgo: Double, description: String?, trusted: Bool) -> String {
        let (override, revision, confirmed, accepted) = lock.withLock { (mealDescriptions[id], mealRevisions[id] ?? 1, mealsConfirmed.contains(id), mealsAccepted.contains(id)) }
        let trusted = trusted || confirmed || accepted
        let macros = accepted
            ? #"{"carbs":{"grams":84.3,"origin":"CAREGIVER"},"protein":{"grams":21.2,"origin":"CAREGIVER"},"fat":{"grams":24.1,"origin":"CAREGIVER"}}"#
            : trusted
            ? #"{"carbs":{"grams":62.3,"origin":"CAREGIVER"},"protein":{"grams":21,"origin":"CAREGIVER"},"fat":{"grams":24,"origin":"CAREGIVER"}}"#
            : #"{"carbs":{"grams":null,"origin":null},"protein":{"grams":null,"origin":null},"fat":{"grams":null,"origin":null}}"#
        let wbt = trusted ? #"{"fat_protein_units":2.6,"auto_threshold_met":true,"reminder":{"enabled":true,"source":"AUTO","remind_at":"\#(iso(-minutesAgo * 60 + 150 * 60))","status":"SENT"}}"# : "null"
        let desc = (override ?? description).map { #""\#($0)""# } ?? "null"
        return #"{"meal_id":"\#(id)","content_revision":\#(revision),"status":"\#(trusted ? "CORRECTED" : "AWAITING_DESCRIPTION")","started_at":"\#(iso(-minutesAgo * 60))","source_carbs_g":50,"description":\#(desc),"has_photo":false,"macros":\#(macros),"pending_proposal_id":null,"proposal_in_progress":false,"proposal_failed":false,"trusted":\#(trusted),"wbt":\#(wbt)}"#
    }

    private func clock(minutesAgo: Double) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: now.addingTimeInterval(-minutesAgo * 60))
    }

    /// The bell: one push of each kind, none read yet on a fresh install (red dot on first launch).
    private func notificationHistory() -> String {
        let meal = "44444444-4444-4444-8444-444444444444"
        func item(_ id: String, type: String, title: String, body: String, minutesAgo: Double, payload: String) -> String {
            #"{"id":"\#(id)","type":"\#(type)","title":"\#(title)","body":"\#(body)","sent_at":"\#(iso(-minutesAgo * 60))","payload":{"type":"\#(type)","patientId":"\#(Self.patientID)",\#(payload)}}"#
        }
        let items = [
            item("n-wbt", type: "wbt_reminder", title: "Przypomnienie o WBT", body: "Pizza o 12:10: czas na insulinę na tłuszcz i białko.", minutesAgo: 4, payload: #""mealId":"\#(Self.pizzaMeal)","routePath":"/patients/\#(Self.patientID)/meals/\#(Self.pizzaMeal)/wbt""#),
            item("n-meal", type: "meal_description", title: "Co było w tym posiłku?", body: "Zapisano nowe węglowodany. Opisz posiłek lub dodaj zdjęcie, a zaproponuję makroskładniki do Twojego zatwierdzenia.", minutesAgo: 150, payload: #""mealId":"\#(meal)","routePath":"/patients/\#(Self.patientID)/meals/\#(meal)""#),
            item("n-rescue", type: "rescue_carbs", title: "Możliwe niedocukrzenie", body: "Ok. \(clock(minutesAgo: -20)) może spaść poniżej 70 · proponuję 4 g", minutesAgo: 1, payload: #""conversationId":"conv-rescue","alertId":"alert-preview","routePath":"/patients/\#(Self.patientID)/conversations/conv-rescue""#),
            item("n-hypo", type: "conversation_question", title: "Hipo o 9:12 · najniżej 57 mg/dL", body: "Opisz, co się działo przed spadkiem i czym go leczono.", minutesAgo: 180, payload: #""conversationId":"conv-hypo","questionId":"hypo_report""#),
            item("n-old", type: "conversation_question", title: "Mellis potrzebuje odpowiedzi", body: "Mam pytanie dotyczące hipo. Twoja odpowiedź pomoże mi lepiej przeanalizować sytuację.", minutesAgo: 60 * 30, payload: #""conversationId":"conv-error","questionId":"q-old""#),
        ]
        return #"{"patient_id":"\#(Self.patientID)","items":[\#(items.joined(separator: ","))]}"#
    }

    private func message(_ id: String, role: String, type: String, content: String, secondsAgo: TimeInterval, extra: String = "") -> String {
        let escaped = content
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return #"{"id":"\#(id)","role":"\#(role)","message_type":"\#(type)","content":"\#(escaped)","created_at":"\#(iso(-secondsAgo))"\#(extra)}"#
    }

    private func conversation(id: String, messages: [String], processing: String = "null", awaiting: Bool = false, pendingQuestion: String = "null", origin: String = "USER", extraFields: String = "") -> String {
        #"{"id":"\#(id)","patient_id":"\#(Self.patientID)","origin":"\#(origin)","awaiting_user_answer":\#(awaiting),"pending_question":\#(pendingQuestion),"messages":[\#(messages.joined(separator: ","))],"processing":\#(processing)\#(extraFields)}"#
    }

    private func sentContent(_ body: Data?) -> String {
        let payload = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return payload["content"] as? String ?? ""
    }

    private func sentPhotoIDs(_ body: Data?) -> [String] {
        let payload = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return payload["photo_ids"] as? [String] ?? []
    }

    /// The fields of a message sent by the caregiver: its author and the photos it carries.
    private func sentMessageExtra(photoIDs: [String]) -> String {
        let photos = photoIDs.map { #""\#($0)""# }.joined(separator: ",")
        return #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr","photo_ids":[\#(photos)]"#
    }

    @discardableResult
    private func recordSent(_ body: Data?, in thread: String) -> Int {
        let content = sentContent(body)
        let photoIDs = sentPhotoIDs(body)
        return lock.withLock {
            sentMessages[thread, default: []].append((content, photoIDs, Date()))
            return sentMessages[thread]!.count - 1
        }
    }

    /// Each sent message, and its answer once three seconds have passed; the processing step while one is pending.
    /// GLUCOMIND_UI_FIXTURES_PENDING_CARDS=<seconds> (cards-after-text.v1): in "conv-meal" the text is finished at 3 s, the
    /// cards' loader stands under it, and the answer with its two options is stored after this many seconds more.
    private static let pendingCardsSeconds: TimeInterval = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PENDING_CARDS"].flatMap(Double.init) ?? 0
    private static let pendingCardOptions = #""answer_options":[{"key":"A","title":"Bolus w dwóch częściach","detail":null,"note":null,"recommended":true},{"key":"B","title":"Cała dawka teraz","detail":null,"note":"⚠️ Większe ryzyko spadku w pierwszej godzinie","recommended":false}]"#

    private func optionCard(_ key: String) -> String {
        "{\"option_key\":\"\(key)\"," + String(splitBolusCard().replacingOccurrences(of: "\"bp-burger\"", with: "\"bp-burger-\(key)\"").dropFirst())
    }

    /// The text is finished and the answer is not stored yet: its cards are coming.
    private func pendingCardsField() -> String {
        guard Self.pendingCardsSeconds > 0, let sentAt = lock.withLock({ sentMessages["conv-meal"]?.last?.sentAt }) else { return "" }
        let age = Date().timeIntervalSince(sentAt)
        return age >= 3 && age < 3 + Self.pendingCardsSeconds ? #","answer_cards_coming":true"# : ""
    }

    private func sentConversationMessages(in conversationID: String, answer: String, extra: String) -> (messages: [String], processing: String) {
        let sent = lock.withLock { sentMessages[conversationID] ?? [] }
        var messages: [String] = []
        var processing = "null"
        for (index, sentMessage) in sent.enumerated() {
            let age = Date().timeIntervalSince(sentMessage.sentAt)
            messages.append(message("sent-\(index)", role: "USER", type: "USER_MESSAGE", content: sentMessage.content, secondsAgo: age, extra: sentMessageExtra(photoIDs: sentMessage.photoIDs)))
            let storedAfter = conversationID == "conv-meal" ? 3 + Self.pendingCardsSeconds : 3
            if age >= storedAfter {
                messages.append(message("sent-answer-\(index)", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: answer, secondsAgo: age - storedAfter, extra: extra))
            } else {
                processing = #"{"status":"PROCESSING","current_step":{"execution_id":"exec-sent","sequence":1,"type":"ANALYZING_REQUEST","status":"STARTED","label":"Analizuję pytanie","tool":null,"detail":null,"time_range":null,"started_at":"\#(iso(-age))","completed_at":null},"steps":[]}"#
            }
        }
        return (messages, processing)
    }

    /// Every meal's chat (shown with the pizza meal): one earlier exchange, then each sent message gets a proposal three seconds later.
    private func mealChat(mealID: String) -> String {
        func chatMessage(_ id: String, role: String, content: String, secondsAgo: TimeInterval, proposal: String = "null") -> String {
            #"{"id":"\#(id)","role":"\#(role)","content":"\#(content)","photo_ids":[],"proposal":\#(proposal),"question":null,"author_display_name":null,"reply_to_message_id":null,"created_at":"\#(iso(-secondsAgo))"}"#
        }
        let proposal = #"{"items":[{"name":"Pizza margherita","grams":250,"carbs_g":62.3,"protein_g":21,"fat_g":24,"source":"DIABCALC"},{"name":"Sok jabłkowy","grams":200,"carbs_g":22,"protein_g":0.2,"fat_g":0.1,"source":"ESTIMATE"}],"carbs_g":84.3,"protein_g":21.2,"fat_g":24.1,"confidence":"MEDIUM","assumptions":"Przyjąłem 2 kawałki pizzy po ok. 125 g i szklankę soku. Jeśli sok był rozcieńczony albo pizza miała grubsze ciasto, wartości będą inne.","proposal_id":null}"#
        var messages = [
            chatMessage("mc-1", role: "USER", content: "Pizza margherita, dwa kawałki", secondsAgo: 600),
            chatMessage("mc-2", role: "ASSISTANT", content: "Dwa kawałki margherity to ok. 62 g węglowodanów.", secondsAgo: 580),
        ]
        let sent = lock.withLock { sentMessages["meal-chat"] ?? [] }
        var pending = false
        for (index, sentMessage) in sent.enumerated() {
            let age = Date().timeIntervalSince(sentMessage.sentAt)
            messages.append(chatMessage("mc-sent-\(index)", role: "USER", content: sentMessage.content, secondsAgo: age))
            if age >= 3 {
                messages.append(chatMessage("mc-answer-\(index)", role: "ASSISTANT", content: Self.mealChatReply, secondsAgo: age - 3, proposal: proposal))
            } else {
                pending = true
            }
        }
        let meal = currentMealJSON(mealID)
        return #"{"patient_id":"\#(Self.patientID)","meal":\#(meal),"messages":[\#(messages.joined(separator: ","))],"reply_pending":\#(pending),"reply_failed":false}"#
    }

    /// One entry of the plan as the GET would give it (after a plate was stored).
    private func planEntryJSON(_ id: String) -> String {
        let all = Self.mealPlanJSON(iso: iso, snackChanged: lock.withLock { planChatAccepted }, plates: lock.withLock { planPlates })
        let entries = (try? JSONSerialization.jsonObject(with: Data(all.utf8)) as? [String: Any])?["entries"] as? [[String: Any]] ?? []
        let entry = entries.first { $0["id"] as? String == id } ?? entries.first ?? [:]
        return (try? JSONSerialization.data(withJSONObject: entry)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The planned meal's chat: each sent message is answered after 3 s with the kisiel swapped for a cereal bar.
    private func planChat(entryID: String) -> String {
        let accepted = lock.withLock { planChatAccepted }
        let proposal = #"{"items":[{"name":"Batonik zbożowy","grams":25,"carbs_g":17,"protein_g":1.5,"fat_g":4,"source":"DIABCALC"},{"name":"Herbatniki","grams":null,"carbs_g":12,"protein_g":0,"fat_g":0,"source":"ESTIMATE"}],"carbs_g":29,"protein_g":1.5,"fat_g":4,"confidence":"MEDIUM","assumptions":"Przyjąłem typowy batonik zbożowy 25 g. Herbatniki zostają jak w jadłospisie.","proposal_id":null}"#
        var messages: [String] = []
        var pending = false
        let sent = lock.withLock { sentMessages["plan-chat"] ?? [] }
        for (index, sentMessage) in sent.enumerated() {
            let age = Date().timeIntervalSince(sentMessage.sentAt)
            let photoIDs = sentMessage.photoIDs.map { "\"\($0)\"" }.joined(separator: ",")
            messages.append(#"{"id":"pc-sent-\#(index)","role":"USER","content":"\#(sentMessage.content)","photo_ids":[\#(photoIDs)],"proposal":null,"question":null,"author_display_name":null,"reply_to_message_id":null,"accepted_at":null,"created_at":"\#(iso(-age))"}"#)
            if age >= 3 {
                let last = index == sent.count - 1
                messages.append(#"{"id":"pc-answer-\#(index)","role":"ASSISTANT","content":"Zamieniam kisiel na batonik zbożowy. Razem wychodzi ok. 29 g węglowodanów.","photo_ids":[],"proposal":\#(proposal),"question":null,"author_display_name":null,"reply_to_message_id":"pc-sent-\#(index)","accepted_at":\#(accepted && last ? "\"\(iso(-1))\"" : "null"),"created_at":"\#(iso(-(age - 3)))"}"#)
            } else {
                pending = true
            }
        }
        return #"{"patient_id":"\#(Self.patientID)","entry":\#(planEntryJSON(entryID)),"messages":[\#(messages.joined(separator: ","))],"reply_pending":\#(pending),"reply_failed":false}"#
    }

    /// Empty until a message is sent; each one gets a short answer.
    /// A conversation in which the AI prepared a meal change (conversation-meal-actions.v1): the card under its answer.
    private func mealChangeConversation() -> String {
        if Self.cardA { return cardAConversation() }
        if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_WHATIF"] != nil { return whatIfConversation() }
        // Each sent message gets the long answer with the burger's bolus card again (tall cards above the next turn).
        let (sent, processing) = sentConversationMessages(in: "conv-meal", answer: Self.longAnswer, extra: Self.pendingCardsSeconds > 0
            ? #",\#(Self.pendingCardOptions),"bolus_proposals":[\#(optionCard("A")),\#(optionCard("B"))]"#
            : #","bolus_proposals":[\#(splitBolusCard())]"#)
        // GLUCOMIND_UI_FIXTURES_METRIC_CARD=1: the value cards above an answer, time in range and daily insulin.
        let metricCards = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_METRIC_CARD"] == nil ? [] : [
            message("u-tir", role: "USER", type: "USER_MESSAGE", content: "Jaki czas w zakresie z ostatnich czternastu dni?", secondsAgo: 2_400),
            message("a-tir", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "To dobry wynik: cel jest spełniony, a czasu poniżej zakresu jest mniej niż 4%. Najwięcej do poprawy jest w czasie powyżej 180.", secondsAgo: 2_380, extra: #","metric_card":{"kind":"TIME_IN_RANGE","period_label":"ostatnie 14 dni","counts":{"very_low":6,"low":110,"in_range":3120,"high":680,"very_high":84}}"#),
            message("u-ddi", role: "USER", type: "USER_MESSAGE", content: "Jakie było średnie DDI z ostatnich czternastu dni?", secondsAgo: 2_300),
            message("a-ddi", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Baza to około 42% dawki dobowej, a pozostałe 58% to bolusy i SMB.", secondsAgo: 2_280, extra: #","metric_card":{"kind":"DAILY_INSULIN","period_label":"średnio na dobę · 14 pełnych dni","total_units":14.2,"bolus_units":5.6,"smb_units":2.6,"basal_units":6}"#),
        ]
        return conversation(id: "conv-meal", messages: metricCards + [
            message("u-meal", role: "USER", type: "USER_MESSAGE", content: "Zamiast ostatniego posiłku zjadł dwa naleśniki z twarogiem", secondsAgo: 90, extra: #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr""#),
            message("a-meal", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Przygotowałem zmianę obiadu z 13:10: zamiast zupy pomidorowej dwa naleśniki z twarogiem, W 36,3 g (DiabCalc). Zapisze się dopiero po „Zatwierdź” na karcie poniżej. Pętla dostała 30 g, więc zjadł ok. 6 g więcej.", secondsAgo: 60, extra: #","meal_actions":[\#(mealActionCard())]"#),
            message("u-burger", role: "USER", type: "USER_MESSAGE", content: "Ile podać na burgera wołowego z frytkami?", secondsAgo: 40, extra: #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr""#),
            message("a-burger", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Burger z frytkami ma dużo tłuszczu (44 g) i białka (32 g), więc wchłania się wolniej: cała dawka od razu grozi spadkiem w pierwszej godzinie [S1]. Proponuję podać to w trzech krokach: teraz 36 g i 1,8 j (połowa dawki na te węgle), za 10 min drugie 1,8 j, a po ok. 90 min resztę węgli, 24 g, z ok. 2,4 j [S2]. Przypomnienia przyjdą do Was obojga; dawkę na 24 g przeliczę wtedy z aktualnego ICR. Insulina na WBT zostaje osobno, jak zwykle.", secondsAgo: 20, extra: #","metadata":{"user_message_id":"u-burger"},"bolus_proposals":[\#(splitBolusCard())]"#),
        ] + sent, processing: processing, extraFields: pendingCardsField())
    }

    /// GLUCOMIND_UI_FIXTURES_WHATIF=1 (settings what-if, icr-whatif-card.v1): the ask for the time of day, then the
    /// all-day card and the morning card, with numbers from one family's 31 days.
    private func whatIfConversation() -> String {
        let block = { (start: String, end: String, label: String, icr: Double, after: Double, meals: Int, below: (Double, Double), above: (Double, Double)) in
            #"{"start":"\#(start)","end":"\#(end)","label":"\#(label)","icr_now":\#(icr),"icr_after":\#(after),"meals":\#(meals),"time_below_70":{"now":\#(below.0),"after":\#(below.1)},"time_above_180":{"now":\#(above.0),"after":\#(above.1)},"small":false}"#
        }
        let blocks = [
            block("06:00", "09:30", "Rano", 5, 6.3, 32, (4.1, 1.3), (22.5, 39.2)),
            block("09:30", "18:00", "W dzień", 8.3, 10.4, 122, (4.5, 1.6), (27.2, 36.9)),
            block("18:00", "24:00", "Wieczorem", 6.8, 8.5, 36, (5.1, 0.6), (29.9, 38.8)),
        ].joined(separator: ",")
        let allCard = #"{"kind":"SETTING_WHATIF","period_label":"9.10–8.11","whatif":{"version":"icr-whatif-card.v1","title":"Wszystkie pory: 20% mniej insuliny na węgle","scope_label":"Wszystkie pory","dose_change_u_per_meal":-0.35,"meals":190,"small_sample":false,"time_below_70":{"now":4.5,"after":1.3},"time_above_180":{"now":26.9,"after":37.7},"mean_mgdl":{"now":149,"after":168},"meals_with_drop_below_70":{"now":87,"after":32},"meals_above_180_over_1h":{"now":110,"after":139},"meals_high_then_low":71,"night":{"nights":24,"drop_below_70":{"now":13,"after":3},"above_180_over_1h":{"now":17,"after":22}},"blocks":[\#(blocks)],"best_block":"18:00","from_label":"9.10","to_label":"8.11","basis":"PROFILE_ISF_WITH_MEASURED_LOOP"}}"#
        let morningCard = #"{"kind":"SETTING_WHATIF","period_label":"9.10–8.11","whatif":{"version":"icr-whatif-card.v1","title":"ICR rano 5 → 6,3","scope_label":"Rano, 6:00–9:30","dose_change_u_per_meal":-0.44,"meals":32,"small_sample":true,"time_below_70":{"now":4.1,"after":1.3},"time_above_180":{"now":22.5,"after":39.2},"mean_mgdl":{"now":145,"after":170},"meals_with_drop_below_70":{"now":12,"after":5},"meals_above_180_over_1h":{"now":15,"after":28},"meals_high_then_low":11,"night":null,"blocks":[\#(blocks)],"best_block":"18:00","from_label":"9.10","to_label":"8.11","basis":"PROFILE_ISF_WITH_MEASURED_LOOP"}}"#
        let user = { (id: String, text: String, ago: Double) in
            self.message(id, role: "USER", type: "USER_MESSAGE", content: text, secondsAgo: ago, extra: #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr""#)
        }
        let ask = "W ustawieniach nie ma ICR 4. Obecnie: rano 5 (6:00–9:30), w dzień 8,3 (9:30–18:00), wieczorem 6,8 (18:00–24:00), w nocy 10 (0:00–6:00). Którą porę przeliczyć o tę samą proporcję co 4 → 5?"
        let chips = #"["Rano 5 → 6,3","W dzień 8,3 → 10,4","Wieczorem 6,8 → 8,5","W nocy 10 → 12,5","Wszystkie pory: 20% mniej insuliny","Podam inną wartość"]"#
        let onlyAsk = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_WHATIF"] == "ask"
        var messages = [
            user("u-w1", "Chcę zmienić ICR z 4 na 5, sprawdź czy to ma sens", 300),
            message("a-w1", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: ask, secondsAgo: 298, extra: #","suggested_follow_ups":\#(chips)"#),
        ]
        if !onlyAsk {
            messages += [
                user("u-w2", "Wszystkie pory: 20% mniej insuliny", 200),
                message("a-w2", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "To przeliczenie posiłków z ostatnich 31 dni, nie ocena zmiany. Mniej insuliny na węgle to mniej spadków po jedzeniu i więcej czasu powyżej 180; najkorzystniej wypada to wieczorem. Przy wielu posiłkach glukoza najpierw rośnie, a potem spada, a zmiana ICR przesuwa tylko jedną z tych stron.", secondsAgo: 190, extra: #","metric_card":\#(allCard),"suggested_follow_ups":["Sprawdź inną wartość","Pokaż jedną porę"]"#),
                user("u-w3", "Rano 5 → 6,3", 100),
                message("a-w3", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "To przeliczenie śniadań z ostatnich 31 dni. Rano czas powyżej 180 rośnie najbardziej ze wszystkich pór, a 32 posiłki to mała próba, więc wynik jest mniej pewny.", secondsAgo: 90, extra: #","metric_card":\#(morningCard),"suggested_follow_ups":["Sprawdź inną wartość"]"#),
            ]
        }
        return conversation(id: "conv-meal", messages: messages)
    }

    /// Card A's two situations: a fatty pizza split in two, and a lunch while glucose falls (carbs now, bolus later).
    private func cardAConversation() -> String {
        conversation(id: "conv-meal", messages: [
            message("u-pizza", role: "USER", type: "USER_MESSAGE", content: "Kuba je pizzę margheritę, ile podać?", secondsAgo: 120, extra: #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr""#),
            message("a-pizza", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Liczę dwa kawałki margherity, ok. 45 g węglowodanów. Pizza jest tłusta, więc karta dzieli dawkę: większość teraz, resztę po półtorej godziny, kiedy tłuszcz zacznie podnosić glukozę.", secondsAgo: 110, extra: #","metadata":{"user_message_id":"u-pizza"},"bolus_proposals":[\#(pizzaCardA())]"#),
            message("u-obiad", role: "USER", type: "USER_MESSAGE", content: "Siada do obiadu, makaron z sosem. Ile dać?", secondsAgo: 40, extra: #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr""#),
            message("a-obiad", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Glukoza spada, a od rana zostało jeszcze trochę insuliny. Najpierw same węglowodany, bolus przyjdzie z przypomnieniem, gdy spadek się zatrzyma.", secondsAgo: 30, extra: #","metadata":{"user_message_id":"u-obiad"},"bolus_proposals":[\#(fallingCardA())]"#),
        ])
    }

    private func cardAChart(_ withPlan: [Int], events: String) -> String {
        let baseline = withPlan.map { $0 + 25 }
        return #"{"policy_version":"card-forecast.v1","start":"\#(iso(0))","step_minutes":5,"baseline":[\#(baseline.map(String.init).joined(separator: ","))],"with_plan":[\#(withPlan.map(String.init).joined(separator: ","))],"band":[\#(withPlan.map { _ in "0" }.joined(separator: ","))],"events":\#(events),"loop_name":"Trio"}"#
    }

    /// GLUCOMIND_UI_FIXTURES_CARD_COMMAND=SUCCEEDED|SENT|PARTIAL|REJECTED|NO_REPLY|UNCERTAIN: the pizza card as sent,
    /// to see the sent card's steps in every outcome (docs and checks).
    private var cardACommandStatus: String? { ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_CARD_COMMAND"] }

    private func cardACommand(insulin: Double, carbs: Int) -> String {
        guard let status = cardACommandStatus else { return "null" }
        let message: String
        switch status {
        case "PARTIAL": message = #""Węglowodany zapisane w Trio, bolus odrzucony: przekroczony maksymalny bolus""#
        case "REJECTED": message = #""Błąd: przekroczony maksymalny bolus""#
        case "SUCCEEDED": message = #""Bolus podany""#
        default: message = "null"
        }
        return #"{"id":"66666666-6666-4666-8666-666666666671","status":"\#(status)","status_message":\#(message),"carbs_g":\#(carbs),"insulin_u":\#(insulin),"meal_record_id":null,"sent_by_me":true,"meal_state":"NONE","authorized_at":"\#(iso(-120))"}"#
    }

    private func pizzaCardA() -> String {
        let kind = lock.withLock { cardAVariants["bp-pizza"] }
        let variants = #"[{"kind":"MORE_LATER","label":"Więcej później","carbs_now_g":27,"insulin_now_u":1.8,"later":[{"trigger":"AFTER_MINUTES","after_minutes":120,"carbs_g":18,"insulin_u":1.2}],"risk":null,"needs_ack":false,"ack_text":null},{"kind":"ALL_NOW","label":"Całość teraz","carbs_now_g":45,"insulin_now_u":3.0,"later":[],"risk":{"min_mgdl":64,"level":"LOW","basis":"WITH_DOSE"},"needs_ack":true,"ack_text":"Prognoza z tą kartą: ok. 64 mg/dL za ok. 75 min, poniżej 70 (zakłada, że pętla nic więcej nie zmieni)."}]"#
        let (carbs, insulin, split) = kind == "ALL_NOW"
            ? (45, 3.0, "null")
            : kind == "MORE_LATER"
                ? (27, 1.8, #"{"kind":"SPLIT","policy_version":"later-plan.v1","now_percent":60,"later_after_minutes":120,"total_carbs_g":45,"total_insulin_u":3.0,"later_carbs_g":18,"later_insulin_u":1.2,"trigger":"AFTER_MINUTES"}"#)
                : (32, 2.1, #"{"kind":"SPLIT","policy_version":"later-plan.v1","now_percent":70,"later_after_minutes":90,"total_carbs_g":45,"total_insulin_u":3.0,"later_carbs_g":13,"later_insulin_u":0.9,"trigger":"AFTER_MINUTES"}"#)
        let risk = kind == "ALL_NOW" ? #"{"min_mgdl":64,"min_in_minutes":75,"level":"LOW","baseline_min_mgdl":120,"basis":"WITH_DOSE","loop_name":"Trio"}"# : #"{"min_mgdl":104,"min_in_minutes":60,"level":"NONE","baseline_min_mgdl":120,"basis":"WITH_DOSE","loop_name":"Trio"}"#
        let plan = kind == "ALL_NOW" ? [142, 140, 136, 128, 118, 106, 94, 84, 76, 70, 66, 64, 66, 72, 82, 96, 110, 124, 134, 140, 144, 146, 146, 145, 144] : [142, 146, 150, 150, 146, 140, 132, 124, 118, 112, 108, 105, 104, 108, 116, 126, 132, 134, 132, 128, 124, 120, 118, 116, 115]
        let events = #"[{"at_minutes":0,"kind":"NOW","carbs_g":\#(carbs),"insulin_u":\#(insulin),"conditional":false}\#(kind == "ALL_NOW" ? "" : #",{"at_minutes":\#(kind == "MORE_LATER" ? 120 : 90),"kind":"LATER","carbs_g":\#(kind == "MORE_LATER" ? 18 : 13),"insulin_u":\#(kind == "MORE_LATER" ? 1.2 : 0.9),"conditional":false}"#)]"#
        return #"{"id":"bp-pizza","purpose":"MEAL","carbs_g":\#(carbs),"insulin_u":\#(insulin),"icr_g_per_u":15,"icr_insulin_u":\#(insulin),"meal_description":"Pizza margherita","meal":null,"reason":"Tłusta pizza: większość teraz, reszta po 90 min.","warnings":[],"expires_at":"\#(iso(15 * 60))","created_at":"\#(iso(-60))","state":"\#(cardACommandStatus == nil ? "PROPOSED" : "SENT")","command":\#(cardACommand(insulin: insulin, carbs: carbs)),"split":\#(split),"planned_bolus":null,"risk":\#(risk),"forecast_chart":\#(cardAChart(plan, events: events)),"dose_calculation":{"summary":"45 g / ICR 15 = 3,0 j, podział 70/30.","short_summary":"45 g / ICR 15 = 3,0 j · podział 70/30","default_u":2.1,"icr_dose_u":2.1,"calculator_u":null,"limited_by":"ICR"},"wbt_plan":{"units":2.4,"standard_dose_u":0.5,"auto":true,"after_minutes":150},"variants":\#(kind == nil ? variants : #"[{"kind":"RECOMMENDED","label":"Plan polecany","carbs_now_g":32,"insulin_now_u":2.1,"later":[{"trigger":"AFTER_MINUTES","after_minutes":90,"carbs_g":13,"insulin_u":0.9}],"risk":null,"needs_ack":false,"ack_text":null}]"#)}"#
    }

    private func fallingCardA() -> String {
        let kind = lock.withLock { cardAVariants["bp-falling"] }
        let variants = #"[{"kind":"HALF_NOW","label":"Połowa dawki teraz · 1,3 j","carbs_now_g":40,"insulin_now_u":1.3,"later":[{"trigger":"GLUCOSE_STOPPED_FALLING","after_minutes":null,"carbs_g":0,"insulin_u":1.4}],"risk":{"min_mgdl":61,"level":"LOW","basis":"LOOP_WITHOUT_DOSE"},"needs_ack":true,"ack_text":"Prognoza Trio bez tej karty: ok. 61 mg/dL za ok. 40 min, poniżej 70. Insulina teraz obniży ją jeszcze bardziej."},{"kind":"FULL_BOLUS_NOW","label":"Cała dawka teraz · 2,7 j","carbs_now_g":40,"insulin_now_u":2.7,"later":[],"risk":{"min_mgdl":52,"level":"VERY_LOW","basis":"WITH_DOSE"},"needs_ack":true,"ack_text":"Z całym bolusem teraz prognoza schodzi do ok. 52 mg/dL w ciągu godziny."}]"#
        let insulin = kind == "FULL_BOLUS_NOW" ? 2.7 : kind == "HALF_NOW" ? 1.3 : 0
        let split = kind == "FULL_BOLUS_NOW" ? "null" : #"{"kind":"DEFERRED_INSULIN","policy_version":"later-plan.v1","now_percent":100,"later_after_minutes":15,"total_carbs_g":40,"total_insulin_u":2.7,"later_carbs_g":0,"later_insulin_u":\#(kind == "HALF_NOW" ? 1.4 : 2.7),"trigger":"GLUCOSE_STOPPED_FALLING"}"#
        let advice = kind == nil
            ? #""situation":{"text":"Bez tej karty Trio przewiduje spadek do ok. 65 mg/dL za ok. 40 min. Węglowodany z karty go łagodzą.","min_mgdl":65,"min_in_minutes":40,"loop_name":"Trio"},"risk":null"#
            : #""risk":{"min_mgdl":\#(kind == "FULL_BOLUS_NOW" ? 52 : 61),"min_in_minutes":45,"level":"\#(kind == "FULL_BOLUS_NOW" ? "VERY_LOW" : "LOW")","baseline_min_mgdl":65,"basis":"WITH_DOSE","loop_name":"Trio"}"#
        let plan = [88, 84, 80, 76, 72, 69, 67, 66, 67, 70, 76, 84, 94, 104, 112, 118, 122, 124, 125, 125, 124, 123, 122, 121, 120]
        let events = #"[{"at_minutes":0,"kind":"NOW","carbs_g":40,"insulin_u":\#(insulin),"conditional":false},{"at_minutes":35,"kind":"LATER","carbs_g":0,"insulin_u":2.7,"conditional":true}]"#
        return #"{"id":"bp-falling","purpose":"MEAL","carbs_g":40,"insulin_u":\#(insulin),"icr_g_per_u":15,"icr_insulin_u":2.7,"meal_description":"Makaron z sosem","meal":null,"reason":"Glukoza spada: najpierw węglowodany.","warnings":[],"expires_at":"\#(iso(15 * 60))","created_at":"\#(iso(-30))","state":"PROPOSED","command":null,"split":\#(split),"planned_bolus":null,\#(advice),"forecast_chart":\#(cardAChart(plan, events: events)),"variants":\#(kind == nil ? variants : #"[{"kind":"RECOMMENDED","label":"Plan polecany","carbs_now_g":40,"insulin_now_u":0,"later":[{"trigger":"GLUCOSE_STOPPED_FALLING","after_minutes":null,"carbs_g":0,"insulin_u":2.7}],"risk":null,"needs_ack":false,"ack_text":null}]"#)}"#
    }

    private func splitBolusCard() -> String {
        let split = #"{"kind":"DEFERRED_INSULIN","policy_version":"later-plan.v1","now_percent":100,"later_after_minutes":10,"total_carbs_g":60,"total_insulin_u":6,"later_carbs_g":0,"later_insulin_u":1.8,"trigger":"AFTER_MINUTES","fixed_insulin_u":1.8,"more_parts":[{"kind":"SPLIT","policy_version":"later-plan.v1","now_percent":60,"later_after_minutes":90,"total_carbs_g":60,"total_insulin_u":6,"later_carbs_g":24,"later_insulin_u":2.4,"trigger":"AFTER_MINUTES"}]}"#
        return #"{"id":"bp-burger","purpose":"MEAL","carbs_g":36,"insulin_u":1.8,"icr_g_per_u":10,"icr_insulin_u":3.6,"meal_description":"Burger wołowy z frytkami","meal":null,"reason":"Dużo tłuszczu i białka: połowa dawki teraz, druga za 10 min, reszta węgli po 90 min.","warnings":[],"expires_at":"\#(iso(15 * 60))","state":"PROPOSED","command":null,"split":\#(split),"planned_bolus":null,"wbt_plan":{"units":4.2,"standard_dose_u":1.25,"auto":true,"after_minutes":150}}"#
    }

    private func mealActionCard() -> String {
        let (status, edit) = lock.withLock { (mealActionStatus, mealActionEdit) }
        let number = { (key: String, fallback: Double) -> String in
            guard let edit else { return String(fallback) }
            return (edit[key] as? Double).map { String($0) } ?? "null"
        }
        let items = edit == nil
            ? #"[{"name":"Naleśnik","grams":120,"carbs_g":34.2,"protein_g":7.8,"fat_g":8.4,"source":"DIABCALC"},{"name":"Twaróg półtłusty","grams":60,"carbs_g":2.1,"protein_g":11.1,"fat_g":2.4,"source":"DIABCALC"}]"#
            : "null"
        let description = (edit?["description"] as? String).map { #""\#($0)""# } ?? #""Naleśnik (120 g), Twaróg półtłusty (60 g)""#
        let before = #"{"kind":"CONTENT","status":"CONFIRMED","description":"Zupa pomidorowa","items":null,"carbs_g":30,"protein_g":10,"fat_g":8,"fat_protein_units":1.1}"#
        let after = #"{"kind":"CONTENT","description":\#(description),"items":\#(items),"carbs_g":\#(number("carbs_g", 36.3)),"protein_g":\#(number("protein_g", 18.9)),"fat_g":\#(number("fat_g", 10.8)),"fat_protein_units":1.7}"#
        let warning = #"{"code":"LOOP_CARBS_DIFFER","message":"Pętla dostała 30 g węglowodanów, a zjedzone to 36,3 g (6,3 g więcej). Wpisu w pętli to nie zmienia."}"#
        let decidedBy = status == "PROPOSED" ? "null" : #""Piotr""#
        return #"{"id":"meal-action-1","user_message_id":"u-meal","operation":"REPLACE_CONTENT","status":"\#(status)","title":"Zmiana posiłku · Zupa pomidorowa (13:10)","reason":"Opiekun napisał, że zamiast zupy zjadł dwa naleśniki z twarogiem.","before":\#(before),"after":\#(after),"warnings":[\#(warning)],"meal_id":"\#(Self.pizzaMeal)","carb_event_id":null,"loop_action_id":null,"can_apply":\#(status == "PROPOSED"),"can_edit":\#(status == "PROPOSED"),"can_undo":\#(status == "APPLIED"),"decided_by":\#(decidedBy),"decided_at":null,"undone_at":null,"created_at":"\#(iso(-60))"}"#
    }

    /// The pizza's WBT proposal (the screen): the standard dose, no history yet.
    private func wbtSuggestion(mealID: String) -> String {
        let result = #"{"basis":"STANDARD","dose_units":0.85,"carbs_equivalent_g":9,"rationale":"Za mało historii: standardowo 30% insuliny na WBT. Glukoza 160 mg/dL, stabilna.","history_cases_used":0,"history_cases":[]}"#
        return #"{"patient_id":"\#(Self.patientID)","meal":\#(currentMealJSON(mealID)),"suggestion":{"id":"wbt-s1","status":"DONE","result":\#(result)},"remote_command":null}"#
    }

    /// The pizza's WBT conversation: each answer proposes 0,5 j, the newest one can be given.
    private func wbtConversation() -> String {
        let sent = lock.withLock { sentMessages["conv-wbt"] ?? [] }
        let answered = sent.indices.filter { Date().timeIntervalSince(sent[$0].sentAt) >= 3 }
        let newest = answered.last
        let extra = { (index: Int) -> String in
            #","metadata":{"user_message_id":"sent-\#(index)"},"wbt_proposal":{"suggestion_id":"wbt-chat-\#(index)","meal_id":"\#(Self.pizzaMeal)","dose_units":0.5,"carbs_equivalent_g":5,"rationale":"Glukoza spada od pół godziny: mniej niż standardowe 0,85 j.","warnings":[],"newest":\#(index == newest),"command":null}"#
        }
        var messages: [String] = []
        var processing = "null"
        for (index, sentMessage) in sent.enumerated() {
            let age = Date().timeIntervalSince(sentMessage.sentAt)
            messages.append(message("sent-\(index)", role: "USER", type: "USER_MESSAGE", content: sentMessage.content, secondsAgo: age, extra: ""))
            if age >= 3 {
                messages.append(message("sent-answer-\(index)", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: Self.wbtAnswer, secondsAgo: age - 3, extra: extra(index)))
            } else {
                processing = #"{"status":"PROCESSING","current_step":{"execution_id":"exec-sent","sequence":1,"type":"ANALYZING_REQUEST","status":"STARTED","label":"Analizuję pytanie","tool":null,"detail":null,"time_range":null,"started_at":"\#(iso(-age))","completed_at":null},"steps":[]}"#
            }
        }
        return #"{"id":"conv-wbt","patient_id":"\#(Self.patientID)","origin":"USER","trigger_type":"MEAL_WBT","awaiting_user_answer":false,"pending_question":null,"messages":[\#(messages.joined(separator: ","))],"processing":\#(processing),"wbt":{"meal_id":"\#(Self.pizzaMeal)"}}"#
    }

    /// A menu read in chat: two hours to check, one of them from an earlier plan.
    private func mealPlanCard() -> String {
        let accepted = lock.withLock { mealPlanAccepted }
        let lunch = #"{"kind":"MEAL","title":"Obiad","time":null,"items":[{"name":"Rosół","carbs_g":12},{"name":"Ziemniaki z kotletem","carbs_g":38}]}"#
        let snack = #"{"kind":"MEAL","title":"Podwieczorek","time":null,"items":[{"name":"Jabłko","carbs_g":15}]}"#
        let sport = #"{"kind":"MOVEMENT","title":"WF","time":"14:45","items":[]}"#
        let days = #"[{"date":"2026-11-09","label":"Poniedziałek, 9 listopada","entries":[\#(lunch),\#(snack)]},{"date":"2026-11-10","label":"Wtorek, 10 listopada","entries":[\#(lunch),\#(sport),\#(snack)]}]"#
        let notes = #"["Dawkę policzę przed każdym posiłkiem.","Makroskładniki są oszacowane dla typowych porcji. Sprawdzisz je przed posiłkiem.","WF: 10 listopada, 14:45.","Przypomnienia przyjdą do: Piotr, Ewa. Każdy może je wyłączyć na swoim telefonie."]"#
        let unreadNote = #"["Nie udało się odczytać: kolacja we wtorek.","#
        return #"{"id":"plan-card-1","status":"\#(accepted ? "ACCEPTED" : "PROPOSED")","summary":"Plan ma 4 posiłki na 2 dni.","notes":\#(unreadNote)\#(notes.dropFirst()),"times_to_check":[{"kind":"MEAL","title":"Obiad","time":"12:30"},{"kind":"MEAL","title":"Podwieczorek","time":null}],"days":\#(days),"first_date":"2026-11-09","button_title":"Włącz 4 przypomnienia: Ania","rules_to_remember":["Podwieczorek jest zaraz po zupie, więc to jeden posiłek."],"rules_remembered":\#(lock.withLock { mealPlanRuleRemembered }),"unread":["kolacja we wtorek"],"replaces":2,"patient_name":"Ania","accepted_line":\#(accepted ? #""Włączono 4 przypomnienia.""# : "null"),"skipped_line":null}"#
    }

    private func mealPlanConversation() -> String {
        conversation(id: "conv-plan", messages: [
            message("u-plan", role: "USER", type: "USER_MESSAGE", content: "Dodaj jadłospis i przypominaj przed posiłkami.", secondsAgo: 120),
            message("a-plan", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Odczytałem jadłospis na 9 i 10 listopada. Sprawdź go na karcie, bo w pliku nie ma wszystkich godzin.", secondsAgo: 60, extra: #","metadata":{"user_message_id":"u-plan"},"meal_plan_proposals":[\#(mealPlanCard())],"food_note_proposals":[{"id":"88888888-8888-4888-8888-888888888881","text":"Zwykle zostaje na talerzu: Buraczki","confirmed":\#(lock.withLock { foodNoteConfirmed })}]"#),
        ])
    }

    /// The therapy settings cards (therapy-settings-card.v1): every board of docs/product/therapy-settings-cards, as
    /// the server builds them; live cards stay "teraz" for 30 minutes after launch.
    private func therapySettingsConversation(id: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let live = formatter.string(from: Date().addingTimeInterval(30 * 60))
        let past = formatter.string(from: Date().addingTimeInterval(-60 * 60))
        let answers = [
            "Jakie Janek ma ustawienia?": "To ustawienia z profilu w Trio.",
            "Jaką bazę ma Janek?": "Pętla zmienia bazę co kilka minut, plan zostaje ten sam.",
            "Jakie jest ICR?": "To ICR z profilu w Trio.",
            "A ISF?": "To ISF z profilu w Trio.",
            "Pokaż ICR i ISF razem": "To ustawienia z profilu w Trio.",
        ]
        var messages: [String] = []
        let parts = id.split(separator: ":")
        let set = String(parts.first ?? "")
        let only = parts.count > 1 ? Int(parts[1]) : nil
        let cards = TherapySettingsFixtureCards.sets[set] ?? []
        for (index, entry) in cards.enumerated() where only == nil || only == index {
            let card = entry.1.replacingOccurrences(of: "__LIVE__", with: live).replacingOccurrences(of: "__PAST__", with: past)
            let seconds = TimeInterval((cards.count - index) * 60)
            messages.append(message("u-ts-\(index)", role: "USER", type: "USER_MESSAGE", content: entry.0, secondsAgo: seconds + 20))
            messages.append(message("a-ts-\(index)", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: entry.1.contains(#""layout":"NO_PROFILE""#) ? "Bazę będzie widać, gdy profil będzie w Mellis." : answers[entry.0] ?? "To ustawienia z profilu w Trio.", secondsAgo: seconds, extra: #","metadata":{"user_message_id":"u-ts-\#(index)"},"metric_card":\#(card)"#))
        }
        if set == "conv-therapy-states", only == nil || only == cards.count {
            messages.append(message("u-ts-iob", role: "USER", type: "USER_MESSAGE", content: "Jaki jest max IOB?", secondsAgo: 15))
            messages.append(message("a-ts-iob", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Tego ustawienia Mellis nie dostaje z Trio. Sprawdź je w Trio. Mellis widzi bazę, ICR, ISF, cel i czas działania insuliny.", secondsAgo: 10, extra: #","metadata":{"user_message_id":"u-ts-iob"}"#))
        }
        return conversation(id: id, messages: messages)
    }

    private func emptyConversation() -> String {
        let (messages, processing) = sentConversationMessages(in: "conv-empty", answer: Self.emptyAnswer, extra: "")
        return conversation(id: "conv-empty", messages: messages, processing: processing)
    }

    /// The meal as every endpoint returns it (with both caregivers' edits).
    private func currentMealJSON(_ mealID: String) -> String {
        // The Bolus tab's meal ("Opisz posiłek"): not described until its proposal is accepted.
        if mealID == "meal-bolus" { return mealJSON(id: mealID, minutesAgo: 10, description: nil, trusted: false) }
        return mealID == Self.lunchMeal
            ? mealJSON(id: Self.lunchMeal, minutesAgo: 90, description: nil, trusted: false)
            : mealJSON(id: Self.pizzaMeal, minutesAgo: 300, description: "Pizza margherita", trusted: true)
    }

    private func longAnswerConversation() -> String {
        let cost = #","ai_cost":{"status":"KNOWN","amount":0.0123,"currency":"PLN","pricing_version":"preview","provider":"fake","model":"fake"}"#
        let (followUps, processing) = sentConversationMessages(in: "conv-long", answer: Self.longAnswer, extra: cost)
        return conversation(id: "conv-long", messages: [
            message("u-1", role: "USER", type: "USER_MESSAGE", content: "Jak minął dzisiejszy dzień?", secondsAgo: 180, extra: #","response_status":null,"analysis_cancellable":false"#),
            message("a-1", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: Self.longAnswer, secondsAgo: 150, extra: cost),
            message("u-2", role: "USER", type: "USER_MESSAGE", content: "A co z posiłkiem po obiedzie?", secondsAgo: 120, extra: #","response_status":null,"analysis_cancellable":false"#),
            message("a-2", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Wpis z Nightscout mówi o 45 g węglowodanów. Bez opisu posiłku nie potrafię ocenić, czy to była pełna ilość.", secondsAgo: 100, extra: cost),
        ] + followUps, processing: processing)
    }

    private func processingConversation() -> String {
        let isCancelled = lock.withLock { cancelled }
        let extra = isCancelled
            ? #","response_status":"CANCELLED","analysis_cancellable":false"#
            : #","response_status":null,"analysis_cancellable":true"#
        let step = { (type: String, status: String, label: String, startedAgo: TimeInterval) in
            #"{"execution_id":"exec-preview","sequence":1,"type":"\#(type)","status":"\#(status)","label":"\#(label)","tool":null,"detail":null,"time_range":null,"started_at":"\#(self.iso(-startedAgo))","completed_at":null,"wait_plan":{"started_at":"\#(self.iso(-(ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_WAIT_AGE"].flatMap(Double.init) ?? 25)))","stale_reading":false,"catalog":["Analizuję dzisiejszy dzień","Szukam możliwych przyczyn"]}}"#
        }
        let processing = isCancelled ? "null" : #"{"status":"PROCESSING","current_step":\#(step("REQUESTING_EVIDENCE", "STARTED", "Sprawdzam insulinę", 9)),"steps":[\#(step("ANALYZING_REQUEST", "SUCCEEDED", "Analizuję pytanie", 25)),\#(step("REQUESTING_EVIDENCE", "SUCCEEDED", "Sprawdzam glikemię · dziś 06:00–14:00", 18)),\#(step("REQUESTING_EVIDENCE", "STARTED", "Sprawdzam insulinę", 9))]}"#
        return conversation(id: "conv-processing", messages: [
            message("msg-processing", role: "USER", type: "USER_MESSAGE", content: "Dlaczego po obiedzie cukier tak wzrósł?", secondsAgo: 30, extra: extra),
        ], processing: processing)
    }

    private func failedConversation() -> String {
        let processing = #"{"status":"FAILED","current_step":{"execution_id":"exec-failed","sequence":3,"type":"FAILED","status":"FAILED","label":"Nie udało się przygotować odpowiedzi","tool":null,"detail":null,"time_range":null,"started_at":"\#(iso(-2400))","completed_at":"\#(iso(-2380))"},"steps":[]}"#
        return conversation(id: "conv-failed", messages: [
            message("u-f", role: "USER", type: "USER_MESSAGE", content: "Porównaj ten tydzień z poprzednim.", secondsAgo: 2410, extra: #","response_status":null,"analysis_cancellable":false"#),
        ], processing: processing)
    }

    /// A rescue carbs alert (rescue-carbs.v1): predicted low in 20 min, 4 g by the formula; POST rescue-carbs logs it.
    private func rescueCarbsBlock() -> String {
        let treatment = lock.withLock { rescueTreatment }
        let declinedAt = lock.withLock { rescueDeclinedAt }
        // Every 5 min from 2 h before the alert (5 min ago) until now, falling to 82.
        // A stale alert (GLUCOMIND_UI_FIXTURES_STALE_ALERT) was a real low: the same curve 20 lower, raised at 65.
        let values = [148, 150, 151, 149, 147, 146, 144, 141, 139, 137, 134, 131, 128, 125, 122, 119, 116, 112, 108, 104, 100, 96, 92, 88, 85, 82].map { rescueShift > 0 ? $0 - 20 : $0 }
        let alertValue = values[values.count - 2]
        let readings = values.enumerated().map { index, value in
            #"{"observed_at":"\#(rescueISO(Double(index - values.count + 1) * 5 * 60))","value":\#(value)}"#
        }
        let forecast = (rescueShift > 0 ? [60, 58, 57, 58, 61, 65, 70] : [76, 70, 65, 61, 58, 59, 62]).enumerated().map { index, value in
            #"{"at":"\#(rescueISO(Double(index + 1) * 5 * 60))","value":\#(value)}"#
        }
        let explanation = #"["Prognoza: 58 mg/dL za ok. 20 min","1 g podnosi o ok. 10 mg/dL (ISF 150 / ICR 15)","(90 − 58) / 10 = 3,2 → 4 g (zakres 3–7 g)"]"#
        let proposal = #"{"carbs_g":4,"min_g":3,"max_g":7,"basis":"FORMULA","csf_mgdl_per_g":10,"isf_mgdl_per_u":150,"icr_g_per_u":15,"iob_u":0.8,"cob_g":0,"trio_carbs_req_g":null,"explanation":\#(explanation)}"#
        let declinedJSON = treatment == nil ? declinedAt.map { #"{"declined_at":"\#($0)","declined_by":"Piotr"}"# } ?? "null" : "null"
        let treatmentJSON = treatment.map { #"{"event_id":"rescue-entry","carbs_g":\#($0.grams),"given_at":"\#($0.givenAt)","logged_by":"Piotr","logged_at":"\#(rescueISO(0))","source":"\#($0.proposalID == nil ? "ALERT" : "CHAT_CARD")","proposal_id":\#($0.proposalID.map { "\"\($0)\"" } ?? "null")}"# } ?? "null"
        return #"{"alert_id":"alert-preview","status":"\#(treatment == nil ? "NOTIFIED" : "TREATED")","level":"PREDICTED_LOW","trigger_source":"TRIO_PREDICTION","detected_at":"\#(rescueISO(-5 * 60))","glucose_mgdl":\#(alertValue),"glucose_at":"\#(rescueISO(-5 * 60))","delta_per_5min":-4,"predicted_min_mgdl":58,"predicted_low_at":"\#(rescueISO(20 * 60))","minutes_to_low":20,"proposal":\#(proposal),"glucose_readings":[\#(readings.joined(separator: ","))],"prediction":[\#(forecast.joined(separator: ","))],"latest_glucose":{"value":\#(values[values.count - 1]),"observed_at":"\#(rescueISO(0))"},"treatment":\#(treatmentJSON),"declined":\#(declinedJSON),"notified_at":"\#(rescueISO(-5 * 60))","reminder_sent_at":null}"#
    }

    /// The alert's conversation: the system message with the computation, a question, and an answer with a card.
    private func rescueConversation() -> String {
        let (sent, processing) = sentConversationMessages(in: "conv-rescue", answer: Self.emptyAnswer, extra: "")
        let card = #"{"id":"rescue-card-1","carbs_g":6,"reason":"Po WF-ie spada szybciej niż zwykle: 6 g zamiast 4 g.","status":"PROPOSED","created_at":"\#(rescueISO(-60))"}"#
        let messages = [
            message("s-rescue", role: "SYSTEM", type: "SYSTEM_MESSAGE", content: "Możliwe niedocukrzenie: ok. \(clock(minutesAgo: -20 + rescueShift / 60)) może spaść do 58 mg/dL. Proponuję 4 g.", secondsAgo: 300 + rescueShift),
            message("u-rescue", role: "USER", type: "USER_MESSAGE", content: "Był godzinę temu na WF-ie, dać więcej?", secondsAgo: 120 + rescueShift, extra: #","response_status":null,"analysis_cancellable":false,"author_display_name":"Piotr""#),
            message("a-rescue", role: "ASSISTANT", type: "ASSISTANT_MESSAGE", content: "Po wysiłku wrażliwość na insulinę jest większa, a pętla już zatrzymała bazę. Proponuję 6 g zamiast 4 g i kontrolę glukozy po 15 min.", secondsAgo: 60 + rescueShift, extra: #","rescue_carb_proposals":[\#(card)]"#),
        ] + sent
        // GLUCOMIND_UI_FIXTURES_RESCUE_ALERT_ONLY=1: only the alert's system message, so the alert block stays on top.
        let shown = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_RESCUE_ALERT_ONLY"] == "1" ? Array(messages.prefix(1)) : messages
        return #"{"id":"conv-rescue","patient_id":"\#(Self.patientID)","origin":"SYSTEM","trigger_type":"RESCUE_CARBS","conversation_type":"TRIGGER_INITIATED","awaiting_user_answer":false,"pending_question":null,"messages":[\#(shown.joined(separator: ","))],"processing":\#(processing),"rescue_carbs":\#(rescueCarbsBlock())}"#
    }

    /// A hypo conversation from before: the episode with its CGM curve above its chat.
    private func hypoConversation() -> String {
        let start = -3 * 3_600.0
        let values = [112, 104, 96, 88, 79, 71, 64, 59, 57, 61, 68, 76, 88, 104, 121, 138, 149, 152, 147, 139]
        let readings = values.enumerated().map { index, value in
            #"{"observed_at":"\#(iso(start - 50 * 60 + Double(index) * 10 * 60))","glucose_mgdl":\#(value)}"#
        }
        let (sentMessages, processing) = sentConversationMessages(in: "conv-hypo", answer: Self.hypoAnswer, extra: "")
        let hypo = #"{"episode_id":"episode-preview","state":"CLOSED","severity":"L1","started_at":"\#(iso(start))","ended_at":"\#(iso(start + 35 * 60))","duration_minutes":35,"minimum_glucose":57,"glucose_readings":[\#(readings.joined(separator: ","))]}"#
        return #"{"id":"conv-hypo","patient_id":"\#(Self.patientID)","episode_id":"episode-preview","origin":"SYSTEM","trigger_type":"HYPO_DETECTED","conversation_type":"TRIGGER_INITIATED","awaiting_user_answer":false,"pending_question":null,"messages":[\#(sentMessages.joined(separator: ","))],"processing":\#(processing),"hypo":\#(hypo)}"#
    }
}

// MARK: - Live events (simulator checks of live-updates.v1)

extension UIPreviewFixtureHTTPClient: EventStreamTransport {
    /// GLUCOMIND_UI_FIXTURES_OTHER_CAREGIVER=1: 20 s after the stream opens "Ewa" describes the meal waiting in "Do
    /// zrobienia", so the meals tab refreshes live and a save from an edit sheet opened before that is refused.
    static let otherCaregiverKey = "GLUCOMIND_UI_FIXTURES_OTHER_CAREGIVER"

    func lines(for request: URLRequest) async throws -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let id = UUID()
        lock.withLock { streams[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.streams[id] = nil }
        }
        for line in ["event: ready", #"data: {"heartbeat_s":15,"live":true}"#, ""] {
            continuation.yield(line)
        }
        scheduleOtherCaregiverIfNeeded()
        return stream
    }

    fileprivate func emit(_ event: String, _ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8) else { return }
        let continuations = lock.withLock { Array(streams.values) }
        for continuation in continuations {
            continuation.yield("event: \(event)")
            continuation.yield("data: \(DocsScreenshotNames.apply(json))")
            continuation.yield("")
        }
    }

    /// Writes the answer as drafts from 0.7 s to 2.7 s after the message, then announces the stored answer (3 s).
    fileprivate func streamAnswer(thread: String, id: String, replyTo: String, text: String, changeKind: String) {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            let characters = Array(text)
            var written = ""
            let steps = 10
            for step in 1...steps {
                let prefix = String(characters[0..<(characters.count * step / steps)])
                let delta = String(prefix.dropFirst(written.count))
                emit("draft", ["thread": thread, "id": id, "reply_to": replyTo, "offset": written.utf16.count, "delta": delta])
                written = prefix
                try? await Task.sleep(for: .milliseconds(200))
            }
            try? await Task.sleep(for: .milliseconds(400))
            if thread == "conversation", Self.pendingCardsSeconds > 0 {
                // The cards arrive one by one, each announced like a saved row (1 s and 2 s after the text).
                for _ in 0..<2 {
                    try? await Task.sleep(for: .seconds(1))
                    emit("change", ["kind": changeKind, "id": id])
                }
                try? await Task.sleep(for: .seconds(max(0, Self.pendingCardsSeconds - 2)))
            }
            emit("change", ["kind": changeKind, "id": id])
            emit("draft", ["thread": thread, "id": id, "cleared": true])
        }
    }

    private func scheduleOtherCaregiverIfNeeded() {
        guard ProcessInfo.processInfo.environment[Self.otherCaregiverKey] == "1" else { return }
        let first = lock.withLock { () -> Bool in
            defer { otherCaregiverScheduled = true }
            return !otherCaregiverScheduled
        }
        guard first else { return }
        Task {
            try? await Task.sleep(for: .seconds(20))
            let meal = Self.lunchMeal
            lock.withLock {
                mealDescriptions[meal] = "Kanapki z szynką i ogórkiem (Ewa)"
                mealsConfirmed.insert(meal)
                mealRevisions[meal] = (mealRevisions[meal] ?? 1) + 1
            }
            emit("change", ["kind": "meal", "id": meal])
            emit("change", ["kind": "meal_chat", "id": meal])
        }
    }
}

/// Debug-only stand-in for sending a bolus (Face ID, the server, APNs) in visual checks: nothing leaves the device.
/// GLUCOMIND_UI_FIXTURES_SEND=success|rejected|partial|noreply picks Trio's answer; the fixtures' GET /remote-commands
/// then reports the command as SENT, TRIO_ACCEPTED and the answer, as the server does while Trio works.
final class UIPreviewFixtureSender: RemoteCommandSending {
    static let environmentKey = "GLUCOMIND_UI_FIXTURES_SEND"
    /// Set when the app runs on UIPreviewFixtureHTTPClient: only then may the Bolus tab use this sender.
    nonisolated(unsafe) static var isActive = false
    static let commands = UIPreviewSimulatedCommands()

    func send(_ draft: RemoteCommandDraft) async -> RemoteSendOutcome {
        try? await Task.sleep(for: .milliseconds(1_200))
        let scenario = ProcessInfo.processInfo.environment[Self.environmentKey] ?? "success"
        // A retry of the insulin after carbs-only goes through, so the whole path can be seen.
        let command = Self.commands.add(draft, scenario: draft.followsCommandID == nil ? scenario : "success")
        if ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_LOOP"] == "1", draft.carbsG > 0, draft.insulinU > 0, scenario != "noreply" {
            // Loop's meal: the bolus push leaves once the fixtures report the carbs stored (5 s after sending).
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                NotificationCenter.default.post(name: .loopBolusPushSent, object: command.id.lowercased())
            }
        }
        if scenario == "ratelimited" {
            return .rateLimited("Nie udało się wysłać: Apple chwilowo ogranicza liczbę wysyłek. Spróbuj ponownie za minutę", retryAt: Date().addingTimeInterval(60))
        }
        return .sent(command)
    }
}

final class UIPreviewSimulatedCommands: @unchecked Sendable {
    /// "Do posiłku" done: the dose's command now belongs to this meal.
    nonisolated(unsafe) static var bolusMealJoinedTo: String?

    private struct Entry {
        let id: String
        let draft: RemoteCommandDraft
        let scenario: String
        let at: Date
        /// Its meal ("Zapisz jako posiłek"): each bolus its own, as on the server (meal-bolus, meal-bolus-2, …).
        var mealID = "meal-bolus"
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func add(_ draft: RemoteCommandDraft, scenario: String) -> RemoteCommand {
        var entry = Entry(id: UUID().uuidString.lowercased(), draft: draft, scenario: scenario, at: Date())
        lock.withLock {
            let meals = entries.filter { $0.draft.createMeal }.count
            if meals > 0 { entry.mealID = "meal-bolus-\(meals + 1)" }
            entries.append(entry)
        }
        return command(entry, now: entry.at)
    }

    /// Newest first, as the server lists them.
    func items(patientID: String) -> [RemoteCommand] {
        let now = Date()
        return lock.withLock { entries }.reversed().map { command($0, now: now) }
    }

    private func command(_ entry: Entry, now: Date) -> RemoteCommand {
        let elapsed = now.timeIntervalSince(entry.at)
        let (status, message): (String, String?) = switch elapsed {
        case _ where entry.scenario == "ratelimited":
            ("SEND_FAILED", "Nie udało się wysłać: Apple chwilowo ogranicza liczbę wysyłek (TooManyRequests)")
        case ..<5: ("SENT", nil)
        case ..<14: ("TRIO_ACCEPTED", nil)
        default:
            switch entry.scenario {
            case "rejected":
                // As long as Trio's own messages get: the screen shows a short reason and keeps this under "Szczegóły".
                ("REJECTED", "Błąd: Bolus failed: the pump did not respond to the bolus command (communication timeout after 3 retries). The bolus was not delivered; check the pump connection in Trio and try again.")
            case "partial":
                ("PARTIAL", "Węglowodany zapisane w Trio, bolus odrzucony: przekroczyłby maksymalne IOB w Trio (5 j, teraz 3.4 j)")
            case "noreply" where elapsed >= 24:
                ("NO_REPLY", "Trio nie odpowiedziało na czas.")
            case "noreply":
                ("TRIO_ACCEPTED", nil)
            default:
                ("SUCCEEDED", nil)
            }
        }
        let iso = { (date: Date) in ISO8601DateFormatter().string(from: date) }
        let json: [String: Any?] = [
            "id": entry.id,
            "status": status,
            "status_message": message,
            "source": entry.draft.source.rawValue,
            "carbs_g": entry.draft.carbsG,
            "insulin_u": NSDecimalNumber(decimal: entry.draft.insulinU).doubleValue,
            "icr_g_per_u": 8,
            "follows_command_id": entry.draft.followsCommandID,
            "sent_by_me": true,
            "authorized_at": iso(entry.at),
            "send_deadline": iso(entry.at.addingTimeInterval(60)),
            "sent_at": iso(entry.at),
            "answered_at": elapsed >= 14 ? iso(entry.at.addingTimeInterval(14)) : nil,
            // "Zapisz jako posiłek": linked to the Meals tab's Bolus meal 10 s after Trio's answer, as the server does
            // once the loop's entry is in Nightscout ("Opisz posiłek" waits, then opens its chat).
            "meal_record_id": entry.draft.createMeal && status == "SUCCEEDED" && elapsed >= 24 ? (Self.bolusMealJoinedTo ?? entry.mealID) : nil,
            "warnings": [Any](),
        ]
        let data = try! JSONSerialization.data(withJSONObject: json.compactMapValues { $0 })
        return try! JSONDecoder().decode(RemoteCommand.self, from: data)
    }
}

extension UIPreviewFixtureHTTPClient {
    /// The new Meals tab: a Bolus tab bolus with two reminders, a chat meal, an older one.
    private func mergeIDs(_ body: Data?) -> [String] {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return json["meal_ids"] as? [String] ?? []
    }

    /// The meal the others join: the burger (described) when ticked, else the first.
    private func mergeTarget(_ ids: [String]) -> String {
        ids.contains(Self.burgerMeal) ? Self.burgerMeal : ids.first ?? ""
    }

    /// Carbs and insulin of the journal's fixture meals (for a merged meal's sums).
    private func journalItemValues() -> [String: (carbs: Double, insulin: Double)] {
        ["meal-bolus": (45, 4.5), Self.burgerMeal: (36, 3.6), "meal-pizza": (60, 7.2), "meal-pancakes": (50, 5)]
    }

    fileprivate func journalItems() -> [String] {
        let (away, into) = lock.withLock { (mergedAway, mergedInto) }
        return baseJournalItems().filter { item in
            !away.contains { item.contains(#""meal_id":"\#($0)""#) }
        }.map { item in
            guard let sums = into.first(where: { item.contains(#""meal_id":"\#($0.key)""#) })?.value else { return item }
            return item
                .replacingOccurrences(of: #""carbs_g":[0-9.]+"#, with: #""carbs_g":\#(sums.carbs)"#, options: .regularExpression)
                .replacingOccurrences(of: #""insulin_total_u":[0-9.]+"#, with: #""insulin_total_u":\#(sums.insulin)"#, options: .regularExpression)
        }
    }

    private func baseJournalItems() -> [String] {
        [
            journalItem("meal-bolus", title: lock.withLock { mealsAccepted.contains("meal-bolus") } ? "Lody waniliowe" : nil, minutesAgo: 10, carbs: 45, insulin: 4.5, source: "BOLUS_SCREEN", reminders: bolusReminders()),
            journalItem(Self.burgerMeal, title: "Burger wołowy z frytkami", minutesAgo: 50, carbs: 36, insulin: 3.6, source: "CHAT", reminders: burgerReminders()),
            journalItem("meal-pizza", title: "Pizza margherita, 2 kawałki", minutesAgo: 300, carbs: 60, insulin: 7.2, source: "CHAT", reminders: #"{"id":"r-rise","kind":"SECOND_DOSE","trigger":"GLUCOSE_RISING","due_at":"\#(iso(-255 * 60))","wait_until":"\#(iso(-195 * 60))","status":"EXPIRED","enabled":true,"fired_at":null}"#),
            journalItem("meal-pancakes", title: "Naleśniki z serem", minutesAgo: 26 * 60, carbs: 50, insulin: 5, source: "CHAT", reminders: ""),
            journalItem("meal-soup", title: "Pomidorowa z makaronem", minutesAgo: 4 * 24 * 60, carbs: 35, insulin: 3.5, source: "CHAT", reminders: ""),
            journalItem("meal-sandwich", title: "Kanapka z serem żółtym", minutesAgo: 4 * 24 * 60 + 180, carbs: 30, insulin: 3, source: "CHAT", reminders: ""),
            journalItem("meal-d5", title: "Owsianka z bananem", minutesAgo: 5 * 24 * 60 + 120, carbs: 40, insulin: 4, source: "CHAT", reminders: ""),
            journalItem("meal-d6", title: "Spaghetti bolognese", minutesAgo: 6 * 24 * 60 + 120, carbs: 40, insulin: 4, source: "CHAT", reminders: ""),
            journalItem("meal-d7", title: "Placki ziemniaczane", minutesAgo: 7 * 24 * 60 + 120, carbs: 40, insulin: 4, source: "CHAT", reminders: ""),
            journalItem("meal-d8", title: "Ryż z kurczakiem", minutesAgo: 8 * 24 * 60 + 120, carbs: 40, insulin: 4, source: "CHAT", reminders: ""),
            journalItem("meal-d9", title: "Pierogi ruskie", minutesAgo: 9 * 24 * 60 + 120, carbs: 40, insulin: 4, source: "CHAT", reminders: ""),
            journalItem("meal-d10", title: "Kanapki z szynką", minutesAgo: 10 * 24 * 60 + 120, carbs: 40, insulin: 4, source: "CHAT", reminders: ""),
        ]
    }

    /// The reminders as they were switched on the meal's page.
    private func withSwitches(_ reminders: String) -> String {
        lock.withLock { mealRemindersOff }.reduce(reminders) { json, id in
            json.replacingOccurrences(of: #"("id":"\#(id)"[^}]*"status":")WAITING"#, with: "$1OFF", options: .regularExpression)
        }
    }

    fileprivate func bolusReminders() -> String {
        withSwitches(#"{"id":"r-second","kind":"SECOND_DOSE","trigger":"AFTER_MINUTES","due_at":"\#(iso(20 * 60))","wait_until":null,"status":"WAITING","enabled":true,"fired_at":null},{"id":"wbt","kind":"WBT","trigger":"AFTER_MINUTES","due_at":"\#(iso(140 * 60))","wait_until":null,"status":"WAITING","enabled":true,"fired_at":null}"#)
    }

    /// The burger's split bolus: its second part came now (its card gives it), the WBT is still to come.
    fileprivate func burgerReminders() -> String {
        withSwitches(#"{"id":"\#(Self.burgerPlan)","kind":"PLANNED_PART","trigger":"AFTER_MINUTES","due_at":"\#(iso(-60))","wait_until":null,"status":"DUE_NOW","enabled":true,"fired_at":"\#(iso(-60))"},{"id":"wbt","kind":"WBT","trigger":"AFTER_MINUTES","due_at":"\#(iso(100 * 60))","wait_until":null,"status":"WAITING","enabled":true,"fired_at":null}"#)
    }

    fileprivate func burgerOverview() -> String {
        let item = journalItem(Self.burgerMeal, title: "Burger wołowy z frytkami", minutesAgo: 50, carbs: 60, insulin: 3.6, source: "CHAT", reminders: burgerReminders())
        let values = [128, 130, 133, 140, 146, 150, 152, 149, 146, 143, 141, 140, 141, 141]
        let readings = values.enumerated().map { index, value in #"{"observed_at":"\#(iso(-66 * 60 + Double(index) * 5 * 60))","glucose_mgdl":\#(value)}"# }.joined(separator: ",")
        let bolus = #"{"at":"\#(iso(-50 * 60))","insulin_u":3.6,"carbs_g":36,"kind":"MEAL","source":"GLUCOMIND","author_name":"Piotr"}"#
        let macros = #"{"carbs":{"grams":60,"origin":"CAREGIVER"},"protein":{"grams":32,"origin":"CAREGIVER"},"fat":{"grams":44,"origin":"CAREGIVER"}}"#
        // GLUCOMIND_UI_FIXTURES_MEAL_GIVEN=1: another caregiver gave insulin since the meal's start (the amber card).
        let given = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_MEAL_GIVEN"] != nil
            ? #"{"since":"\#(iso(-50 * 60))","total_u":1.2,"doses":[{"at":"\#(iso(-26 * 60))","insulin_u":1.2,"by":"Ewa"}],"line":"⚠️ Od \#(clock(-50 * 60)) podano już 1,2 j (\#(clock(-26 * 60)), Ewa)."}"#
            : #"{"since":"\#(iso(-50 * 60))","total_u":0,"doses":[],"line":"Żaden z opiekunów nie podał jeszcze tej dawki."}"#
        return #"{"patient_id":"\#(Self.patientID)","overview":\#(item.dropLast()),"short_name":"Burger wołowy","description":"Burger wołowy z frytkami i sosem BBQ","macros":\#(macros),"glucose":[\#(readings)],"boluses":[\#(bolus)],"given_since_start":\#(given)}}"#
    }

    fileprivate func journalItem(_ id: String, title: String?, minutesAgo: Double, carbs: Double, insulin: Double, source: String, reminders: String, extra: String = "") -> String {
        let titleJSON = title.map { "\"\($0)\"" } ?? "null"
        let conversation = source == "CHAT" ? "\"conv-long\"" : "null"
        return #"{"meal_id":"\#(id)","started_at":"\#(iso(-minutesAgo * 60))","title":\#(titleJSON),"carbs_g":\#(carbs),"insulin_total_u":\#(insulin),"source":"\#(source)","conversation_id":\#(conversation),"has_macros":\#(title != nil),"reminders":[\#(reminders)]\#(extra)}"#
    }

    fileprivate func clock(_ offsetSeconds: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date().addingTimeInterval(offsetSeconds))
    }

    /// GLUCOMIND_UI_FIXTURES_COVERAGE=covered|single|planned|held|gap|inflight|excess|neighbour: the pizza page's
    /// meal-coverage.v1 bar in that state (the server writes these texts the same way); absent: no bar.
    fileprivate func mealCoverageFixture() -> String {
        let quoted = { (text: String) in "\"" + text + "\"" }
        let seg = { (kind: String, units: Double, at: Double?) -> String in
            let time = at.map { quoted(self.iso($0 * 60)) } ?? "null"
            return "{\"kind\":\"\(kind)\",\"insulin_u\":\(units),\"at\":\(time)}"
        }
        let neighbour = #"{"meal_id":"meal-bolus","started_at":"\#(iso(-277 * 60))","insulin_u":2.4,"carbs_g":20,"line":"O \#(clock(-277 * 60)) zapisano osobny posiłek: 2,4 j na 20 g."}"#
        let make = { (headline: String, segments: [String], excess: Double, notes: [String], neighbours: [String]) -> String in
            let list = notes.map(quoted).joined(separator: ",")
            return #"{"version":"meal-coverage.v1","headline":"\#(headline)","segments":[\#(segments.joined(separator: ","))],"excess_u":\#(excess),"notes":[\#(list)],"accessibility_label":"Insulina na węglowodany: \#(headline)","neighbours":[\#(neighbours.joined(separator: ","))]}"#
        }
        switch ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_COVERAGE"] {
        case "covered"?: return make("6 j na 60 g", [seg("GIVEN", 2, -300), seg("GIVEN", 2, -290), seg("GIVEN", 2, -280)], 0, [], [])
        case "single"?: return make("6 j na 60 g · jedna dawka", [], 0, [], [])
        case "planned"?: return make("3 j podane · 3 j o \(clock(30 * 60))", [seg("GIVEN", 3, -300), seg("PLANNED", 3, 30)], 0, [], [])
        case "held"?: return make("4,6 j na 60 g", [seg("GIVEN", 4.6, -300), seg("HELD", 1.4, nil)], 0, ["1,4 j mniej: insulina z wcześniejszych dawek jeszcze działała."], [])
        case "gap"?: return make("4 j z 6 j", [seg("GIVEN", 2, -300), seg("GIVEN", 2, -290), seg("GAP", 2, nil)], 0, [], [])
        case "inflight"?: return make("6 j na 60 g", [seg("GIVEN", 4.8, -300), seg("IN_FLIGHT", 1.2, -2)], 0, ["1,2 j o \(clock(-2 * 60)): sprawdzam, czy doszło."], [])
        case "excess"?: return make("6 j na 60 g", [seg("GIVEN", 3, -300), seg("GIVEN", 3, -290)], 1.5, [], [])
        case "neighbour"?: return make("3,8 j na 32 g", [seg("GIVEN", 1.2, -300), seg("GIVEN", 1.2, -293), seg("GIVEN", 1.4, -282)], 0, [], [neighbour])
        default: return "null"
        }
    }

    fileprivate func mealOverview(_ id: String) -> String {
        let isBolus = id == "meal-bolus"
        let start: Double = isBolus ? -10 : -300
        let values: [Int] = isBolus ? [150, 141, 134, 128, 131, 136, 141] : [118, 125, 150, 178, 198, 212, 205, 190, 170, 150, 128, 105, 85, 68, 82, 100, 112]
        let step: Double = isBolus ? 5 : 20
        let readings = values.enumerated().map { index, value in #"{"observed_at":"\#(iso((start - (isBolus ? 15 : 20)) * 60 + Double(index) * step * 60))","glucose_mgdl":\#(value)}"# }.joined(separator: ",")
        let item = isBolus
            ? journalItem(id, title: nil, minutesAgo: 10, carbs: 45, insulin: 4.5, source: "BOLUS_SCREEN", reminders: bolusReminders())
            : journalItem(id, title: "Pizza margherita, 2 kawałki", minutesAgo: 300, carbs: 60, insulin: 7.2, source: "CHAT", reminders: "")
        let boluses = isBolus
            // A second part a minute later (one label column with the first).
            ? #"{"at":"\#(iso(-10 * 60))","insulin_u":4.5,"carbs_g":45,"kind":"MEAL","source":"GLUCOMIND","author_name":"Piotr"},{"at":"\#(iso(-9 * 60))","insulin_u":0.2,"carbs_g":1,"kind":"MEAL","source":"GLUCOMIND","author_name":"Piotr"}"#
            : #"{"at":"\#(iso(-300 * 60))","insulin_u":6,"carbs_g":60,"kind":"MEAL","source":"GLUCOMIND","author_name":"Piotr"},{"at":"\#(iso(-255 * 60))","insulin_u":1.2,"carbs_g":12,"kind":"OTHER","source":"GLUCOMIND","author_name":"Ewa"}"#
        let timeline = isBolus
            ? #"{"at":"\#(iso(-10 * 60))","type":"BOLUS","bolus":{"at":"\#(iso(-10 * 60))","insulin_u":4.5,"carbs_g":45,"kind":"MEAL","source":"GLUCOMIND","author_name":"Piotr"}},{"at":"\#(iso(20 * 60))","type":"REMINDER","reminder":{"id":"r-second","kind":"SECOND_DOSE","trigger":"AFTER_MINUTES","due_at":"\#(iso(20 * 60))","wait_until":null,"status":"WAITING","enabled":true,"fired_at":null}},{"at":"\#(iso(140 * 60))","type":"REMINDER","reminder":{"id":"wbt","kind":"WBT","trigger":"AFTER_MINUTES","due_at":"\#(iso(140 * 60))","wait_until":null,"status":"WAITING","enabled":true,"fired_at":null}}"#
            : #"{"at":"\#(iso(-300 * 60))","type":"BOLUS","bolus":{"at":"\#(iso(-300 * 60))","insulin_u":6,"carbs_g":60,"kind":"MEAL","source":"GLUCOMIND","author_name":"Piotr"}}"#
        let description = isBolus ? "null" : #""Pizza margherita, 2 kawałki","short_name":"Pizza margherita""#
        let given = isBolus
            ? #"{"since":"\#(iso(-10 * 60))","total_u":0,"doses":[],"line":"Żaden z opiekunów nie podał jeszcze tej dawki."}"#
            : #"{"since":"\#(iso(-300 * 60))","total_u":1.2,"doses":[{"at":"\#(iso(-255 * 60))","insulin_u":1.2,"by":"Ewa"}],"line":"⚠️ Od \#(clock(-300 * 60)) podano już 1,2 j (\#(clock(-255 * 60)), Ewa)."}"#
        let coverage = isBolus ? "null" : mealCoverageFixture()
        return #"{"patient_id":"\#(Self.patientID)","overview":\#(item.dropLast()),"meal_coverage":\#(coverage),"description":\#(description),"macros":\#(isBolus ? #"{"carbs":{"grams":null,"origin":null},"protein":{"grams":null,"origin":null},"fat":{"grams":null,"origin":null}}"# : #"{"carbs":{"grams":60,"origin":"CAREGIVER"},"protein":{"grams":22,"origin":"CAREGIVER"},"fat":{"grams":26,"origin":"CAREGIVER"}}"#),"status":"CONFIRMED","trusted":true,"content_revision":1,"has_photo":false,"glucose":[\#(readings)],"boluses":[\#(boluses)],"timeline":[\#(timeline)],"given_since_start":\#(given)}}"#
    }
    /// GLUCOMIND_UI_FIXTURES_PREDICTION=on draws the line; any other value is a hidden reason. With plan markers and a late-rise window.
    static func predictionAnswer(patientID: String) -> String {
        let reason = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_PREDICTION"].flatMap { $0 == "on" ? nil : $0 }
        let origin = Date().addingTimeInterval(-180)
        let format = ISO8601DateFormatter()
        let points = [(15, 128, 112, 146), (30, 134, 110, 160), (45, 139, 104, 176), (60, 142, 100, 186), (75, 144, 96, 192), (90, 145, 94, 198)]
            .map { #"{"at":"\#(format.string(from: origin.addingTimeInterval(Double($0.0) * 60)))","value":\#($0.1),"low":\#($0.2),"high":\#($0.3)}"# }
            .joined(separator: ",")
        let hidden = reason.map { #""\#($0)""# } ?? "null"
        let at = { (minutes: Double) in format.string(from: Date().addingTimeInterval(minutes * 60)) }
        let plan = #"[{"kind":"BOLUS_PART","at":"\#(at(40))","title":null,"state":"PLANNED"},{"kind":"WBT_INSULIN","at":"\#(at(110))","title":null,"state":"PLANNED"},{"kind":"PLANNED_MEAL","at":"\#(at(160))","title":"Obiad","state":"PLANNED"}]"#
        let rise = #"[{"meal_id":"m1","from":"\#(at(55))","to":"\#(at(175))","insulin_planned":true,"insulin_given":false}]"#
        return #"{"patient_id":"\#(patientID)","prediction":{"loop":{"glucose":{"at":"\#(format.string(from: origin))","value":124}},"line":{"points":[\#(reason == nil ? points : "")],"hidden_reason":\#(hidden)},"plan":\#(plan),"late_rise":\#(rise)}}"#
    }

}

#endif
