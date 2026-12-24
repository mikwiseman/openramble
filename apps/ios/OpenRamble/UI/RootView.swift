import SwiftUI

/// A new install meets the first run, which starts the model's download on its
/// first screen; anyone else meets the download, if the model is missing, and
/// then the page of takes.
struct RootView: View {
    @Environment(ModelSetup.self) private var setup
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(HomeKeys.self) private var keys
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @AppStorage("iosOnboardingCompleted") private var onboardingCompleted = false
    @AppStorage(IOSOnboardingStep.savedStepKey) private var savedOnboardingStep = -1
    @State private var showingWalkthrough = false

    private var shouldCoverScreen: Bool {
        scenePhase != .active || isSceneCaptured
    }

    var body: some View {
        ZStack {
            if showingWalkthrough {
                IOSOnboardingFlowView(
                    initialStep: IOSOnboardingStep.restored(savedRawValue: savedOnboardingStep >= 0 ? savedOnboardingStep : nil),
                    isReplay: onboardingCompleted
                ) {
                    onboardingCompleted = true
                    savedOnboardingStep = -1
                    showingWalkthrough = false
                }
                .transition(.opacity)
            } else if !setup.isReady {
                SetupView()
                    .transition(.opacity)
            } else {
                HomeView()
                    .transition(.opacity)
            }

            if shouldCoverScreen {
                Bauspiel.Palette.ground
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .background { NeutralSurface() }
        .tint(Bauspiel.Palette.ink)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: setup.isReady)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: showingWalkthrough)
        // Never into an open microphone: it would be written down.
        .announces(dictation.phase == .idle ? store.saveFailure : nil)
        // During the first run the page stays, and the voice may be learned.
        .onChange(of: setup.isReady) {
            if !showingWalkthrough { AccessibilityNotification.ScreenChanged().post() }
        }
        .onChange(of: !showingWalkthrough && setup.isReady, initial: true) { _, isHome in keys.isHome = isHome }
        .onAppear {
            showingWalkthrough = IOSOnboardingPolicy.shouldShowWalkthrough(
                completed: onboardingCompleted,
                existingTakeCount: store.takes.count
            )
        }
    }
}

/// After model removal the only primary action here is to download it again.
struct SetupView: View {
    @Environment(ModelSetup.self) private var setup
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pace = DownloadPace()
    @State private var showsGuide = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 8) {
                    Text("One download to go")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("One \(DownloadPace.size(setup.totalDownloadByteCount)) download. No account.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    state
                        .padding(.top, 16)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : 320)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Bauspiel.Palette.sheet)
        .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: setup.phase)
        .onChange(of: setup.phase, initial: true) { _, phase in
            if case let .downloading(received, _) = phase {
                pace.note(received: received, at: Date.now.timeIntervalSinceReferenceDate)
            } else {
                pace = DownloadPace()
            }
        }
        .sheet(isPresented: $showsGuide) {
            IOSFeatureGuideSheet()
        }
    }

    @ViewBuilder private var state: some View {
        switch setup.phase {
        case .checking, .removing, .ready:
            SignView(sign: .writing, size: 24)
                .frame(height: Bauspiel.Size.controlWide)
                .accessibilityLabel("Getting ready")
        case .absent:
            Button { setup.download() } label: {
                // At the largest sizes the size takes its own line, rather
                // than leaving the dot at the end of the first.
                ViewThatFits(in: .horizontal) {
                    Text("Download · \(DownloadPace.size(setup.totalDownloadByteCount))")
                    Text("Download\n\(DownloadPace.size(setup.totalDownloadByteCount))")
                }
            }
            .prominentGlassAction()
            .accessibilityLabel("Download, \(DownloadPace.size(setup.totalDownloadByteCount))")
        case let .downloading(received, total):
            downloading(received: received, total: total)
        case .verifying:
            HStack(spacing: 8) {
                SignView(sign: .writing, size: 24)
                Text("Getting ready")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
            .frame(height: Bauspiel.Size.controlWide)
            .accessibilityElement(children: .combine)
        case let .failed(message, detail):
            VStack(spacing: 12) {
                SignView(sign: .needsYou, size: 32)
                Text(message)
                    .typeset(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { setup.download() }
                    .prominentGlassAction()
                if let detail {
                    FailureDetail(text: detail)
                }
            }
        }
    }

    private func downloading(received: Int64, total: Int64) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            let stalled = pace.isStalled(at: now)
            VStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        ProgressBlocks(fraction: Double(received) / Double(max(total, 1)), stalled: stalled)
                        sizes(received, total)
                    }
                    VStack(spacing: 8) {
                        ProgressBlocks(fraction: Double(received) / Double(max(total, 1)), stalled: stalled)
                        sizes(received, total)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Speech model")
                .accessibilityValue(spokenSizes(received, total, stalled: stalled))
                if stalled {
                    Text("Waiting for the network")
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else if let left = pace.left(total: total, at: now) {
                    Text(left)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                } else {
                    Text("You can leave the app. The download carries on.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { downloadActions }
                    VStack(spacing: 0) { downloadActions }
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private var downloadActions: some View {
        Button("Cancel") { setup.cancel() }
            .buttonStyle(.quiet)
        Button("How Ramble works") { showsGuide = true }
            .buttonStyle(.quiet)
    }

    private func spokenSizes(_ received: Int64, _ total: Int64, stalled: Bool) -> String {
        let sizes = DownloadPace.sizes(received: received, total: total)
        return stalled ? String(localized: "\(sizes), waiting for the network") : sizes
    }

    private func sizes(_ received: Int64, _ total: Int64) -> some View {
        Text(DownloadPace.sizes(received: received, total: total))
            .typeset(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.secondary)
            .lineLimit(1)
            .fixedSize()
    }
}

/// What the system said about a failure, behind one quiet word: there for
/// whoever wants it, selectable to paste into a report, never in the way of
/// the sentence above it.
struct FailureDetail: View {
    let text: String
    @State private var shown = false

    var body: some View {
        VStack(spacing: 4) {
            Button(shown ? "Hide details" : "Details") { shown.toggle() }
                .buttonStyle(.quiet)
            if shown {
                Text(text)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
