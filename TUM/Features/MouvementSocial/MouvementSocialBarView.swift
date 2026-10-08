import SwiftUI

enum MouvementSocialBarMetrics {
    static let height: CGFloat = 44
}

private struct AppTopBannersPlaybackEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var appTopBannersPlaybackEnabled: Bool {
        get { self[AppTopBannersPlaybackEnabledKey.self] }
        set { self[AppTopBannersPlaybackEnabledKey.self] = newValue }
    }
}

extension MouvementSocialNavbarColors {
    static func gradient(for event: MouvementSocialEvent, colorScheme: ColorScheme) -> LinearGradient {
        let colors: [Color]
        if colorScheme == .dark {
            colors = [
                color(event.navbarGradientDarkFrom ?? "orange-600"),
                color(event.navbarGradientDarkTo ?? "red-700")
            ]
        } else {
            colors = [
                color(event.navbarGradientFrom ?? "orange-500"),
                color(event.navbarGradientTo ?? "red-600")
            ]
        }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }
}

struct MouvementSocialNavigation: Identifiable, Hashable {
    let slug: String
    var id: String { slug }
}

@MainActor
final class MouvementSocialRouter: ObservableObject {
    static let shared = MouvementSocialRouter()

    @Published var pendingNavigation: MouvementSocialNavigation?

    func open(slug: String) {
        pendingNavigation = MouvementSocialNavigation(slug: slug)
    }

    func clearPendingNavigation() {
        pendingNavigation = nil
    }
}

@MainActor
final class MouvementSocialEventsStore: ObservableObject {
    static let shared = MouvementSocialEventsStore()

    @Published private(set) var activeEvents: [MouvementSocialEvent] = []
    @Published private(set) var isLoading = true

    private var refreshTask: Task<Void, Never>?

    var hasActiveEvents: Bool { !activeEvents.isEmpty }

    func start() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    func refresh() async {
        do {
            activeEvents = try await MouvementSocialService.loadActiveEvents()
        } catch {
            print("⚠️ Mouvement social:", error.localizedDescription)
            activeEvents = []
        }
        isLoading = false
    }
}

struct MouvementSocialBarView: View {
    let events: [MouvementSocialEvent]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                MouvementSocialEventBarRow(
                    event: event,
                    showsDivider: index < events.count - 1
                )
            }
        }
    }
}

private struct MouvementSocialEventBarRow: View {
    let event: MouvementSocialEvent
    let showsDivider: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appTopBannersPlaybackEnabled) private var playbackEnabled
    @State private var introVisible = false
    @State private var showsMessage = false

    private struct IntroIdentity: Equatable {
        let eventID: String
        let text: String
        let reduceMotion: Bool
        let playbackEnabled: Bool
    }

    private var bannerText: String {
        let title = event.navbarTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? (event.navbarTitle ?? event.pageDate)
            : event.pageDate
        let content = event.navbarContent?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? (event.navbarContent ?? "")
            : (event.messageTitle ?? "Mouvement social")
        return "\(title) · \(content)"
    }

    var body: some View {
        Button {
            MouvementSocialRouter.shared.open(slug: event.slug)
        } label: {
            ZStack {
                if showsMessage {
                    messageContent
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .opacity
                        ))
                } else {
                    urgentIntro
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .frame(height: MouvementSocialBarMetrics.height)
            .frame(maxWidth: .infinity)
            .background(
                MouvementSocialNavbarColors.gradient(for: event, colorScheme: colorScheme)
            )
            .clipped()
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Urgent, mouvement social, \(bannerText)")
        .accessibilityHint("Afficher les détails")
        .task(id: IntroIdentity(
            eventID: event.id,
            text: bannerText,
            reduceMotion: reduceMotion,
            playbackEnabled: playbackEnabled
        )) {
            await playIntro()
        }
    }

    private var messageContent: some View {
        HStack(spacing: 10) {
            Image(systemName: "burst.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28)

            AdaptiveMarqueeText(
                text: bannerText,
                textStyle: .subheadline,
                fontWeight: .medium,
                foregroundStyle: .white,
                lineHeight: 20,
                edgeFadeWidth: 8,
                scrollSpeed: reduceMotion ? 0 : 32,
                synchronizesPhase: false
            )

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.9))
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var urgentIntro: some View {
        ZStack {
            if !reduceMotion {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.white.opacity(0.22))
                        .frame(width: 56, height: geometry.size.height * 2)
                        .rotationEffect(.degrees(20))
                        .offset(
                            x: introVisible ? geometry.size.width + 80 : -100,
                            y: -geometry.size.height / 2
                        )
                        .animation(.easeInOut(duration: 0.75).delay(0.1), value: introVisible)
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "burst.fill")
                    .font(.system(size: 20, weight: .bold))

                Text("URGENT")
                    .font(.system(size: 22, weight: .black, design: .rounded).italic())
                    .tracking(2.5)
            }
            .foregroundStyle(.white)
            .scaleEffect(introVisible || reduceMotion ? 1 : 0.92)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true)
    }

    @MainActor
    private func playIntro() async {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            introVisible = false
            showsMessage = false
        }
        // MainTabView existe déjà sous le splash et les annonces plein écran.
        // Attendre que son contenu soit visible avant de consommer l'introduction.
        guard playbackEnabled else { return }

        do {
            // Laisser monter le bandeau avant l'entrée du titre et du reflet.
            try await Task.sleep(for: .milliseconds(60))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.28)) {
                introVisible = true
            }
            try await Task.sleep(for: .milliseconds(2_400))
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.48)) {
                showsMessage = true
            }
        } catch {
            // SwiftUI annule la séquence si le bandeau disparaît ou change de contenu.
        }
    }
}
