import SwiftUI

struct AuthView: View {
    var opensRegister: Bool = false

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var rgpd = RgpdConsentStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var isPasswordVisible = false
    @State private var localError: String?
    @State private var isBiometricSigningIn = false
    @State private var useAnotherAccount = false
    @State private var showForgotPassword = false
    @State private var showRegister = false
    @FocusState private var focused: Field?

    enum Field { case email, password }

    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentCyan, accentPink],
        startPoint: .leading,
        endPoint: .trailing
    )

    private var rememberedAccount: RememberedAccount? {
        RememberedAccountStore.account
    }

    private var showsCompactLogin: Bool {
        rememberedAccount != nil && !useAnotherAccount
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            if showsCompactLogin, let account = rememberedAccount {
                rememberedHeader(account)
            } else {
                header
            }
            Spacer().frame(height: showsCompactLogin ? 32 : 48)
            form
            Spacer()
            footer
        }
        .padding(.horizontal, 28)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Connexion")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: auth.isAuthenticated) { newValue in
            if newValue {
                NotificationRouter.shared.selectedTab = 0
                dismiss()
            }
        }
        .onChange(of: auth.error) { error in
            if let error, !error.isEmpty {
                localError = error
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .rgpdConsentDidChange)) { _ in
            rgpd.reloadConsentState()
        }
        .onAppear {
            applyPrefill()
            if opensRegister {
                showRegister = true
            }
        }
        .navigationDestination(isPresented: $showForgotPassword) {
            ForgotPasswordView(prefilledEmail: emailForPasswordReset)
        }
        .navigationDestination(isPresented: $showRegister) {
            RegisterView()
        }
        .authErrorToast(message: authErrorBinding)
    }

    private var authErrorBinding: Binding<String?> {
        Binding(
            get: { localError ?? auth.error },
            set: { newValue in
                localError = newValue
                auth.error = newValue
            }
        )
    }

    private var header: some View {
        VStack(spacing: 16) {
            Image("busconnect-logo")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 160)
            Text("Connectez-vous pour accéder\nà tous les services")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func rememberedHeader(_ account: RememberedAccount) -> some View {
        VStack(spacing: 14) {
            rememberedAvatar(account)
            VStack(spacing: 4) {
                Text(account.displayName)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(account.email)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Text("Entrez votre mot de passe ou utilisez \(BiometricAuthService.biometryLabel)")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
    }

    @ViewBuilder
    private func rememberedAvatar(_ account: RememberedAccount) -> some View {
        if let image = RememberedAccountStore.avatarImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 88, height: 88)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color(.separator).opacity(0.25), lineWidth: 1))
        } else {
            Circle()
                .fill(Self.brandGradient)
                .frame(width: 88, height: 88)
                .overlay {
                    Text(account.initials)
                        .font(.title.weight(.semibold))
                        .foregroundStyle(.white)
                }
        }
    }

    private var form: some View {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                if !showsCompactLogin {
                    HStack {
                        Image(systemName: "envelope.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        TextField("Adresse email", text: $email)
                            .keyboardType(.emailAddress)
                            .autocapitalization(.none)
                            .autocorrectionDisabled()
                            .focused($focused, equals: .email)
                            .submitLabel(.next)
                            .onSubmit { focused = .password }
                    }
                    .padding(14)
                    .background(.background, in: RoundedRectangle(cornerRadius: 12))
                }

                HStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    Group {
                        if isPasswordVisible {
                            TextField("Mot de passe", text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("Mot de passe", text: $password)
                        }
                    }
                    .textContentType(.password)
                    .focused($focused, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { Task { await signIn() } }

                    Button {
                        isPasswordVisible.toggle()
                    } label: {
                        Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isPasswordVisible ? "Masquer le mot de passe" : "Afficher le mot de passe")
                }
                .padding(14)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))

                Button {
                    showForgotPassword = true
                } label: {
                    Text("Mot de passe oublié ?")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Self.accentCyan)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if !rgpd.isAccepted {
                RgpdRequiredAlert {
                    rgpd.requestShowBanner()
                }
            }

            if canShowBiometricSignIn {
                Button {
                    Task { await signInWithBiometrics() }
                } label: {
                    HStack(spacing: 10) {
                        if isBiometricSigningIn {
                            ProgressView()
                        } else {
                            Image(systemName: BiometricAuthService.biometrySymbol)
                                .font(.title3)
                        }
                        Text("Se connecter avec \(BiometricAuthService.biometryLabel)")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .foregroundStyle(.primary)
                    .background(
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 1)
                    )
                }
                .disabled(auth.isLoading || isBiometricSigningIn || !rgpd.isAccepted)
                .opacity(!rgpd.isAccepted ? 0.6 : 1)
            }

            Button {
                Task { await signIn() }
            } label: {
                Group {
                    if auth.isLoading {
                        ProgressView().tint(.white)
                    } else {
                        Text("Se connecter")
                            .font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .foregroundStyle(.white)
                .background(Self.brandGradient, in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(!canSubmitSignIn || auth.isLoading || !rgpd.isAccepted)
            .opacity(!canSubmitSignIn || !rgpd.isAccepted ? 0.6 : 1)

            if showsCompactLogin {
                Button {
                    useAnotherAccount = true
                    password = ""
                    isPasswordVisible = false
                    email = ""
                    localError = nil
                    auth.error = nil
                } label: {
                    Text("Utiliser un autre compte")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            if !showsCompactLogin {
                HStack {
                    Rectangle().fill(Color(.separator).opacity(0.35)).frame(height: 1)
                    Text("ou")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Rectangle().fill(Color(.separator).opacity(0.35)).frame(height: 1)
                }

                Button {
                    showRegister = true
                } label: {
                    Text("Pas encore de compte ? S'inscrire")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .foregroundStyle(.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 1)
                        )
                }
            }
        }
    }

    private var footer: some View {
        Text("Bus Connect v\(AppVersion.display)")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .padding(.bottom, 8)
    }

    private var canShowBiometricSignIn: Bool {
        BiometricAuthService.isAvailable && BiometricAuthService.hasSavedLoginCredentials
    }

    private var canSubmitSignIn: Bool {
        if showsCompactLogin {
            return !password.isEmpty
        }
        return !email.isEmpty && !password.isEmpty
    }

    private var emailForPasswordReset: String {
        if showsCompactLogin, let account = rememberedAccount {
            return account.email
        }
        return email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func applyPrefill() {
        if showsCompactLogin, let account = rememberedAccount {
            email = account.email
        } else if email.isEmpty, let savedEmail = BiometricAuthService.lastLoginEmail {
            email = savedEmail
        } else if email.isEmpty, let savedEmail = rememberedAccount?.email {
            email = savedEmail
        }

        if showsCompactLogin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                focused = .password
            }
        }
    }

    private func signInWithBiometrics() async {
        guard canShowBiometricSignIn, rgpd.isAccepted else { return }

        focused = nil
        localError = nil
        auth.error = nil
        isBiometricSigningIn = true

        let reason = "Se connecter à Bus Connect"
        guard let credentials = await BiometricAuthService.loadLoginCredentials(reason: reason) else {
            isBiometricSigningIn = false
            return
        }

        email = credentials.email
        await auth.signIn(email: credentials.email, password: credentials.password)
        isBiometricSigningIn = false

        if auth.isAuthenticated {
            BiometricAuthService.saveLoginCredentials(
                email: credentials.email,
                password: credentials.password
            )
        } else {
            localError = auth.error ?? "Connexion impossible. Réessayez avec votre mot de passe."
        }
    }

    private func signIn() async {
        focused = nil
        localError = nil
        auth.error = nil

        guard rgpd.isAccepted else {
            localError = "Vous devez accepter notre politique de confidentialité pour vous connecter."
            rgpd.requestShowBanner()
            return
        }

        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        await auth.signIn(email: trimmedEmail, password: password)

        if auth.isAuthenticated {
            BiometricAuthService.saveLoginCredentials(email: trimmedEmail, password: password)
        }
    }
}

// MARK: - Mot de passe oublié

struct ForgotPasswordView: View {
    var prefilledEmail: String = ""

    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .email
    @State private var email = ""
    @State private var code = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isLoading = false
    @State private var localError: String?
    @State private var resendCooldown = 0
    @FocusState private var focused: Field?

    private enum Step {
        case email
        case code
        case newPassword
        case success
    }

    private enum Field {
        case email, code, newPassword, confirmPassword
    }

    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentCyan, accentPink],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                stepContent
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Mot de passe oublié")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if email.isEmpty, !prefilledEmail.isEmpty {
                email = prefilledEmail
            }
        }
        .authErrorToast(message: $localError)
    }

    @ViewBuilder
    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: step == .success ? "checkmark.circle.fill" : "lock.rotation")
                .font(.system(size: 44))
                .foregroundStyle(Self.brandGradient)
            Text(headerTitle)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(headerSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    private var headerTitle: String {
        switch step {
        case .email: return "Réinitialiser votre mot de passe"
        case .code: return "Entrez le code reçu"
        case .newPassword: return "Nouveau mot de passe"
        case .success: return "Mot de passe modifié"
        }
    }

    private var headerSubtitle: String {
        switch step {
        case .email:
            return "Nous vous enverrons un code à 6 chiffres par email si un compte existe avec cette adresse."
        case .code:
            return "Un code a été envoyé à \(trimmedEmail). Il expire après quelques minutes."
        case .newPassword:
            return "Choisissez un nouveau mot de passe sécurisé."
        case .success:
            return "Vous pouvez maintenant vous connecter avec votre nouveau mot de passe."
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .email:
            emailStep
        case .code:
            codeStep
        case .newPassword:
            newPasswordStep
        case .success:
            successStep
        }
    }

    private var emailStep: some View {
        VStack(spacing: 16) {
            inputRow(icon: "envelope.fill") {
                TextField("Adresse email", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.emailAddress)
                    .focused($focused, equals: .email)
                    .submitLabel(.send)
                    .onSubmit { Task { await sendCode() } }
            }

            primaryButton(title: "Envoyer le code", enabled: !trimmedEmail.isEmpty) {
                Task { await sendCode() }
            }
        }
        .onAppear { focused = .email }
    }

    private var codeStep: some View {
        VStack(spacing: 16) {
            inputRow(icon: "number") {
                TextField("Code à 6 chiffres", text: $code)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .focused($focused, equals: .code)
                    .onChange(of: code) { newValue in
                        let filtered = newValue.filter(\.isNumber)
                        code = String(filtered.prefix(6))
                    }
            }

            primaryButton(title: "Vérifier le code", enabled: code.count == 6) {
                Task { await verifyCode() }
            }

            Button {
                Task { await sendCode() }
            } label: {
                if resendCooldown > 0 {
                    Text("Renvoyer le code (\(resendCooldown)s)")
                } else {
                    Text("Renvoyer le code")
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(resendCooldown > 0 ? .tertiary : .secondary)
            .disabled(isLoading || resendCooldown > 0)
        }
        .onAppear { focused = .code }
    }

    private var newPasswordStep: some View {
        VStack(spacing: 16) {
            inputRow(icon: "lock.fill") {
                SecureField("Nouveau mot de passe", text: $newPassword)
                    .textContentType(.newPassword)
                    .focused($focused, equals: .newPassword)
                    .submitLabel(.next)
                    .onSubmit { focused = .confirmPassword }
            }

            Text("Au moins 6 caractères")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)

            inputRow(icon: "lock.fill") {
                SecureField("Confirmer le mot de passe", text: $confirmPassword)
                    .textContentType(.newPassword)
                    .focused($focused, equals: .confirmPassword)
                    .submitLabel(.done)
                    .onSubmit { Task { await updatePassword() } }
            }

            primaryButton(
                title: "Enregistrer",
                enabled: !newPassword.isEmpty && !confirmPassword.isEmpty
            ) {
                Task { await updatePassword() }
            }
        }
        .onAppear { focused = .newPassword }
    }

    private var successStep: some View {
        primaryButton(title: "Retour à la connexion", enabled: true) {
            dismiss()
        }
    }

    private func inputRow<Content: View>(icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            content()
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
    }

    private func primaryButton(title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView().tint(.white)
                } else {
                    Text(title)
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .foregroundStyle(.white)
            .background(Self.brandGradient, in: RoundedRectangle(cornerRadius: 14))
        }
        .disabled(!enabled || isLoading)
        .opacity(!enabled || isLoading ? 0.6 : 1)
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sendCode() async {
        focused = nil
        localError = nil
        guard !trimmedEmail.isEmpty else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            try await SupabaseService.shared.requestPasswordReset(email: trimmedEmail)
            step = .code
            startResendCooldown()
        } catch {
            localError = error.localizedDescription
        }
    }

    private func verifyCode() async {
        focused = nil
        localError = nil
        guard code.count == 6 else { return }

        isLoading = true
        defer { isLoading = false }

        do {
            try await SupabaseService.shared.verifyPasswordResetCode(email: trimmedEmail, code: code)
            step = .newPassword
        } catch {
            localError = error.localizedDescription
        }
    }

    private func updatePassword() async {
        focused = nil
        localError = nil

        guard newPassword == confirmPassword else {
            localError = "Les mots de passe ne correspondent pas."
            return
        }
        guard newPassword.count >= 6 else {
            localError = "Le mot de passe doit contenir au moins 6 caractères."
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            try await SupabaseService.shared.updatePassword(newPassword)
            await SupabaseService.shared.signOut()
            BiometricAuthService.clearLoginCredentials()
            step = .success
        } catch {
            localError = error.localizedDescription
        }
    }

    private func startResendCooldown() {
        resendCooldown = 60
        Task {
            while resendCooldown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                resendCooldown -= 1
            }
        }
    }
}
