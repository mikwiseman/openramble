import SwiftUI

/// The model first, then the walkthrough on a new install, then the page of takes.
struct RootView: View {
    @Environment(ModelSetup.self) private var setup
    @Environment(TakeStore.self) private var store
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
        .animation(.smooth(duration: 0.4), value: setup.isReady)
        .animation(.smooth(duration: 0.35), value: showingWalkthrough)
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

/// The first screen: iconic editorial arrival and the one on-device model download.
struct SetupView: View {
    @Environment(ModelSetup.self) private var setup
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .largeTitle) private var headline: CGFloat = 44
    @State private var showsGuide = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 36)

                    // Sculptural OpenRamble brand medallion.
                    BrandMarkGlyph(size: 30)
                        .foregroundStyle(Color(white: 0.08))
                        .frame(width: 56, height: 56)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                        }
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.09), radius: 8, y: 3)
                        .padding(.bottom, 26)

                    Text("Your words,\nwritten here.")
                        .font(.system(size: headline, weight: .regular, design: .serif))
                        .tracking(-headline * 0.022)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Text("OpenRamble turns speech into text on this iPhone. Nothing you say is sent anywhere.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .padding(.top, 16)
                        .fixedSize(horizontal: false, vertical: true)

                    // Quiet promise strip: private, offline, multilingual.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            promiseChip(icon: "lock.shield.fill", text: "100% on-device")
                            promiseChip(icon: "airplane", text: "Works offline")
                            promiseChip(icon: "globe", text: "25 languages")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                promiseChip(icon: "lock.shield.fill", text: "100% on-device")
                                promiseChip(icon: "airplane", text: "Works offline")
                            }
                            promiseChip(icon: "globe", text: "25 languages")
                        }
                    }
                    .padding(.top, 22)
                    .accessibilityHidden(true)

                    Spacer(minLength: 36)

                    model
                        .padding(20)
                        .background(
                            Theme.card(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .strokeBorder(
                                    Theme.hairline(for: colorScheme, increasedContrast: contrast == .increased),
                                    lineWidth: 0.75
                                )
                        }

                    Button {
                        showsGuide = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "book.pages")
                                .font(.footnote.weight(.semibold))
                            Text("Explore features while you wait")
                                .font(.footnote.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 14)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(.systemGroupedBackground))
        .sheet(isPresented: $showsGuide) {
            IOSFeatureGuideSheet()
        }
    }

    private func promiseChip(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Theme.recessed(for: colorScheme), in: Capsule(style: .continuous))
    }

    @ViewBuilder private var model: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch setup.phase {
            case .checking, .removing:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 110)
            case .absent:
                about
                wide("Download") { setup.download() }
                    .padding(.top, 6)
            case let .downloading(received, total):
                about
                progress(Double(received) / Double(max(total, 1)))
                ViewThatFits(in: .horizontal) {
                    HStack {
                        progressLabel(received, of: total)
                        Spacer()
                        cancel
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        progressLabel(received, of: total)
                        cancel
                    }
                }
                Text("You can leave the app. The download carries on.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .verifying:
                about
                progress(1)
                Text("Checking every byte…")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
            case let .failed(message):
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                wide("Try Again") { setup.download() }
                    .padding(.top, 6)
            case .ready:
                EmptyView()
            }
        }
        .animation(.smooth, value: setup.phase)
    }

    private func progressLabel(_ received: Int64, of total: Int64) -> some View {
        Text(received == 0
             ? "Starting…"
             : "\(received.formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))")
            .font(Theme.caption)
            .foregroundStyle(.secondary)
            .contentTransition(.numericText())
    }

    private var cancel: some View {
        Button("Cancel") { setup.cancel() }
            .font(.footnote.weight(.medium))
    }

    private func wide(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .fontWeight(.semibold)
                // The fill is the app's ink, near black in light and near
                // white in dark, so the label takes the page's colour.
                .foregroundStyle(Color(.systemBackground))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.extraLarge)
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                Text("First, the voice model")
                    .font(.headline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(setup.modelName), \(setup.totalByteCount.formatted(.byteCount(style: .file))). Downloaded once; after that OpenRamble works offline.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func progress(_ fraction: Double) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(.primary)
                    .frame(width: max(4, geometry.size.width * min(1, fraction)))
            }
        }
        .frame(height: 4)
        .animation(.linear(duration: 0.2), value: fraction)
        .accessibilityElement()
        .accessibilityLabel("Download progress")
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}
