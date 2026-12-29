import Combine
import SwiftUI
import GlucoMindCore

/// The first tab: a glance at the patient with no scrolling. The glucose with IOB and COB, the chart with the last bolus
/// in its header, problems in rows of their own while there are any, and time in range next to the loop and equipment. (The "Teraz" strip between the
/// glucose and the chart was dropped on 2026-10-23: it mostly repeated the tiles and the meals tab's badge.)
struct DashboardView: View {
    let apiClient: APIClient
    let patientID: String
    let patientName: String
    /// The other patients, offered in a bubble under the name.
    let patientChoices: PatientChoices
    let onShowPatientSelection: () -> Void
    let onOpenNotification: (_ pushUserInfo: [AnyHashable: Any]) -> Void
    let onSignOut: () async -> Void
    /// The home-screen widget's equipment field was tapped: the equipment list opens.
    let equipmentRequest: UUID?
    let onEquipmentRequestHandled: (UUID) -> Void
    /// A pattern's push was tapped: Wzorce open at its card.
    let therapyPatternRequest: TherapyPatternRequest?
    let onTherapyPatternRequestHandled: (TherapyPatternRequest) -> Void
    /// Wzorce for this caregiver (an owner of a Trio patient): their row on Teraz.
    let therapyPatternsAvailable: Bool
    /// The server has answered about this patient: off then means off, and the remembered row goes.
    let therapyPatternsAnswered: Bool
    /// The server serves the forecast line for this patient; with this phone's switch on the chart keeps room on the
    /// right and draws the line there.
    let predictionLineAvailable: Bool
    @AppStorage(PredictionLinePreference.key) private var lineShown = PredictionLinePreference.defaultShown
    /// Swiping the screen sideways goes to the previous or the next patient.
    let swipe: PatientSwipe

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.liveUpdates) private var liveUpdates
    @StateObject private var viewModel: DashboardViewModel
    /// The tab is on screen (a hidden tab does not read on a return; it reads when shown, through its loop).
    @State private var isOnScreen = false
    /// The chart's data with its scrolled-back history. Plain @State like `pull`: only the chart card observes it, so
    /// loading history never re-renders the rest of the screen.
    @State private var chartStore: DashboardChartStore
    /// Pull to refresh, handled here instead of by a scroll view: how far the finger pulled the cards (rubber-banded)
    /// and whether it is still down. Each card springs after it on its own, which gives the cascade.
    /// Held as plain @State (not @StateObject): the screen itself does not observe it, so a drag frame re-renders only
    /// the thin wrappers that move the cards, never the cards' contents (the chart above all).
    @State private var pull = PullModel()
    @State private var showsEquipment = false
    @State private var showsTimeInRange = false
    /// The newest reading the home-screen widget was told about.
    @State private var widgetReading: String?
    @StateObject private var predictionLine: PredictionLineModel
    /// Where the carousel is while a sideways swipe moves it. Plain @State like `pull`, for the same reason.
    @State private var swipeModel = PatientSwipeModel()
    /// The other patients' glucose for the pill under the name (another patient below 70).
    @StateObject private var othersWatch = OtherPatientsWatch()
    /// Wzorce's row on Teraz (what repeats, a change being compared).
    @StateObject private var patternsRow: TherapyPatternsRowModel
    @State private var patternsSheet: TherapyPatternsSheet?
    /// The Teraz tour (TerazTour): whose "seen" mark, what else is on screen, the requests from Ustawienia.
    let tourHost: BolusTourHost?
    /// Patients on this phone: the other patients' step only with more than one.
    let patientCount: Int
    private static let tourStore = UserDefaultsSpotlightTourSeenStore()
    @State private var terazTourKey: String?

    init(
        patient: AccessiblePatient,
        apiClient: APIClient,
        patientChoices: PatientChoices,
        onShowPatientSelection: @escaping () -> Void,
        onOpenNotification: @escaping (_ pushUserInfo: [AnyHashable: Any]) -> Void,
        onSignOut: @escaping () async -> Void,
        equipmentRequest: UUID? = nil,
        onEquipmentRequestHandled: @escaping (UUID) -> Void = { _ in },
        therapyPatternRequest: TherapyPatternRequest? = nil,
        onTherapyPatternRequestHandled: @escaping (TherapyPatternRequest) -> Void = { _ in },
        therapyPatternsAvailable: Bool = false,
        therapyPatternsAnswered: Bool = false,
        predictionLineAvailable: Bool = false,
        swipe: PatientSwipe,
        tourHost: BolusTourHost? = nil,
        patientCount: Int = 1
    ) {
        self.tourHost = tourHost
        self.patientCount = patientCount
        self.apiClient = apiClient
        self.patientID = patient.patient_id
        self.patientName = patient.display_name
        self.patientChoices = patientChoices
        self.onShowPatientSelection = onShowPatientSelection
        self.onOpenNotification = onOpenNotification
        self.onSignOut = onSignOut
        self.equipmentRequest = equipmentRequest
        self.onEquipmentRequestHandled = onEquipmentRequestHandled
        self.therapyPatternRequest = therapyPatternRequest
        self.onTherapyPatternRequestHandled = onTherapyPatternRequestHandled
        self.therapyPatternsAvailable = therapyPatternsAvailable
        self.therapyPatternsAnswered = therapyPatternsAnswered
        _patternsRow = StateObject(wrappedValue: TherapyPatternsRowModel(apiClient: apiClient, patientID: patient.patient_id))
        self.predictionLineAvailable = predictionLineAvailable
        self.swipe = swipe
        // From the cache: the page swiped to is already loaded, and the tabs rebuilt for that patient show the same data.
        let page = swipe.pages.page(for: patient.patient_id, apiClient: apiClient)
        _viewModel = StateObject(wrappedValue: page.viewModel)
        _predictionLine = StateObject(wrappedValue: page.predictionLine)
        _chartStore = State(initialValue: page.chartStore)
    }

    private var lineOn: Bool { predictionLineAvailable && lineShown }

    var body: some View {
        // The top bar is a real toolbar, so the bell and settings bubble is the very one the chat and meals get.
        NavigationStack {
            // The cards fill the space above the tab bar and the chart takes whatever the others leave, so the
            // screen never scrolls. Only the cards are pulled down to refresh; the top bar stays put.
            // The patients before and after sit one page to each side and come along with the finger.
            carousel
                // Teraz has no text field: a keyboard left from another tab or a sheet must not squeeze the chart to its
                // minimum and leave empty space under the tiles.
                .ignoresSafeArea(.keyboard, edges: .bottom)
                // The glucose is 92 pt and the lines under it are already large: a larger system text size made them
                // wrap and crowd the screen. Smaller sizes still apply; larger ones stop at the default here.
                .dynamicTypeSize(...DynamicTypeSize.large)
                .overlay(alignment: .top) {
                    PullIndicator(pull: pull)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 12)
                // Which patient this is: small dots centred between the name and the glucose, shown for a few seconds
                // on entry and while and after a swipe, then gone.
                .overlay(alignment: .top) {
                    if swipe.count > 1 {
                        // Another patient below 70: their dot grows into a pill with name and value, a tap opens them.
                        PatientDots(model: swipeModel, watch: othersWatch, index: swipe.index, count: swipe.count, order: patientOrder, onRed: onUrgentRed, onOpen: openPatient)
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(pullGesture)
                // One patient: no sideways gesture at all, the screen never moves sideways.
                .simultaneousGesture(swipe.count > 1 ? swipeGesture : nil)
                .coordinateSpace(.named(PatientSwipeModel.space))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if swipeModel.width != $0 + 32 { swipeModel.width = $0 + 32 } }
                .background(DashboardPalette.pageBackground)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                // The title in white on the red of Teraz below 54, also in light mode.
                .toolbarColorScheme(onUrgentRed ? .dark : nil, for: .navigationBar)
                .toolbar {
                    topBar
                }
                #endif
                .sheet(isPresented: $showsEquipment) {
                    if let dashboard = viewModel.dashboard {
                        EquipmentSheet(items: DashboardGlance.equipment(dashboard, now: .now), loop: DashboardGlance.loop(dashboard, now: .now))
                    }
                }
                .sheet(item: $patternsSheet, onDismiss: {
                    Task { await patternsRow.load() }
                }) { sheet in
                    TherapyPatternsScreen(apiClient: apiClient, patientID: patientID, initialKey: sheet.key)
                }
                .sheet(isPresented: $showsTimeInRange) {
                    if let dashboard = viewModel.dashboard {
                        TimeInRangeSheet(
                            dayBands: DashboardGlance.rangeBands(dashboard.readings, hours: 24, now: .now),
                            dayCoverage: DashboardGlance.sensorCoverage(dashboard.readings, hours: 24, now: .now),
                            load: { [apiClient, patientID] days in try await apiClient.getDashboardTimeInRange(patientID: patientID, days: days) }
                        )
                    }
                }
        }
        .overlay {
            if viewModel.dashboard == nil, viewModel.errorMessage == nil {
                BrandSpinner(delay: 0.4)
                    .transition(.opacity)
            }
        }
        // The first data fades in and the spinner out, instead of the screen filling in one frame.
        .animation(.easeOut(duration: 0.25), value: viewModel.dashboard == nil)
        // Every refresh's last 24 h go on top of the chart's history.
        .onReceive(viewModel.$dashboard) { dashboard in
            if let dashboard {
                chartStore.apply(dashboard)
                LaunchSplashController.shared.markContentReady()
            }
            // A new reading while the app is open: the widget reloads now (free in the foreground, not from its budget).
            if let reading = dashboard?.glucose?.observed_at, reading != widgetReading {
                widgetReading = reading
                HomeWidgetReloader.reload()
            }
        }
        // The line reads every minute while it is on and the screen is open; off, nothing is asked and nothing stays.
        .task(id: lineOn && scenePhase == .active) {
            guard lineOn else {
                predictionLine.clear()
                return
            }
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await predictionLine.load()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        .onReceive(viewModel.$errorMessage) { error in
            if error != nil { LaunchSplashController.shared.markContentReady() }
        }
        .onChange(of: equipmentRequest, initial: true) { _, request in
            guard let request else { return }
            showsEquipment = true
            onEquipmentRequestHandled(request)
        }
        .onChange(of: therapyPatternRequest, initial: true) { _, request in
            guard let request else { return }
            patternsSheet = TherapyPatternsSheet(key: request.key)
            onTherapyPatternRequestHandled(request)
        }
        // Wzorce read with the screen: on every return to the foreground.
        .task(id: therapyPatternsAvailable && scenePhase == .active) {
            guard therapyPatternsAvailable, scenePhase == .active else { return }
            await patternsRow.load()
        }
        .onChange(of: therapyPatternsAnswered && !therapyPatternsAvailable, initial: true) { _, off in
            if off { patternsRow.forget() }
        }
        // The tab's loop while it is on screen and the app is in the foreground (stale-ui.v1): started again on every
        // return and tab switch; after inactivity the glucose is dimmed with a spinner until the new read is in.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await viewModel.run()
        }
        // The other patients read every two minutes or so while this screen is on and the app active, for the pill.
        .task(id: scenePhase == .active) {
            guard scenePhase == .active, patientChoices.canChange else { return }
            othersWatch.watch(patientChoices.others.map { (patient: $0, viewModel: swipe.pages.page(for: $0.patient_id, apiClient: apiClient).viewModel) })
            await othersWatch.run()
        }
        .onAppear {
            isOnScreen = true
            if swipe.count > 1, LaunchSplashController.shared.phase == .gone { swipeModel.showDots() }
        }
        // On app launch the dots wait for the hummingbird splash to go, so they are not spent behind it.
        .onReceive(LaunchSplashController.shared.$phase) { phase in
            if phase == .gone, swipe.count > 1, isOnScreen { swipeModel.showDots(for: 3) }
        }
        .onDisappear {
            isOnScreen = false
            interruptTerazTour()
        }
        // Once per person on this phone, when Teraz is calm (never over a low or a button to act).
        .task(id: isOnScreen) {
            guard isOnScreen else { return }
            await autoStartTerazTour()
        }
        .onChange(of: tourHost?.request ?? 0) { _, _ in requestTerazTour() }
        // A low, a forecast low or a button to act comes up: the tour goes at once and is not counted as seen.
        .onChange(of: terazCalm.allowsTour) { _, calm in
            if !calm { interruptTerazTour() }
        }
        .environment(\.terazTourRequest, tourHost == nil ? nil : { requestTerazTour() })
        #if canImport(UIKit)
        // A read on every foreground transition, not only through SwiftUI restarting the task above (a read already
        // running is joined, never doubled).
        // Before the first frame back: after a while away Teraz opens on the loader, not on the old read or an old failure.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            guard isOnScreen else { return }
            viewModel.prepareForReturn()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard isOnScreen else { return }
            Task { await viewModel.refreshAfterReturn() }
        }
        #endif
        // The live stream came back (reconnect after the background or a dropped connection): events may have been
        // missed while it was down, so the dashboard reads again too.
        .onReceive(liveUpdates?.changes.filter { $0 == .resync }.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in
            guard isOnScreen, scenePhase == .active else { return }
            Task { await viewModel.refreshAfterReturn() }
        }
        // The other caregiver tapped "Podano" or "Cofnij": this phone shows it at once.
        .onReceive(liveUpdates?.changes.filter { $0 != .resync && $0.concerns(kind: "hypo") }.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()) { _ in
            guard isOnScreen, scenePhase == .active else { return }
            Task { await viewModel.refreshAfterUndoWindow() }
        }
    }

    // MARK: Teraz tour

    /// What the tour needs to know about the screen now.
    private var terazCalm: TerazTour.Calm {
        guard let dashboard = viewModel.dashboard else {
            return TerazTour.Calm(state: nil, needsAttention: false, hasAction: false, glucose: nil, fresh: false)
        }
        let now = Date()
        let situation = NowSituation.display(situation: dashboard.situation, glucose: dashboard.glucose, freshness: viewModel.freshness,
                                             readFailed: viewModel.errorMessage != nil, lastSuccessAt: viewModel.lastSuccessAt, now: now).situation
        let age = dashboard.glucose?.observedAt.map { DashboardFormat.wholeMinutes(since: $0, now: now) } ?? Int.max
        let fresh = !viewModel.freshness.hidesGlucose(observedAt: dashboard.glucose?.observedAt, now: now) && age <= 10
        return TerazTour.Calm(state: situation?.state, needsAttention: situation?.needsAttention ?? false,
                              hasAction: situation?.action != nil, glucose: dashboard.glucose.map { Double($0.value) }, fresh: fresh)
    }

    /// Wzorce's row as DashboardCards shows it (the tour never runs over a low, which hides it).
    private var hasPatternsRowOnScreen: Bool {
        (therapyPatternsAvailable || !therapyPatternsAnswered) && patternsRow.dashboardRow != nil
    }

    private func terazConditions(_ host: BolusTourHost) -> TerazTour.StartConditions {
        TerazTour.StartConditions(
            calm: terazCalm,
            setupGuideShowing: host.setupGuideShowing(),
            modalShowing: host.modalShowing() || showsEquipment || showsTimeInRange || patternsSheet != nil,
            onScreen: isOnScreen && scenePhase == .active,
            otherTourActive: host.controller.tour?.isActive == true && host.controller.tour?.tourID != TerazTour.id
        )
    }

    private func autoStartTerazTour() async {
        guard let host = tourHost else { return }
        #if DEBUG
        // GLUCOMIND_UI_FIXTURES_TERAZ_TOUR=1…6 (or a step's name): the tour at that step, whatever was seen (screenshots).
        if let value = ProcessInfo.processInfo.environment["GLUCOMIND_UI_FIXTURES_TERAZ_TOUR"], let step = TerazTourStep.fixture(value) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, host.controller.tour == nil else { return }
            startTerazTour(at: step, key: nil)
            return
        }
        #endif
        guard host.autoStartAllowed else { return }
        // Settled for two checks in a row (the first read, the splash, a sheet closing); a calm moment may come later.
        var settled = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled, host.controller.tour == nil else { return }
            guard let key = host.key() else { continue }
            guard SpotlightTourSeen.shouldAutoStart(tourID: TerazTour.id, key: key, store: Self.tourStore) else { return }
            settled = terazConditions(host).allowsAutoStart && LaunchSplashController.shared.phase == .gone ? settled + 1 : 0
            if settled >= 2 {
                startTerazTour(at: nil, key: key)
                return
            }
        }
    }

    /// The legend's row and Ustawienia: as soon as nothing else is up and the screen is calm.
    private func requestTerazTour() {
        guard let host = tourHost else { return }
        Task { @MainActor in
            for _ in 0..<20 {
                // The legend's sheet or Ustawienia closing first.
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard host.controller.tour == nil else { return }
                let conditions = terazConditions(host)
                if conditions.allowsRequestedStart && !conditions.modalShowing {
                    startTerazTour(at: nil, key: host.key())
                    return
                }
            }
        }
    }

    private func startTerazTour(at step: TerazTourStep?, key: String?) {
        guard let host = tourHost else { return }
        terazTourKey = key
        let available = TerazTour.isAvailable(patientCount: patientCount, hasPatternsRow: hasPatternsRowOnScreen)
        host.controller.isAvailable = available
        host.controller.sampleStep = false
        host.controller.onEnd = { outcome in
            SpotlightTourSeen.noteEnded(outcome, tourID: TerazTour.id, key: terazTourKey, store: Self.tourStore)
            withAnimation(.easeInOut(duration: 0.25)) { host.controller.tour = nil }
        }
        withAnimation(.easeInOut(duration: 0.25)) {
            host.controller.tour = SpotlightTour(tourID: TerazTour.id, steps: TerazTour.steps(hasSentence: terazCalm.state != nil),
                                                 startAt: step?.rawValue, isAvailable: available)
        }
    }

    private func interruptTerazTour() {
        guard let host = tourHost, host.controller.tour?.tourID == TerazTour.id, host.controller.tour?.isActive == true else { return }
        host.controller.tour?.interrupt()
        withAnimation(.easeInOut(duration: 0.2)) { host.controller.tour = nil }
    }

    /// Left: the hummingbird and the patient (a chevron when there are more patients), right: the bell and settings.
    #if os(iOS)
    @ToolbarContentBuilder
    private var topBar: some ToolbarContent {
        BubblelessToolbarItem(placement: .topBarLeading) {
            patientTitle
        }
        // No "Odśwież": the cards refresh by pulling them.
        ToolbarItem(placement: .topBarTrailing) {
            TopBarTrailingControls(
                apiClient: apiClient,
                patientID: patientID,
                onShowPatientSelection: onShowPatientSelection,
                onOpenNotification: onOpenNotification,
                onSignOut: onSignOut
            )
        }
    }
    #endif

    private var patientTitle: some View {
        SwipingPatientTitle(
            model: swipeModel,
            current: PatientTitle(name: patientName, choices: patientChoices, onRed: onUrgentRed),
            previousName: swipe.previous?.display_name,
            nextName: swipe.next?.display_name,
            choices: patientChoices
        )
        // White on the red of Teraz below 54, also in light mode.
        .foregroundStyle(onUrgentRed ? Color.white : Color.primary)
        .tourAnchor(.patients)
    }

    /// Only while the red is on screen: an old saved read waiting for the new one has none.
    private var onUrgentRed: Bool {
        guard let dashboard = viewModel.dashboard else { return false }
        return NowSituation.display(situation: dashboard.situation, glucose: dashboard.glucose, freshness: viewModel.freshness,
                                    readFailed: viewModel.errorMessage != nil, lastSuccessAt: viewModel.lastSuccessAt, now: .now).situation?.isUrgentRed == true
    }

    /// The patients in the list's order: the ones before this one, this one, the ones after.
    private var patientOrder: [String] {
        var order = patientChoices.others.map(\.patient_id)
        order.insert(patientID, at: min(swipe.index, order.count))
        return order
    }

    /// The pill's patient: the one beside this one slides in as with a swipe, any other opens straight away.
    private func openPatient(_ patientID: String) {
        guard !swipeModel.leaving else { return }
        if let next = swipe.next, next.patient_id == patientID {
            swipeModel.leave(toward: .leading, velocity: 0) { swipe.onSwipe(next) }
        } else if let previous = swipe.previous, previous.patient_id == patientID {
            swipeModel.leave(toward: .trailing, velocity: 0) { swipe.onSwipe(previous) }
        } else if let patient = patientChoices.others.first(where: { $0.patient_id == patientID }) {
            patientChoices.select(patient)
        }
    }

    private var pullGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                let distance = value.translation.height
                guard !pull.isSuppressed, distance > abs(value.translation.width) else {
                    pull.drag(distance: 0) { await viewModel.refreshFromPull() }
                    return
                }
                pull.drag(distance: distance) { await viewModel.refreshFromPull() }
            }
            .onEnded { _ in
                pull.release()
            }
    }

    /// The patient on screen with the patients before and after one page (the screen's width) to each side.
    private var carousel: some View {
        PatientCarousel(
            model: swipeModel,
            current: DashboardCards(
                viewModel: viewModel,
                chartStore: chartStore,
                pull: pull,
                prediction: lineOn ? predictionLine.line : nil,
                predictionOn: lineOn,
                // A sideways swipe that started on a tile is not a tap on it.
                onShowTimeInRange: { if !swipeModel.justSwiped { showsTimeInRange = true } },
                onShowEquipment: { if !swipeModel.justSwiped { showsEquipment = true } },
                onOpenConversation: { patientID, conversationID in
                    // Through the push routing, the one way into a conversation from outside the chat tab.
                    onOpenNotification(["gluco": ["type": "conversation_answer", "patientId": patientID, "conversationId": conversationID]])
                },
                onOpenMealPlanEntry: { patientID, entryID in
                    // The meal plan push's own way to its page.
                    onOpenNotification(["gluco": ["type": "meal_plan", "patientId": patientID, "entryId": entryID, "routePath": "/patients/\(patientID)/meal-plan/\(entryID)"]])
                },
                onOpenMealRecord: { patientID, mealID in
                    // A meal push's own way to its page.
                    onOpenNotification(["gluco": ["type": "meal_description", "patientId": patientID, "mealId": mealID]])
                },
                patternsRow: therapyPatternsAvailable || !therapyPatternsAnswered ? patternsRow.dashboardRow : nil,
                onOpenPatterns: { if !swipeModel.justSwiped { patternsSheet = TherapyPatternsSheet(key: nil) } },
                onChartFrame: { swipeModel.chartFrame = $0 }
            ),
            previous: swipe.previous.map { NeighbourDashboard(page: swipe.pages.page(for: $0.patient_id, apiClient: apiClient), apiClient: apiClient, patient: $0, capabilities: swipe.capabilities) },
            next: swipe.next.map { NeighbourDashboard(page: swipe.pages.page(for: $0.patient_id, apiClient: apiClient), apiClient: apiClient, patient: $0, capabilities: swipe.capabilities) }
        )
        .environment(\.patientSwipeModel, swipeModel)
    }

    /// A sideways move moves the carousel with the finger; far or fast enough, it goes on to the next or previous
    /// patient, otherwise back, both as a spring that carries on the finger's speed. A move that starts on the chart
    /// card is the chart's (it scrolls its history), never the carousel's. At the first and the last patient the
    /// carousel only gives a little.
    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .named(PatientSwipeModel.space))
            .onChanged { value in
                let model = swipeModel
                guard !model.leaving, swipe.count > 1 else { return }
                if model.axis == nil {
                    let width = value.translation.width
                    let onChart = model.chartFrame.insetBy(dx: -4, dy: -4).contains(value.startLocation)
                    let horizontal = !onChart && !pull.touchesChart && !pull.isSuppressed && abs(width) > abs(value.translation.height) * 1.2
                    model.axis = horizontal ? .horizontal : .vertical
                    if horizontal {
                        model.swipedAt = .now
                        model.startX = width
                        pull.isSuppressed = true
                    }
                }
                guard model.axis == .horizontal else { return }
                model.follow(value.translation.width - model.startX, canGoBack: swipe.previous != nil, canGoForward: swipe.next != nil)
            }
            .onEnded { value in
                let model = swipeModel
                defer {
                    if model.axis == .horizontal { model.swipedAt = .now }
                    model.axis = nil
                    pull.touchesChart = false
                }
                guard model.axis == .horizontal, !model.leaving else { return }
                pull.isSuppressed = false
                let moved = value.translation.width - model.startX
                let flung = value.predictedEndTranslation.width - model.startX
                let target = moved < 0 ? swipe.next : swipe.previous
                let velocity = value.velocity.width
                if let target, abs(moved) > model.width * 0.3 || (abs(flung) > model.width * 0.5 && (flung < 0) == (moved < 0)) {
                    model.leave(toward: moved < 0 ? .leading : .trailing, velocity: velocity) {
                        swipe.onSwipe(target)
                    }
                } else {
                    model.settle(velocity: velocity)
                }
            }
    }
}


/// The cards of one patient's dashboard: the patient on screen, and the patients next to them in the carousel.
struct DashboardCards: View {
    @ObservedObject var viewModel: DashboardViewModel
    let chartStore: DashboardChartStore
    let pull: PullModel
    /// The experiment's line, on a neighbour's page in the swipe too: the swipe ends on the very chart it showed.
    var prediction: ChartPredictionLine? = nil
    var predictionOn = false
    @Environment(\.loopSystem) private var loopSystem
    @ObservedObject private var pushContexts = SituationPushContextStore.shared
    var onShowTimeInRange: () -> Void = {}
    var onShowEquipment: () -> Void = {}
    /// "Porozmawiaj ›" made a conversation: open it.
    var onOpenConversation: (_ patientID: String, _ conversationID: String) -> Void = { _, _ in }
    /// v5: the bar's button opens a planned meal's page.
    var onOpenMealPlanEntry: (_ patientID: String, _ entryID: String) -> Void = { _, _ in }
    /// meal-eaten.v1: a meal's page.
    var onOpenMealRecord: (_ patientID: String, _ mealID: String) -> Void = { _, _ in }
    /// Wzorce's row. A neighbour's page shows the one remembered on the phone, so the swipe ends on the same cards.
    var patternsRow: InsightDashboardRow? = nil
    var onOpenPatterns: () -> Void = {}
    /// Where the chart card is (in the carousel's space): a sideways move there is the chart's.
    var onChartFrame: ((CGRect) -> Void)? = nil

    /// The rescue push opened last, if it is about this patient.
    private func pushContext(of dashboard: DashboardResponse?) -> SituationPushContext? {
        guard let context = pushContexts.context else { return nil }
        if let dashboard, dashboard.patient_id != context.patientID { return nil }
        return context
    }

    /// What to draw. A failed read after opening a push shows the push's own words; otherwise the server's situation.
    private func display(_ dashboard: DashboardResponse, now: Date) -> NowSituationDisplay {
        if viewModel.freshness == .failed, let offline = pushContext(of: dashboard)?.offlineSituation(now: now) { return .situation(offline) }
        return NowSituation.display(situation: dashboard.situation, glucose: dashboard.glucose, freshness: viewModel.freshness,
                                    readFailed: viewModel.errorMessage != nil, lastSuccessAt: viewModel.lastSuccessAt, now: now, loopSystem: loopSystem,
                                    earlyGlucose: viewModel.earlyGlucose)
    }

    private func staleLine(_ dashboard: DashboardResponse, now: Date) -> String? {
        guard let situation = dashboard.situation, let context = pushContext(of: dashboard) else { return nil }
        return context.staleLine(situation: situation, delta: dashboard.glucose?.delta, now: now)
    }

    var body: some View {
        if let dashboard = viewModel.dashboard {
            // Ages ("3 min temu", "1 d 4 h") keep counting between refreshes.
            TimelineView(.periodic(from: .now, by: 15)) { context in
                let equipment = DashboardGlance.equipment(dashboard, now: context.date)
                let situationState = display(dashboard, now: context.date).situation?.state
                // After a break the screen still holds the old read while the new one loads: its loop age is not now's.
                let checking = display(dashboard, now: context.date) == .waiting
                    || display(dashboard, now: context.date).situation?.isEarly == true
                    || viewModel.freshness.hidesGlucose(observedAt: dashboard.glucose?.observedAt, now: context.date)
                // The sentence already says the loop sends nothing: no second line about it.
                let attentionRows = DashboardGlance.attentionRows(equipment: equipment, loop: DashboardGlance.loop(dashboard, now: context.date),
                                                                  loopSystem: loopSystem, checking: checking)
                    .filter { !($0.source == .loop && ["9c", "6e", "3d"].contains(situationState ?? "")) }
                    // On the red below 54 a yellow row would take the chips' room; a red one stays.
                    .filter { row in display(dashboard, now: context.date).situation?.isUrgentRed != true || row.level == .alarm }
                // Below 70 the whole screen is for the low: settings can wait, and the tiles keep their room above the tab bar.
                let screenSituation = display(dashboard, now: context.date).situation
                let lowOnScreen = screenSituation?.needsAttention == true && screenSituation?.state.hasPrefix("5") == false
                let shownPatternsRow = lowOnScreen ? nil : patternsRow
                // One gap between all the cards: the same 8 pt as between the chips and between the tiles.
                VStack(spacing: 8) {
                    GlucoseHero(glucose: dashboard.glucose, loop: dashboard.loop, basal: DashboardBasalCapsule.make(dashboard, now: context.date),
                                now: context.date, pull: pull, freshness: viewModel.freshness, refreshFailed: viewModel.errorMessage != nil,
                                situation: display(dashboard, now: context.date).situation,
                                waitingForRead: display(dashboard, now: context.date) == .waiting,
                                earlyGlucose: viewModel.earlyGlucose,
                                staleLine: staleLine(dashboard, now: context.date),
                                dayLineScope: dashboard.patient_id,
                                hidesDayLine: !attentionRows.isEmpty,
                                onGiven: { await viewModel.logGivenCarbs($0) },
                                onUndo: { await viewModel.undoGivenCarbs(eventID: $0) },
                                onUndoWindowEnd: { await viewModel.refreshAfterUndoWindow() },
                                onTalk: {
                                    guard let id = await viewModel.startSituationConversation() else { return false }
                                    onOpenConversation(dashboard.patient_id, id)
                                    return true
                                },
                                onOpenMeal: { entryID in onOpenMealPlanEntry(dashboard.patient_id, entryID) },
                                onOpenMealRecord: { mealID in onOpenMealRecord(dashboard.patient_id, mealID) }) {
                        Task { await viewModel.retryNow() }
                    }
                    .pullCascade(pull, step: 0)
                    ChartCard(viewModel: viewModel, store: chartStore, now: context.date, pull: pull,
                              prediction: prediction,
                              futureSeconds: predictionOn ? ChartCard.predictionFuture : 0)
                        .padding(.horizontal, -16)
                        .frame(minHeight: 112, maxHeight: .infinity)
                        .tourAnchor(.chart)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PatientSwipeModel.space)) } action: { frame in
                            onChartFrame?(frame)
                        }
                        .pullCascade(pull, step: 1)
                    // Problems in rows of their own, only while there are any; below them time in range and the loop with the
                    // equipment. The last bolus is in the chart's header.
                    let loop = DashboardGlance.loop(dashboard, now: context.date)
                    VStack(spacing: 8) {
                        ForEach(attentionRows) { row in
                            // Moves as one piece: without it the text and its background part ways for a few frames.
                            AttentionRowButton(row: row) { onShowEquipment() }
                                .geometryGroup()
                                .transition(.opacity)
                        }
                        HStack(spacing: 8) {
                            TimeInRangeTile(
                                tir: dashboard.time_in_range,
                                bands: DashboardGlance.rangeBands(dashboard.readings, hours: dashboard.time_in_range?.hours ?? 24, now: context.date),
                                coverage: DashboardGlance.sensorCoverage(dashboard.readings, hours: dashboard.time_in_range?.hours ?? 24, now: context.date)
                            ) {
                                onShowTimeInRange()
                            }
                            StatusTile(summary: DashboardGlance.statusSummary(equipment: equipment, loop: loop, checking: checking)) {
                                onShowEquipment()
                            }
                            .tourAnchor(.equipment)
                        }
                        .geometryGroup()
                        if let shownPatternsRow {
                            TherapyPatternsDashboardRowView(row: shownPatternsRow) { onOpenPatterns() }
                                .tourAnchor(.patterns)
                                .geometryGroup()
                                .transition(.opacity)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .pullCascade(pull, step: 2)
                    // The server is still reading the Nightscout history (a new install or restore, 1.0.5): one quiet
                    // line, gone once the import is complete.
                    if let history = dashboard.nightscout_history?.rowText {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(history)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("dashboard.historyImport")
                    }
                    // A failed refresh is said in the glucose's own line (GlucoseHero), so nothing below moves.
                }
                // A row coming or going: the chart gives way or takes the room smoothly, never in one jump.
                .animation(.smooth(duration: 0.35), value: attentionRows.map(\.id).joined(separator: ",") + (shownPatternsRow == nil ? "" : "+patterns"))
                // The answer about the loop comes after the page: its name fades in, the row does not jump to it.
                .animation(.smooth(duration: 0.35), value: loopSystem)
                .modifier(ScrollsWithLargeText(hasSituation: dashboard.situation != nil))
            }
            .transition(.opacity)
        } else if viewModel.errorMessage != nil, let offline = pushContext(of: nil)?.offlineSituation(now: .now) {
            // Opened from a push with no network: the push's own words.
            SituationBlock(situation: offline, glucose: nil, now: .now, pull: pull, refreshFailed: true) {
                Task { await viewModel.retryNow() }
            }
            .padding(.top, 8)
        } else if viewModel.errorMessage != nil {
            ContentUnavailableView {
                Label("Brak danych", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Nie udało się wczytać danych. Sprawdź połączenie i spróbuj ponownie.")
            } actions: {
                Button("Spróbuj ponownie") {
                    Task { await viewModel.retryNow() }
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 60)
        } else {
            // The spinner is laid over the whole screen (see body), not under the top bar.
            Color.clear
                .transition(.opacity)
        }
    }
}

#if os(iOS)
/// A toolbar item without the iOS 26 glass bubble (the logo is not a button).
struct BubblelessToolbarItem<Content: View>: ToolbarContent {
    let placement: ToolbarItemPlacement
    @ViewBuilder let content: () -> Content

    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: placement, content: content)
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: placement, content: content)
        }
    }
}
#endif

/// The hummingbird and the patient, top left on the dashboard and the Bolus tab; with a chevron, a tap opens a bubble with
/// the other patients.
struct PatientTitle: View {
    let name: String
    let choices: PatientChoices
    private var canChangePatient: Bool { choices.canChange }
    /// On the red of Teraz below 54.
    var onRed = false
    /// More icons on the right than the bell and settings (the Bolus tab's history and "?"): the name leaves them room,
    /// or iOS folds the whole group into "•••" and the tour's history step has nothing to point at (owner 2026-11-14).
    var extraTrailingWidth: CGFloat = 0

    /// The bar's width less the logo, the chevron, the bell-and-settings bubble and the margins.
    static func maxNameWidth(extra: CGFloat = 0) -> CGFloat {
        #if os(iOS)
        let width = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first ?? 390
        return max(70, width - 210 - extra)
        #else
        return 240
        #endif
    }

    var body: some View {
        let label = HStack(spacing: 7) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            // Its own width up to what leaves the logo, the chevron and the bell and settings room: a longer name ends in
            // "…". Without the cap the toolbar squeezed it to nothing; with its full width a long name pushed the
            // controls into the "⋯" menu.
            Text(name)
                .font(.title3.weight(.bold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: Self.maxNameWidth(extra: extraTrailingWidth), alignment: .leading)
                .fixedSize()
            if canChangePatient {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(onRed ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            }
        }
        if canChangePatient {
            // A bubble with the other patients under the name, not the full patient list: one tap there switches, as a
            // swipe of the dashboard does.
            Menu {
                ForEach(choices.others, id: \.patient_id) { patient in
                    Button(patient.display_name) { choices.select(patient) }
                }
            } label: {
                label.contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .tint(.primary)
            .accessibilityLabel("Pacjent: \(name)")
            .accessibilityHint("Zmień pacjenta")
        } else {
            label.accessibilityElement(children: .combine).accessibilityLabel("Pacjent: \(name)")
        }
    }
}

/// The patients the name in the top bar offers (in the patient list's order, without the one on screen) and how to go
/// to one.
struct PatientChoices {
    var others: [AccessiblePatient] = []
    var select: (AccessiblePatient) -> Void = { _ in }
    var canChange: Bool { !others.isEmpty }
}

// MARK: - Patient carousel

/// The patients next to the one on screen (in the patient list's order), their cached dashboards and how to go to one.
struct PatientSwipe {
    var previous: AccessiblePatient?
    var next: AccessiblePatient?
    var index = 0
    var count = 1
    let pages: DashboardPageCache
    let capabilities: PatientCapabilitiesStore
    var onSwipe: (AccessiblePatient) -> Void = { _ in }
}

/// The dashboards of the caregiver's patients, kept across patient switches: the patients next to the one on screen
/// are read ahead for the carousel, and the tabs rebuilt after a swipe show the same data instead of reading again.
@MainActor
final class DashboardPageCache {
    struct Page {
        let viewModel: DashboardViewModel
        let chartStore: DashboardChartStore
        let predictionLine: PredictionLineModel
    }

    private var pages: [String: Page] = [:]

    func page(for patientID: String, apiClient: APIClient) -> Page {
        if let page = pages[patientID] { return page }
        let page = Page(
            viewModel: DashboardViewModel(apiClient: apiClient, patientID: patientID, lastRead: .shared),
            chartStore: DashboardChartStore(apiClient: apiClient, patientID: patientID),
            predictionLine: PredictionLineModel(api: apiClient, patientID: patientID)
        )
        pages[patientID] = page
        return page
    }

    func removeAll() {
        pages = [:]
    }
}

/// The dashboard of the patient before or after, beside the one on screen: read once when it comes next to it (again
/// when older than a minute), never refreshed in a loop, not touchable.
private struct NeighbourDashboard: View {
    @ObservedObject var viewModel: DashboardViewModel
    let chartStore: DashboardChartStore
    let patientID: String
    @ObservedObject var capabilities: PatientCapabilitiesStore
    @ObservedObject var predictionLine: PredictionLineModel
    @AppStorage(PredictionLinePreference.key) private var lineShown = PredictionLinePreference.defaultShown
    @State private var pull = PullModel()
    /// Wzorce's row as the phone remembers it: the patient's own page opens with it from its first frame, so it is here
    /// during the swipe too instead of popping in when the swipe ends.
    private let rememberedPatternsRow: InsightDashboardRow?

    init(page: DashboardPageCache.Page, apiClient: APIClient, patient: AccessiblePatient, capabilities: PatientCapabilitiesStore) {
        viewModel = page.viewModel
        chartStore = page.chartStore
        predictionLine = page.predictionLine
        patientID = patient.patient_id
        self.capabilities = capabilities
        rememberedPatternsRow = InsightDashboardRowMemory.load(patientID: patient.patient_id)
    }

    var body: some View {
        let predictionOn = capabilities.predictionLineAvailable(of: patientID) && lineShown
        // The same rule as the patient's own page: shown until the server has said Wzorce are off for them.
        let patternsOn = capabilities.therapyPatternsAvailable(of: patientID) || !capabilities.hasAnswer(for: patientID)
        DashboardCards(viewModel: viewModel, chartStore: chartStore, pull: pull,
                       prediction: predictionOn ? predictionLine.line : nil, predictionOn: predictionOn,
                       patternsRow: patternsOn ? rememberedPatternsRow : nil)
            // This patient's loop, not the one of the patient on screen, whose capabilities the tabs carry.
            .environment(\.loopSystem, capabilities.loopSystem(of: patientID))
            // The page in the middle owns the tour's anchors: the same cards here must not take their place.
            .environment(\.tourAnchorsEnabled, false)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay {
                if viewModel.dashboard == nil, viewModel.errorMessage == nil {
                    ProgressView()
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onReceive(viewModel.$dashboard) { dashboard in
                if let dashboard { chartStore.apply(dashboard) }
            }
            .task {
                let last = viewModel.lastSuccessAt
                if viewModel.dashboard == nil || last.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
                    await viewModel.refresh()
                }
            }
            // The same rule for the line: read when it comes next to the screen, again when older than a minute.
            .task(id: predictionOn) {
                guard predictionOn else {
                    predictionLine.clear()
                    return
                }
                if predictionLine.loadedAt.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
                    await predictionLine.load()
                }
            }
    }
}

extension EnvironmentValues {
    /// The carousel of the screen, for the controls on its pages to tell a swipe from a tap. Not observed.
    @Entry var patientSwipeModel: PatientSwipeModel?
}

/// Where the carousel is during a sideways swipe. Only the thin wrapper that moves it observes it, so a drag frame
/// never re-renders the cards themselves.
@MainActor
final class PatientSwipeModel: ObservableObject {
    @Published private(set) var offset: CGFloat = 0
    /// The page dots are on screen (for a few seconds on entry, and during and after a swipe).
    @Published private(set) var dotsShown: Bool
    private var hideDots: Task<Void, Never>?
    /// The last switch by a swipe: the next patient's screen opens with the dots already showing, so they don't blink.
    private static var switchedAt: Date?
    /// One page: the cards' width and their side margins. Published: the first layout can measure far too little, and a
    /// page left at that place puts the patient next to this one on the screen.
    @Published var width: CGFloat = 402
    var axis: Axis?
    var startX: CGFloat = 0
    /// The chart card of the patient on screen, in the carousel's coordinate space.
    var chartFrame: CGRect = .zero

    nonisolated static let space = "dashboard.carousel"
    /// When the last sideways swipe moved or ended: a tile's tap right after it is the same touch.
    var swipedAt: Date?
    private(set) var leaving = false
    /// Switches to the patient the carousel is moving to, once.
    private var switchPatient: (() -> Void)?
    private var leaveFallback: Task<Void, Never>?
    /// Well past the spring's 0.45 s, so it only ever acts when the completion did not come.
    private static let leaveFallbackDelay = 0.8

    var justSwiped: Bool {
        axis == .horizontal || swipedAt.map { Date.now.timeIntervalSince($0) < 0.4 } ?? false
    }

    init() {
        dotsShown = Self.switchedAt.map { Date.now.timeIntervalSince($0) < 1 } ?? false
    }

    /// The dots fade in (if hidden) and fade out again `seconds` later; while the finger moves the carousel they stay.
    func showDots(for seconds: Double = 2.5) {
        hideDots?.cancel()
        if !dotsShown { withAnimation(.smooth(duration: 0.4)) { dotsShown = true } }
        hideDots = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.axis != .horizontal else { return }
            withAnimation(.smooth(duration: 0.7)) { self.dotsShown = false }
        }
    }

    func follow(_ moved: CGFloat, canGoBack: Bool, canGoForward: Bool) {
        if !dotsShown || hideDots != nil {
            hideDots?.cancel()
            hideDots = nil
            if !dotsShown { withAnimation(.smooth(duration: 0.3)) { dotsShown = true } }
        }
        let allowed = moved > 0 ? canGoBack : canGoForward
        // No patient that way: a rubber band that stops at about 32 points.
        let target = allowed ? moved : 32 * moved / (abs(moved) + 140)
        let rounded = (target * 2).rounded() / 2
        if rounded != offset { offset = rounded }
    }

    /// Back to the patient on screen, carrying on the finger's speed (points per second).
    func settle(velocity: CGFloat) {
        showDots()
        withAnimation(.interpolatingSpring(duration: 0.5, bounce: 0.18, initialVelocity: relative(velocity, to: 0))) {
            offset = 0
        }
    }

    /// The carousel moves one page toward `edge` as a spring that carries on the finger's speed, then `done` switches
    /// the patient (the new tabs open on that page, so nothing jumps).
    func leave(toward edge: HorizontalEdge, velocity: CGFloat, done: @escaping () -> Void) {
        leaving = true
        switchPatient = done
        Self.switchedAt = .now
        Self.haptic()
        let target = edge == .leading ? -width : width
        withAnimation(.interpolatingSpring(duration: 0.45, bounce: 0.08, initialVelocity: relative(velocity, to: target)), completionCriteria: .logicallyComplete) {
            offset = target
        } completion: { [weak self] in
            self?.finishLeaving()
        }
        // SwiftUI can drop this completion. The page next to this one would then stay on screen: it looks like the
        // patient's dashboard but takes no touch, and `leaving` turns the swipe off too.
        leaveFallback = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.leaveFallbackDelay))
            guard !Task.isCancelled, let self, self.switchPatient != nil else { return }
            NSLog("[CAROUSEL] animation completion lost, switching patient")
            self.finishLeaving()
        }
    }

    private func finishLeaving() {
        leaveFallback?.cancel()
        leaveFallback = nil
        let done = switchPatient
        switchPatient = nil
        done?()
    }

    /// A spring's initial velocity is in units of the distance left to go per second.
    private func relative(_ velocity: CGFloat, to target: CGFloat) -> CGFloat {
        let left = target - offset
        guard abs(left) > 1 else { return 0 }
        return min(max(velocity / left, 0), 12)
    }

    private static func haptic() {
        #if canImport(UIKit)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

/// The three pages, moved by the swipe. A page leaving the middle sinks back a little (smaller, fainter) and the one
/// coming in rises to full size, so the move has depth instead of a flat slide. Only this view observes the model,
/// so a drag frame never re-renders the cards themselves.
private struct PatientCarousel<Current: View, Neighbour: View>: View {
    @ObservedObject var model: PatientSwipeModel
    let current: Current
    let previous: Neighbour?
    let next: Neighbour?

    var body: some View {
        ZStack {
            page(current, at: 0)
            if let previous { page(previous, at: -model.width) }
            if let next { page(next, at: model.width) }
        }
    }

    private func page(_ content: some View, at base: CGFloat) -> some View {
        let x = base + model.offset
        let away = min(abs(x) / max(model.width, 1), 1)
        return content
            // With a minimum too: the page takes exactly the room given, so one page too wide (a neighbour's too) cannot widen them all.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .scaleEffect(1 - 0.08 * away, anchor: .center)
            .opacity(1 - 0.45 * away)
            .offset(x: x)
    }
}

/// The patient's name in the top bar: during a swipe it fades over to the patient coming in, so the bar and the
/// cards change together.
private struct SwipingPatientTitle: View {
    @ObservedObject var model: PatientSwipeModel
    let current: PatientTitle
    let previousName: String?
    let nextName: String?
    let choices: PatientChoices

    var body: some View {
        let progress = min(abs(model.offset) / max(model.width, 1), 1)
        let incoming = model.offset > 0 ? previousName : model.offset < 0 ? nextName : nil
        ZStack(alignment: .leading) {
            current
                .opacity(incoming == nil ? 1 : 1 - min(progress * 2, 1))
            if let incoming {
                PatientTitle(name: incoming, choices: choices)
                    .opacity(max(progress * 2 - 1, 0))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// One dot per patient, bare (no pill around them, so they don't catch the eye), centred between the name and the
/// glucose. The filled dot moves to the patient coming in once the swipe is past half a page. Shown for a few seconds,
/// then it fades away (PatientSwipeModel).
///
/// Another patient below 70 (OtherPatientsWatch): once the dots go, that patient's dot grows into a pill with their
/// name, value and arrow (red; solid red below 54; grey when the reading went old), and a tap opens them. When the dots
/// come back (a swipe), the pill shrinks back into that dot. "+N" beside it lists the others.
private struct PatientDots: View {
    @ObservedObject var model: PatientSwipeModel
    @ObservedObject var watch: OtherPatientsWatch
    let index: Int
    let count: Int
    /// The patients in the list's order, for the dot a pill grows from.
    let order: [String]
    /// Teraz is solid red (below 54 for the patient on screen): the pill turns white so it stands apart from the red.
    var onRed = false
    let onOpen: (String) -> Void
    @Namespace private var morph

    var body: some View {
        let signals = watch.signals
        let showsPill = !model.dotsShown && !signals.isEmpty
        ZStack {
            if showsPill, let first = signals.first {
                pillRow(first, more: Array(signals.dropFirst()))
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.12)),
                        removal: .opacity.animation(.easeIn(duration: 0.12))
                    ))
            } else {
                dots(flagged: signals.first.flatMap { order.firstIndex(of: $0.patientID) })
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.1)),
                        removal: .opacity.animation(.easeIn(duration: 0.15))
                    ))
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: showsPill)
        .animation(.spring(response: 0.5, dampingFraction: 0.8), value: signals.first?.patientID)
        .padding(.vertical, 7)
        .opacity(model.dotsShown || showsPill ? 1 : 0)
        .scaleEffect(model.dotsShown || showsPill ? 1 : 0.85)
        .blur(radius: model.dotsShown || showsPill ? 0 : 2)
        // Half way between the name in the top bar and the glucose.
        .offset(y: Self.lift)
    }

    private func dots(flagged: Int?) -> some View {
        let shift = model.offset < -model.width / 2 ? 1 : model.offset > model.width / 2 ? -1 : 0
        let shown = min(max(index + shift, 0), count - 1)
        return HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { dot in
                Capsule()
                    .fill(dot == flagged ? DashboardPalette.red : dot == shown ? Color.primary.opacity(0.6) : Color.primary.opacity(0.2))
                    .frame(width: dot == shown ? 14 : 6, height: 6)
                    .matchedGeometryEffect(id: dot == flagged ? "pill" : "dot\(dot)", in: morph)
            }
        }
        .animation(.snappy(duration: 0.25), value: shown)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Pacjent \(index + 1) z \(count)")
    }

    private func pillRow(_ first: OtherPatientLow, more: [OtherPatientLow]) -> some View {
        let (foreground, background) = Self.colors(first.level, onRed: onRed)
        return HStack(spacing: 6) {
            Button { onOpen(first.patientID) } label: {
                HStack(spacing: 5) {
                    Text(first.name)
                        .fontWeight(.bold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 110)
                        .fixedSize()
                    Text(Self.detail(first))
                        .monospacedDigit()
                        .lineLimit(1)
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .opacity(0.7)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, 11)
                .frame(minHeight: 26)
                .background {
                    // The flagged dot, grown: the same shape flies between the two places.
                    Capsule()
                        .fill(background)
                        .matchedGeometryEffect(id: "pill", in: morph)
                }
                // A finger-sized target around the small pill.
                .contentShape(Rectangle().inset(by: -9))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(first.spokenLabel)
            .accessibilityHint("Otwiera ekran tego pacjenta")
            .accessibilityIdentifier("dashboard.otherPatientLow")
            if !more.isEmpty {
                Menu {
                    ForEach(more) { signal in
                        Button("\(signal.name) \(Self.detail(signal))") { onOpen(signal.patientID) }
                    }
                } label: {
                    Text("+\(more.count)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DashboardPalette.rowText(.alarm))
                        .padding(.horizontal, 9)
                        .frame(minHeight: 26)
                        .background(Capsule().fill(DashboardPalette.rowBackground(.alarm)))
                        .contentShape(Rectangle().inset(by: -8))
                }
                .accessibilityLabel("Jeszcze \(more.count)")
            }
        }
        .animation(.smooth(duration: 0.3), value: first)
    }

    static func detail(_ signal: OtherPatientLow) -> String {
        switch signal.level {
        case .noReading:
            return "brak odczytu od \(signal.minutesSinceReading) min"
        case .low, .urgent:
            return [String(signal.value), GlucoseTrend.arrowCharacter(signal.direction)].compactMap { $0 }.joined(separator: " ")
        }
    }

    /// Text and capsule: solid red below 54, red tint below 70, grey with an old reading.
    static func colors(_ level: OtherPatientLow.Level, onRed: Bool = false) -> (Color, Color) {
        if onRed {
            return level == .noReading ? (.white, Color.white.opacity(0.25)) : (DashboardPalette.red, .white)
        }
        switch level {
        case .urgent: return (.white, DashboardPalette.red)
        case .low: return (DashboardPalette.rowText(.alarm), DashboardPalette.rowBackground(.alarm))
        case .noReading: return (.secondary, DashboardPalette.chipBackground)
        }
    }

    static let lift: CGFloat = -10
}

// MARK: - Other patients below 70

/// The other patients' dashboards while Teraz is on screen and the app active: each read again when its last read is
/// older than `rereadAfter` (the patients beside this one are often fresh already from the carousel), and the signals
/// worked out again every `tick`, so a reading going old turns the pill grey and later takes it away.
@MainActor
final class OtherPatientsWatch: ObservableObject {
    @Published private(set) var signals: [OtherPatientLow] = []
    private var pages: [(patient: AccessiblePatient, viewModel: DashboardViewModel)] = []
    private var dashboards: [String: DashboardResponse] = [:]
    private var subscriptions: Set<AnyCancellable> = []

    static let tick: Duration = .seconds(30)
    static let rereadAfter: TimeInterval = 110

    func watch(_ pages: [(patient: AccessiblePatient, viewModel: DashboardViewModel)]) {
        self.pages = pages
        subscriptions = []
        dashboards = [:]
        for page in pages {
            let id = page.patient.patient_id
            if let dashboard = page.viewModel.dashboard { dashboards[id] = dashboard }
            // `$dashboard` sends before the property changes: the value comes from the publisher, not the view model.
            page.viewModel.$dashboard
                .sink { [weak self] dashboard in
                    self?.dashboards[id] = dashboard
                    self?.update()
                }
                .store(in: &subscriptions)
        }
        update()
    }

    func update(now: Date = .now) {
        let next = OtherPatientLow.mostPressingFirst(pages.compactMap {
            OtherPatientLow.evaluate(patientID: $0.patient.patient_id, name: $0.patient.display_name, dashboard: dashboards[$0.patient.patient_id], now: now)
        })
        if next != signals {
            withAnimation(.smooth(duration: 0.3)) { signals = next }
        }
    }

    func run() async {
        while !Task.isCancelled {
            let stale = pages.map(\.viewModel).filter { $0.lastSuccessAt.map { Date.now.timeIntervalSince($0) > Self.rereadAfter } ?? true }
            await withTaskGroup(of: Void.self) { group in
                for viewModel in stale {
                    group.addTask { await viewModel.refresh() }
                }
            }
            update()
            try? await Task.sleep(for: Self.tick)
        }
    }
}

// MARK: - Glucose

/// The glucose in the middle, big, with the trend and the 5-minute change; under it one line: unit, age (yellow or red
/// when old), IOB and COB.
private struct GlucoseHero: View {
    let glucose: DashboardGlucose?
    let loop: DashboardLoop?
    /// The basal capsule beside IOB and COB; nil without any basal data.
    let basal: DashboardBasalCapsule?
    let now: Date
    /// Only for the refresh spinner, which observes the refresh on its own (not this view).
    let pull: PullModel
    /// stale-ui.v1: refreshing after a return (dimmed, spinner) or failed (dimmed, "nie udało się odświeżyć").
    var freshness: DashboardFreshness = .fresh
    /// The last read failed: the info line says so and retries on a tap.
    var refreshFailed = false
    /// Teraz that reacts to the situation; nil: the plain hero, which is the way back.
    var situation: NowSituation? = nil
    /// The saved read is too old to show: the new layout waits for the new one, never the plain hero in between.
    var waitingForRead = false
    /// glucose-first.v1: the newest reading read on its own; the number and arrow of a situation that has only it.
    var earlyGlucose: DashboardGlucose? = nil
    var staleLine: String? = nil
    var dayLineScope = ""
    var hidesDayLine = false
    var onGiven: (Int) async -> Bool = { _ in false }
    var onUndo: (String) async -> Bool = { _ in false }
    var onUndoWindowEnd: () async -> Void = {}
    var onTalk: () async -> Bool = { false }
    var onOpenMeal: (String) -> Void = { _ in }
    var onOpenMealRecord: (String) -> Void = { _ in }
    var onRetry: () -> Void = {}

    /// The value and arrow dimmed in place (StaleReading, as on the widgets): a refresh after a return is running or
    /// failed, or the reading itself is over 15 min old.
    private var isStale: Bool {
        freshness.dimsGlucose || StaleReading.isStale(observedAt: glucose?.observedAt, now: now)
    }

    /// Opening or returning with a reading over 5 min old: no old number while the new one is on its way.
    private var hidesGlucose: Bool {
        freshness.hidesGlucose(observedAt: glucose?.observedAt, now: now)
    }
    /// The chips follow the glucose: waiting (empty, the light passing) while the number is hidden or the screen waits
    /// for a read, dimmed while it is dimmed by a refresh or a failed one.
    private var chipFreshness: ChipFreshness {
        if waitingForRead || hidesGlucose || situation?.isEarly == true { return .pending }
        return freshness.dimsGlucose ? .dimmed : .fresh
    }
    /// The number has come and the loader is still gliding to its place: the arrow takes over once it is there.
    @State private var loaderLanding = false
    private static let loaderGlide = 0.5
    /// The waiting loader and the trend circle beside the number are one circle: it glides from the middle to its place.
    @Namespace private var heroSpace
    /// The height of the 92 pt number's line.
    private static let numberLineHeight: CGFloat = 110

    var body: some View {
        VStack(spacing: 2) {
            if waitingForRead {
                SituationWaiting(pull: pull, space: heroSpace)
                    // Gone quickly, so its line never stands over the arriving sentence.
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.easeOut(duration: 0.12))))
            } else if let situation {
                SituationBlock(situation: situation, staleLine: staleLine, glucose: situation.isEarly ? earlyGlucose : glucose, now: now, pull: pull, dayLineScope: dayLineScope, hidesDayLine: hidesDayLine, freshness: freshness, refreshFailed: refreshFailed, badgeSpace: heroSpace, arriving: loaderLanding, onRetry: onRetry, onGiven: onGiven, onUndo: onUndo, onUndoWindowEnd: onUndoWindowEnd, onTalk: onTalk, onOpenMeal: onOpenMeal, onOpenMealRecord: onOpenMealRecord)
                    .tourAnchor(.situation)
            } else {
            VStack(spacing: 2) {
            HStack(alignment: .center, spacing: 10) {
                if let glucose {
                    let level = DashboardThresholds.glucose(glucose.value)
                    if !hidesGlucose {
                        Text("\(glucose.value)")
                            .font(.system(size: 92, weight: .bold))
                            .monospacedDigit()
                            .tracking(-2)
                            // A new reading rolls the digits to their new value.
                            .contentTransition(.numericText(value: Double(glucose.value)))
                            .animation(.snappy, value: glucose.value)
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                            .foregroundStyle(DashboardPalette.glucose(level))
                            .staleDimmed(isStale)
                            .animation(.easeInOut(duration: 0.25), value: isStale)
                            .transition(.opacity)
                    }
                    trend(glucose, level: level)
                } else {
                    Text("—")
                        .font(.system(size: 92, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            // The number's line keeps its height while only the loader is shown.
            .frame(minHeight: Self.numberLineHeight)
            // The loader alone stands in the middle; when the reading comes it glides to its place beside the number.
            .animation(.smooth(duration: Self.loaderGlide), value: hidesGlucose)
            .onChange(of: hidesGlucose) { wasHidden, hidden in
                guard wasHidden, !hidden else { return }
                loaderLanding = true
                Task {
                    try? await Task.sleep(for: .seconds(Self.loaderGlide))
                    loaderLanding = false
                }
            }
            Group {
                if refreshFailed {
                    // The same line, so nothing moves: the age, then the failure with a retry.
                    Button(action: onRetry) {
                        // Text only (no inline symbol): the line keeps its height, so the chips below never move.
                        (info + Text(" · ") + Text("nie udało się odświeżyć").foregroundStyle(DashboardPalette.red).fontWeight(.semibold)
                            + Text(" · ") + Text("Odśwież").foregroundStyle(Brand.interactive).fontWeight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Nie udało się odświeżyć. Spróbuj ponownie")
                } else if hidesGlucose {
                    Text("Sprawdzam aktualny odczyt…")
                } else {
                    info
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            }
            // The glucose and its line read as one; the chips below are elements of their own (the basal one opens a bubble).
            .accessibilityElement(children: .combine)
            }
            // Insulin and carbs on board and the basal, as chips of their own: read at a glance next to the glucose.
            // They wait with the glucose: no old IOB while the new read is on its way.
            chips
                .tourAnchor(.chips)
                .environment(\.chipFreshness, chipFreshness)
                .chipSheen(active: chipFreshness == .pending)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .background {
            // Dark while waiting for a read: the light spreads out when the read comes.
            if situation != nil || waitingForRead { SituationGlow(tone: waitingForRead ? nil : situation?.glucose?.tone) }
        }
        .layoutPriority(situation == nil && !waitingForRead ? 0 : 1)
        // The read has come: the loader glides beside the number, the number and words come into focus, the chips glide
        // to their place.
        .animation(.smooth(duration: Self.loaderGlide), value: waitingForRead)
        // Set while the loader waits, so the block that replaces it is born arriving; cleared once the glide is over.
        .onChange(of: waitingForRead, initial: true) { _, waiting in
            if waiting {
                loaderLanding = true
            } else if loaderLanding {
                Task {
                    try? await Task.sleep(for: .seconds(Self.loaderGlide))
                    if !waitingForRead { loaderLanding = false }
                }
            }
        }
        // Without a reading there is no trend circle to turn into the spinner: it waits at the side then.
        .overlay(alignment: .trailing) {
            if glucose == nil {
                PullRefreshSpinner(pull: pull)
            }
        }
    }

    private var info: Text {
        var line = Text("mg/dL")
        if let observedAt = glucose?.observedAt {
            let minutes = DashboardFormat.wholeMinutes(since: observedAt, now: now)
            let level = DashboardThresholds.readingAge(minutes: minutes)
            line = line + Text(" · ") + Text(minutes < 1 ? "przed chwilą" : StaleReading.ageText(minutes: minutes))
                .foregroundStyle(level == .normal ? Color.secondary : DashboardPalette.color(level))
                .fontWeight(level == .normal ? .regular : .semibold)
        }
        return line
    }

    /// IOB, COB and the basal in one row, icons without names (the owner's choice: three named chips never fit a phone);
    /// with too little room IOB of 10 U and more drops to one decimal, then the basal's plan goes (still in its bubble);
    /// at the largest text sizes the basal moves to a second row. Numbers are never cut.
    private var chips: some View {
        ViewThatFits(in: .horizontal) {
            chipRow(plan: true, compactIOB: false)
            chipRow(plan: true, compactIOB: true)
            chipRow(plan: false, compactIOB: true)
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    iobChip(compact: true)
                    cobChip()
                }
                if let basal { BasalChip(basal: basal, plan: true, order: 2) }
            }
        }
    }

    private func chipRow(plan: Bool, compactIOB: Bool) -> some View {
        ChipColumns {
            iobChip(compact: compactIOB)
            cobChip()
            if let basal { BasalChip(basal: basal, plan: plan, order: 2) }
        }
    }

    private func iobChip(compact: Bool) -> some View {
        let units = loopGone ? nil : loop?.iob_units
        let value = units.map { units in
            compact && abs(units) >= 10 ? "\(DashboardFormat.dose((units * 10).rounded() / 10)) j" : "\(DashboardFormat.iob(units)) j"
        }
        return LoopChip(icon: "drop.fill", tint: DashboardPalette.insulin, name: "IOB", value: value,
                        details: loopAgeNote + LoopChipText.iob(units, loopSilent: loopGone), order: 0, stale: loopSilentMinutes != nil)
    }

    private func cobChip() -> some View {
        let grams = loopGone ? nil : loop?.cob_grams
        return LoopChip(icon: "fork.knife", tint: .orange, name: "COB", value: grams.map { "\(Int($0.rounded())) g" },
                        details: loopAgeNote + LoopChipText.cob(grams, loopSilent: loopGone), order: 1, stale: loopSilentMinutes != nil)
    }

    /// Minutes since the loop's last calculation, when over 15: IOB and COB are then old and turn grey.
    private var loopSilentMinutes: Int? {
        guard let observed = loop.flatMap({ ServerDate.parse($0.observed_at) }) else { return nil }
        let minutes = Int(Date().timeIntervalSince(observed) / 60)
        return minutes > 15 ? minutes : nil
    }

    /// An hour without the loop: its last IOB and COB no longer say anything about now, so the chips show "—".
    private var loopGone: Bool { (loopSilentMinutes ?? 0) >= 60 }

    private var loopAgeNote: [String] {
        guard let minutes = loopSilentMinutes else { return [] }
        if loopGone { return ["Pętla nie przysyła danych od \(StaleReading.span(minutes: minutes)), więc ta wartość nie jest znana."] }
        return ["To wartość z ostatniego obliczenia pętli, \(minutes) min temu."]
    }

    /// The trend arrow in a translucent circle (tinted yellow or red with the value) with the 5-minute change under
    /// it, as one block centred beside the digits.
    @ViewBuilder
    private func trend(_ glucose: DashboardGlucose, level: DashboardLevel) -> some View {
        VStack(spacing: 6) {
            // Nightscout's direction, else from the 5-minute change: the same rule as the Bolus tab and the chat.
            TrendBadge(
                direction: hidesGlucose || loaderLanding ? nil : GlucoseTrend.direction(nightscout: glucose.direction, delta: glucose.delta.map(Double.init)),
                level: hidesGlucose || loaderLanding ? .normal : level,
                activity: pull.activity,
                refreshing: freshness == .refreshing || loaderLanding,
                dimmed: isStale
            )
            if let delta = glucose.delta {
                Text(DashboardFormat.signedDelta(delta))
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(level == .normal ? Color.primary : DashboardPalette.color(level))
                    .staleDimmed(isStale)
                    .accessibilityLabel("Zmiana \(DashboardFormat.signedDelta(delta)) mg/dL na 5 minut")
                    // Its room stays, so the loader moves only sideways.
                    .opacity(hidesGlucose ? 0 : 1)
            }
        }
        // Spans the digits' height: the circle at their top, the change just above their baseline.
        .padding(.top, 2)
    }
}

/// How IOB, COB and the basal stand beside the glucose (stale-ui.v1): they come with the same read, so they wait with it.
enum ChipFreshness: Equatable {
    case fresh
    /// The glucose is dimmed (a refresh runs or failed): the chips too.
    case dimmed
    /// The glucose is not shown while the new read is on its way: no old values either.
    case pending
}

extension EnvironmentValues {
    @Entry var chipFreshness: ChipFreshness = .fresh
}

extension View {
    /// While the chips wait: one band of light passing across the whole row, on the capsules only, a moment after the
    /// waiting line's own (so the light runs down the hero). Fades out when the read comes; nothing with "Ogranicz ruch".
    func chipSheen(active: Bool) -> some View {
        modifier(ChipSheen(active: active))
    }
}

private struct ChipSheen: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.overlay {
            if active && !reduceMotion {
                TimelineView(.animation) { context in
                    // The waiting line's rhythm (a pass in 1.6 s every 2.1 s), 0.25 s later.
                    let cycle = 2.1
                    let progress = (context.date.timeIntervalSinceReferenceDate - 0.25).truncatingRemainder(dividingBy: cycle) / 1.6
                    GeometryReader { proxy in
                        let band = max(proxy.size.width * 0.32, 80)
                        // White on the dark capsules; on the white ones a faint brand teal (white would not show).
                        LinearGradient(colors: [.clear, colorScheme == .dark ? Color.white.opacity(0.13) : Brand.interactive.opacity(0.13), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: band, height: proxy.size.height)
                            .offset(x: -band + (proxy.size.width + band) * min(progress, 1))
                            .opacity(progress <= 1 ? 1 : 0)
                    }
                }
                .mask { content }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity.animation(.easeOut(duration: 0.3)))
            }
        }
    }
}

/// IOB, COB and the basal side by side, as wide as DashboardChipWidths says. Asked for its ideal width the row answers
/// with what its look needs (equal short chips included), so ViewThatFits goes on to a shorter row when they do not fit.
private struct ChipColumns: Layout {
    private let spacing: CGFloat = 8

    private func ideal(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).width }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        let spacings = spacing * CGFloat(max(0, subviews.count - 1))
        let needed = CGFloat(DashboardChipWidths.idealTotal(needs: ideal(subviews).map(Double.init))) + spacings
        return CGSize(width: proposal.width ?? needed, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let free = bounds.width - spacing * CGFloat(max(0, subviews.count - 1))
        let needs = ideal(subviews)
        let widths = DashboardChipWidths.widths(needs: needs.map(Double.init), free: Double(free)).map { CGFloat($0) }
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: widths[index], height: bounds.height))
            x += widths[index] + spacing
        }
    }
}

/// What IOB, COB and the basal share: the icon always in the same place on the left, the value in the middle of the
/// room left between the icon and the capsule's right edge.
private struct ChipContent<Icon: View, Value: View>: View {
    let alignment: VerticalAlignment
    /// The chip's place in the row (0 on the left): on arrival the values come in one after another, left to right,
    /// as the glow spreads from the left.
    var order = 0
    @ViewBuilder let icon: Icon
    let iconBaseline: (ViewDimensions) -> CGFloat
    @ViewBuilder let value: Value
    /// As wide as the widest icon, so each one is centred on the same line whatever its shape.
    @ScaledMetric(relativeTo: .footnote) private var iconWidth: CGFloat = 14
    @Environment(\.chipFreshness) private var freshness
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pending = freshness == .pending
        // Only the value's own fade, blur and scale take these timings (the chip's place glides with the hero).
        let reveal: Animation = pending ? .easeOut(duration: 0.15) : .smooth(duration: 0.5).delay(reduceMotion ? 0 : 0.12 + 0.08 * Double(order))
        HStack(alignment: alignment, spacing: 0) {
            icon
                .frame(width: iconWidth)
                .alignmentGuide(.firstTextBaseline, computeValue: iconBaseline)
                .animation(reveal) { $0.opacity(pending ? 0.45 : 1) }
            // Even padding on both sides of the value, so the middle is the true middle of the room left.
            // Waiting: the old value keeps its room (nothing moves) but is not shown; a soft bar stands in its place.
            // When the read comes the value comes into focus out of a blur, chip after chip.
            value
                .animation(reveal) { content in
                    content
                        .opacity(pending ? 0 : 1)
                        .blur(radius: pending && !reduceMotion ? 7 : 0)
                        .scaleEffect(pending && !reduceMotion ? 0.9 : 1)
                }
                .animation(.easeInOut(duration: 0.25)) { $0.staleDimmed(freshness == .dimmed) }
                .overlay {
                    if pending {
                        Capsule()
                            .fill(Color.secondary.opacity(0.22))
                            .frame(width: 30, height: 9)
                            .transition(.opacity.animation(.easeOut(duration: 0.2)))
                    }
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
        }
        .lineLimit(1)
        .padding(.leading, 12)
        .frame(maxWidth: .infinity, minHeight: 36)
        .background(Capsule().fill(DashboardPalette.cardBackground))
    }
}

/// What the IOB and COB bubbles say: the name in words with the value, then what it means.
enum LoopChipText {
    static func iob(_ units: Double?, loopSilent: Bool = false) -> [String] {
        var lines = [units.map { "Aktywna insulina (IOB): \(DashboardFormat.iob($0)) j" } ?? "Aktywna insulina (IOB)",
                     "Insulina, która jeszcze działa: z\u{00A0}bolusów, SMB i\u{00A0}bazy podanej ponad plan. Liczy ją pętla."]
        if let units, units < 0 {
            lines.append("Wynik poniżej zera oznacza, że pętla podawała mniej bazy niż w planie.")
        }
        if units == nil, !loopSilent { lines.append("Pętla nie przysłała teraz tej wartości.") }
        return lines
    }

    static func cob(_ grams: Double?, loopSilent: Bool = false) -> [String] {
        var lines = [grams.map { "Węgle w trakcie wchłaniania (COB): \(Int($0.rounded())) g" } ?? "Węgle w trakcie wchłaniania (COB)",
                     "Węgle z\u{00A0}wpisanych posiłków, których pętla jeszcze nie uznała za wchłonięte."]
        if grams == nil, !loopSilent { lines.append("Pętla nie przysłała teraz tej wartości.") }
        return lines
    }
}

/// "1,85 j" in a capsule: the icon in the dose's colour, the value large and bold ("—" when the loop has none). The name
/// is not shown, only spoken (VoiceOver): the icon stands for it. A tap opens a bubble saying what the value is.
private struct LoopChip: View {
    let icon: String
    let tint: Color
    let name: String
    let value: String?
    let details: [String]
    var order = 0
    /// The loop has been silent over 15 min: the value is old, grey as an old glucose.
    var stale = false
    @Environment(\.patientSwipeModel) private var swipeModel
    @Environment(\.chipFreshness) private var freshness
    @State private var showsDetails = false

    var body: some View {
        // As the basal chip: a swipe that started on the chip is not a tap. While waiting the bubble would tell the old value.
        Button { if swipeModel?.justSwiped != true, freshness != .pending { showsDetails = true } } label: {
            ChipContent(alignment: .firstTextBaseline, order: order) {
                Image(systemName: icon)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(tint)
            } iconBaseline: { $0[.bottom] - 2 } value: {
                Text(value ?? "—")
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(value == nil || stale ? Color.secondary : Color.primary)
                    // A new value after a refresh rolls its digits, as the glucose does.
                    .contentTransition(.numericText())
                    .animation(.snappy, value: value)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(freshness == .pending ? "\(name), sprawdzam aktualną wartość" : "\(name) \(value ?? "brak danych")")
        .accessibilityHint("Pokazuje, co to znaczy")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("dashboard.\(name.lowercased())Chip")
        .popover(isPresented: $showsDetails, arrowEdge: .top) {
            ChipDetails(sentences: details)
        }
    }
}

/// The chips' bubble: the first sentence bold, the rest grey.
private struct ChipDetails: View {
    let sentences: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(sentences.enumerated()), id: \.offset) { index, sentence in
                Text(sentence)
                    .font(index == 0 ? .subheadline.weight(.semibold) : .subheadline)
                    .foregroundStyle(index == 0 ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .presentationCompactAdaptation(.popover)
    }
}

/// The basal capsule: the chart's square wave, the rate and, when it differs, the plan ("z 0,2"); a tap opens a
/// bubble with full sentences (since when, the plan, an override, the SMBs of the hour). Never in warning colours.
private struct BasalChip: View {
    let basal: DashboardBasalCapsule
    let plan: Bool
    var order = 0
    @Environment(\.patientSwipeModel) private var swipeModel
    @Environment(\.chipFreshness) private var freshness
    @State private var showsDetails = false

    var body: some View {
        // The page follows the finger, so a swipe that started on the chip also ends on it: that is not a tap.
        Button { if swipeModel?.justSwiped != true, freshness != .pending { showsDetails = true } } label: {
            // On the value's baseline, as IOB and COB; the two-line "Pompa wstrzymana" centred on the icon.
            ChipContent(alignment: basal.value == nil ? .center : .firstTextBaseline, order: order) {
                SquareWave()
                    .stroke(DashboardPalette.basal, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .frame(width: 13, height: 10)
            } iconBaseline: { $0[.bottom] - 1 } value: {
                if let value = basal.value {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        // "0,5 j/h, plan 0,25": the comma only when the plan follows.
                        Text(plan && basal.plan != nil ? value + "," : value)
                            .font(.system(size: 17, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(basal.dimmed ? Color.secondary : Color.primary)
                        if plan, let planText = basal.plan {
                            Text(planText)
                                .font(.footnote)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    // Two short lines in the chip's height, so the three chips keep one row.
                    Text(basal.title.replacingOccurrences(of: " ", with: "\n"))
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, -3)
                }
            }
            .opacity(basal.dimmed ? 0.6 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(freshness == .pending ? "Baza, sprawdzam aktualną wartość" : basal.accessibilityLabel)
        .accessibilityHint("Pokazuje szczegóły bazy")
        .accessibilityIdentifier("dashboard.basalChip")
        .popover(isPresented: $showsDetails, arrowEdge: .top) {
            ChipDetails(sentences: basal.details)
                .accessibilityIdentifier("dashboard.basalDetails")
        }
    }
}

/// The trend arrow in its translucent circle; while a pull's refresh runs the arrow gives way to an arc spinning along
/// the circle's edge and comes back when the data are in. Observes only the refresh, so a drag frame never re-renders it.
struct TrendBadge: View {
    let direction: String?
    let level: DashboardLevel
    @ObservedObject var activity: PullActivity
    /// The refresh after a return (stale-ui.v1): the same arc as a pull's.
    var refreshing = false
    /// A stale glucose: the circle and arrow dimmed with the value (the spinner stays plain, it is the news).
    var dimmed = false
    /// On the red of Teraz below 54: the arrow in white.
    var tintOverride: Color? = nil

    var body: some View {
        let spins = activity.refreshing || refreshing
        let tint = tintOverride ?? (dimmed ? Color.secondary : (level == .normal ? Color.primary : DashboardPalette.color(level)))
        let showsCircle = direction != nil || spins
        ZStack {
            if showsCircle {
                Circle()
                    .fill(level == .normal || dimmed ? DashboardPalette.chipBackground : DashboardPalette.color(level).opacity(0.18))
                    .transition(.opacity)
            }
            if spins {
                // The arc runs along the circle's own edge.
                SpinningArc(lineWidth: 3, color: dimmed ? Brand.interactive : tint, length: 0.32)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                    .accessibilityLabel("Odświeżam")
            } else if let direction {
                TrendArrow(direction: direction)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(tint)
                    .staleDimmed(dimmed)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        // The slot stays when there is no trend, so the change below never moves.
        .frame(width: 40, height: 40)
        .animation(.snappy(duration: 0.3), value: spins)
    }
}

/// Nightscout directions as arrows; the double ones as two arrows side by side.
struct TrendArrow: View {
    let direction: String?

    var body: some View {
        Group {
            switch direction {
            case "DoubleUp": double("arrow.up")
            case "SingleUp": arrow("arrow.up")
            case "FortyFiveUp": arrow("arrow.up.right")
            case "Flat": arrow("arrow.right")
            case "FortyFiveDown": arrow("arrow.down.right")
            case "SingleDown": arrow("arrow.down")
            case "DoubleDown": double("arrow.down")
            default: EmptyView()
            }
        }
        .font(.system(size: 18, weight: .bold))
        .accessibilityLabel(Self.label(direction))
    }

    private func arrow(_ name: String) -> some View {
        Image(systemName: name)
    }

    private func double(_ name: String) -> some View {
        HStack(spacing: -6) {
            Image(systemName: name)
            Image(systemName: name)
        }
    }

    static func isKnown(_ direction: String?) -> Bool {
        GlucoseTrend.isKnown(direction)
    }

    static func label(_ direction: String?) -> String {
        GlucoseTrend.label(direction) ?? ""
    }
}

// MARK: - Bottom row

/// Time in range as a five-band ring marked "TIR" with the percentage; the time below range in red instead of the
/// caption when it is too high. Opens the five-band breakdown.
private struct TimeInRangeTile: View {
    let tir: DashboardTimeInRange?
    /// The five bands from the same readings; the percentages here match the breakdown's.
    let bands: [DashboardGlance.RangeBand]?
    /// Percent of the window's 5-minute slots with a reading: under 70 % (Battelino 2019) the caption says how many
    /// hours of readings the percentage stands on, instead of the whole window.
    let coverage: Int?
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                if let tir {
                    let inRange = bands?.first { $0.kind == .inRange }?.percent ?? tir.in_range_percent
                    let below = bands.map { $0.filter { $0.kind == .low || $0.kind == .veryLow }.map(\.percent).reduce(0, +) } ?? tir.low_percent
                    let level = DashboardThresholds.timeInRange(percent: inRange)
                    let belowLevel = DashboardThresholds.timeBelowRange(percent: below)
                    ZStack {
                        // The ring reaches 2 pt past the 38 pt slot, as the old one did, so the tile keeps its height.
                        TimeInRangeRing(arcs: tileArcs(tir), diameter: 35, lineWidth: 7, gap: 1.5)
                            .accessibilityHidden(true)
                        Text("TIR")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(inRange)%")
                            .font(.system(size: 19, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(level == .normal ? Color.primary : DashboardPalette.color(level))
                        Group {
                            if belowLevel == .alarm {
                                Text("▼ \(below)% poniżej").foregroundStyle(DashboardPalette.red).fontWeight(.semibold)
                            } else {
                                Text(caption(tir)).foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                } else {
                    Text("Zakres: brak danych").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .glanceTile()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Pokazuje czas w pięciu zakresach")
    }

    /// "w zakresie · 24 h", or "z 14 h odczytów" when readings cover under 70 % of the window.
    private func caption(_ tir: DashboardTimeInRange) -> String {
        guard let coverage, coverage < 70 else { return "w zakresie · \(tir.hours) h" }
        let hours = max(1, Int((Double(coverage * tir.hours) / 100).rounded()))
        return "z \(hours) h odczytów"
    }

    /// 4% at the least: a thinner arc would not show on this ring. Without the five bands, the server's three.
    private func tileArcs(_ tir: DashboardTimeInRange) -> [DashboardGlance.RangeArc] {
        if let bands { return DashboardGlance.rangeArcs(bands, minimumShare: 4) }
        return DashboardGlance.rangeArcs(
            percents: [.inRange: tir.in_range_percent, .high: tir.high_percent, .low: tir.low_percent],
            minimumShare: 4
        )
    }
}

/// The time-in-range breakdown: a large five-band ring with the share in range in its middle, above the five bands with
/// their share and the consensus target. 24 h comes from the dashboard's own
/// readings (as on the tile); 7 and 14 days from the server, loaded when the sheet opens and kept while it is open.
private struct TimeInRangeSheet: View {
    let dayBands: [DashboardGlance.RangeBand]?
    let dayCoverage: Int
    let load: (_ days: Int) async throws -> DashboardTimeInRangePeriod

    private enum PeriodState {
        case loading
        case loaded(bands: [DashboardGlance.RangeBand]?, coverage: Int)
        case failed
    }

    @State private var period: DashboardGlance.RangePeriod = .day
    @State private var states: [DashboardGlance.RangePeriod: PeriodState] = [:]
    /// The period picked before: its breakdown stays (dimmed) while the new one loads, so the sheet does not jump.
    @State private var previous: DashboardGlance.RangePeriod = .day
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Okres", selection: $period) {
                    ForEach(DashboardGlance.RangePeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .navigationTitle("Czas w zakresie")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        // All five bands at once.
        .presentationDetents([.large])
        .onChange(of: period) { old, _ in
            if case .loaded = state(old) { previous = old }
        }
        // Every period at once when the sheet opens, so switching between them shows no loader. Lives as long as the
        // sheet, so a switch never cancels a request; a retry runs it again for whatever is missing.
        .task(id: attempt) {
            async let week: Void = loadIfNeeded(.week)
            async let twoWeeks: Void = loadIfNeeded(.twoWeeks)
            _ = await (week, twoWeeks)
        }
    }

    private func state(_ period: DashboardGlance.RangePeriod) -> PeriodState {
        if period == .day { return .loaded(bands: dayBands, coverage: dayCoverage) }
        return states[period] ?? .loading
    }

    @ViewBuilder
    private var content: some View {
        switch state(period) {
        case let .loaded(bands, coverage):
            if let bands {
                breakdown(bands, coverage: coverage, period: period)
            } else {
                ContentUnavailableView("Brak odczytów", systemImage: "chart.bar", description: Text("Nie ma odczytów z okresu: \(period.caption)."))
            }
        case .loading:
            if case let .loaded(bands?, coverage) = state(previous) {
                breakdown(bands, coverage: coverage, period: period)
                    .opacity(0.35)
                    .overlay { ProgressView().controlSize(.large) }
                    .allowsHitTesting(false)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .failed:
            ContentUnavailableView {
                Label("Nie udało się wczytać", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Czas w zakresie z okresu: \(period.caption).")
            } actions: {
                Button("Spróbuj ponownie") {
                    states[period] = nil
                    attempt += 1
                }
            }
        }
    }

    private func loadIfNeeded(_ period: DashboardGlance.RangePeriod) async {
        guard period != .day else { return }
        switch states[period] {
        case .loaded?, .failed?: return
        default: break
        }
        states[period] = .loading
        do {
            let response = try await load(period.days)
            states[period] = .loaded(bands: DashboardGlance.rangeBands(response), coverage: response.sensor_coverage_percent)
        } catch {
            // The sheet was closed.
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                states[period] = nil
            } else {
                states[period] = .failed
            }
        }
    }

    /// The ring in the middle of what the list leaves free, the list at the bottom. Scrolls only when it does not fit
    /// (large text sizes).
    private func breakdown(_ bands: [DashboardGlance.RangeBand], coverage: Int, period: DashboardGlance.RangePeriod) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)
                    ring(bands)
                    // The same space as above the ring, whose lower part holds the "Cel" heading.
                    Spacer(minLength: 32)
                    list(bands)
                    footer(coverage: coverage, period: period)
                        .padding(.top, 12)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .animation(.snappy, value: bands)
    }

    private func ring(_ bands: [DashboardGlance.RangeBand]) -> some View {
        let inRange = bands.first { $0.kind == .inRange }?.percent ?? 0
        return ZStack {
            TimeInRangeRing(arcs: DashboardGlance.rangeArcs(bands, minimumShare: 1.5), diameter: 206, lineWidth: 26, gap: 3)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Text("\(inRange)%")
                    .font(.system(size: 52, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(inRangeColor(inRange))
                Text("w zakresie")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(width: 232, height: 232)
    }

    private func list(_ bands: [DashboardGlance.RangeBand]) -> some View {
        VStack(spacing: 0) {
            ForEach(bands) { band in
                row(band)
                if band.kind != .veryLow { Divider().padding(.leading, 14) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(DashboardPalette.chipBackground))
        // Over the card, outside the layout: the ring is centred between the period picker and the card itself.
        .overlay(alignment: .topTrailing) {
            Text("Cel")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: Self.targetWidth)
                .padding(.trailing, 14)
                .alignmentGuide(.top) { $0[.bottom] + 6 }
                .accessibilityHidden(true)
        }
    }

    private func footer(coverage: Int, period: DashboardGlance.RangePeriod) -> some View {
        // The consensus asks for at least 70% of the period from the sensor before the numbers are read.
        (Text("\(period.caption) · mg/dL · ")
            + Text("dane z sensora: \(coverage)% czasu").foregroundColor(coverage < 70 ? DashboardPalette.yellow : .secondary))
        .monospacedDigit()
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    /// As on the tile: the band keeps its green on the ring, the number carries the warning.
    private func inRangeColor(_ percent: Int) -> Color {
        let level = DashboardThresholds.timeInRange(percent: percent)
        return level == .normal ? .primary : DashboardPalette.color(level)
    }

    private static let targetWidth: CGFloat = 58

    private func row(_ band: DashboardGlance.RangeBand) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(Self.color(band.kind)).frame(width: 10, height: 10)
                .padding(.trailing, 2)
            Text(band.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .monospacedDigit()
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(band.percentText)
                .font(.system(size: 19, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(resultColor(band))
                .contentTransition(.numericText())
                .padding(.trailing, 6)
            Text(band.target)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: Self.targetWidth)
                .padding(.vertical, 3)
                .background(Capsule().fill(DashboardPalette.chipBackground))
        }
        .frame(minHeight: 60)
        .padding(.horizontal, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(band.title) mg/dL, \(band.percentText), cel \(band.target)")
    }

    /// The target is judged in the result's colour, so nothing else has to say it was missed.
    private func resultColor(_ band: DashboardGlance.RangeBand) -> Color {
        guard band.targetMet == false else { return .primary }
        return DashboardPalette.color(band.kind == .inRange || band.kind == .high ? .warning : .alarm)
    }

    static func color(_ kind: DashboardGlance.RangeBand.Kind) -> Color {
        TimeInRangeColors.color(kind)
    }
}

/// A problem in its own row, tinted by its level: a full sentence and what else there is. Opens the loop and equipment list.
private struct AttentionRowButton: View {
    let row: DashboardGlance.AttentionRow
    let onOpen: () -> Void

    var body: some View {
        let color = DashboardPalette.rowText(row.level)
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Text(row.text)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                if !row.more.isEmpty {
                    Text("+\(row.more.count)")
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(color.opacity(0.18)))
                        .accessibilityLabel("Uwagi wymaga też: \(row.more.joined(separator: ", ").lowercased())")
                }
            }
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DashboardPalette.rowBackground(row.level)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Pokazuje pętlę i cały sprzęt")
        .accessibilityIdentifier("dashboard.attention.\(row.id)")
    }
}

/// The loop and the equipment together: all is well in one line, or what still works when a row above names a problem.
private struct StatusTile: View {
    let summary: DashboardGlance.StatusSummary
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 1) {
                Text(summary.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(summary.isQuiet ? Color.secondary : summary.level == .normal ? Color.primary : DashboardPalette.rowText(summary.level))
                if !summary.caption.isEmpty {
                    Text(summary.caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .glanceTile()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Pokazuje pętlę i cały sprzęt")
        .accessibilityIdentifier("dashboard.status")
    }
}

private extension View {
    /// The bottom row's card: same height and padding for both tiles.
    func glanceTile() -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(DashboardPalette.cardBackground))
    }
}

/// Everything about the pump, sensor and site: what needs attention first (with what to do), the rest after it.
private struct EquipmentSheet: View {
    let items: [DashboardGlance.EquipmentItem]
    let loop: DashboardGlance.LoopStatus?
    @Environment(\.loopSystem) private var loopSystem

    private struct Row: Identifiable {
        let id: String
        let name: String
        let note: String
        let value: String
        let level: DashboardLevel
        let fraction: Double?
    }

    /// The loop first: it is the one a stop of which matters most.
    private var loopRow: Row? {
        guard let loop else { return nil }
        return Row(id: "loop", name: "Pętla", note: loop.level == .normal ? "liczy na bieżąco" : "sprawdź \(loopSystem.names.accusative)",
                   value: DashboardGlance.ago(minutes: loop.minutes), level: loop.level, fraction: nil)
    }

    private var rows: [Row] {
        let equipment = items.map { Row(id: "\($0.id)", name: $0.name, note: $0.hint ?? $0.note, value: $0.value, level: $0.level, fraction: $0.fraction) }
        return (loopRow.map { [$0] } ?? []) + equipment
    }

    var body: some View {
        let attention = rows.filter { $0.level != .normal }
        let fine = rows.filter { $0.level == .normal }
        NavigationStack {
            List {
                if !attention.isEmpty {
                    Section("Wymaga uwagi") {
                        ForEach(attention) { row($0) }
                    }
                }
                if !fine.isEmpty {
                    Section("W porządku") {
                        ForEach(fine) { row($0) }
                    }
                }
                if items.isEmpty {
                    Text("Brak danych o sprzęcie z Nightscout.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Pętla i sprzęt")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ item: Row) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(item.level == .normal ? Brand.rescue : DashboardPalette.color(item.level))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.body.weight(.semibold))
                Text(item.note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Text(item.value)
                    .font(.body.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(item.level == .normal ? Color.primary : DashboardPalette.color(item.level))
                if let fraction = item.fraction {
                    Meter(fraction: fraction, level: item.level)
                        .frame(width: 80)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Meter: View {
    let fraction: Double
    let level: DashboardLevel

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(DashboardPalette.chipBackground)
                Capsule()
                    .fill(level == .normal ? DashboardPalette.green : DashboardPalette.color(level))
                    .frame(width: geometry.size.width * min(max(fraction, 0.02), 1))
            }
        }
        .frame(height: 3)
    }
}

// MARK: - Style

enum DashboardPalette {
    /// In range: the brand's emerald (Brand.inRange) instead of the system's bright green, which clashed with the petrol.
    static let green = Brand.inRange
    /// Darker than system yellow, so yellow numbers stay readable on a white card.
    static let yellow = Color(red: 0.878, green: 0.631, blue: 0.0)
    static let red = Color(red: 1.0, green: 0.231, blue: 0.188)
    /// The basal's blue: the chart's band, the bubble's and the capsule's square wave.
    static let basal = Color(red: 0.36, green: 0.61, blue: 1.0)

    /// Insulin, as the chart's bolus marks. Lighter in dark mode: the light mode's blue is only 3.7:1 on the dark card.
    static let insulin = Brand.dynamic(light: 0x0A6CFF, dark: 0x409CFF)
    /// The SMB doses' labels, darker than the SMB marks on a white card; on the dark card the marks' own purple reads better.
    static let smbLabel = Brand.dynamic(light: 0x6F5BD6, dark: 0x8E7CF0)

    #if canImport(UIKit)
    /// The tile panel: just off the page (barely lighter than black in dark mode), so it reads as one quiet surface.
    static let panelBackground = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.075, alpha: 1) : .secondarySystemGroupedBackground })
    static let panelHairline = Color(uiColor: .separator)
    static let pageBackground = Color(uiColor: .systemGroupedBackground)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let chipBackground = Color(uiColor: .tertiarySystemFill)
    #else
    static let panelBackground = Color(nsColor: .controlBackgroundColor)
    static let panelHairline = Color(nsColor: .separatorColor)
    static let pageBackground = Color(nsColor: .windowBackgroundColor)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let chipBackground = Color.secondary.opacity(0.12)
    #endif

    /// Text in an attention row: the yellow darker on light backgrounds, where the numbers' yellow is too faint for small text.
    static func rowText(_ level: DashboardLevel) -> Color {
        switch level {
        case .normal: return .primary
        case .warning: return Brand.dynamic(light: 0x9A6B00, dark: 0xE0A100)
        case .alarm: return Brand.dynamic(light: 0xD70015, dark: 0xFF3B30)
        }
    }

    /// An attention row's tint.
    static func rowBackground(_ level: DashboardLevel) -> Color {
        switch level {
        case .normal: return cardBackground
        case .warning: return Brand.dynamic(light: 0xFFF4D6, dark: 0x2A2106)
        case .alarm: return Brand.dynamic(light: 0xFFE9E7, dark: 0x2C1210)
        }
    }

    static func color(_ level: DashboardLevel) -> Color {
        switch level {
        case .normal: return .primary
        case .warning: return yellow
        case .alarm: return red
        }
    }

    /// Glucose in range is green, not the neutral text colour of the other values.
    static func glucose(_ level: DashboardLevel) -> Color {
        level == .normal ? green : color(level)
    }

}

/// A pattern's push asked for Wzorce at this card (one request per tap; the patient switch happens first).
struct TherapyPatternRequest: Equatable {
    let id = UUID()
    let key: String
}

/// Wzorce in a sheet, at a pattern's card or at the top.
struct TherapyPatternsSheet: Identifiable {
    let id = UUID()
    let key: String?
}

/// Wzorce on Teraz in a row of their own: what repeats, or the day of a change being compared. Not an alarm: no tinted
/// background, red text only for nights under 54.
private struct TherapyPatternsDashboardRowView: View {
    let row: InsightDashboardRow
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                if let icon = row.icon {
                    // Lows by shape, not only colour.
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(row.isLows ? DashboardPalette.rowText(.alarm) : .primary)
                }
                Text(row.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(titleColor(row.tone))
                Spacer(minLength: 0)
                Text(row.caption)
                    .font(.footnote)
                    // Readable in the sun: the caption in full contrast.
                    .foregroundStyle(Color.primary)
            }
            .lineLimit(dynamicTypeSize >= .xLarge ? 2 : 1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DashboardPalette.cardBackground))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken ?? "\(row.title), \(row.caption.replacingOccurrences(of: " ›", with: ""))")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Otwiera Wzorce.")
        .accessibilityIdentifier("dashboard.therapyPatterns")
    }

    private func titleColor(_ tone: InsightTileTone) -> Color {
        switch tone {
        case .red: return DashboardPalette.rowText(.alarm)
        case .orange: return BrandTint.amber.glyph
        case .brand, .neutral: return .primary
        }
    }
}
