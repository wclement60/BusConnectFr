import SwiftUI

// MARK: - Version

enum AppVersion {
    /// Version marketing lue depuis le bundle (Info.plist).
    static var marketingVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "5.11"
    }

    static var display: String {
        marketingVersion
    }

    static var copyrightYear: String {
        String(Calendar.current.component(.year, from: Date()))
    }

    static let appStoreId = "1544247813"
    static let appStoreURL = URL(string: "https://apps.apple.com/fr/app/bus-connect/id\(appStoreId)")!

    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a < b { return .orderedAscending }
            if a > b { return .orderedDescending }
        }
        return .orderedSame
    }
}

// MARK: - Blocs réutilisables

private struct LegalContentSection: View {
    let title: String
    let bodyText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            Text(bodyText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Conditions d'utilisation (EULA)

struct TermsOfUseView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Conditions d'utilisation (EULA)")
                    .font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                termsSection(
                    title: "Objet",
                    body: """
                    Les présentes conditions régissent l'utilisation de l'application mobile Bus Connect (« l'Application »), éditée par Bus Connect (SIRET 103 196 309 00019).

                    En téléchargeant, installant ou utilisant l'Application, vous acceptez sans réserve ces conditions d'utilisation.
                    """
                )

                termsSection(
                    title: "Description du service",
                    body: """
                    Bus Connect permet de consulter des horaires, itinéraires et informations de transport en temps réel à partir de données publiques.

                    CONNECT+ est une offre optionnelle payante qui débloque des fonctionnalités premium (sans publicité, mode sombre, badge profil, etc.). Les informations de transport restent indicatives et proviennent de sources tierces.
                    """
                )

                termsSection(
                    title: "Abonnement CONNECT+ (auto-renouvelable)",
                    body: """
                    • Intitulé : CONNECT+ (abonnement mensuel)
                    • Durée : 1 mois, renouvelé automatiquement
                    • Prix : 0,99 € / mois
                    • Le paiement est débité sur votre identifiant Apple lors de la confirmation d'achat
                    • L'abonnement se renouvelle automatiquement sauf résiliation au moins 24 heures avant la fin de la période en cours
                    • Le renouvellement est facturé dans les 24 heures précédant la fin de la période en cours
                    • Vous pouvez gérer ou résilier votre abonnement dans Réglages → [votre nom] → Abonnements sur votre appareil Apple
                    • Aucun remboursement n'est possible pour la période en cours après activation, conformément aux règles Apple
                    """
                )

                termsSection(
                    title: "Compte utilisateur",
                    body: """
                    Certaines fonctionnalités nécessitent la création d'un compte. Vous êtes responsable de la confidentialité de vos identifiants et de l'activité réalisée depuis votre compte.

                    Vous pouvez supprimer votre compte à tout moment depuis l'onglet Profil de l'Application.
                    """
                )

                termsSection(
                    title: "Propriété intellectuelle",
                    body: """
                    L'Application, son contenu éditorial, sa marque et son interface sont la propriété de Bus Connect ou de ses partenaires. Toute reproduction non autorisée est interdite.

                    Les données de transport proviennent de sources Open Data ; leurs conditions d'utilisation propres s'appliquent en complément.
                    """
                )

                termsSection(
                    title: "Limitation de responsabilité",
                    body: """
                    Bus Connect s'efforce de fournir des informations fiables mais ne garantit ni l'exactitude ni la disponibilité permanente des horaires, positions ou alertes.

                    En cas de perturbation sur le réseau, contactez l'opérateur de transport concerné. Bus Connect ne saurait être tenu responsable des retards, annulations ou conséquences liées à l'utilisation des informations affichées.
                    """
                )

                termsSection(
                    title: "Modifications",
                    body: """
                    Bus Connect peut modifier l'Application, les présentes conditions ou les tarifs de CONNECT+. Les changements substantiels seront portés à votre connaissance via l'Application ou le site busconnect.fr.

                    La poursuite de l'utilisation après modification vaut acceptation des nouvelles conditions.
                    """
                )

                termsSection(
                    title: "Contact",
                    body: """
                    Pour toute question relative à ces conditions : clement@busconnect.fr

                    Vous pouvez aussi ouvrir un ticket support depuis le menu de l'Application.
                    """
                )

                Text("Dernière mise à jour : juin 2026")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("EULA")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Fermer") { dismiss() }
            }
        }
    }

    private func termsSection(title: String, body: String) -> some View {
        LegalContentSection(title: title, bodyText: body)
    }
}

// MARK: - Mentions légales (contenu complet in-app)

struct LegalNoticeView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Mentions légales")
                    .font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                LegalContentSection(
                    title: "Éditeur de l'application",
                    bodyText: """
                    Nom : Bus Connect
                    SIRET : 103 196 309 00019
                    Contact : clement@busconnect.fr
                    """
                )

                LegalContentSection(
                    title: "Hébergeur",
                    bodyText: """
                    OVH (SAS OVH)
                    Siège social : 2 rue Kellermann – 59100 Roubaix – France
                    Site web : www.ovh.com
                    """
                )

                LegalContentSection(
                    title: "Délégué à la protection des données",
                    bodyText: "Pour toute question relative à vos données personnelles : clement@busconnect.fr"
                )

                LegalContentSection(
                    title: "Données Open Data & temps réel",
                    bodyText: """
                    L'application Bus Connect utilise des données de transport en temps réel, notamment via la plateforme officielle transport.data.gouv.fr.

                    Utilisation de l'Open Data
                    Les données ouvertes sont accessibles librement et gratuitement. Bus Connect facilite l'accès aux horaires, passages et disponibilités des véhicules, réutilisées conformément aux conditions d'utilisation des données ouvertes.

                    Temps réel
                    Le temps réel repose sur la mise à jour continue des positions et horaires. Les informations proviennent des opérateurs et des plateformes Open Data. Retards, annulations ou perturbations peuvent survenir indépendamment de l'application.
                    """
                )

                Link("Communes : IGN / contributeurs OpenStreetMap, via data.gouv.fr (ODbL)",
                     destination: URL(string: "https://gtfs.busconnect.fr/geography/")!)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                LegalContentSection(
                    title: "Absence de garantie & responsabilité",
                    bodyText: """
                    Les informations sont présentées à titre indicatif et proviennent de sources tierces. Bus Connect ne garantit ni la disponibilité ni l'exactitude absolue des données.

                    En cas de problème sur le réseau, contactez l'opérateur de transport concerné. Vous pouvez aussi nous écrire via les tickets support dans le menu de l'application.
                    """
                )

                Text("Dernière mise à jour : avril 2026")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Mentions légales")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Fermer") { dismiss() }
            }
        }
    }
}

// MARK: - Partenaires

private enum PreviPlusStoreLinks {
    static let playStore = URL(string: "https://play.google.com/store/apps/details?id=com.dealcover.previplus")!
    static let appStore = URL(string: "https://apps.apple.com/app/id6474153838")!
    static let facebook = URL(string: "https://www.facebook.com/ITOOISE")!
}

struct PartnersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private struct Partner: Identifiable {
        let id: Int
        let name: String
        let description: String
        let category: String
        let imageName: String?
        let website: URL?
        let playStore: URL?
        let appStore: URL?
        let facebook: URL?

        var hasLinks: Bool {
            website != nil || playStore != nil || appStore != nil || facebook != nil
        }
    }

    private let partners: [Partner] = [
        Partner(
            id: 1,
            name: "Prévi +",
            description: "Vos prévisions météo, l'expertise en plus.",
            category: "Applications",
            imageName: "partner-previ",
            website: nil,
            playStore: PreviPlusStoreLinks.playStore,
            appStore: PreviPlusStoreLinks.appStore,
            facebook: PreviPlusStoreLinks.facebook
        ),
        Partner(
            id: 2,
            name: "Nationale 2 infos",
            description: "Informations routières, prévention et actualité, au niveau national et international.",
            category: "Transport",
            imageName: "partner-nationale2",
            website: nil,
            playStore: nil,
            appStore: nil,
            facebook: nil
        ),
        Partner(
            id: 4,
            name: "Open Data Transport",
            description: "Plateforme de données ouvertes des transports en France.",
            category: "Données",
            imageName: "partner-opendata",
            website: nil,
            playStore: nil,
            appStore: nil,
            facebook: nil
        ),
        Partner(
            id: 5,
            name: "OVH",
            description: "Hébergeur cloud et services web.",
            category: "Technologie",
            imageName: "partner-ovh",
            website: nil,
            playStore: nil,
            appStore: nil,
            facebook: nil
        ),
    ]

    private var partnersByCategory: [(String, [Partner])] {
        Dictionary(grouping: partners, by: \.category)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted { $0.id < $1.id }) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(
                    "Bus Connect travaille avec des partenaires pour vous offrir les meilleures informations de transport en temps réel."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                ForEach(partnersByCategory, id: \.0) { category, items in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(category)
                            .font(.headline)

                        ForEach(items) { partner in
                            partnerCard(partner)
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Nos partenaires")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Fermer") { dismiss() }
            }
        }
    }

    private func partnerCard(_ partner: Partner) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                partnerLogo(partner)

                VStack(alignment: .leading, spacing: 4) {
                    Text(partner.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(partner.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if partner.id == 1, partner.hasLinks {
                partnerLinks(partner)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func partnerLinks(_ partner: Partner) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Télécharger l'application")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 118), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                if let url = partner.playStore {
                    partnerLinkButton(title: "Google Play", style: .googlePlay, url: url)
                }
                if let url = partner.appStore {
                    partnerLinkButton(title: "App Store", style: .appStore, url: url)
                }
                if let url = partner.facebook {
                    partnerLinkButton(title: "Facebook", style: .facebook, url: url)
                }
            }
        }
    }

    private enum PartnerLinkStyle {
        case googlePlay
        case appStore
        case facebook

        var background: Color {
            switch self {
            case .googlePlay, .appStore:
                .white
            case .facebook:
                Color(red: 24 / 255, green: 119 / 255, blue: 242 / 255) // #1877F2
            }
        }

        var foreground: Color {
            switch self {
            case .googlePlay, .appStore:
                .black
            case .facebook:
                .white
            }
        }

        var showsLightBorder: Bool {
            switch self {
            case .googlePlay, .appStore: true
            case .facebook: false
            }
        }
    }

    private func partnerLinkButton(title: String, style: PartnerLinkStyle, url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 6) {
                switch style {
                case .googlePlay:
                    Image("icon-google-play")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                case .appStore:
                    Image(systemName: "apple.logo")
                        .font(.caption.weight(.semibold))
                case .facebook:
                    Image("icon-facebook-white")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(style.foreground)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(style.background, in: Capsule())
            .overlay {
                if style.showsLightBorder {
                    Capsule()
                        .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5)
                }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func partnerLogo(_ partner: Partner) -> some View {
        if let imageName = partner.imageName {
            Image(imageName)
                .resizable()
                .scaledToFit()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

// MARK: - Informations légales abonnement (Guideline 3.1.2 Apple)

struct ConnectPlusSubscriptionLegalDisclosure: View {
    let subscriptionTitle: String
    let priceLabel: String
    var onPrivacyPolicy: () -> Void
    var onTermsOfUse: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(subscriptionTitle)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Abonnement mensuel · \(priceLabel) / mois")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text("Renouvellement automatique. Le paiement est débité sur votre identifiant Apple. Résiliable à tout moment dans Réglages → Abonnements.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    Button("Politique de confidentialité", action: onPrivacyPolicy)
                        .font(.caption2)
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Button("EULA", action: onTermsOfUse)
                        .font(.caption2)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Button("Politique de confidentialité", action: onPrivacyPolicy)
                        .font(.caption2)
                    Button("EULA", action: onTermsOfUse)
                        .font(.caption2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Réseaux sociaux Bus Connect

enum BusConnectSocialLinks {
    static let facebookWebURL = URL(string: "https://www.facebook.com/busconnectfr")!
    static let websiteURL = URL(string: "https://www.busconnect.fr")!
    static let facebookColor = Color(red: 24 / 255, green: 119 / 255, blue: 242 / 255) // #1877F2
    static let websiteColor = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255) // #06B6D4

    /// Ouvre la page Facebook dans le navigateur (ou l'app via Universal Links).
    /// Les schémas `fb://page/` / `fb://profile/` ouvrent souvent l'app sans afficher la page.
    static func openFacebook() {
        UIApplication.shared.open(facebookWebURL)
    }

    static func openWebsite() {
        UIApplication.shared.open(websiteURL)
    }
}

// MARK: - Pied de menu

struct MenuLegalFooterView: View {
    var body: some View {
        VStack(spacing: 16) {
            realtimeCertificationCard
            socialLinksBlock

            VStack(spacing: 4) {
                Text("v. \(AppVersion.display)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text("© \(AppVersion.copyrightYear) Bus Connect. Tous droits réservés.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.top, 8)
    }

    private var realtimeCertificationCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .font(.title2)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 6) {
                Text("Horaires temps réel certifiés")
                    .font(.subheadline.weight(.semibold))
                Text(
                    "Les horaires affichés proviennent des données publiques officielles des réseaux de transport, mises à jour en temps réel et certifiées par les opérateurs."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.green.opacity(0.25), lineWidth: 0.5)
        )
    }

    private var socialLinksBlock: some View {
        VStack(spacing: 12) {
            Text("Suivez Bus Connect")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 16) {
                Button {
                    BusConnectSocialLinks.openFacebook()
                } label: {
                    Image("icon-facebook-white")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 22, height: 22)
                        .frame(width: 48, height: 48)
                        .background(BusConnectSocialLinks.facebookColor, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ouvrir Facebook Bus Connect")

                Button {
                    BusConnectSocialLinks.openWebsite()
                } label: {
                    Image(systemName: "globe")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(BusConnectSocialLinks.websiteColor, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ouvrir le site busconnect.fr")
            }
        }
    }
}
