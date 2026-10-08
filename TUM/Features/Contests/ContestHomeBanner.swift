import SwiftUI

/// Text-only promotion: contest artwork belongs on the detail screen.
struct ContestHomeBanner: View {
    var compact = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var contests = ContestStore.shared

    var body: some View {
        if let contest = contests.featured {
            let upcoming = contest.phase(at: contests.now) == .upcoming
            Button {
                ContestRouter.shared.show(contestID: contest.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if compact {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Label(upcoming ? "Concours à venir" : "Jeu concours", systemImage: "gift.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.9))
                            Spacer(minLength: 0)
                            action(upcoming: upcoming)
                        }
                        Text(contest.title)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    } else {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "gift.fill")
                                .font(.subheadline)
                                .padding(8)
                                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(upcoming ? "JEU CONCOURS · PROCHAINEMENT" : "JEU CONCOURS · EN COURS")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.9))
                                Text(contest.title)
                                    .font(.subheadline.weight(.bold))
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    let prizeDescription = contest.description.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !prizeDescription.isEmpty {
                        Text("À gagner · \(prizeDescription)")
                            .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                            .foregroundStyle(Color(red: 1, green: 0.90, blue: 0.55))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }

                    if !compact {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                deadline(contest, upcoming: upcoming)
                                Spacer(minLength: 0)
                                action(upcoming: upcoming)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 4) {
                                deadline(contest, upcoming: upcoming)
                                action(upcoming: upcoming)
                            }
                        }
                        .padding(.top, 3)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(compact ? 10 : 14)
                .foregroundStyle(.white)
                .background(
                    LinearGradient(colors: [Color(red: 0.04, green: 0.40, blue: 0.47), Color(red: 0.35, green: 0.22, blue: 0.53)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20)
                )
                .contentShape(RoundedRectangle(cornerRadius: 20))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Ouvre le concours dans Bus Connect")
        }
    }

    private func deadline(_ contest: Contest, upcoming: Bool) -> some View {
        Text(dateLabel(contest, upcoming: upcoming))
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.9))
    }

    private func action(upcoming: Bool) -> some View {
        Label(upcoming ? "Découvrir" : "Participer", systemImage: "arrow.right")
            .font(.caption.weight(.semibold))
    }

    private func dateLabel(_ contest: Contest, upcoming: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "d MMM à HH:mm"
        return (upcoming ? "Dès le " : "Jusqu’au ") + formatter.string(from: upcoming ? contest.startsAt : contest.endsAt)
    }
}
