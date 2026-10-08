import SwiftUI
import UIKit
import UserNotifications

// MARK: - Notification Inbox View

struct NotificationInboxView: View {
    @ObservedObject private var store = InAppNotificationStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.notifications.isEmpty {
                    emptyState
                } else {
                    notificationList
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
                if !store.notifications.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                store.markAllRead()
                            } label: {
                                Label("Tout marquer comme lu", systemImage: "checkmark.circle")
                            }
                            Button(role: .destructive) {
                                store.deleteAll()
                            } label: {
                                Label("Supprimer tout", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
        }
        .onDisappear {
            store.markAllRead() // → didSet → badge icône mis à jour automatiquement
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            guard let userId = AuthStore.shared.currentUser?.id else { return }
            Task {
                try? await SupabaseService.shared.markAllNotificationsRead(userId: userId)
                try? await SupabaseService.shared.resetUserBadge(userId: userId)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - List

    private var notificationList: some View {
        List {
            ForEach(store.notifications) { notif in
                NotificationRow(notif: notif)
                    .listRowBackground(
                        notif.isRead
                            ? Color(.secondarySystemGroupedBackground)
                            : Color.blue.opacity(0.07)
                    )
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
            .onDelete { offsets in
                offsets.forEach { store.delete(store.notifications[$0].id) }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "bell.slash")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Aucune notification")
                .font(.headline)
            Text("Vous recevrez ici les alertes\nsur vos réseaux et lignes favorites.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row

private struct NotificationRow: View {
    let notif: InAppNotification
    @State private var isExpanded = false

    var body: some View {
        Button {
            if !notif.isRead { InAppNotificationStore.shared.markRead(notif.id) }
            withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
        } label: {
            HStack(alignment: .top, spacing: 14) {
                // Icône selon le type
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(notifIconColor(notif.type).opacity(0.12))
                        .frame(width: 42, height: 42)
                    Image(systemName: notifIconName(notif.type))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(notifIconColor(notif.type))
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        Text(notif.title)
                            .font(.subheadline.weight(notif.isRead ? .regular : .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(isExpanded ? nil : 1)
                            .multilineTextAlignment(.leading)

                        Spacer()

                        HStack(spacing: 6) {
                            if !notif.isRead {
                                Circle()
                                    .fill(.blue)
                                    .frame(width: 8, height: 8)
                            }
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        }
                    }

                    Text(notif.body)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .multilineTextAlignment(.leading)

                    RelativeTimeLabel(date: notif.receivedAt)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isExpanded ? "Réduire la notification" : "Afficher le détail")
    }

    private func notifIconName(_ type: String?) -> String {
        switch type {
        case "ticket_reply":     return "bubble.left.and.bubble.right.fill"
        case "ticket_resolved":  return "checkmark.seal.fill"
        case "ticket_closed":    return "checkmark.seal.fill"
        case "ticket_admin_new", "ticket_admin_reply", "trip_delay":
            return "exclamationmark.triangle.fill"
        case "bus_approaching", "trip_live_started":  return "bus.doubledecker.fill"
        case "trip_cancellation": return "xmark.circle.fill"
        case "network_banner_alert": return "speaker.wave.2.fill"
        case "line_disruption":  return "exclamationmark.triangle.fill"
        default:                 return "bell.fill"
        }
    }

    private func notifIconColor(_ type: String?) -> Color {
        switch type {
        case "ticket_reply":     return .purple
        case "ticket_resolved":  return .green
        case "ticket_closed":    return .green
        case "ticket_admin_new", "ticket_admin_reply", "trip_delay": return .orange
        case "bus_approaching", "trip_live_started":  return .green
        case "trip_cancellation": return .red
        case "network_banner_alert": return .orange
        case "line_disruption":  return .red
        default:                 return .secondary
        }
    }
}

// MARK: - Push detail modal (tap notification iOS)

struct PushNotificationDetailSheet: View {
    let detail: PushNotificationDetail
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText: String
    @State private var isLoadingFull = false

    init(detail: PushNotificationDetail) {
        self.detail = detail
        _bodyText = State(initialValue: detail.body)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(iconColor.opacity(0.12))
                                .frame(width: 48, height: 48)
                            Image(systemName: iconName)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(iconColor)
                        }

                        Text(detail.title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text(bodyText)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if detail.type == "bus_approaching" || detail.type == "trip_live_started" {
                        Button {
                            NotificationRouter.shared.selectedTab = 1
                            dismiss()
                        } label: {
                            Label("Ouvrir Mes trajets", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    if isLoadingFull {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(20)
            }
            .navigationTitle("Notification")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                }
            }
            .task { await loadFullBodyIfNeeded() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func loadFullBodyIfNeeded() async {
        // 1) Inbox locale
        if let local = InAppNotificationStore.shared.bestBody(matchingTitle: detail.title),
           local.count > bodyText.count {
            bodyText = local
        }

        // 2) Supabase (texte inbox complet, même si push était tronquée)
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        let ext: String? = {
            if let source = detail.source, let id = detail.disruptionId {
                return "\(source):\(id)"
            }
            if let id = detail.disruptionId { return id }
            return nil
        }()

        isLoadingFull = true
        defer { isLoadingFull = false }
        do {
            if let full = try await SupabaseService.shared.fetchNotificationBody(
                userId: userId,
                externalDisruptionId: ext,
                title: detail.title
            ), full.count > bodyText.count {
                bodyText = full
                // Mets aussi à jour l'inbox locale
                InAppNotificationStore.shared.add(
                    title: detail.title,
                    body: full,
                    type: detail.type,
                    networkId: detail.networkId
                )
            }
        } catch {
            print("⚠️ loadFullBodyIfNeeded: \(error)")
        }
    }

    private var iconName: String {
        switch detail.type {
        case "ticket_reply": return "bubble.left.and.bubble.right.fill"
        case "bus_approaching", "trip_live_started": return "bus.doubledecker.fill"
        case "trip_cancellation": return "xmark.circle.fill"
        case "network_banner_alert": return "speaker.wave.2.fill"
        case "line_disruption", "trip_delay": return "exclamationmark.triangle.fill"
        default: return "bell.fill"
        }
    }

    private var iconColor: Color {
        switch detail.type {
        case "bus_approaching", "trip_live_started": return .green
        case "trip_cancellation", "line_disruption": return .red
        case "network_banner_alert", "trip_delay": return .orange
        default: return .secondary
        }
    }
}

// MARK: - Bell Button

struct NotificationBellButton: View {
    @ObservedObject private var store = InAppNotificationStore.shared
    @State private var showInbox = false

    var body: some View {
        Button {
            showInbox = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "bell.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(store.unreadCount > 0 ? .red : .primary)
                    .frame(width: 44, height: 44)

                if store.unreadCount > 0 {
                    Text(store.unreadCount > 9 ? "9+" : "\(store.unreadCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.red, in: Capsule())
                        .padding(.top, 5)
                        .padding(.trailing, 4)
                }
            }
        }
        .sheet(isPresented: $showInbox) {
            NotificationInboxView()
        }
    }
}

// MARK: - Relative time label (auto-rafraîchi)

private struct RelativeTimeLabel: View {
    let date: Date
    @State private var label: String = ""

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()

    var body: some View {
        Text(label)
            .font(.caption2)
            .foregroundStyle(Color(.tertiaryLabel))
            .onAppear { refresh() }
            // Rafraîchit toutes les 30 secondes tant que la vue est visible
            .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { _ in
                refresh()
            }
    }

    private func refresh() {
        let diff = Date().timeIntervalSince(date)
        if diff < 60 {
            label = "À l'instant"
        } else if diff < 3600 {
            label = "Il y a \(Int(diff / 60)) min"
        } else if diff < 86400 {
            label = "Il y a \(Int(diff / 3600)) h"
        } else {
            label = Self.dateFormatter.string(from: date)
        }
    }
}
