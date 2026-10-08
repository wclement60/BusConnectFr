import SwiftUI
import PhotosUI
import UIKit

/// Avatar avec cadre gris fin et badge appareil photo — ouvre la photothèque pour changer la photo.
struct EditableProfileAvatar: View {
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentCyan, accentPink],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    let size: CGFloat
    var onConnectPlusBadgeTap: (() -> Void)? = nil

    @State private var pickerItem: PhotosPickerItem?
    @State private var isUploading = false

    private var badgeSize: CGFloat { max(28, size * 0.36) }

    private var isConnectPlusMember: Bool {
        connectPlus.hasConnectPlusAccess
    }

    var body: some View {
        PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
            avatarPickerContent
        }
        .buttonStyle(.plain)
        .disabled(isUploading)
        .overlay(alignment: .topTrailing) {
            if isConnectPlusMember {
                Button {
                    onConnectPlusBadgeTap?()
                } label: {
                    connectPlusBadge
                }
                .buttonStyle(.plain)
                .offset(x: 3, y: -3)
            }
        }
        .frame(width: size + 10, height: size + 10)
        .accessibilityLabel("Modifier la photo de profil")
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task { await upload(from: item) }
        }
    }

    private var avatarPickerContent: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                avatarImage
                    .frame(width: size, height: size)
                    .clipShape(Circle())

                if isUploading {
                    Circle()
                        .fill(.black.opacity(0.4))
                    ProgressView()
                        .tint(.white)
                }
            }
            .overlay(
                Circle()
                    .strokeBorder(Color.black, lineWidth: 2)
            )

            cameraBadge
                .offset(x: 3, y: 3)
        }
        .frame(width: size + 10, height: size + 10)
    }

    @ViewBuilder
    private var avatarImage: some View {
        if let img = auth.cachedAvatar {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
        } else if let remembered = rememberedAvatarImage {
            Image(uiImage: remembered)
                .resizable()
                .scaledToFill()
        } else {
            Circle()
                .fill(Self.brandGradient)
                .overlay(
                    Text(displayInitials)
                        .font(.system(size: size * 0.32, weight: .bold))
                        .foregroundStyle(.white)
                )
        }
    }

    private var rememberedAvatarImage: UIImage? {
        guard let user = auth.currentUser,
              let remembered = RememberedAccountStore.account,
              emailsMatch(user.email, remembered.email) else { return nil }
        return RememberedAccountStore.avatarImage
    }

    private var displayInitials: String {
        if let initials = auth.profile?.initials, !initials.isEmpty {
            return initials
        }
        if let user = auth.currentUser,
           let remembered = RememberedAccountStore.account,
           emailsMatch(user.email, remembered.email),
           !remembered.initials.isEmpty {
            return remembered.initials
        }
        return "?"
    }

    private func emailsMatch(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var connectPlusBadge: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.orange, Color(red: 1, green: 0.55, blue: 0)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: badgeSize, height: badgeSize)
                .overlay(
                    Circle()
                        .strokeBorder(.white, lineWidth: 2)
                )

            Text("+")
                .font(.system(size: badgeSize * 0.52, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .shadow(color: Color.orange.opacity(0.4), radius: 4, y: 2)
        .accessibilityLabel("Membre CONNECT+")
        .accessibilityHint("Affiche les membres qui soutiennent le projet")
    }

    private var cameraBadge: some View {
        ZStack {
            Circle()
                .fill(Color.white)
                .frame(width: badgeSize, height: badgeSize)
                .overlay(
                    Circle()
                        .strokeBorder(Color.black, lineWidth: 2)
                )

            Image(systemName: "camera.fill")
                .font(.system(size: badgeSize * 0.38, weight: .medium))
                .foregroundStyle(.black)
        }
        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
    }

    private func upload(from item: PhotosPickerItem) async {
        isUploading = true
        defer {
            isUploading = false
            pickerItem = nil
        }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                auth.error = "Impossible de lire la photo sélectionnée."
                return
            }
            let uploadData: Data
            let mimeType: String
            if let uiImage = UIImage(data: data), let jpeg = uiImage.jpegData(compressionQuality: 0.85) {
                uploadData = jpeg
                mimeType = "image/jpeg"
            } else {
                uploadData = data
                mimeType = "image/jpeg"
            }
            try await auth.updateAvatar(imageData: uploadData, mimeType: mimeType)
        } catch {
            auth.error = error.localizedDescription
        }
    }
}
