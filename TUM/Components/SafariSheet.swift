import SwiftUI
import SafariServices

/// Petit wrapper SwiftUI autour de `SFSafariViewController`.
/// Permet d'afficher une URL (page web ou PDF) directement dans l'app via une feuille.
struct SafariSheet: UIViewControllerRepresentable {
    let url: URL
    var entersReaderIfAvailable: Bool = false
    var dismissButtonStyle: SFSafariViewController.DismissButtonStyle = .close

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = entersReaderIfAvailable

        let controller = SFSafariViewController(url: url, configuration: config)
        controller.dismissButtonStyle = dismissButtonStyle
        controller.preferredControlTintColor = UIColor.systemBlue
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

/// Item identifiable pour piloter `.sheet(item:)` avec une URL.
struct SafariURL: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var title: String? = nil
}
