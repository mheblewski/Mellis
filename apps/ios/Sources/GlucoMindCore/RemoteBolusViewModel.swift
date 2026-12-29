import Combine
import Foundation

/// What the confirmation shows (W4): the exact values, the data behind them and the warnings to acknowledge.
public struct RemoteBolusConfirmation: Equatable, Identifiable {
    /// Kept when the caregiver changes the values in the confirmation, so the sheet stays open.
    public let id: UUID
    public let draftBase: RemoteBolusDraftBase
    public let preview: RemoteCommandPreview
    /// When this phone got the preview: older than RemoteBolusViewModel.previewMaxAge, it is read again before sending.
    public let checkedAt: Date
    /// Why the slide did not send (the data were read again): shown above the slider.
    public let notice: String?
    /// The data are being read again: the slider waits.
    public let isRechecking: Bool

    public init(id: UUID = UUID(), draftBase: RemoteBolusDraftBase, preview: RemoteCommandPreview, checkedAt: Date = Date(), notice: String? = nil, isRechecking: Bool = false) {
        self.id = id
        self.draftBase = draftBase
        self.preview = preview
        self.checkedAt = checkedAt
        self.notice = notice
        self.isRechecking = isRechecking
    }

    /// [Podaj] only without blocks, and not while the data are read again.
    public var canConfirm: Bool { preview.blocks.isEmpty && !isRechecking }

    public var carbsG: Int { draftBase.carbsG }
    public var insulinU: Decimal { draftBase.insulinU }

    public static func == (lhs: RemoteBolusConfirmation, rhs: RemoteBolusConfirmation) -> Bool {
        lhs.id == rhs.id && lhs.draftBase == rhs.draftBase && lhs.preview == rhs.preview && lhs.notice == rhs.notice && lhs.isRechecking == rhs.isRechecking
    }

    public var draft: RemoteCommandDraft {
        var draft = RemoteCommandDraft(
            source: draftBase.source,
            carbsG: draftBase.carbsG,
            insulinU: draftBase.insulinU,
            conversationID: draftBase.conversationID,
            proposalID: draftBase.proposalID,
            meal: draftBase.meal,
            followsCommandID: draftBase.followsCommandID,
            acknowledgedWarnings: preview.warnings.map(\.acknowledgementKey),
            confirmedAt: ServerDate.parse(preview.context.now),
            pumpBolusStep: preview.pumpBolusStep,
            wbtMealID: draftBase.wbtMealID,
            plannedBolusID: draftBase.plannedBolusID
        )
        draft.rescueAlertID = draftBase.rescueAlertID
        draft.rescueProposalID = draftBase.rescueProposalID
        return draft
    }
}

/// The values a confirmation is for, wherever they came from (the Bolus tab, a chat card, a new meal).
public struct RemoteBolusDraftBase: Equatable {
    public let source: RemoteCommandSource
    public let carbsG: Int
    public let insulinU: Decimal
    public let conversationID: String?
    public let proposalID: String?
    public let meal: RemoteCommandMeal?
    /// A retry of the command Trio refused (the bolus alone when its carbs were stored).
    public let followsCommandID: String?
    /// When the refused command it follows was sent: loop data older than that say nothing about it (role review).
    public var followsAt: Date? = nil
    /// The refused attempt's carbs that are probably in the loop already (a pump that did not answer): sent as 0 g.
    public var carbsMaybeInLoopG: Int? = nil
    /// The WBT window's meal: the carbs-equivalent and bolus are its WBT.
    public let wbtMealID: String?
    /// The planned second part of a split meal bolus: its carbs and bolus join that meal.
    public let plannedBolusID: String?
    /// The chat card's own warnings (a forecast low for its amounts, fast carbs advised …), shown in the confirmation
    /// next to the live checks; they were made for `cardCarbsG` / `cardInsulinU`.
    public var cardWarnings: [RemoteCommandNotice] = []
    public var cardCarbsG: Int? = nil
    public var cardInsulinU: Decimal? = nil
    /// Rescue carbs (source .rescueCarbs): the alert or the chat card they answer.
    public var rescueAlertID: String? = nil
    public var rescueProposalID: String? = nil
    /// Until when the chat card behind this draft may be given (nil: no card, or one that never expires).
    public var proposalExpiresAt: Date? = nil

    /// The card behind this draft is past its validity: the server would refuse it (PROPOSAL_EXPIRED).
    public func proposalExpired(at now: Date) -> Bool {
        proposalExpiresAt.map { $0 <= now } ?? false
    }

    /// Rescue carbs to Trio: whole grams, no insulin, no meal.
    public static func rescueCarbs(grams: Int, conversationID: String?, alertID: String?, proposalID: String?) -> RemoteBolusDraftBase {
        var base = RemoteBolusDraftBase(source: .rescueCarbs, carbsG: grams, insulinU: 0, conversationID: conversationID)
        base.rescueAlertID = alertID
        base.rescueProposalID = proposalID
        return base
    }

    public var isRescue: Bool { source == .rescueCarbs }

    public init(source: RemoteCommandSource, carbsG: Int, insulinU: Decimal, conversationID: String? = nil, proposalID: String? = nil, meal: RemoteCommandMeal? = nil, followsCommandID: String? = nil, wbtMealID: String? = nil, plannedBolusID: String? = nil, cardWarnings: [RemoteCommandNotice] = []) {
        self.cardWarnings = cardWarnings
        if !cardWarnings.isEmpty {
            self.cardCarbsG = carbsG
            self.cardInsulinU = insulinU
        }
        self.followsCommandID = followsCommandID
        self.wbtMealID = wbtMealID
        self.plannedBolusID = plannedBolusID
        self.source = source
        self.carbsG = carbsG
        self.insulinU = insulinU
        self.conversationID = conversationID
        self.proposalID = proposalID
        self.meal = meal
    }

    /// The same command with other amounts.
    public func with(carbsG: Int, insulinU: Decimal) -> RemoteBolusDraftBase {
        var draft = RemoteBolusDraftBase(source: source, carbsG: carbsG, insulinU: insulinU, conversationID: conversationID, proposalID: proposalID, meal: meal, followsCommandID: followsCommandID, wbtMealID: wbtMealID, plannedBolusID: plannedBolusID)
        draft.cardWarnings = cardWarnings
        draft.cardCarbsG = cardCarbsG
        draft.cardInsulinU = cardInsulinU
        draft.rescueAlertID = rescueAlertID
        draft.rescueProposalID = rescueProposalID
        draft.proposalExpiresAt = proposalExpiresAt
        draft.followsAt = followsAt
        draft.carbsMaybeInLoopG = carbsMaybeInLoopG
        return draft
    }

    /// The card's warnings still describe these amounts (the caregiver did not change them).
    public func cardWarningsMatch(carbsG: Int, insulinU: Decimal) -> Bool {
        cardCarbsG == carbsG && cardInsulinU == insulinU
    }
}

public enum RemoteBolusSendState: Equatable {
    case idle
    case checking
    case sending
    case sent(RemoteCommand)
    case failed(String)
}

/// Amounts typed in the confirmation, rounded down to the bolus step as they are checked.
public struct RemoteBolusAmounts: Equatable {
    public let carbsG: Int
    public let insulinU: Decimal
}

/// The phone's own limits and pump step for a patient's loop (TrioRemoteSettings, LoopRemoteSettings).
public protocol RemoteCommandLimits {
    var bolusIncrement: Decimal { get }
    func limitProblem(carbsG: Int, insulinU: Decimal) -> String?
}

extension TrioRemoteSettings: RemoteCommandLimits {}
extension LoopRemoteSettings: RemoteCommandLimits {}

/// Confirmation and sending, shared by every place a dose can be given from.
@MainActor
public final class RemoteBolusFlow: ObservableObject {
    @Published public var confirmation: RemoteBolusConfirmation? {
        didSet {
            // Another confirmation (or none): what was typed in the previous one does not apply.
            if confirmation?.id != oldValue?.id { typedAmounts = nil; checkError = nil }
        }
    }
    @Published public private(set) var state: RemoteBolusSendState = .idle {
        // Every new state clears it; the data-changed refusal sets it right after its own state.
        didSet { lastFailureDataChanged = false }
    }
    /// The last failure was the server's "data changed while sending" refusal (bolus-not-sent.v1: the sheet, not a line).
    public private(set) var lastFailureDataChanged = false
    /// Apple refused the last push as too many (429): until then nothing is sent and the sliders stay off. The app's
    /// estimate, not Apple's word.
    @Published public private(set) var retryAt: Date?
    /// What did not go out, for the line above the wait.
    @Published public private(set) var retryFailure = ""
    private var retryWaitTask: Task<Void, Never>?
    /// The amounts last typed in the open confirmation (nil: none typed). Until their check is back the confirmation is
    /// still for other values and cannot be sent.
    @Published public private(set) var typedAmounts: RemoteBolusAmounts?
    /// Why the check of the typed amounts failed: shown in the sheet, which cannot send until a check succeeds.
    @Published public private(set) var checkError: String?

    /// The confirmation is for what was typed last and its check succeeded: only then the slider may send it.
    public var confirmationIsCurrent: Bool {
        guard let confirmation, checkError == nil else { return false }
        guard let typedAmounts else { return true }
        return typedAmounts == RemoteBolusAmounts(carbsG: confirmation.carbsG, insulinU: confirmation.insulinU)
    }

    /// The patient every command of this flow is for: named on the confirmation, in Face ID and the notifications.
    public let patientID: String
    @Published public var patientName: String?
    private let api: RemoteCommandsAPI
    /// This phone's settings for the patient's loop (Trio's or Loop's), read when needed: the loop may change.
    private let limits: () -> RemoteCommandLimits?
    private let makeSender: () -> RemoteCommandSending
    private let now: () -> Date
    /// This phone's DIY acknowledgement (DIYAcknowledgement, scope .remoteBolus); nil: none asked (tests, previews).
    private let acknowledgement: DIYAcknowledgementStoring?
    /// The acknowledgement was accepted on this phone: until then the confirmation asks for it and nothing is sent.
    @Published public private(set) var bolusAcknowledged: Bool

    public init(patientID: String, patientName: String? = nil, api: RemoteCommandsAPI, limits: @escaping () -> RemoteCommandLimits?, acknowledgement: DIYAcknowledgementStoring? = nil, makeSender: @escaping () -> RemoteCommandSending, now: @escaping () -> Date = Date.init) {
        self.patientName = patientName
        self.patientID = patientID
        self.api = api
        self.limits = limits
        self.makeSender = makeSender
        self.now = now
        self.acknowledgement = acknowledgement
        self.bolusAcknowledged = acknowledgement?.isAccepted(.remoteBolus) ?? true
    }

    /// "Rozumiem i akceptuję" in the confirmation: remembered on this phone, for every patient.
    public func acceptBolusAcknowledgement() {
        acknowledgement?.acceptIfNeeded(.remoteBolus, at: now())
        bolusAcknowledged = true
    }

    /// Read again (another screen of this phone may have accepted it meanwhile).
    public func refreshBolusAcknowledgement() {
        let accepted = acknowledgement?.isAccepted(.remoteBolus) ?? true
        if accepted != bolusAcknowledged { bolusAcknowledged = accepted }
    }

    /// Trio's settings only (tests, previews).
    public convenience init(patientID: String, patientName: String? = nil, api: RemoteCommandsAPI, settingsStore: TrioRemoteSettingsStore, acknowledgement: DIYAcknowledgementStoring? = nil, makeSender: @escaping () -> RemoteCommandSending, now: @escaping () -> Date = Date.init) {
        self.init(patientID: patientID, patientName: patientName, api: api, limits: { (try? settingsStore.load(patientID: patientID)) ?? nil }, acknowledgement: acknowledgement, makeSender: makeSender, now: now)
    }

    /// A card's dose refused as expired (by this phone or the server): the chat reads the card's state again.
    public let proposalExpired = PassthroughSubject<String, Never>()

    /// Device mode: fetches the signing challenge as soon as a confirmation opens (the bolus key signs it at [Podaj]).
    public var prepareSigning: (() async -> Void)?
    /// Reads the loop's address ahead (Trio: TrioTargetCache), so sending goes straight to Face ID.
    public var prefetchTarget: (@MainActor () async -> Void)?

    static let expiredNotice = "Karta jest nieaktualna: glukoza i IOB mogły się zmienić. Przelicz dawkę na aktualnych danych."

    /// The pump's step from the last check (Trio reports it to Nightscout); it wins over this phone's setting.
    public private(set) var pumpBolusStep: Decimal?

    public var bolusStep: Decimal {
        pumpBolusStep ?? limits()?.bolusIncrement ?? Decimal(string: "0.05")!
    }

    /// The phone's own limits for these amounts (settings of this patient); nil when they fit or nothing is set.
    public func limitProblem(carbsG: Int, insulinU: Decimal) -> String? {
        limits()?.limitProblem(carbsG: carbsG, insulinU: insulinU)
    }

    /// Remembers the pump's step a check reported.
    public func adopt(_ preview: RemoteCommandPreview) {
        if let step = preview.pumpBolusStep { pumpBolusStep = step }
    }

    /// Checks the exact values with fresh data and opens the confirmation; blocks are shown there and keep [Podaj] off.
    public func prepare(_ base: RemoteBolusDraftBase) async {
        // A card past its validity (the chat not refreshed since) never opens a confirmation.
        if base.proposalExpired(at: now()) {
            expire(base)
            return
        }
        state = .checking
        do {
            var (rounded, preview) = try await check(base)
            // The check may report a coarser pump step than assumed: rounded down again and checked again.
            let again = RemoteCommandFormat.roundDown(rounded.insulinU, step: bolusStep)
            if again != rounded.insulinU {
                (rounded, preview) = try await check(rounded)
            }
            // A retry is counted on the data of now (diabetologist review 2026-11-12): when the calculator lowers the
            // refused dose (glucose, trend or IOB changed since), the confirmation opens with the lower one and says so.
            var notice: String? = nil
            if base.followsCommandID != nil, let lower = Self.retryLowered(preview, sent: rounded.insulinU, step: bolusStep) {
                let before = rounded.insulinU
                (rounded, preview) = try await check(rounded.with(carbsG: rounded.carbsG, insulinU: lower))
                notice = "Dawka przeliczona na teraz: \(RemoteCommandFormat.units(NSDecimalNumber(decimal: rounded.insulinU).doubleValue)) j (wcześniej \(RemoteCommandFormat.units(NSDecimalNumber(decimal: before).doubleValue)) j)."
            }
            state = .idle
            confirmation = RemoteBolusConfirmation(draftBase: rounded, preview: preview, checkedAt: now(), notice: notice)
            if let prepareSigning { Task { await prepareSigning() } }
        } catch {
            state = .failed(error.remoteCommandRefusal ?? "Nie udało się sprawdzić danych pacjenta.")
        }
    }

    /// The calculator's dose now, when it is below the refused one by a step or more (lowering only); nil otherwise.
    static func retryLowered(_ preview: RemoteCommandPreview, sent: Decimal, step: Decimal) -> Decimal? {
        guard sent > 0, let calculated = preview.dose_calculation?.default_u else { return nil }
        let lower = RemoteCommandFormat.roundDown(Decimal(calculated), step: step)
        return lower + step <= sent ? max(0, lower) : nil
    }

    /// A chat card's dose may be finer than the pump step: rounded down, never up, then checked.
    private func check(_ base: RemoteBolusDraftBase) async throws -> (RemoteBolusDraftBase, RemoteCommandPreview) {
        let rounded = base.with(carbsG: base.carbsG, insulinU: RemoteCommandFormat.roundDown(base.insulinU, step: bolusStep))
        let preview = try await api.previewRemoteCommand(patientID: patientID, carbsG: rounded.carbsG, insulinU: rounded.insulinU, bolusStep: bolusStep, mealInMinutes: nil, proposalID: rounded.proposalID, source: rounded.source, plannedBolusID: rounded.plannedBolusID)
        adopt(preview)
        return (rounded, preview)
    }

    /// The caregiver changed the values in the confirmation: checked again, the sheet stays. Until the check is back
    /// (and when it fails) the confirmation is not current, so the old values are never sent under the new ones.
    public func update(carbsG: Int, insulinU: Decimal) async {
        guard let current = confirmation else { return }
        // A typed dose is rounded down to the pump step (never up).
        let insulinU = RemoteCommandFormat.roundDown(insulinU, step: bolusStep)
        let requested = RemoteBolusAmounts(carbsG: carbsG, insulinU: insulinU)
        typedAmounts = requested
        checkError = nil
        let base = current.draftBase.with(carbsG: carbsG, insulinU: insulinU)
        do {
            let preview = try await api.previewRemoteCommand(patientID: patientID, carbsG: carbsG, insulinU: insulinU, bolusStep: bolusStep, mealInMinutes: nil, proposalID: base.proposalID, source: base.source, plannedBolusID: base.plannedBolusID)
            adopt(preview)
            // A newer check (other amounts typed meanwhile) or another confirmation wins over this answer.
            guard confirmation?.id == current.id, typedAmounts == requested else { return }
            confirmation = RemoteBolusConfirmation(id: current.id, draftBase: base, preview: preview, checkedAt: now())
        } catch {
            // A check replaced by the next keystroke says nothing; the confirmation stays not current meanwhile.
            guard !Task.isCancelled, confirmation?.id == current.id, typedAmounts == requested else { return }
            checkError = error.remoteCommandRefusal ?? "Nie udało się sprawdzić dawki. Sprawdź połączenie i spróbuj ponownie."
        }
    }

    /// "Sprawdź ponownie" after a failed check: the amounts typed last, checked again.
    public func recheck() async {
        guard let typedAmounts else { return }
        await update(carbsG: typedAmounts.carbsG, insulinU: typedAmounts.insulinU)
    }

    /// Sends without a confirmation sheet (the Bolus tab is the confirmation itself).
    public func send(_ draft: RemoteCommandDraft) async {
        refreshBolusAcknowledgement()
        guard bolusAcknowledged else {
            state = .failed(DIYAcknowledgement.requiredMessage)
            return
        }
        guard retryAt == nil else { return }
        state = .sending
        let outcome = await makeSender().send(draft)
        // The outcome's name only: its message can name the dose.
        DiagnosticLog.shared.record(.remote, "command_send_finished", ["outcome": outcome.diagnosticName, "source": draft.proposalID == nil ? "form" : "card"])
        switch outcome {
        case let .sent(command):
            state = .sent(command)
        case let .proposalExpired(message):
            state = .failed(message)
            if let id = draft.proposalID { proposalExpired.send(id) }
        case let .notSent(message), let .sendFailed(message):
            state = .failed(message)
        case let .dataChanged(message):
            state = .failed(message)
            lastFailureDataChanged = true
        case let .rateLimited(message, retryAt):
            state = .failed(message)
            startRetryWait(until: retryAt, draft: draft)
        }
    }

    public func cancel() {
        confirmation = nil
        state = .idle
    }

    /// [Podaj] in the confirmation: Face ID, the server, the push. Data older than the Bolus tab allows (the sheet open a
    /// while) are read again first and the caregiver slides again: the server notices only changed warnings.
    /// Insulin while glucose is below 70 or a low is near (INSULIN_WHILE_LOW): the slide asks once more, separately,
    /// before Face ID (dose-calculator.v1).
    public var confirmationNeedsLowGlucoseStep: Bool {
        confirmation.map(confirmationNeedsLowGlucoseStepFor) ?? false
    }

    private func confirmationNeedsLowGlucoseStepFor(_ confirmation: RemoteBolusConfirmation) -> Bool {
        confirmation.insulinU > 0 && confirmation.preview.warnings.contains(where: \.needsSeparateConfirmation)
    }

    public func confirm(lowGlucoseConfirmed: Bool = false, pumpChecked: Bool = false) async {
        guard let confirmation, confirmation.canConfirm, confirmationIsCurrent, retryAt == nil else { return }
        refreshBolusAcknowledgement()
        guard bolusAcknowledged else { return }
        if confirmation.insulinU > 0, confirmation.preview.warnings.needsStep(lowGlucoseConfirmed: lowGlucoseConfirmed, pumpChecked: pumpChecked) { return }
        if confirmation.draftBase.proposalExpired(at: now()) {
            self.confirmation = nil
            expire(confirmation.draftBase)
            return
        }
        if now().timeIntervalSince(confirmation.checkedAt) > RemoteBolusViewModel.previewMaxAge {
            await refreshStaleData(confirmation)
            return
        }
        self.confirmation = nil
        state = .sending
        var draft = confirmation.draft
        draft.lowGlucoseConfirmed = lowGlucoseConfirmed && confirmation.insulinU > 0 && confirmation.preview.warnings.asksAboutLow
        draft.pumpChecked = pumpChecked && confirmation.insulinU > 0 && confirmation.preview.warnings.asksAboutPump
        switch await makeSender().send(draft) {
        case let .sent(command):
            state = .sent(command)
        case let .proposalExpired(message):
            state = .failed(message)
            if let id = confirmation.draftBase.proposalID { proposalExpired.send(id) }
        case let .notSent(message), let .sendFailed(message):
            state = .failed(message)
        case let .dataChanged(message):
            state = .failed(message)
            lastFailureDataChanged = true
        case let .rateLimited(message, retryAt):
            state = .failed(message)
            startRetryWait(until: retryAt, draft: draft)
        }
    }

    public func reset() {
        state = .idle
    }

    private func startRetryWait(until date: Date, draft: RemoteCommandDraft) {
        retryFailure = draft.insulinU > 0 ? "Bolus nie został wysłany" : "Węglowodany nie zostały wysłane"
        retryAt = date
        retryWaitTask?.cancel()
        retryWaitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.retryWaitEnded(date)
        }
    }

    /// The wait after Apple's 429 is over: its line and the failure go, the amounts stay.
    func retryWaitEnded(_ endedAt: Date) {
        guard retryAt == endedAt else { return }
        retryAt = nil
        if case .failed = state { state = .idle }
    }

    /// Nothing is sent for an expired card; the chat reads it again (it then shows "Przelicz na aktualnych danych").
    private func expire(_ base: RemoteBolusDraftBase) {
        state = .failed(Self.expiredNotice)
        if let id = base.proposalID { proposalExpired.send(id) }
    }

    static let recheckingNotice = "Odświeżam dane pacjenta…"
    static let recheckedNotice = "Dane pacjenta zostały odświeżone. Sprawdź i przesuń ponownie."
    static let recheckFailedNotice = "Nie udało się odświeżyć danych pacjenta. Przesuń ponownie, żeby spróbować jeszcze raz."

    /// The same values checked again with fresh data; the sheet stays and nothing is sent.
    private func refreshStaleData(_ current: RemoteBolusConfirmation) async {
        confirmation = RemoteBolusConfirmation(id: current.id, draftBase: current.draftBase, preview: current.preview, checkedAt: current.checkedAt, notice: Self.recheckingNotice, isRechecking: true)
        do {
            let (rounded, preview) = try await check(current.draftBase)
            guard confirmation?.id == current.id else { return }
            confirmation = RemoteBolusConfirmation(id: current.id, draftBase: rounded, preview: preview, checkedAt: now(), notice: Self.recheckedNotice)
        } catch {
            guard confirmation?.id == current.id else { return }
            confirmation = RemoteBolusConfirmation(id: current.id, draftBase: current.draftBase, preview: current.preview, checkedAt: current.checkedAt, notice: error.remoteCommandRefusal ?? Self.recheckFailedNotice)
        }
    }
}

/// What became of the command sent from the Bolus tab, followed until Trio's final answer. The form keeps the typed
/// amounts until then: cleared when the bolus was given, kept when Trio refused or did not answer, and only the carbs
/// cleared when Trio stored them but refused the bolus.
public enum RemoteBolusOutcome: Equatable {
    /// Sent and waiting for Trio: the form is locked.
    case waiting(RemoteCommand)
    case given(RemoteCommand)
    case refused(RemoteCommand, TrioReplyText)
    /// The carbs are in Trio, the bolus was refused: only the insulin stays on the form.
    case carbsOnly(RemoteCommand, TrioReplyText)
    /// Trio did not answer in time: the dose may or may not have been given.
    case noReply(RemoteCommand)
    /// The pump's answer was garbled and the loop's bolus did not reach Nightscout while the app checked: it may have
    /// been given (check the pump). Never offered again; turns into `given` if the bolus shows up later.
    case uncertain(RemoteCommand)

    public var command: RemoteCommand {
        switch self {
        case let .waiting(command), let .given(command), let .refused(command, _), let .carbsOnly(command, _), let .noReply(command), let .uncertain(command): return command
        }
    }

    public var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }

    /// The step reached while waiting: 0 sending, 1 sent (Trio has not answered), 2 Trio accepted and doses.
    public var step: Int {
        switch command.status {
        case "AUTHORIZED": return 0
        case "SENT": return 1
        default: return 2
        }
    }
}

/// A retry of a command Trio refused, set from the history: the bolus alone when Trio kept the carbs.
public struct RemoteBolusRetryTarget: Equatable {
    public let followsCommandID: String
    public let proposalID: String?
    public let conversationID: String?
    /// PARTIAL: the carbs are in Trio already, only insulin may be sent.
    public let carbsKept: Bool
}

/// The Bolus tab (W3, layout chosen 2026-10-19): carbs → insulin by ICR (editable on a keypad), the patient's data, and
/// a slider that sends at once (it is the confirmation itself); the history of commands next to it.
@MainActor
public final class RemoteBolusViewModel: ObservableObject {
    @Published public var carbsText = "" {
        didSet {
            guard carbsText != oldValue else { return }
            if !isSettingInsulin { dismissFinishedOutcome() }
            startOverIfEmptied()
            fillQuickDose()
            schedulePreview()
        }
    }
    /// Any change the caregiver makes to the dose is theirs, an emptied field too (no dose, or one about to be typed):
    /// the ICR dose comes back only with "przelicz z ICR", or once the whole form is empty.
    @Published public var insulinText = "" {
        didSet { if insulinText != oldValue && !isSettingInsulin { insulinEdited = true; dismissFinishedOutcome(); startOverIfEmptied(); schedulePreview() } }
    }
    @Published public private(set) var insulinEdited = false
    /// "Posiłek za 15 min": the carbs are eaten 15 min from now: the dose comes from the ICR of that time, Trio dates the
    /// carbs then (`scheduled_time`, the bolus starts now) and the chart has them then instead of the usual 10 min after
    /// the bolus (bolus-forecast.v3).
    @Published public var mealLater = false {
        // The caregiver's own change of the meal time: the dose of that time's ICR comes with its check.
        didSet {
            guard mealLater != oldValue else { return }
            // "Pora na posiłek" belongs to "Za 15 min": ticked with it (owner 2026-12-08, a meal time missed without
            // the push), back to "Teraz" it goes. The caregiver may untick it before sending.
            if reminderPlan.mealTime != mealLater { reminderPlan.mealTime = mealLater }
            fillQuickDose()
            schedulePreview()
        }
    }
    public static let mealLaterMinutes = 15
    /// "Przypomnij": what to remind about after this bolus (Bolus tab sends only; cleared with the form). A reminder
    /// needs a meal: setting one ticks "Zapisz jako posiłek", clearing them all puts the box back as it was before.
    @Published public var reminderPlan = BolusReminderPlan() {
        didSet {
            switch (!oldValue.needsMeal, !reminderPlan.needsMeal) {
            case (true, false):
                saveAsMealBeforeReminders = saveAsMeal
                saveAsMeal = true
            case (false, true):
                saveAsMeal = saveAsMealBeforeReminders ?? saveAsMeal
                saveAsMealBeforeReminders = nil
            default: break
            }
        }
    }
    /// "Zapisz jako posiłek": the dose becomes a meal of the Meals journal (Bolus tab, with carbs). Ticked by default
    /// (owner 2026-11-01) and after every cleared form; fixed while a reminder is set.
    @Published public var saveAsMeal = true
    private var saveAsMealBeforeReminders: Bool?
    /// The box follows the reminders while any is set (they belong to the meal).
    public var saveAsMealLocked: Bool { reminderPlan.needsMeal }
    @Published public private(set) var preview: RemoteCommandPreview?
    @Published public private(set) var previewError: String?
    @Published public private(set) var recentCommands: [RemoteCommand] = []
    @Published public private(set) var retry: RemoteBolusRetryTarget?
    /// The command sent from this tab and what became of it (nil before a send, and once the caregiver moves on).
    @Published public private(set) var outcome: RemoteBolusOutcome?
    /// How often the history is read while a command waits for Trio (live updates may be late or off).
    nonisolated public static let outcomePollInterval: TimeInterval = 2
    private var outcomeTask: Task<Void, Never>?
    /// Trio's final answer while it is shown on the steps (the last one resolves) before the card and the form change:
    /// the answer and the card would otherwise arrive in the same instant, and the last step would never be seen.
    @Published public private(set) var settling: RemoteCommand?
    /// How long the resolved steps stay (0 applies the answer at once).
    public var outcomeHold: TimeInterval = 0.9
    /// Commands sent from this tab as a meal ("Zapisz jako posiłek", or a retry of one): their given card offers
    /// "Opisz posiłek". Only this phone's, for as long as the tab lives (the Meals tab offers it for the rest).
    private var mealCommandIDs: Set<String> = []
    /// The server links the command to its meal once the loop's entry is in Nightscout, a while after Trio's answer:
    /// the history is read now and then until it does (live updates may be late or off).
    /// Every 10 s for the first 3 min, then every 30 s up to 15 min (2026-11-24: reading stopped after 3 min, and a
    /// link that came later reached the card only through live updates, which may be off: the loader stayed).
    nonisolated public static let mealLinkPollInterval: TimeInterval = 10
    nonisolated public static let mealLinkFastPollLimit: TimeInterval = 180
    nonisolated public static let mealLinkSlowPollInterval: TimeInterval = 30
    nonisolated public static let mealLinkPollLimit: TimeInterval = 15 * 60
    private var mealLinkTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    /// Why the slide did not send (data changed meanwhile): shown above the slider.
    @Published public private(set) var slideNotice: String?
    /// A slide that sent nothing (bolus-not-sent.v1, owner 2026-11-19): the card above the slider says that nothing went
    /// to the loop, why, and the risk. It goes with the next slide, a change of the amounts or a newer reading.
    @Published public private(set) var notSent: BolusNotSent?
    /// "Najpierw węglowodany" changed the form: what it changed, until "Cofnij", a change of the amounts or a send.
    @Published public private(set) var carbsFirst: BolusCarbsFirstChange?
    /// The Bolus tab is in front and the app is active: a refusal is a card and a haptic, never a notification.
    public var isOnScreen = false
    /// Posts "Bolus nie został wysłany" when the caregiver is not looking at the Bolus tab.
    /// Set by the Bolus screen (the app's notification center); nil in tests and previews, where nothing is posted.
    public var notSentNotifier: RemoteCommandNotifier?
    /// The patient's loop by name (set by the tab from its environment), for the notification's words.
    public var loopNames: LoopSystemNames = LoopSystemKind.trio.names
    private var isApplyingCarbsFirst = false
    /// The slide asked for insulin while glucose is below 70 or a low is near: the separate confirmation is open.
    @Published public var pendingLowGlucoseConfirmation = false

    public let flow: RemoteBolusFlow
    private let patientID: String
    private let api: RemoteCommandsAPI
    private let now: () -> Date
    private var previewTask: Task<Void, Never>?
    private var isSettingInsulin = false
    /// The form is being filled from a refused command: not the caregiver's typing.
    private var isApplyingRetry = false
    private var liveSubscription: AnyCancellable?
    private var flowSubscription: AnyCancellable?
    private var previewedAt: Date?
    /// The meal time the last check was for ("+15 min" or not): it changes the ICR and the carbs' date in Trio.
    private var previewedMealLater = false
    private var previewMealTimeMatches: Bool { previewedMealLater == (mealLater && (carbsG ?? 0) > 0) }
    /// Each check's number: only the newest one's answer is shown (an older one may arrive later).
    private var previewGeneration = 0

    /// The data behind the slider may be this old when it is slid; older data are read again first.
    nonisolated public static let previewMaxAge: TimeInterval = 120
    /// How old the ICR behind the dose counted on this phone may be (owner 2026-11-14: "podać od razu"): the ICR is the
    /// profile's and changes rarely; the server checks everything again when the dose is sent.
    nonisolated public static let icrMaxAge: TimeInterval = 30 * 60

    /// The last 3 hours of glucose for the chart on top (the dashboard's readings).
    @Published public private(set) var readings: [DashboardReading] = []
    /// The readings were asked for once (the chart shows its loader until then).
    @Published public private(set) var readingsLoaded = false
    private let glucoseHistory: (() async -> [DashboardReading])?
    /// The last check brought the chart's readings: nothing else needs reading for them.
    private var readingsCameWithPreview = false
    /// The glucose of the last dashboard read on this phone, until the first check answers.
    private let savedGlucose: RemoteCommandContextView.Glucose?
    /// The first try of the check being waited for.
    private var previewWaitStart: Date?
    /// The tab was opened or pulled: the next check's time is reported to the server.
    private var reportsNextPreview = false
    private var pendingTiming: RemoteCommandPreviewTiming?
    private let previewRetryDelays: [Duration]
    /// A check that failed on the connection is tried again by itself; the error shows only once these are used up.
    private var previewRetry: Task<Void, Never>?
    private var previewFailures = 0
    /// Reading everything again after opening or returning: an old glucose is not shown meanwhile.
    @Published public private(set) var isRereading = false
    /// The history this phone read: a command it waits for that the server settled drops its "Brak odpowiedzi".
    private let settled: @MainActor ([RemoteCommand]) -> Void
    /// Meals whose bolus push already left this phone for Loop (lowercased ids): the server knows only that Loop
    /// stored the carbs until Loop answers the bolus.
    @Published public private(set) var loopBolusSent: Set<String> = []
    private var loopBolusSubscription: AnyCancellable?

    public init(
        patientID: String,
        api: RemoteCommandsAPI,
        flow: RemoteBolusFlow,
        now: @escaping () -> Date = Date.init,
        glucoseHistory: (() async -> [DashboardReading])? = nil,
        savedReadings: [DashboardReading] = [],
        savedRead: DashboardResponse? = nil,
        previewRetryDelays: [Duration] = [.seconds(1), .seconds(3), .seconds(5)],
        icrSchedules: IcrScheduleStoring = IcrScheduleStore.shared,
        prefetched: BolusCheckPrefetch.Entry? = nil,
        settled: @escaping @MainActor ([RemoteCommand]) -> Void = { RemoteCommandSettlement.settled($0) }
    ) {
        self.icrSchedules = icrSchedules
        savedSchedule = icrSchedules.load(patientID: patientID)
        self.settled = settled
        self.previewRetryDelays = previewRetryDelays
        // The chart has its past and the glucose its number at once, from the last read kept on the phone.
        let since = now().addingTimeInterval(-3 * 3600)
        readings = (savedRead?.readings ?? savedReadings).filter { (ServerDate.parse($0.at) ?? .distantPast) >= since }
        savedGlucose = savedRead?.glucose.map { .init(value: Double($0.value), observed_at: $0.observed_at, delta: $0.delta.map(Double.init), direction: $0.direction) }
        self.patientID = patientID
        self.api = api
        self.flow = flow
        self.now = now
        self.glucoseHistory = glucoseHistory
        flowSubscription = flow.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        loopBolusSubscription = NotificationCenter.default.publisher(for: .loopBolusPushSent)
            .compactMap { $0.object as? String }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in self?.loopBolusSent.insert(id) }
        // The empty form's check read ahead (BolusCheckPrefetch): the tab opens with it, as if its own first check had
        // answered then; the tab still checks again at once.
        if let prefetched, prefetched.preview.carbs_g == 0, prefetched.preview.insulin_u == 0 {
            adoptPrefetched(prefetched)
        }
    }

    private func adoptPrefetched(_ entry: BolusCheckPrefetch.Entry) {
        let result = entry.preview
        if let chartReadings = result.chart_readings {
            readingsCameWithPreview = true
            showReadings(chartReadings)
            readingsLoaded = true
        }
        flow.adopt(result)
        preview = result
        previewedAt = entry.at
        previewedMealLater = false
        if let schedule = result.icr_schedule {
            savedSchedule = IcrScheduleStore.Saved(schedule: schedule, pumpBolusStep: result.pumpBolusStep, savedAt: entry.at)
        }
    }

    public func loopBolusWasSent(_ command: RemoteCommand) -> Bool { loopBolusSent.contains(command.id.lowercased()) }

    public var carbsG: Int? {
        let trimmed = carbsText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 0 }
        return Int(trimmed)
    }

    public var insulinU: Decimal? {
        let normalized = insulinText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if normalized.isEmpty { return 0 }
        return Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The slider is on: amounts given and checked (the check matches what is on screen), nothing blocking, nothing in
    /// progress. It follows the keypad as the caregiver types.
    /// By ICR (dose-basis.v1) also before the check of these carbs answers: the dose counted on this phone from the last
    /// check's ICR (`quickDoseOnScreen`). The server checks everything again when it is sent, and refuses a dose with a
    /// warning nobody saw yet.
    public var canGive: Bool {
        guard let carbs = carbsG, let insulin = insulinU else { return false }
        let checked = preview.map { $0.carbs_g == carbs && Decimal($0.insulin_u) == insulin && previewMealTimeMatches } ?? false
        // Before the tab's first check: a dose counted from the ICR kept on the phone (the server checks it when sent);
        // after it, also one of the segment's two doses (2026-11-14).
        let ready = checked ? (preview?.blocks.isEmpty ?? false) : (quickDoseOnScreen || segmentDoseOnScreen) && (preview.map(Self.blocksNothingButAmounts) ?? true)
        return (carbs > 0 || insulin > 0) && ready && limitProblem == nil && flow.state != .sending && flow.state != .checking && !isLocked && flow.bolusAcknowledged
    }

    // MARK: Dose by ICR before the check (owner 2026-11-13)

    /// The dose this phone counted from the ICR the moment the carbs were typed, and what it was counted for.
    private struct QuickDose: Equatable {
        let carbsG: Int
        let insulinU: Decimal
        let mealLater: Bool
        let icr: Double
        /// When the ICR was read: counted from the kept schedule (now), or the check it came from.
        let icrAt: Date
    }
    private var quickDose: QuickDose?
    /// The dose on the form came from the ICR kept on this phone, before any check of this visit: the first check that
    /// says carbs come first (glucose low) replaces it (it was never known to be safe).
    private var doseFromKeptICR = false

    /// The ICR schedule from the last check that brought one (kept on the phone across launches).
    private let icrSchedules: IcrScheduleStoring
    private var savedSchedule: IcrScheduleStore.Saved?
    /// A kept schedule older than this is not used (the profile may have changed meanwhile without a check).
    nonisolated static let scheduleMaxAge: TimeInterval = 7 * 24 * 3600

    /// The ICR to count new carbs from now, and the step: the kept schedule at the meal's time (now, or in 15 min), else
    /// (an older server) the last check's ICR when it is fresh and for the same meal time.
    private func quickICR(carbs: Int) -> (icr: Double, step: Decimal, at: Date)? {
        let later = mealLater && carbs > 0
        if let saved = savedSchedule, now().timeIntervalSince(saved.savedAt) <= Self.scheduleMaxAge,
           let icr = saved.schedule.gramsPerUnit(at: now().addingTimeInterval(later ? Double(Self.mealLaterMinutes * 60) : 0)) {
            return (icr, flow.pumpBolusStep ?? saved.pumpBolusStep ?? flow.bolusStep, now())
        }
        guard let preview, let checkedAt = previewedAt, now().timeIntervalSince(checkedAt) <= Self.icrMaxAge,
              previewedMealLater == later, let icr = preview.icr_g_per_u else { return nil }
        return (icr, flow.bolusStep, checkedAt)
    }

    /// The last check (of the last 10 minutes) said carbs come first, asked for a separate confirmation (glucose low or a
    /// low near) or that the meal had its bolus: the dose waits for the check of the new carbs, as before.
    private var lastCheckSaysWait: Bool {
        guard let preview, let checkedAt = previewedAt, now().timeIntervalSince(checkedAt) <= 10 * 60 else { return false }
        return preview.same_meal_zero == true || preview.dose_calculation?.carbsFirst == true || preview.warnings.contains(where: \.needsSeparateConfirmation)
    }

    /// The carbs and meal time the dose on the form was filled for (by this phone or by a check).
    private struct DoseFill: Equatable {
        let carbsG: Int
        let mealLater: Bool
    }
    private var doseFilledFor: DoseFill?

    /// The form shows a dose filled for exactly these carbs and meal time, untouched: no check may change it any more
    /// (owner 2026-11-13: a dose changing between typing and the slide is the worst that can happen). A low forecast or
    /// any other news of a later check comes as its warnings under the fields, the number stays.
    var dosePinned: Bool {
        guard !insulinEdited, retry == nil, let doseFilledFor, let carbs = carbsG, carbs > 0, !insulinText.isEmpty else { return false }
        return doseFilledFor == DoseFill(carbsG: carbs, mealLater: mealLater)
    }

    /// carbs / ICR rounded down to the step, exactly as the server counts it (insulinForCarbs, roundDownToStep: in
    /// hundredths, so 77 g / ICR 7,7 is 10 j, not 9,95).
    nonisolated static func icrDose(carbsG: Int, icr: Double, step: Decimal) -> Decimal? {
        guard carbsG > 0, icr > 0 else { return nil }
        let stepDouble = NSDecimalNumber(decimal: step).doubleValue
        let stepHundredths = Int((stepDouble > 0 ? stepDouble : 0.05) * 100 + 0.5)
        let unitsHundredths = Int((Double(carbsG) / icr * 100 + 1e-6).rounded(.down))
        guard stepHundredths > 0 else { return nil }
        return Decimal((unitsHundredths / stepHundredths) * stepHundredths) / 100
    }

    /// A check's blocks that are only about the amounts it was for (an empty form): they say nothing about new carbs.
    nonisolated static func blocksNothingButAmounts(_ preview: RemoteCommandPreview) -> Bool {
        preview.blocks.allSatisfy { $0.code == "INVALID_AMOUNTS" }
    }

    /// New carbs by ICR: the dose goes on the form at once, counted from the ICR of the last check (fresh, same meal
    /// time), without waiting for the check of these carbs. Not over the caregiver's own dose, a retry, held amounts, nor
    /// when the last check said carbs come first or asked for a separate confirmation (glucose low or a low near): the
    /// calculator's dose waits for the check then, as before.
    private func fillQuickDose() {
        quickDose = nil
        if !isSettingInsulin { doseFilledFor = nil }
        // On the Bolus tab carbs / ICR goes on the form at once whatever the dose source (owner 2026-11-14: "gramy →
        // insulina wg ICR natychmiast"); the calculator comes as the segment's other dose when its check answers.
        guard !isSettingInsulin, !isApplyingRetry, !insulinEdited, retry == nil, !amountsHeld,
              let carbs = carbsG, carbs > 0, !lastCheckSaysWait, let source = quickICR(carbs: carbs),
              let dose = Self.icrDose(carbsG: carbs, icr: source.icr, step: source.step) else { return }
        // Before any check of this visit: replaced by the check's own dose if it says carbs come first (glucose low).
        doseFromKeptICR = preview == nil
        setInsulin(NSDecimalNumber(decimal: dose).doubleValue)
        quickDose = QuickDose(carbsG: carbs, insulinU: dose, mealLater: mealLater && carbs > 0, icr: source.icr, icrAt: source.at)
        doseFilledFor = DoseFill(carbsG: carbs, mealLater: mealLater && carbs > 0)
    }

    /// The dose on the form is one of the two the segment offered from a fresh check of these same carbs and meal time
    /// (review 2026-11-14: the slider greyed for 2–3 s although 3,75 j was known). As with the ICR dose before its check,
    /// the server checks everything again when it is sent and refuses a warning nobody saw.
    public var segmentDoseOnScreen: Bool {
        guard retry == nil, let preview, let carbs = carbsG, carbs > 0, preview.carbs_g == carbs, previewMealTimeMatches,
              let checkedAt = previewedAt, now().timeIntervalSince(checkedAt) <= Self.previewMaxAge,
              doseSwitchValues != nil, doseSwitch?.selected != nil else { return false }
        return true
    }

    /// The dose on the form is the one this phone counted from the ICR, unchanged, and its ICR still fresh.
    public var quickDoseOnScreen: Bool {
        guard let quickDose, !insulinEdited, retry == nil, carbsG == quickDose.carbsG, insulinU == quickDose.insulinU,
              (mealLater && quickDose.carbsG > 0) == quickDose.mealLater else { return false }
        return now().timeIntervalSince(quickDose.icrAt) <= Self.icrMaxAge
    }

    /// The caregiver agreed to the dose (finger on the slider, the slide) before the check of it answered: until the
    /// form is free again nothing new appears in or under the fields (owner 2026-11-13: nothing may jump while giving).
    /// Warnings of a check that answered meanwhile show once the form is free; the slide itself never sends past them.
    private var holdStartedUnchecked = false
    private var formFrozen: Bool { holdStartedUnchecked && amountsHeld }

    /// Over this phone's limits: said as it is typed and the slider stays off (nothing is sent to be refused later).
    public var limitProblem: String? {
        guard let carbs = carbsG, let insulin = insulinU else { return nil }
        return flow.limitProblem(carbsG: carbs, insulinU: insulin)
    }

    /// Blocks worth showing: on an empty form "type an amount" is obvious from the inactive slider (a dose off the pump
    /// step still says so).
    public var visibleBlocks: [RemoteCommandNotice] {
        guard previewMatchesScreen, !isLocked else { return [] }
        let empty = (carbsG ?? 0) == 0 && (insulinU ?? 0) == 0
        let waiting = waitingUntil != nil
        return (preview?.blocks ?? []).filter { !(empty && $0.code == "INVALID_AMOUNTS") && !(waiting && $0.code == "COMMAND_IN_FLIGHT") }
    }

    /// Until when a command of this patient (from any phone) may still get Trio's answer: the slider waits, with a
    /// countdown instead of a refusal after sliding. Nil when nothing waits.
    public var waitingUntil: Date? {
        guard let waiting = recentCommands.first(where: { $0.isWaitingForTrio }),
              let start = ServerDate.parse(waiting.sent_at ?? waiting.authorized_at) else { return nil }
        let until = start.addingTimeInterval(RemoteCommandSender.lockTimeout)
        return until > now() ? until : nil
    }

    /// The warnings of the check of the amounts on screen (none while a newer check is on its way).
    /// None while this form's own command is sent or waits for the loop (2026-11-15: a check during the send counted the
    /// command itself and showed "Ten posiłek mógł już być wysłany" for a moment).
    public var visibleWarnings: [RemoteCommandNotice] {
        previewMatchesScreen && !isLocked ? (preview?.warnings ?? []) : []
    }

    /// The last check was for the amounts on screen. While typing, the previous check (e.g. of the empty form: "Podaj
    /// węglowodany…") would flash under the new amounts until the new one arrives.
    /// While the form is frozen (the dose agreed to before its check answered) the check is not shown yet.
    public var previewMatchesScreen: Bool {
        checkMatchesScreen && !formFrozen
    }

    /// The last check was for the amounts on screen, shown or not.
    private var checkMatchesScreen: Bool {
        guard let preview, let carbs = carbsG, let insulin = insulinU else { return false }
        return preview.carbs_g == carbs && Decimal(preview.insulin_u) == insulin
    }

    /// The chart is behind the form: the amounts or the meal time changed and the new forecast is on its way (or the
    /// first one is). Not while the amounts cannot be read or the check failed.
    public var chartIsUpdating: Bool {
        guard previewError == nil, let carbs = carbsG, insulinU != nil else { return false }
        guard let preview else { return true }
        if !checkMatchesScreen { return true }
        let shown = preview.forecast?.meal_in_minutes ?? Self.usualMealInMinutes
        return shown != (mealLater && carbs > 0 ? Self.mealLaterMinutes : Self.usualMealInMinutes)
    }
    /// Nothing to draw yet: the tab was just opened and the first check or the readings are on their way.
    public var chartIsLoading: Bool {
        (preview == nil && previewError == nil) || !readingsLoaded
    }

    /// The server's usual meal time on the chart (bolus-forecast.v3: 10 min after the bolus).
    static let usualMealInMinutes = 10

    /// The line under the amounts: where the dose comes from.
    public var icrHint: String? {
        guard previewMatchesScreen, let preview, let icr = preview.icr_g_per_u, let carbs = carbsG, carbs > 0, let fromICR = preview.icr_insulin_u else { return nil }
        // "+15 min": the ICR of the meal's time, said with that time.
        let at = preview.context.carbs_at.flatMap(ServerDate.parse).map { " o \(BolusReminderPlan.clock($0, calendar: .current))" } ?? ""
        return insulinEdited
            ? "Zmieniono ręcznie · z ICR \(RemoteCommandFormat.units(icr))\(at): \(RemoteCommandFormat.units(fromICR)) j"
            : "Z ICR \(RemoteCommandFormat.units(icr))\(at) · stuknij liczbę, żeby zmienić"
    }

    /// Opening the tab: the check and the history at once. The check brings the chart's readings; the dashboard is read
    /// for them only from an older server or when the check failed.
    public func load() async {
        reportsNextPreview = true
        // Where the loop is, read now: the slide goes straight to Face ID.
        if let prefetchTarget = flow.prefetchTarget { Task { await prefetchTarget() } }
        // The check runs as the tab's one check task: typing meanwhile replaces it instead of adding a second request.
        previewTask?.cancel()
        let check = Task { [weak self] in _ = await self?.refreshPreview() }
        previewTask = check
        async let recent: Void = refreshRecent()
        _ = await (check.value, recent)
        await refreshReadings()
    }

    /// Everything on the screen read again: a return to the app, a pull. A pull's task may be cancelled by SwiftUI when the
    /// screen updates, so the read runs in a task of its own.
    public func refreshAll() async {
        await Task { [weak self] in
            guard let self else { return }
            self.isRereading = true
            await self.load()
            self.isRereading = false
        }.value
    }

    /// The glucose in the row above the chart, or nil while it is being read again and is 5 min old or more.
    public func shownContext(now date: Date) -> RemoteCommandContextView? {
        guard let context = preview?.context else { return nil }
        guard isRereading, let observedAt = context.glucose.flatMap({ ServerDate.parse($0.observed_at) }),
              date.timeIntervalSince(observedAt) >= DashboardFreshness.hidesGlucoseAfter else { return context }
        return nil
    }

    /// Until the first check answers: the glucose kept on the phone, shown dimmed. From 5 minutes it may no longer be the
    /// patient's glucose, so only the loader shows. The slider waits for the check either way.
    public func provisionalGlucose(now date: Date) -> RemoteCommandContextView.Glucose? {
        guard preview == nil, let savedGlucose, let observedAt = ServerDate.parse(savedGlucose.observed_at),
              date.timeIntervalSince(observedAt) < DashboardFreshness.hidesGlucoseAfter else { return nil }
        return savedGlucose
    }

    /// The tab was left: nothing is tried again behind it.
    public func stopRetrying() {
        previewRetry?.cancel()
        previewRetry = nil
    }

    public func refreshReadings() async {
        defer { if !readingsLoaded { readingsLoaded = true } }
        // Nothing to read: the last check brought them.
        guard !(readingsCameWithPreview && previewFailures == 0 && previewError == nil), let glucoseHistory else { return }
        let fetched = await glucoseHistory()
        // A read cut short (the tab was left) or failed comes back empty: the readings on screen stay.
        guard !Task.isCancelled else { return }
        showReadings(fetched)
    }

    private func showReadings(_ fetched: [DashboardReading]) {
        guard !fetched.isEmpty || readings.isEmpty else { return }
        let since = now().addingTimeInterval(-3 * 3600)
        let recent = fetched.filter { (ServerDate.parse($0.at) ?? .distantPast) >= since }
        if recent != readings { readings = recent }
    }

    /// "30 g ÷ ICR 8 = 3,8 j": where the dose from the carbs comes from (nil without carbs or ICR).
    public var icrLine: String? {
        // The dose counted on this phone: the same line from the ICR it was counted with, until the check answers.
        if !checkMatchesScreen || formFrozen, quickDoseOnScreen, let quickDose {
            return "\(quickDose.carbsG) g ÷ ICR \(RemoteCommandFormat.units(quickDose.icr)) = \(RemoteCommandFormat.units(NSDecimalNumber(decimal: quickDose.insulinU).doubleValue)) j"
        }
        guard previewMatchesScreen, let preview, let icr = preview.icr_g_per_u, let carbs = carbsG, carbs > 0, let fromICR = preview.icr_insulin_u else { return nil }
        return "\(carbs) g ÷ ICR \(RemoteCommandFormat.units(icr)) = \(RemoteCommandFormat.units(fromICR)) j"
    }

    public func refreshRecent() async {
        if let items = try? await api.listRemoteCommands(patientID: patientID, limit: 50) {
            recentCommands = items
            settled(items)
            applyOutcome()
            retireFinishedRetry()
        }
    }

    /// A retry the history has made pointless ends by itself, or its dose would stay on the form and hide the calculator's:
    /// a bolus went through after the refused command (from this form, a chat card, another phone, or an answer that came
    /// late), or the server's retry window passed.
    private func retireFinishedRetry() {
        guard let retry, !isLocked, settling == nil,
              let refused = recentCommands.first(where: { $0.id == retry.followsCommandID }),
              let refusedAt = ServerDate.parse(refused.authorized_at) else { return }
        let windowPassed = now().timeIntervalSince(refusedAt) >= Self.retryWindow
        let givenLater = recentCommands.contains { command in
            guard command.id != refused.id, command.isSuccess, command.insulin_u > 0, let at = ServerDate.parse(command.authorized_at) else { return false }
            return at > refusedAt
        }
        guard windowPassed || givenLater else { return }
        self.retry = nil
        insulinEdited = false
        dismissFinishedOutcome()
        schedulePreview()
    }

    /// New commands (also the other caregiver's) and their answers change the history and the checks.
    public func bindLiveUpdates(_ live: LiveUpdates?) {
        liveSubscription = live?.changes
            .filter { $0.concerns(kind: "remote_command") }
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                Task {
                    await self?.refreshRecent()
                    // As the tab's one check task (2026-11-15: live updates added checks beside the typing ones, up to
                    // eight at once queued on the server).
                    self?.schedulePreview()
                }
            }
    }

    /// Back to the dose the form starts from: the calculator's default (dose-calculator.v1), else carbs / ICR.
    public func useICRDose() {
        insulinEdited = false
        let restored = preview.flatMap(Self.defaultDose)
        setInsulin(restored)
        if let carbs = carbsG, carbs > 0, restored != nil { doseFilledFor = DoseFill(carbsG: carbs, mealLater: mealLater && carbs > 0) } else { doseFilledFor = nil }
        schedulePreview()
    }

    /// The dose an empty form starts from (dose-basis.v1): carbs / ICR unless the caregiver chose the calculator in
    /// Settings; glucose low or a low near keeps the calculator's (carbs first). An older server: carbs / ICR.
    nonisolated static func defaultDose(_ preview: RemoteCommandPreview) -> Double? {
        // The same meal already had its bolus: never the whole dose a second time by default.
        if preview.same_meal_zero == true { return 0 }
        if DoseBasisPreference.prefersICR, preview.dose_calculation?.carbsFirst != true, let icr = loweredICRDose(preview) { return icr }
        return preview.dose_calculation?.default_u ?? preview.icr_insulin_u
    }

    /// By ICR (dose-basis.v1) the dose on the form came from a check of these same carbs: the next check is for it (the
    /// server's default would be the calculator's). A check after new carbs asks for the default and the form follows.
    private func startsByICR(_ carbs: Int) -> Bool {
        guard let preview, preview.carbs_g == carbs, previewMealTimeMatches,
              let icr = Self.loweredICRDose(preview) else { return false }
        return Self.sameUnits(insulinU, icr)
    }

    /// The dose "Przywróć" puts back (nil without carbs or a calculation).
    public var defaultDose: Double? {
        guard let preview, (carbsG ?? 0) > 0 else { return nil }
        return Self.defaultDose(preview)
    }

    /// Where the dose on the form can come from, the corner ± switch's two modes (only one at a time, lower wins):
    /// - the calculator lowered the default: `.icr` offers carbs / ICR (switch on: the calculator's dose is on the form),
    ///   `.calculator` brings the calculator's dose back (switch off);
    /// - an opt-in higher dose exists (dose-calculator.v2): `.higher` puts it on the form (switch off: the default is on),
    ///   `.withoutHigher` goes back to the default (switch on: the higher dose is on).
    public enum DoseSource: Equatable, Sendable {
        case icr
        case calculator
        case higher
        case withoutHigher
    }

    /// carbs / ICR (rounded to the pump step) when the calculator's default is below it; nil when not lowered.
    nonisolated static func loweredICRDose(_ preview: RemoteCommandPreview) -> Double? {
        guard let calculation = preview.dose_calculation, let icr = preview.icr_insulin_u ?? calculation.icr_dose_u,
              icr > calculation.default_u + 1e-9 else { return nil }
        return icr
    }

    /// The opt-in higher dose (half a correction on top of the default; at 0 g the correction alone), when offered and
    /// the default is not lowered (the lower mode wins).
    nonisolated static func higherDose(_ preview: RemoteCommandPreview) -> Double? {
        guard loweredICRDose(preview) == nil, let calculation = preview.dose_calculation, calculation.offersHigher else { return nil }
        return calculation.higher_u
    }

    /// The insulin field's corner ± switch: the source a tap puts on the form, nil when it is not shown. Lowered: shown
    /// only with carbs, on while the calculator's lower default is on the form (it offers carbs / ICR), off for carbs /
    /// ICR or a typed dose (it offers the calculator's default back, the way "Przywróć" used to). Higher (also at 0 g):
    /// off while the default (or a typed dose) is on the form, on while the higher dose is. Read from the last check of
    /// these carbs (not only one for the exact dose), so it does not blink while the new dose is checked.
    public var doseSourceOffer: DoseSource? {
        guard retry == nil, !isLocked, !formFrozen, let carbs = carbsG, let preview, preview.carbs_g == carbs,
              let calculation = preview.dose_calculation else { return nil }
        if carbs > 0, Self.loweredICRDose(preview) != nil {
            return Self.sameUnits(insulinU, calculation.default_u) ? .icr : .calculator
        }
        if let higher = Self.higherDose(preview) {
            return Self.sameUnits(insulinU, higher) ? .withoutHigher : .higher
        }
        return nil
    }

    /// The corner switch's two segments, top and bottom: the calculator (its lower dose, or the opt-in dose with the
    /// correction) and "ICR" (carbs / ICR, the default).
    public enum DoseSwitchSegment: Equatable, Sendable {
        case calculator
        case icr
    }

    /// The vertical two-segment switch in the insulin field's corner (it replaced the ± button, same place, same
    /// visibility): which segment is filled, nil for a dose typed by hand (neither).
    public struct DoseSwitchState: Equatable, Sendable {
        public let selected: DoseSwitchSegment?
        /// The opt-in higher mode (dose-calculator.v2): the calculator segment adds half a correction.
        public let addsCorrection: Bool

        public init(selected: DoseSwitchSegment?, addsCorrection: Bool) {
            self.selected = selected
            self.addsCorrection = addsCorrection
        }

        /// What VoiceOver says the dose in the field is.
        public var accessibilityValue: String {
            switch selected {
            case .calculator?: return "kalkulator"
            case .icr?: return "przelicznik"
            case nil: return "wpisana ręcznie"
            }
        }

        /// The segment a tap on `segment` puts on the form: a tap anywhere switches to the other one; with a typed dose
        /// (neither filled) the tapped one.
        public func target(tapping segment: DoseSwitchSegment) -> DoseSwitchSegment {
            switch selected {
            case .calculator?: return .icr
            case .icr?: return .calculator
            case nil: return segment
            }
        }
    }

    /// The corner switch; nil: not shown (exactly when `doseSourceOffer` is nil).
    public var doseSwitch: DoseSwitchState? {
        guard let offer = doseSourceOffer, let preview, let calculation = preview.dose_calculation else { return nil }
        switch offer {
        case .icr, .calculator:
            if Self.sameUnits(insulinU, calculation.default_u) { return DoseSwitchState(selected: .calculator, addsCorrection: false) }
            if let icr = Self.loweredICRDose(preview), Self.sameUnits(insulinU, icr) { return DoseSwitchState(selected: .icr, addsCorrection: false) }
            return DoseSwitchState(selected: nil, addsCorrection: false)
        case .higher, .withoutHigher:
            if let higher = Self.higherDose(preview), Self.sameUnits(insulinU, higher) { return DoseSwitchState(selected: .calculator, addsCorrection: true) }
            // The default: carbs / ICR, at 0 g an empty dose.
            let isDefault = (carbsG ?? 0) > 0
                ? Self.sameUnits(insulinU, calculation.default_u)
                : (insulinU ?? 0) == 0 && !insulinEdited
            return DoseSwitchState(selected: isDefault ? .icr : nil, addsCorrection: true)
        }
    }

    /// The segment's tap: the tapped dose on the form; the one already there stays (a segment, not a toggle).
    public func selectDoseSegment(_ segment: DoseSwitchSegment) {
        guard let state = doseSwitch, state.selected != segment else { return }
        tapDoseSwitch(segment)
    }

    /// A tap on one of the switch's segments (or VoiceOver's adjustable action, `segment` nil): the same actions as the
    /// old ± button (lower mode: calculator ↔ carbs / ICR; higher mode: carbs / ICR ↔ calculator with the correction).
    public func tapDoseSwitch(_ segment: DoseSwitchSegment?) {
        guard let state = doseSwitch else { return }
        let target = state.target(tapping: segment ?? .calculator)
        switch (target, state.addsCorrection) {
        case (.calculator, false): useDoseSource(.calculator)
        case (.icr, false): useDoseSource(.icr)
        case (.calculator, true): useDoseSource(.higher)
        case (.icr, true): useDoseSource(.withoutHigher)
        }
    }

    /// The switch is in its opt-in higher mode (dose-calculator.v2).
    public var doseSwitchAddsCorrection: Bool {
        doseSourceOffer == .higher || doseSourceOffer == .withoutHigher
    }

    /// Carbs / ICR is the dose on screen while the calculator would give less.
    public var icrDoseChosen: Bool {
        guard previewMatchesScreen, let preview, (carbsG ?? 0) > 0, let icr = Self.loweredICRDose(preview) else { return false }
        return Self.sameUnits(insulinU, icr)
    }

    /// The opt-in higher dose is the dose on screen.
    public var higherDoseChosen: Bool {
        guard previewMatchesScreen, let preview, let higher = Self.higherDose(preview) else { return false }
        return Self.sameUnits(insulinU, higher)
    }

    /// The corner button's tap: carbs / ICR or the higher dose (a dose of the caregiver's, checked and warned about like
    /// a typed one), or back to the calculator's default (at 0 g: an empty dose).
    public func useDoseSource(_ source: DoseSource) {
        switch source {
        case .calculator:
            // By ICR (the default): the calculator's lower dose is the caregiver's choice, as carbs / ICR is the other way.
            if DoseBasisPreference.prefersICR, let calculation = preview?.dose_calculation, (carbsG ?? 0) > 0 {
                setInsulin(calculation.default_u)
                insulinEdited = true
                dismissFinishedOutcome()
                schedulePreview()
            } else {
                useICRDose()
            }
        case .icr:
            guard let preview, let icr = Self.loweredICRDose(preview) else { return }
            setInsulin(icr)
            insulinEdited = true
            dismissFinishedOutcome()
            schedulePreview()
        case .higher:
            guard let preview, let higher = Self.higherDose(preview) else { return }
            setInsulin(higher)
            insulinEdited = true
            dismissFinishedOutcome()
            schedulePreview()
        case .withoutHigher:
            if (carbsG ?? 0) > 0 {
                useICRDose()
            } else {
                insulinEdited = false
                setInsulin(nil)
                dismissFinishedOutcome()
                schedulePreview()
            }
        }
    }

    nonisolated private static func sameUnits(_ value: Decimal?, _ units: Double) -> Bool {
        guard let value else { return false }
        return abs(NSDecimalNumber(decimal: value).doubleValue - units) < 1e-6
    }

    /// The calculator's line under the dose: why it is what it is (dose-calculator.v1). Nil while the check is not for the
    /// screen, without a calculation, and for an empty form. With carbs / ICR chosen over a lower default: how much more
    /// than the calculator and why it gave less ("Z przelicznika: 1,6 j więcej niż kalkulator (aktywna insulina)"). Under a
    /// typed dose: the calculator's own dose and its reason ("Kalkulator: 0 j (glukoza spada)"), nothing when equal.
    public var calculatorLine: String? {
        // dose-calculator.v2: the higher dose on the form says what it adds; offered, the line says it can be added.
        if let line = higherLine { return line }
        guard previewMatchesScreen, let calculation = preview?.dose_calculation, !calculation.summary.isEmpty else { return nil }
        guard (carbsG ?? 0) > 0 || (insulinU ?? 0) > 0 else { return nil }
        if icrDoseChosen, let preview, let icr = Self.loweredICRDose(preview) {
            let more = ((icr - calculation.default_u) * 100).rounded() / 100
            let why = calculation.reason_code.flatMap(Self.loweredReasonWords).map { " (\($0))" } ?? ""
            return "Z przelicznika: \(RemoteCommandFormat.units(more))\u{00A0}j więcej niż kalkulator\(why)"
        }
        if typedDoseOnForm { return Self.typedDoseLine(calculation, insulin: insulinU) }
        return calculation.line
    }

    /// The caregiver's own dose is on the form: typed, not the calculator's default, carbs / ICR or the higher dose
    /// put there by the ± button.
    private var typedDoseOnForm: Bool {
        insulinEdited && !icrDoseChosen && !higherDoseChosen
    }

    /// Under a typed dose, not the calculator's explanation of its own number (it read like the typed dose's): what the
    /// calculator gives, with its short reason ("Kalkulator: 0 j (glukoza spada)"); nil when it gives the typed dose.
    nonisolated static func typedDoseLine(_ calculation: DoseCalculation, insulin: Decimal?) -> String? {
        // With carbs: the default the form starts from; at 0 g (no carbs / ICR): the calculator's correction, as the
        // server's own line says it ("Kalkulator: 0,6 j").
        let units = calculation.icr_dose_u == nil ? max(0, calculation.calculator_u ?? calculation.default_u) : calculation.default_u
        if sameUnits(insulin, units) { return nil }
        let why = calculation.reason_code.flatMap(loweredReasonWords).map { " (\($0))" } ?? ""
        return "Kalkulator: \(RemoteCommandFormat.units(units))\u{00A0}j\(why)"
    }

    /// The server's reason for a lower default, in the words of its line (dose-calculator.ts LOWERED_REASON_WORDS).
    nonisolated public static func loweredReasonWords(_ code: String) -> String? {
        switch code {
        case "ACTIVE_INSULIN": return "aktywna insulina"
        case "FALLING": return "glukoza spada"
        case "BELOW_TARGET": return "glukoza poniżej celu"
        case "LOW_CARBS_FIRST": return "niska glukoza — najpierw węglowodany"
        case "LOOP_FORECAST_LOW": return "prognoza poniżej celu"
        default: return nil
        }
    }

    /// The whole explanation and the formula behind the line's info button (nil when the line says it all).
    public var calculatorDetails: String? {
        guard calculatorLine != nil else { return nil }
        if higherLine != nil, let calculation = preview?.dose_calculation {
            // Offered over a meal's default: what the default itself is, then the correction's reasoning.
            let offeredOverMeal = !higherDoseChosen && (carbsG ?? 0) > 0
            let base = offeredOverMeal ? (calculation.details ?? calculation.line) : nil
            return [base, calculation.higherDetails].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        return preview?.dose_calculation?.details
    }

    /// The line while the switch is in its higher mode, short enough for one line of the Insulina tile (the glucose,
    /// trend, IOB and formula are behind the info button): on, what the correction adds ("+0,3 j korekty (połowa)" at
    /// 0 g, "+0,3 j korekty do przelicznika (połowa)" over a meal); off with the default (an empty dose at 0 g) on the
    /// form, that it can be added ("Korekta do wyboru: +0,3 j (przełącznik)"). Nil otherwise (under a typed dose: what the
    /// calculator gives, typedDoseLine).
    private var higherLine: String? {
        guard previewMatchesScreen, let calculation = preview?.dose_calculation, let extra = calculation.higherExtraU,
              let offer = doseSourceOffer, offer == .higher || offer == .withoutHigher else { return nil }
        let units = "+\(RemoteCommandFormat.units(extra))\u{00A0}j"
        let carbs = carbsG ?? 0
        if higherDoseChosen {
            return carbs > 0 ? "\(units) korekty do przelicznika (połowa)" : "\(units) korekty (połowa)"
        }
        let onDefault = carbs > 0 ? Self.sameUnits(insulinU, calculation.default_u) : (insulinU ?? 0) == 0
        guard onDefault else { return nil }
        return "Korekta do wyboru: \(units) (przełącznik)"
    }

    // MARK: Dose segment and the one "calculating" state (bolus screen review 2026-11-14)

    /// The two doses the segment under the insulin offers, read from the last check of these carbs (so they do not
    /// blink while the chosen one is checked): lower mode the calculator's lower default and carbs / ICR; higher mode
    /// the default (carbs / ICR, 0 at 0 g) and the default with half a correction. Nil when the segment is not shown.
    public var doseSwitchValues: (calculator: Double, icr: Double)? {
        guard let offer = doseSourceOffer, let preview, let calculation = preview.dose_calculation else { return nil }
        switch offer {
        case .icr, .calculator:
            guard let icr = Self.loweredICRDose(preview) else { return nil }
            return (calculation.default_u, icr)
        case .higher, .withoutHigher:
            guard let higher = Self.higherDose(preview) else { return nil }
            return (higher, (carbsG ?? 0) > 0 ? calculation.default_u : 0)
        }
    }

    /// One line under the segment: why the calculator differs ("Kalkulator: aktywna insulina"); the numbers are on the
    /// segment itself. Nil without the segment.
    public var doseSwitchReason: String? {
        guard let offer = doseSourceOffer, let preview, let calculation = preview.dose_calculation, let state = doseSwitch else { return nil }
        // Only about the dose that is on the form (review 2026-11-14: the calculator's reason stayed under carbs / ICR).
        guard let selected = state.selected else { return "Twoja dawka" }
        switch (offer, selected) {
        case (.icr, .calculator), (.calculator, .calculator):
            return "↓ \(calculation.reason_code.flatMap(Self.loweredReasonWords) ?? "aktywna insulina i trend")"
        case (.icr, .icr), (.calculator, .icr):
            // Carbs / ICR on the form, the calculator lower: why it is lower, so the other button says something.
            if let why = calculation.reason_code.flatMap(Self.loweredReasonWords) { return "↓ \(why)" }
            guard let icr = preview.icr_g_per_u, let carbs = carbsG else { return "Węglowodany ÷ ICR" }
            return "\(carbs) g ÷ ICR \(RemoteCommandFormat.units(icr))"
        case (.higher, .calculator), (.withoutHigher, .calculator):
            return "Korekta: połowa wyliczenia, najwyżej 1\u{00A0}j"
        default:
            return (carbsG ?? 0) > 0 ? "Węglowodany ÷ ICR" : "Bez korekty"
        }
    }

    /// The check of what is on screen is on its way (new amounts, the meal time, the dose source): one state for the
    /// dose, the chart and the slider. Not before anything is typed, not while sending, not after a failed check.
    public var isCalculating: Bool {
        guard !isLocked, previewError == nil else { return false }
        guard (carbsG ?? 0) > 0 || (insulinU ?? 0) > 0 else { return false }
        return chartIsUpdating
    }

    /// The dose itself waits for the check (carbs typed, the dose field empty and not the caregiver's): the field shows
    /// a placeholder, not "0 j".
    public var waitsForDose: Bool {
        guard isCalculating, (carbsG ?? 0) > 0, !insulinEdited, retry == nil else { return false }
        return (insulinU ?? 0) == 0
    }

    /// The default is below carbs / ICR: the line is shown as a warning colour.
    public var calculatorLowersDose: Bool {
        previewMatchesScreen && (preview?.dose_calculation?.lowersDose ?? false) && (carbsG ?? 0) > 0
    }

    /// "Podaj ponownie" in the history: the form takes the refused dose (insulin alone when Trio kept the carbs).
    public func prepareRetry(of command: RemoteCommand) {
        guard command.status == "PARTIAL" || command.status == "REJECTED" else { return }
        let carbsKept = command.status == "PARTIAL"
        retry = RemoteBolusRetryTarget(followsCommandID: command.id, proposalID: command.proposal_id, conversationID: command.conversation_id, carbsKept: carbsKept)
        isApplyingRetry = true
        defer { isApplyingRetry = false }
        isSettingInsulin = true
        carbsText = carbsKept ? "" : String(command.carbs_g)
        insulinText = RemoteCommandFormat.units(command.insulin_u)
        isSettingInsulin = false
        insulinEdited = true
        slideNotice = nil
        schedulePreview()
    }

    public func cancelRetry() {
        retry = nil
        outcome = nil
        clearForm()
    }

    /// The server takes a retry for this long after the refused command (REMOTE_COMMAND_POLICY.retry_window_minutes).
    nonisolated static let retryWindow: TimeInterval = 30 * 60

    /// The slide: sends what is on screen, with the warnings on screen acknowledged. When the data behind the screen are
    /// old or do not match the amounts (typed after the last check), they are read again and the caregiver slides again.
    /// `lowGlucoseConfirmed`, `pumpChecked`: the warning sheet showed that reason and its red button was tapped.
    public func slideToGive(lowGlucoseConfirmed: Bool = false, pumpChecked: Bool = false) async {
        slideInProgress = true
        defer { slideInProgress = false }
        slideNotice = nil
        notSent = nil
        guard let carbs = carbsG, let insulin = insulinU else { return }
        // Before the tab's first check answered there is no check at all: only a dose counted by ICR can go.
        let current = preview.map { $0.carbs_g == carbs && Decimal($0.insulin_u) == insulin && previewMealTimeMatches } ?? false
        let warnings = preview?.warnings ?? []
        let fresh = previewedAt.map { now().timeIntervalSince($0) <= Self.previewMaxAge } ?? false
        // Agreed to before the check of this dose answered (by ICR, counted on this phone): sent as it is, the server
        // checks everything again and refuses a warning nobody acknowledged. A check that came meanwhile with a warning
        // or a block was never on screen: nothing is sent, the caregiver sees it and slides again.
        let unchecked = holdStartedUnchecked
        let quick = unchecked && !current && quickDoseOnScreen && (preview.map(Self.blocksNothingButAmounts) ?? true)
        let unseen = unchecked && current && !warnings.isEmpty
        guard quick || (current && fresh && (preview?.blocks.isEmpty ?? false) && !unseen) else {
            holdStartedUnchecked = false
            // Nothing was sent: said at once (a slow check must not leave the slider at its end without a word), and the
            // form may follow the new data again. Warnings that came during the slide are already for this dose: shown
            // now, no new check needed.
            slideInProgress = false
            // bolus-not-sent.v1: the card says what changed, in numbers where the phone knows them.
            let before = heldGlucose ?? preview?.context.glucose
            let newWarnings = unseen ? warnings : []
            if !(unseen && fresh && (preview?.blocks.isEmpty ?? false)) { await refreshPreview() }
            let after = preview?.context.glucose
            // The sheet only when it got worse (the server's rule, owner 2026-11-19): a new warning, or glucose ≥ 5 lower.
            let worse = !newWarnings.isEmpty || Self.glucoseDropped(before: before, after: after)
            await reportNotSent(why: Self.phoneRefusalWhy(before: before, after: after, newWarnings: newWarnings, loop: loopNames), risk: nil, carbs: carbs, insulin: insulin, warnings: preview?.warnings ?? [], dataChanged: worse, refresh: false)
            return
        }
        // Insulin while carbs should come first: a separate, explicit confirmation before anything is sent.
        if !quick, warnings.needsStep(lowGlucoseConfirmed: lowGlucoseConfirmed, pumpChecked: pumpChecked) {
            pendingLowGlucoseConfirmation = true
            return
        }
        pendingLowGlucoseConfirmation = false
        let draft = RemoteCommandDraft(
            source: retry?.proposalID != nil ? .chatCard : .bolusScreen,
            carbsG: carbs,
            insulinU: insulin,
            conversationID: retry?.conversationID,
            proposalID: retry?.proposalID,
            meal: nil,
            followsCommandID: retry?.followsCommandID,
            acknowledgedWarnings: quick ? [] : warnings.map(\.acknowledgementKey),
            confirmedAt: quick ? now() : preview.flatMap { ServerDate.parse($0.context.now) },
            pumpBolusStep: quick ? (flow.pumpBolusStep ?? savedSchedule?.pumpBolusStep) : preview?.pumpBolusStep
        )
        await sendWithoutCheck(draft, lowGlucoseConfirmed: !quick && lowGlucoseConfirmed && insulin > 0 && warnings.asksAboutLow, pumpChecked: !quick && pumpChecked && insulin > 0 && warnings.asksAboutPump)
    }

    /// Sends a draft with the form's reminders, meal and meal time, then follows Trio's answer.
    private func sendWithoutCheck(_ draft: RemoteCommandDraft, lowGlucoseConfirmed: Bool = false, pumpChecked: Bool = false) async {
        var withReminders = draft
        withReminders.lowGlucoseConfirmed = lowGlucoseConfirmed
        withReminders.pumpChecked = pumpChecked
        if draft.source == .bolusScreen, draft.carbsG > 0 {
            withReminders.reminders = reminderPlan.reminders.filter { $0 != .mealTime || mealLater }
            withReminders.createMeal = saveAsMeal || reminderPlan.needsMeal
            if mealLater { withReminders.mealInMinutes = Self.mealLaterMinutes }
        }
        outcome = nil
        let asMeal = withReminders.createMeal == true || retry.map { mealCommandIDs.contains($0.followsCommandID) } == true
        await flow.send(withReminders)
        if case let .sent(command) = flow.state {
            if asMeal { mealCommandIDs.insert(command.id) }
            carbsFirst = nil
            // Sent, not given: the amounts stay (locked) until Trio's final answer.
            follow(command)
        } else if case let .failed(message) = flow.state, flow.retryAt == nil {
            // Nothing left the phone (the server's refusal, Face ID, APNs): the haptic and a line, or a notification;
            // the sheet only when the data changed while sending.
            let dataChanged = flow.lastFailureDataChanged
            let parts = BolusNotSent.parts(of: message)
            await reportNotSent(why: parts.why, risk: parts.risk, carbs: draft.carbsG, insulin: draft.insulinU, warnings: preview?.warnings ?? [], dataChanged: dataChanged)
        }
        await refreshRecent()
    }

    /// The form is locked while this tab's command waits for Trio (and while it is being sent).
    public var isLocked: Bool {
        flow.state == .sending || (outcome?.isWaiting ?? false)
    }

    /// The caregiver's finger is on the slider, or the question before sending is open. The dose they are agreeing to
    /// stays as it is; a check that answered differently meanwhile takes effect once the finger lets go.
    public var sliderHoldsDose = false {
        didSet {
            // The finger went on the slider: whether the dose on it had its check by then.
            if !oldValue, sliderHoldsDose, !heldBesidesSlider { holdStartedUnchecked = !(checkMatchesScreen && previewMealTimeMatches) }
            // The reading the caregiver agreed on: a refusal says how it changed since (bolus-not-sent.v1).
            if !oldValue, sliderHoldsDose { heldGlucose = preview?.context.glucose }
            if oldValue, !sliderHoldsDose, !checkMatchesScreen { schedulePreview() }
        }
    }
    private var heldGlucose: RemoteCommandContextView.Glucose?

    /// The phone's own refusal in words: the reading before and after, else the new warning, else the data in general.
    nonisolated static func phoneRefusalWhy(before: RemoteCommandContextView.Glucose?, after: RemoteCommandContextView.Glucose?, newWarnings: [RemoteCommandNotice], loop: LoopSystemNames) -> String {
        if let before, let after, before.observed_at != after.observed_at {
            let from = Int(before.value.rounded()), to = Int(after.value.rounded())
            if to < from { return "W trakcie wysyłania glukoza spadła z \(from) do \(to) mg/dL." }
            return "W trakcie wysyłania przyszedł nowy odczyt: \(to) mg/dL."
        }
        if let warning = newWarnings.first {
            return "W trakcie wysyłania pojawiło się ostrzeżenie: \(warning.message)"
        }
        return "W trakcie wysyłania \(loop.nominative) \(loop.agree(m: "przysłał", f: "przysłała", n: "przysłało")) nowe dane. Dawka czeka na sprawdzenie."
    }
    /// From the slide's end until the command is followed (or the slide sent nothing).
    private var slideInProgress = false

    /// New glucose and insulin on board must not change the dose once the caregiver agreed to it or it was sent: only
    /// clearing the form or the caregiver's own change does. Without Trio's answer the amounts stay too.
    private var amountsHeld: Bool {
        sliderHoldsDose || heldBesidesSlider
    }

    /// Held by anything but the finger on the slider.
    private var heldBesidesSlider: Bool {
        if isLocked || slideInProgress || pendingLowGlucoseConfirmation { return true }
        if case .noReply? = outcome { return true }
        return false
    }

    /// The slider's end: the dose is held from this moment, before the send's task gets to run. The slide holds it from
    /// here on, so the slider's own hold ends even if the slider leaves the screen before it can say so.
    public func give(lowGlucoseConfirmed: Bool = false, pumpChecked: Bool = false) {
        if !amountsHeld { holdStartedUnchecked = !(checkMatchesScreen && previewMealTimeMatches) }
        slideInProgress = true
        sliderHoldsDose = false
        Task { await slideToGive(lowGlucoseConfirmed: lowGlucoseConfirmed, pumpChecked: pumpChecked) }
    }

    /// Follows a sent command until Trio's final answer: the history is read every couple of seconds (live updates
    /// read it too) and each read applies what it says.
    public func follow(_ command: RemoteCommand) {
        outcome = .waiting(command)
        outcomeTask?.cancel()
        outcomeTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(RemoteCommandSender.lockTimeout + 30)
            while !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(nanoseconds: UInt64(Self.outcomePollInterval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.refreshRecent()
                if self.outcome?.isWaiting != true { return }
            }
        }
    }

    /// What the newest history says about the followed command.
    func applyOutcome() {
        // "Nie wiadomo" turns into the given card once the loop's bolus reached Nightscout.
        if settling == nil, case let .uncertain(shown)? = outcome, let command = recentCommands.first(where: { $0.id == shown.id }), command.isSuccess {
            outcome = .given(command)
            followMealLink(of: command)
            return
        }
        guard settling == nil, case let .waiting(followed)? = outcome, let command = recentCommands.first(where: { $0.id == followed.id }) else { return }
        // The pump's garbled answer: "Sprawdzam" until Nightscout shows the bolus or the check ends.
        guard command.isSettled || command.status == "NO_REPLY" || (command.isUncertain && !command.isCheckingUncertain(now: now())) else {
            outcome = .waiting(command)
            return
        }
        outcomeTask?.cancel()
        guard outcomeHold > 0 else { return finish(command) }
        // The steps show the answer first (still locked); the card and the form follow a moment later.
        outcome = .waiting(command)
        settling = command
        let hold = outcomeHold
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.settling = nil
            self.finish(command)
        }
    }

    /// Trio's final answer on the form: the card, and the amounts cleared or kept.
    private func finish(_ command: RemoteCommand) {
        switch command.status {
        case "SUCCEEDED":
            outcome = .given(command)
            retry = nil
            clearForm()
            followMealLink(of: command)
        case "PARTIAL":
            // The carbs are in Trio: only the insulin stays, and the next slide sends it alone.
            prepareRetry(of: command)
            outcome = .carbsOnly(command, TrioReplyText(statusMessage: command.status_message))
        case "REJECTED", "SEND_FAILED", "EXPIRED":
            prepareRetry(of: command)
            outcome = .refused(command, TrioReplyText(statusMessage: command.status_message))
        case "NO_REPLY":
            outcome = .noReply(command)
        case "UNCERTAIN":
            // It may have been given: no retry and nothing kept on the form (2026-11-10: the kept dose was given again).
            outcome = .uncertain(command)
            retry = nil
            clearForm()
            keepFollowing(command)
        default:
            outcome = .waiting(command)
        }
    }

    /// After "Nie wiadomo" the history is still read for a while: a late bolus in Nightscout makes it "Podano".
    private func keepFollowing(_ command: RemoteCommand) {
        outcomeTask?.cancel()
        outcomeTask = Task { [weak self] in
            let deadline = Date().addingTimeInterval(5 * 60)
            while !Task.isCancelled, Date() < deadline {
                try? await Task.sleep(nanoseconds: UInt64(Self.outcomePollInterval * 5 * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.refreshRecent()
                guard case let .uncertain(shown)? = self.outcome, shown.id == command.id else { return }
            }
        }
    }

    /// The given card offers "Opisz posiłek": the command was sent as a meal.
    public var offersMealDescription: Bool {
        guard case let .given(given)? = outcome else { return false }
        return mealCommandIDs.contains(given.id)
    }

    /// The given card's meal, once the server linked the command to it (nil: the button waits).
    public var describableMealID: String? {
        guard offersMealDescription, let given = outcome?.command else { return nil }
        return (recentCommands.first { $0.id == given.id } ?? given).meal_record_id
    }

    /// The given meal command was linked to the loop's entry without a meal (the server left its dose unassigned): no
    /// meal will come, so nothing waits for one (2026-11-24: "Zapisuję posiłek…" spun for good after a 16th retry the
    /// server could not trace back to its meal).
    public var givenMealNotComing: Bool {
        guard offersMealDescription, let given = outcome?.command else { return false }
        let current = recentCommands.first { $0.id == given.id } ?? given
        return current.meal_record_id == nil && current.loop_action_id != nil
    }

    /// Reads the history until the given meal command is linked to its meal (or the limit passes).
    private func followMealLink(of command: RemoteCommand) {
        mealLinkTask?.cancel()
        guard mealCommandIDs.contains(command.id), command.meal_record_id == nil else { return }
        mealLinkTask = Task { [weak self] in
            var waited: TimeInterval = 0
            while waited < Self.mealLinkPollLimit {
                let interval = waited < Self.mealLinkFastPollLimit ? Self.mealLinkPollInterval : Self.mealLinkSlowPollInterval
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                waited += interval
                guard let self, !Task.isCancelled else { return }
                guard case let .given(given)? = self.outcome, given.id == command.id else { return }
                if self.describableMealID != nil || self.givenMealNotComing { return }
                await self.refreshRecent()
            }
        }
    }

    /// A finished outcome's card goes once the caregiver types something new.
    private func dismissFinishedOutcome() {
        if !isApplyingCarbsFirst {
            notSent = nil
            carbsFirst = nil
        }
        guard let outcome, !outcome.isWaiting, !isApplyingRetry else { return }
        self.outcome = nil
    }

    // MARK: Not sent (bolus-not-sent.v1)

    /// The card is for the reading it was refused on: a newer one takes it away (the usual warning row says the rest).
    public var visibleNotSent: BolusNotSent? {
        guard let notSent else { return nil }
        guard let at = notSent.glucoseObservedAt, let current = preview?.context.glucose?.observed_at else { return notSent }
        return at == current ? notSent : nil
    }

    /// Nothing left the phone: the card (and its haptic) on the tab, a notification when the tab is not in front.
    /// Glucose fell by the server's threshold (bolus-not-sent.v1: 5 mg/dL) between the slide and the refusal.
    nonisolated static func glucoseDropped(before: RemoteCommandContextView.Glucose?, after: RemoteCommandContextView.Glucose?) -> Bool {
        guard let before, let after else { return false }
        return before.value - after.value >= 5
    }

    private func reportNotSent(why: String?, risk: String?, carbs: Int, insulin: Decimal, warnings: [RemoteCommandNotice], dataChanged: Bool, refresh: Bool = true) async {
        // The phone's own refusal has read the data already: never a second check (the one shown is the one it read).
        if refresh { await refreshPreview() }
        let lowRisk = risk != nil || warnings.contains { Self.lowWarningCodes.contains($0.code) || $0.needsSeparateConfirmation }
        let card = BolusNotSent(
            id: UUID(),
            insulinU: insulin,
            carbsG: carbs,
            why: why,
            risk: risk,
            glucoseObservedAt: preview?.context.glucose?.observed_at,
            offersCarbsFirst: dataChanged && insulin > 0 && carbs > 0 && lowRisk,
            dataChanged: dataChanged
        )
        notSent = card
        if !isOnScreen {
            notSentNotifier?.commandNotSent(patientID: patientID, title: card.notificationTitle(patientName: flow.patientName), body: card.notificationBody(loop: loopNames))
        }
    }

    nonisolated static let lowWarningCodes: Set<String> = ["INSULIN_WHILE_LOW", "DOSE_LINE_LOW", "LOW_GLUCOSE", "GLUCOSE_FALLING_OR_LOW"]

    #if DEBUG
    /// Visual checks with fixtures (GLUCOMIND_UI_FIXTURES_NOT_SENT): the card of 18.11 without sending anything.
    public func showFixtureNotSent(dataChanged: Bool = true) {
        notSent = BolusNotSent(
            id: UUID(),
            insulinU: insulinU ?? 3.6,
            carbsG: carbsG ?? 30,
            why: dataChanged ? "W trakcie wysyłania glukoza wyraźnie spadła z 97 do 90 mg/dL." : "Face ID nie potwierdziło.",
            risk: dataChanged ? "Z tą dawką prognoza schodzi do ok. 62 mg/dL." : nil,
            glucoseObservedAt: nil,
            offersCarbsFirst: dataChanged,
            dataChanged: dataChanged
        )
    }
    #endif

    // MARK: The short warning sheet (bolus-short-warnings.v1)

    /// The sheet for the amounts on screen and their check; nil: the slider may send. `summary`: the checks' row (it
    /// decides whether the forecast is asked about).
    public func warningSheet(summary: BolusCheckSummary, loopLowAt: Date?, loopGenitive: String?) -> BolusWarningSheet? {
        guard let preview, let insulin = insulinU, let carbs = carbsG else { return nil }
        let forecast = preview.forecast
        let drawsDoseLine = forecast?.excessLine != nil || forecast?.drawsDoseLineOverLoop == true || forecast?.isLoopOnly == false
        let doseLow = drawsDoseLine ? forecast?.lowMarker : nil
        let calculation = preview.dose_calculation
        return BolusWarningSheet.make(BolusWarningSheet.Input(
            insulinU: NSDecimalNumber(decimal: insulin).doubleValue,
            carbsG: carbs,
            warnings: preview.warnings,
            glucose: preview.context.glucose,
            glucoseAgeMinutes: preview.context.glucose.flatMap { ServerDate.parse($0.observed_at) }.map { max(0, Int(now().timeIntervalSince($0) / 60)) },
            loopLowAt: loopLowAt,
            loopGenitive: loopGenitive,
            withDoseLow: doseLow,
            withDoseIsLow: doseLow != nil || forecast?.totalLowWithoutLine != nil,
            asksForecast: summary.confirmations.contains { $0.id.hasPrefix("forecast-") },
            calculatorU: calculation.flatMap { Self.sheetCalculatorDose($0, carbsG: carbs, step: preview.bolus_step ?? 0.05) },
            calculatorWhy: calculation?.reason_code.flatMap(Self.loweredReasonWords),
            icrU: calculation?.icr_dose_u,
            carbsAlreadySent: retry?.carbsKept == true
        ))
    }

    /// The calculator's dose as the form offers it: its default for a meal; at 0 g the offered correction, else its own
    /// result rounded down to the pump's step. Nil when it could not count.
    nonisolated static func sheetCalculatorDose(_ calculation: DoseCalculation, carbsG: Int, step: Double) -> Double? {
        guard calculation.calculated != false else { return nil }
        if carbsG > 0 { return calculation.default_u }
        if calculation.offersHigher, let higher = calculation.higher_u { return higher }
        let raw = max(0, calculation.calculator_u ?? calculation.default_u)
        let hundredths = max(1, Int((step * 100).rounded()))
        return Double(Int((raw * 100 + 1e-6).rounded(.down)) / hundredths * hundredths) / 100
    }

    /// After "Zmień na X j" the same question does not come back (BolusAcceptedChange).
    private var acceptedChange: BolusAcceptedChange?

    public func silencesWarning(_ sheet: BolusWarningSheet) -> Bool {
        acceptedChange?.silences(sheet, now: now()) ?? false
    }

    /// The sheet's large button on the form; nothing is sent. "Wróć…" changes nothing.
    public func apply(_ main: BolusWarningSheet.Main, from sheet: BolusWarningSheet) {
        switch main {
        case .carbsFirst:
            startCarbsFirst(insulin: insulinU ?? 0, card: nil)
        case let .change(units):
            acceptedChange = BolusAcceptedChange(sheet: sheet, units: units, at: now())
            setInsulin(units)
            insulinEdited = true
            dismissFinishedOutcome()
            schedulePreview()
        case .typeCarbs:
            insulinText = "0"
        case .noInsulin:
            insulinText = ""
        case .checkPump, .checkHistory, .back:
            break
        }
    }

    /// "Najpierw węglowodany": the carbs now, no insulin, a reminder when glucose stops falling (the reminder ticks "Zapisz
    /// jako posiłek"). Only the form changes: the slider sends, as always.
    public func applyCarbsFirst() {
        guard let card = visibleNotSent, card.offersCarbsFirst else { return }
        startCarbsFirst(insulin: card.insulinU, card: card)
    }

    private func startCarbsFirst(insulin: Decimal, card: BolusNotSent?) {
        let change = BolusCarbsFirstChange(
            insulinBefore: insulinText,
            insulinEditedBefore: insulinEdited,
            reminderPlanBefore: reminderPlan,
            insulinU: insulin,
            latestReminderAt: now().addingTimeInterval(TimeInterval(BolusReminderPlan.stoppedFallingLimitMinutes * 60)),
            card: card
        )
        isApplyingCarbsFirst = true
        defer { isApplyingCarbsFirst = false }
        insulinText = "0"
        var plan = reminderPlan
        plan.secondDose = .whenStoppedFalling
        // No bolus now: no insulin waits for the meal, so "Pora na posiłek" would never come (the plan before comes back with "Cofnij").
        plan.mealTime = false
        reminderPlan = plan
        notSent = nil
        carbsFirst = change
    }

    /// "Cofnij": the form as it was before "Najpierw węglowodany" (the refusal card does not come back: nothing changed
    /// about it, and the slider says what it sends).
    public func undoCarbsFirst() {
        guard let change = carbsFirst else { return }
        isApplyingCarbsFirst = true
        defer { isApplyingCarbsFirst = false }
        reminderPlan = change.reminderPlanBefore
        insulinText = change.insulinBefore
        insulinEdited = change.insulinEditedBefore
        carbsFirst = nil
        notSent = change.card
    }

    /// The caregiver emptied the whole form, whichever field went last: the next carbs fill the dose again, and a retry
    /// of a refused command is over (its amounts are gone).
    private func startOverIfEmptied() {
        guard !isSettingInsulin, carbsText.trimmingCharacters(in: .whitespaces).isEmpty, insulinText.isEmpty else { return }
        insulinEdited = false
        retry = nil
    }

    /// After a sent command the form starts over; the command's state stays visible. Nothing holds the amounts any more.
    public func clearForm() {
        acceptedChange = nil
        sliderHoldsDose = false
        holdStartedUnchecked = false
        quickDose = nil
        doseFilledFor = nil
        slideInProgress = false
        pendingLowGlucoseConfirmation = false
        isSettingInsulin = true
        carbsText = ""
        insulinText = ""
        isSettingInsulin = false
        insulinEdited = false
        mealLater = false
        reminderPlan = BolusReminderPlan()
        saveAsMeal = true
        saveAsMealBeforeReminders = nil
        schedulePreview()
    }

    /// Glucose has risen for the last 10 min (three readings, each higher): "gdy zacznie rosnąć" would fire at once.
    public var glucoseRisingNow: Bool {
        BolusReminderPlan.isRising(readings, now: now())
    }

    /// Glucose falls now (readings, or the calculator lowering for it): "Gdy przestanie spadać" is offered.
    public var glucoseFallingNow: Bool {
        if let code = preview?.dose_calculation?.reason_code, code == "FALLING" || code == "LOW_CARBS_FIRST" { return true }
        return BolusReminderPlan.isFalling(readings, now: now())
    }

    /// After "Podano" the loop's new forecast is waited for: the empty form is checked again (no request while one is
    /// on its way, nothing while the form holds amounts). 2026-11-15: nothing else asked for it, so "przelicza po
    /// bolusie" stayed up to 15 min.
    public func recheckForLoopForecast() {
        guard !isLocked, (carbsG ?? 0) == 0, (insulinU ?? 0) == 0 else { return }
        schedulePreview()
    }

    private func schedulePreview() {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await self?.refreshPreview()
        }
    }

    public func refreshPreview() async {
        previewGeneration += 1
        let generation = previewGeneration
        stopRetrying()
        guard let carbs = carbsG, let insulin = insulinU else {
            previewError = "Wpisz liczby."
            return
        }
        let later = mealLater && carbs > 0
        // Held amounts are checked as they are, so the check matches the screen.
        let heldAtStart = amountsHeld
        // A retry goes on counting from the first try; a new check (typing) starts over.
        if previewWaitStart == nil || previewFailures == 0 { previewWaitStart = now() }
        let timing = pendingTiming
        do {
            // A dose already on the form for these carbs is checked as it is, never replaced (owner 2026-11-13).
            let pinnedAtStart = dosePinned
            let result = try await api.previewRemoteCommand(patientID: patientID, carbsG: carbs, insulinU: insulinEdited || heldAtStart || pinnedAtStart || startsByICR(carbs) ? insulin : nil, bolusStep: flow.bolusStep, mealInMinutes: later ? Self.mealLaterMinutes : nil, proposalID: retry?.proposalID, source: retry?.proposalID != nil ? .chatCard : .bolusScreen, plannedBolusID: nil, timing: timing)
            if timing != nil, pendingTiming == timing { pendingTiming = nil }
            // A newer check was asked for meanwhile (typing, live updates): its answer wins, this one is dropped.
            guard generation == previewGeneration else { return }
            notePreviewTime(of: result)
            if let chartReadings = result.chart_readings {
                readingsCameWithPreview = true
                showReadings(chartReadings)
                if !readingsLoaded { readingsLoaded = true }
            } else {
                readingsCameWithPreview = false
            }
            flow.adopt(result)
            previewedMealLater = later
            preview = result
            previewedAt = now()
            // The empty form's answer is the next opening's read-ahead too.
            if carbs == 0, result.carbs_g == 0, result.insulin_u == 0 { BolusCheckPrefetch.shared.store(result, patientID: patientID, at: now()) }
            if let schedule = result.icr_schedule {
                let saved = IcrScheduleStore.Saved(schedule: schedule, pumpBolusStep: result.pumpBolusStep, savedAt: now())
                savedSchedule = saved
                icrSchedules.save(saved, patientID: patientID)
            }
            // A dose counted on the phone before any check, while glucose turns out low: the check's own dose (carbs
            // first) replaces it (owner 2026-11-14).
            if doseFromKeptICR, !insulinEdited, !amountsHeld, carbsG == carbs, carbs > 0,
               result.dose_calculation?.carbsFirst == true || result.warnings.contains(where: \.needsSeparateConfirmation) {
                doseFromKeptICR = false
                let filled = Self.defaultDose(result)
                setInsulin(filled)
                quickDose = nil
                doseFilledFor = filled != nil ? DoseFill(carbsG: carbs, mealLater: later) : nil
                schedulePreview()
                return
            }
            doseFromKeptICR = false
            previewError = nil
            previewFailures = 0
            // Not from a check started before the form was held or cleared.
            // Nor over a dose the form already shows for these carbs: once it is there, only the caregiver changes it
            // (new carbs, the meal time, their own dose or a tap); a later check only says what it thinks of it.
            if !insulinEdited, !heldAtStart, !amountsHeld, !pinnedAtStart, !dosePinned, carbsG == carbs {
                // The calculator's default (never above carbs / ICR); an older server: carbs / ICR.
                let filled = carbs > 0 ? Self.defaultDose(result) : nil
                setInsulin(filled)
                doseFilledFor = filled != nil ? DoseFill(carbsG: carbs, mealLater: later) : nil
                // By ICR (dose-basis.v1) the form's dose is not the one this check was for: check it, so the chart,
                // the warnings and the line under the dose are for the dose on screen.
                if carbs > 0, let shown = Self.defaultDose(result), abs(shown - result.insulin_u) > 1e-6 { schedulePreview() }
            }
        } catch {
            // A check cancelled by a newer one (typing) or cut short by leaving the tab is not a failure: the last check
            // stays on screen.
            guard generation == previewGeneration, !Task.isCancelled, !error.isRequestCancellation else { return }
            if let refusal = error.remoteCommandRefusal {
                previewError = refusal
                return
            }
            // The connection (a lock, a tunnel, a slow moment): the last check stays on screen and is tried again. The
            // slider still refuses a check older than `previewMaxAge`.
            if previewFailures < previewRetryDelays.count {
                let delay = previewRetryDelays[previewFailures]
                previewFailures += 1
                previewRetry = Task { [weak self] in
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    // This task must not cancel itself by the new check's stopRetrying.
                    self?.previewRetry = nil
                    await self?.refreshPreview()
                }
            } else {
                previewError = "Nie udało się wczytać danych pacjenta."
            }
        }
    }

    /// The tab's opening, a pull, a retry or a slow answer is reported with the next check, and said in the phone's log.
    private func notePreviewTime(of result: RemoteCommandPreview) {
        defer {
            previewWaitStart = nil
            reportsNextPreview = false
        }
        guard let start = previewWaitStart else { return }
        let waited = Int((now().timeIntervalSince(start) * 1000).rounded())
        guard reportsNextPreview || previewFailures > 0 || waited >= 2_000 else { return }
        pendingTiming = RemoteCommandPreviewTiming(clientMs: max(0, waited), serverMs: result.server_ms, attempts: previewFailures + 1)
        NSLog("[BOLUS-TAB] check waited=%dms server=%dms attempts=%d", waited, result.server_ms ?? -1, previewFailures + 1)
    }

    private func setInsulin(_ value: Double?) {
        isSettingInsulin = true
        insulinText = value.map { RemoteCommandFormat.units($0) } ?? ""
        isSettingInsulin = false
    }
}


/// "Przypomnij" in the Bolus tab: the WBT and/or a second dose, when glucose starts rising or after a set time. Nothing
/// here computes a dose: at the reminder the caregiver decides.
public struct BolusReminderPlan: Equatable, Sendable {
    public enum SecondDose: Equatable, Sendable {
        case whenRising
        case whenStoppedFalling
        case after(minutes: Int)
    }

    /// "Gdy przestanie spadać" waits at most this long (the sheet's "najpóźniej za 3 h").
    public static let stoppedFallingLimitMinutes = 180

    public var wbt = false
    public var secondDose: SecondDose?
    /// meal-time.v1 (owner 2026-11-25): "Pora na posiłek" when a "Za 15 min" meal is due. Only with "Za 15 min": the view
    /// model ticks it when "Za 15 min" is chosen (owner 2026-12-08) and clears it when the meal time goes back to "Teraz".
    public var mealTime = false

    /// The ready-made delays of "Kolejna dawka za zadany czas"; "Inny" takes 5-240 min.
    public static let presetMinutes = [15, 30, 60]
    public static let customMinutesRange = 5...240
    /// The WBT reminder comes 2,5 h after the bolus.
    public static let wbtMinutes = 150

    public init(wbt: Bool = false, secondDose: SecondDose? = nil, mealTime: Bool = false) {
        self.wbt = wbt
        self.secondDose = secondDose
        self.mealTime = mealTime
    }

    public var isEmpty: Bool { !wbt && secondDose == nil && !mealTime }
    public var count: Int { (wbt ? 1 : 0) + (secondDose == nil ? 0 : 1) + (mealTime ? 1 : 0) }
    /// The meal's own reminders (WBT, a second dose): they need the dose to become a meal. "Pora na posiłek" does not.
    public var needsMeal: Bool { wbt || secondDose != nil }

    public var reminders: [BolusReminder] {
        var list: [BolusReminder] = []
        switch secondDose {
        case .whenRising?: list.append(.secondDoseWhenRising)
        case .whenStoppedFalling?: list.append(.secondDoseWhenStoppedFalling)
        case let .after(minutes)?: list.append(.secondDoseAfter(minutes: minutes))
        case nil: break
        }
        if wbt { list.append(.wbt) }
        if mealTime { list.append(.mealTime) }
        return list
    }

    /// "18:35 · WBT 20:35", "Gdy rośnie · WBT 20:35": the chip once something is set.
    public func chipText(from start: Date, calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if mealTime { parts.append("posiłek \(Self.clock(start.addingTimeInterval(TimeInterval(RemoteBolusViewModel.mealLaterMinutes * 60)), calendar: calendar))") }
        switch secondDose {
        case .whenRising?: parts.append("Gdy rośnie")
        case .whenStoppedFalling?: parts.append("Gdy przestanie spadać")
        case let .after(minutes)?: parts.append(Self.clock(start.addingTimeInterval(TimeInterval(minutes * 60)), calendar: calendar))
        case nil: break
        }
        if wbt { parts.append("WBT \(Self.clock(start.addingTimeInterval(TimeInterval(Self.wbtMinutes * 60)), calendar: calendar))") }
        return parts.joined(separator: " · ")
    }

    /// Rising: the last three readings span at least 10 min, each higher than the one before, at least 3 mg/dL in all
    /// (the server's rule for "gdy zacznie rosnąć"). Readings older than 20 min say nothing about now.
    /// Falling: the last three readings span at least 10 min, each lower than the one before, at least 6 mg/dL in all.
    public static func isFalling(_ readings: [DashboardReading], now: Date) -> Bool {
        let dated = readings.compactMap { reading in ServerDate.parse(reading.at).map { (at: $0, value: reading.value) } }
            .filter { now.timeIntervalSince($0.at) <= 20 * 60 }
            .sorted { $0.at < $1.at }
        guard dated.count >= 3 else { return false }
        let last = Array(dated.suffix(3))
        guard last[2].at.timeIntervalSince(last[0].at) >= 10 * 60 - 30 else { return false }
        return last[0].value > last[1].value && last[1].value > last[2].value && last[0].value - last[2].value >= 6
    }

    public static func isRising(_ readings: [DashboardReading], now: Date) -> Bool {
        let dated = readings.compactMap { reading in ServerDate.parse(reading.at).map { (at: $0, value: reading.value) } }
            .filter { now.timeIntervalSince($0.at) <= 20 * 60 }
            .sorted { $0.at < $1.at }
        guard dated.count >= 3 else { return false }
        let last = Array(dated.suffix(3))
        guard last[2].at.timeIntervalSince(last[0].at) >= 10 * 60 - 30 else { return false }
        return last[0].value < last[1].value && last[1].value < last[2].value && last[2].value - last[0].value >= 3
    }

    public static func clock(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pl_PL")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

/// A slide that sent nothing (bolus-not-sent.v1, owner 2026-11-19). The server's refusal reads "<why>\n<risk>" (the
/// worsening since the slide, then the forecast with this dose); the phone's own refusals have only a why.
public struct BolusNotSent: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let insulinU: Decimal
    public let carbsG: Int
    /// "Dlaczego?": one sentence, never "Nic nie zostało wysłane" again (the card says it once).
    public let why: String?
    /// The risk in red: "Z tą dawką prognoza schodzi do ok. 62 mg/dL."
    public let risk: String?
    /// The reading on screen once it was refused: a newer one takes the card away.
    public let glucoseObservedAt: String?
    /// "Najpierw węglowodany" fits: insulin with carbs, refused over a low.
    public let offersCarbsFirst: Bool
    /// The data changed while sending (the server's or the phone's refusal): the sheet. Otherwise (Face ID, the
    /// network, limits) a line above the slider is enough (owner 2026-11-19).
    public var dataChanged: Bool = false

    /// The refusal sheet's one line: "Glukoza spadła z 97 do 90.", "Trio podało 1,2 j o 11:41."; a new warning is said
    /// by the short sheet's heading, its whole text is behind "Dlaczego?".
    public func shortWhy(newWarning: String?) -> String? {
        guard var text = why else { return nil }
        if text.hasPrefix("Pojawiło się nowe ostrzeżenie:") || text.contains("pojawiło się ostrzeżenie:") {
            return newWarning.map { "\($0)." } ?? "Pojawiło się nowe ostrzeżenie."
        }
        for (long, short) in [("W trakcie wysyłania ", ""), ("wyraźnie ", ""), (" mg/dL", "")] {
            text = text.replacingOccurrences(of: long, with: short)
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    public var title: String { insulinU > 0 ? "Bolus nie został wysłany" : "Węglowodany nie zostały wysłane" }

    /// The server's (or the phone's) words split into why and risk; the repeated "nothing was sent" goes.
    public static func parts(of message: String) -> (why: String?, risk: String?) {
        let lines = message.split(separator: "\n").map { cleaned(String($0)) }.filter { !$0.isEmpty }
        return (lines.first, lines.count > 1 ? lines[1] : nil)
    }

    nonisolated static func cleaned(_ text: String) -> String {
        var out = text
        for phrase in ["Nic nie zostało wysłane.", "Nic nie zostało wysłane", "Nic nie wysłano.", "Nic nie wysłano,"] {
            out = out.replacingOccurrences(of: phrase, with: "")
        }
        return out.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func notificationTitle(patientName: String?) -> String {
        patientName.map { "\(title) · \($0)" } ?? title
    }

    public func notificationBody(loop: LoopSystemNames) -> String {
        ["Nic nie zostało wysłane do \(loop.genitive).", why, "Otwórz Bolus, aby sprawdzić i przesunąć ponownie."]
            .compactMap { $0 }.joined(separator: " ")
    }
}

/// What "Najpierw węglowodany" changed on the form, for its summary and "Cofnij".
public struct BolusCarbsFirstChange: Equatable, Sendable {
    public let insulinBefore: String
    public let insulinEditedBefore: Bool
    public let reminderPlanBefore: BolusReminderPlan
    public let insulinU: Decimal
    public let latestReminderAt: Date
    /// The refusal card it replaced: "Cofnij" brings it back; nil from the warning sheet (nothing was refused).
    public let card: BolusNotSent?
}
