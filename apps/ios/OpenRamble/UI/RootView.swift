import SwiftUI

/// The model first, then the walkthrough on a new install, then the page of takes.
struct RootView: View {
    @Environment(ModelSetup.self) private var setup
    @Environment(TakeStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("iosOnboardingCompleted") private var onboardingCompleted = false
    @State private var showingWalkthrough = false

    var body: some View {
        ZStack {
            if !setup.isReady {
                SetupView()
                    .transition(.opacity)
            } else if showingWalkthrough {
                IOSOnboardingFlowView {
                    onboardingCompleted = true
                    showingWalkthrough = false
                }
                .transition(.opacity)
            } else {
                HomeView()
                    .transition(.opacity)
            }
        }
        .background(Bauspiel.Palette.page)
        .tint(Bauspiel.Palette.ink)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: setup.isReady)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: showingWalkthrough)
        .onChange(of: setup.isReady, initial: true) { _, ready in
            guard ready else { return }
            if IOSOnboardingPolicy.shouldShowWalkthrough(
                completed: onboardingCompleted,
                existingTakeCount: store.takes.count
            ) {
                showingWalkthrough = true
            }
        }
    }
}

/// The first screen: two words, one line, the download, and the red block
/// already under the thumb. Pressing the block starts what it needs.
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
                    Text("say anything.")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text("the voice model is downloaded once and stays on this iPhone.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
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
            .defaultScrollAnchor(.bottom)
            .scrollBounceBehavior(.basedOnSize)
            .fadesAtTop()

            RecordBlock(recording: false) { setup.download() }
                .accessibilityHint("Downloads the voice model.")
                .padding(.top, 12)
                .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Bauspiel.Palette.page)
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
            WritingDots(dot: 6)
                .frame(height: Bauspiel.Size.controlWide)
                .accessibilityLabel("Getting ready")
        case .absent:
            Button("download · \(DownloadPace.size(setup.byteCount))") { setup.download() }
                .buttonStyle(.ink)
        case let .downloading(received, total):
            downloading(received: received, total: total)
        case .verifying:
            HStack(spacing: 8) {
                WritingDots(dot: 6)
                Text("getting ready")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
            .frame(height: Bauspiel.Size.controlWide)
            .accessibilityElement(children: .combine)
        case let .failed(message):
            VStack(spacing: 12) {
                SignView(sign: .needsYou, size: 32)
                Text(message)
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button("try again") { setup.download() }
                    .buttonStyle(.ink)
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
                .accessibilityLabel("Voice model")
                .accessibilityValue(DownloadPace.sizes(received: received, total: total)
                    + (stalled ? ", waiting for the network" : ""))
                if stalled {
                    Text("waiting for the network")
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                } else {
                    Text(pace.left(total: total, at: now) ?? "you can leave the app; the download carries on.")
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
                HStack(spacing: 8) {
                    Button("cancel") { setup.cancel() }
                        .buttonStyle(.quiet)
                    Button("how it works") { showsGuide = true }
                        .buttonStyle(.quiet)
                }
                .padding(.top, 4)
            }
        }
    }

    private func sizes(_ received: Int64, _ total: Int64) -> some View {
        Text(DownloadPace.sizes(received: received, total: total))
            .typeset(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.grey)
            .lineLimit(1)
            .fixedSize()
    }
}
