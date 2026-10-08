import SwiftUI

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Politique de confidentialité")
                    .font(.title2.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                policySection(
                    title: "Protection de vos données personnelles",
                    body: """
                    Bus Connect traite certaines informations pour personnaliser votre expérience sur l'application (compte, favoris, notifications). En continuant à utiliser l'application, vous acceptez cette politique de confidentialité.
                    """
                )

                policySection(
                    title: "Introduction",
                    body: """
                    La présente politique décrit les pratiques de Bus Connect en matière de collecte, d'utilisation, de conservation et de protection des informations relatives aux utilisateurs.

                    Notre objectif est de garantir la transparence, le respect de la vie privée et la confidentialité des données personnelles. Cette page vous informe sur les données collectées, leur utilisation et vos droits.
                    """
                )

                policySection(
                    title: "Données collectées",
                    body: """
                    Données de compte (à la création) :
                    • Prénom et nom
                    • Adresse e-mail
                    • Date de naissance, genre, département
                    • Photo de profil (facultative)

                    Préférences :
                    • Thème clair ou sombre
                    • Notifications
                    • Réseau de bus par défaut

                    Données d'utilisation :
                    • Réseaux, lignes, arrêts et trajets favoris
                    • Historique de navigation dans l'application

                    Formulaires & support :
                    • Messages de contact et tickets support
                    • Réponses aux sondages (genre, âge, appréciation, avis)

                    Données techniques :
                    • Jeton de notification push
                    • Identifiants de session et préférences stockées sur l'appareil
                    • Modèle d'appareil et version de l'application
                    """
                )

                policySection(
                    title: "Base légale",
                    body: """
                    Le traitement repose sur votre consentement lors de la création du compte ou de l'utilisation des services. Certaines données sont nécessaires au fonctionnement de l'application et sont traitées sur la base de notre intérêt légitime à améliorer nos services.
                    """
                )

                policySection(
                    title: "Utilisation des données",
                    body: """
                    • Fournir nos services : horaires, favoris, personnalisation de l'interface
                    • Améliorer l'application : correction de bugs, nouvelles fonctionnalités
                    • Communication : réponse à vos demandes, informations importantes
                    • Statistiques anonymisées : amélioration des services de transport
                    """
                )

                policySection(
                    title: "Durée de conservation",
                    body: """
                    Vos données sont conservées pendant toute la durée d'utilisation de votre compte. Elles sont supprimées au bout de 31 jours après suppression du compte.

                    Les statistiques anonymisées peuvent être conservées indéfiniment, sans permettre de vous identifier.
                    """
                )

                policySection(
                    title: "Partage des données",
                    body: """
                    Bus Connect ne vend ni ne transmet vos données personnelles à des tiers à des fins commerciales. Aucune revente de données n'est effectuée.
                    """
                )

                policySection(
                    title: "Mesures de sécurité",
                    body: """
                    Des mesures techniques et organisationnelles sont en place : chiffrement des connexions, accès restreint aux personnes autorisées, afin de prévenir tout accès non autorisé, perte ou divulgation inappropriée.
                    """
                )

                policySection(
                    title: "Vos droits RGPD",
                    body: """
                    Conformément au RGPD, vous disposez des droits suivants :
                    • Droit d'accès à vos données
                    • Droit de rectification (depuis votre profil)
                    • Droit à l'effacement : suppression du compte depuis l'onglet Profil
                    • Droit à la portabilité (sur demande)
                    • Droit d'opposition à certains traitements

                    Pour exercer vos droits :
                    • Modifiez vos informations ou supprimez votre compte depuis l'onglet Profil
                    • Gérez le consentement RGPD depuis le menu → Mes données personnelles
                    • Modifiez les préférences publicitaires depuis le menu → Préférences publicitaires
                    • Écrivez-nous : clement@busconnect.fr
                    • Ouvrez un ticket support depuis le menu
                    """
                )

                policySection(
                    title: "Contact",
                    body: """
                    Pour toute question ou demande de suppression de données : clement@busconnect.fr
                    """
                )

                Text("Dernière mise à jour : avril 2026")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Confidentialité")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Fermer") { dismiss() }
            }
        }
    }

    private func policySection(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            Text(body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct RgpdPreferencesView: View {
    @ObservedObject private var rgpd = RgpdConsentStore.shared
    @ObservedObject private var adConsent = AdConsentManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showPrivacyPolicy = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .long
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if adConsent.canManageAdPreferences {
                    adPreferencesCard
                }

                if rgpd.isAccepted, let date = rgpd.acceptanceDate {
                    acceptedCard(date: date)
                } else if rgpd.isRefused {
                    refusedCard
                } else {
                    pendingCard
                }

                Button {
                    showPrivacyPolicy = true
                } label: {
                    Label("Lire la politique de confidentialité", systemImage: "doc.text")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                if !rgpd.isAccepted {
                    Button {
                        rgpd.accept()
                    } label: {
                        Label("Accepter la politique", systemImage: "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }

                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        rgpd.requestShowBanner()
                    }
                } label: {
                    Label("Afficher le bandeau RGPD", systemImage: "rectangle.bottomthird.inset.filled")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.bordered)

                if rgpd.isAccepted {
                    Button(role: .destructive) {
                        rgpd.revokeConsent()
                    } label: {
                        Label("Retirer mon consentement", systemImage: "xmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                } else if !rgpd.isRefused {
                    Button(role: .destructive) {
                        rgpd.refuse()
                    } label: {
                        Label("Je refuse", systemImage: "hand.raised.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Mes données")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Fermer") { dismiss() }
            }
        }
        .sheet(isPresented: $showPrivacyPolicy) {
            NavigationStack {
                PrivacyPolicyView()
            }
        }
        .task {
            await adConsent.refreshForSettings()
        }
        .alert("Préférences publicitaires", isPresented: Binding(
            get: { adConsent.presentationError != nil },
            set: { if !$0 { adConsent.clearPresentationError() } }
        )) {
            Button("OK", role: .cancel) { adConsent.clearPresentationError() }
        } message: {
            Text(adConsent.presentationError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .rgpdConsentDidChange)) { _ in
            rgpd.reloadConsentState()
        }
    }

    private var adPreferencesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Publicités", systemImage: "megaphone.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)

            Text("Modifiez vos choix concernant les annonces personnalisées (acceptation, refus ou personnalisation).")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                adConsent.presentPrivacyOptionsForm()
            } label: {
                Label("Gérer les préférences publicitaires", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("Gestion de vos données personnelles")
                    .font(.headline)
                Text("Consultez et modifiez vos préférences directement dans l'application.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func acceptedCard(date: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Consentement donné", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
            Text("Vous avez accepté notre politique de confidentialité le \(Self.dateFormatter.string(from: date)).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var refusedCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Consentement refusé", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
            Text("Certaines fonctionnalités (connexion, inscription) nécessitent l'acceptation de notre politique de confidentialité.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var pendingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Consentement en attente", systemImage: "clock.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.blue)
            Text("Vous n'avez pas encore accepté notre politique de confidentialité.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }
}
