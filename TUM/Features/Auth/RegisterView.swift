import SwiftUI

struct RegisterView: View {
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var rgpd = RgpdConsentStore.shared
    @Environment(\.dismiss) private var dismiss

    private enum Step: Int, CaseIterable {
        case identity
        case credentials
        case profile
        case success
    }

    @State private var step: Step = .identity
    @State private var firstName = ""
    @State private var lastName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var birthDay = 1
    @State private var birthMonth = 1
    @State private var birthYear = Calendar.current.component(.year, from: Date()) - 18
    @State private var gender = ""
    @State private var departementCode = ""
    @State private var isPasswordVisible = false
    @State private var isConfirmPasswordVisible = false
    @State private var localError: String?
    @FocusState private var focusedField: Field?

    private enum Field {
        case firstName, lastName, email, password, confirmPassword
    }

    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentCyan, accentPink],
        startPoint: .leading,
        endPoint: .trailing
    )

    private var birthYears: [Int] {
        let current = Calendar.current.component(.year, from: Date())
        return Array((current - 99)...current).reversed()
    }

    private var daysInSelectedMonth: Int {
        guard birthMonth > 0, birthYear > 0 else { return 31 }
        var components = DateComponents(year: birthYear, month: birthMonth)
        let calendar = Calendar.current
        guard let date = calendar.date(from: components),
              let range = calendar.range(of: .day, in: .month, for: date) else { return 31 }
        return range.count
    }

    private var stepMeta: (icon: String, title: String, subtitle: String) {
        switch step {
        case .identity:
            return ("person.badge.plus", "Qui êtes-vous ?", "Commençons par votre identité.")
        case .credentials:
            return ("envelope", "Vos identifiants", "Créez votre email et votre mot de passe.")
        case .profile:
            return ("person.text.rectangle", "Votre profil", "Quelques informations pour personnaliser votre expérience.")
        case .success:
            return ("checkmark.circle.fill", "Compte créé", "Votre compte a été créé avec succès.")
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                heroIcon
                    .padding(.top, 8)
                    .padding(.bottom, 20)

                stepDots
                    .padding(.bottom, 24)

                Text(stepMeta.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)

                Text(stepMeta.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
                    .fixedSize(horizontal: false, vertical: true)

                if step == .success {
                    successBanner("Compte créé avec succès")
                        .padding(.top, 20)
                }

                VStack(spacing: 12) {
                    stepContent
                }
                .padding(.top, 24)

                if step == .identity {
                    Button {
                        dismiss()
                    } label: {
                        HStack(spacing: 0) {
                            Text("Déjà un compte ? ")
                                .foregroundStyle(.secondary)
                            Text("Se connecter")
                                .fontWeight(.semibold)
                                .foregroundStyle(Self.accentCyan)
                        }
                        .font(.subheadline)
                    }
                    .padding(.top, 16)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 40)
            .animation(.easeInOut(duration: 0.22), value: step)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Créer un compte")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(step != .identity)
        .toolbar {
            if step != .identity && step != .success {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                    }
                }
            }
        }
        .interactiveDismissDisabled(step != .identity && step != .success)
        .onChange(of: auth.isAuthenticated) { isAuth in
            if isAuth, step == .success {
                NotificationRouter.shared.selectedTab = 0
            }
        }
        .onChange(of: birthMonth) { _ in clampBirthDay() }
        .onChange(of: birthYear) { _ in clampBirthDay() }
        .onReceive(NotificationCenter.default.publisher(for: .rgpdConsentDidChange)) { _ in
            rgpd.reloadConsentState()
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

    private var heroIcon: some View {
        ZStack {
            Circle()
                .fill(Color(.secondarySystemGroupedBackground))
                .frame(width: 64, height: 64)
            Image(systemName: stepMeta.icon)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(step == .success ? Color.green : Self.accentCyan)
                .symbolRenderingMode(.hierarchical)
        }
        .id(step)
        .transition(.opacity.combined(with: .scale(scale: 0.92)))
    }

    private var stepDots: some View {
        HStack(spacing: 8) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                Circle()
                    .fill(item.rawValue <= step.rawValue ? Self.accentCyan : Color(.separator))
                    .frame(width: 8, height: 8)
            }
        }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .identity:
            identityStep
        case .credentials:
            credentialsStep
        case .profile:
            profileStep
        case .success:
            primaryButton(title: "Commencer", enabled: true) {
                NotificationRouter.shared.selectedTab = 0
                dismiss()
            }
        }
    }

    private var identityStep: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                inputRow(icon: "person") {
                    TextField("Prénom", text: $firstName)
                        .textContentType(.givenName)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .firstName)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .lastName }
                }

                inputRow(icon: "person") {
                    TextField("Nom", text: $lastName)
                        .textContentType(.familyName)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .lastName)
                        .submitLabel(.continue)
                        .onSubmit { continueFromIdentity() }
                }
            }

            primaryButton(
                title: "Continuer",
                enabled: !firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !lastName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ) {
                continueFromIdentity()
            }
        }
        .onAppear { focusedField = .firstName }
    }

    private var credentialsStep: some View {
        VStack(spacing: 12) {
            inputRow(icon: "envelope.fill") {
                TextField("Adresse email", text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.emailAddress)
                    .focused($focusedField, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .password }
            }

            inputRow(icon: "lock.fill") {
                Group {
                    if isPasswordVisible {
                        TextField("Mot de passe", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("Mot de passe", text: $password)
                    }
                }
                .textContentType(.newPassword)
                .focused($focusedField, equals: .password)
                .submitLabel(.next)
                .onSubmit { focusedField = .confirmPassword }

                passwordVisibilityButton(isVisible: $isPasswordVisible)
            }

            Text("Au moins 6 caractères")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .padding(.top, -4)

            inputRow(icon: "lock.fill") {
                Group {
                    if isConfirmPasswordVisible {
                        TextField("Confirmer le mot de passe", text: $confirmPassword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField("Confirmer le mot de passe", text: $confirmPassword)
                    }
                }
                .textContentType(.newPassword)
                .focused($focusedField, equals: .confirmPassword)
                .submitLabel(.continue)
                .onSubmit { continueFromCredentials() }

                passwordVisibilityButton(isVisible: $isConfirmPasswordVisible)
            }

            primaryButton(
                title: "Continuer",
                enabled: !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !password.isEmpty
                    && !confirmPassword.isEmpty
            ) {
                continueFromCredentials()
            }
        }
        .onAppear { focusedField = .email }
    }

    private var profileStep: some View {
        VStack(spacing: 12) {
            birthDateWheelPicker

            fieldBlock(title: "Genre") {
                Picker("Genre", selection: $gender) {
                    Text("Sélectionnez").tag("")
                    Text("Homme").tag("male")
                    Text("Femme").tag("female")
                    Text("Autre").tag("other")
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            fieldBlock(title: "Département") {
                Picker("Département", selection: $departementCode) {
                    Text("Sélectionnez").tag("")
                    ForEach(FrenchDepartments.all) { dep in
                        Text(dep.label).tag(dep.code)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !rgpd.isAccepted {
                RgpdRequiredAlert {
                    rgpd.requestShowBanner()
                }
            }

            primaryButton(
                title: "S'inscrire",
                enabled: !gender.isEmpty && !departementCode.isEmpty && rgpd.isAccepted
            ) {
                Task { await submit() }
            }
        }
    }

    private var birthDateWheelPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Date de naissance")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    wheelColumn(title: "Jour") {
                        Picker("Jour", selection: $birthDay) {
                            ForEach(1...daysInSelectedMonth, id: \.self) { day in
                                Text("\(day)").tag(day)
                            }
                        }
                    }

                    wheelColumn(title: "Mois") {
                        Picker("Mois", selection: $birthMonth) {
                            ForEach(1...12, id: \.self) { month in
                                Text(frenchMonthName(month)).tag(month)
                            }
                        }
                    }

                    wheelColumn(title: "Année") {
                        Picker("Année", selection: $birthYear) {
                            ForEach(birthYears, id: \.self) { year in
                                Text(String(year)).tag(year)
                            }
                        }
                    }
                }
                .frame(height: 148)
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .clipped()
        }
    }

    private func wheelColumn<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 4)

            content()
                .pickerStyle(.wheel)
                .frame(maxWidth: .infinity)
                .labelsHidden()
        }
    }

    private func inputRow<Content: View>(icon: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            content()
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func passwordVisibilityButton(isVisible: Binding<Bool>) -> some View {
        Button {
            isVisible.wrappedValue.toggle()
        } label: {
            Image(systemName: isVisible.wrappedValue ? "eye.slash" : "eye")
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isVisible.wrappedValue ? "Masquer le mot de passe" : "Afficher le mot de passe")
    }

    private func fieldBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func primaryButton(title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if auth.isLoading {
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
        .disabled(!enabled || auth.isLoading)
        .opacity(!enabled || auth.isLoading ? 0.55 : 1)
        .padding(.top, 8)
    }

    private func successBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.green)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.green.opacity(0.25), lineWidth: 0.5)
                )
        )
    }

    private func goBack() {
        localError = nil
        auth.error = nil
        focusedField = nil
        withAnimation(.easeInOut(duration: 0.22)) {
            switch step {
            case .credentials:
                step = .identity
            case .profile:
                step = .credentials
            case .identity, .success:
                break
            }
        }
    }

    private func continueFromIdentity() {
        focusedField = nil
        localError = nil
        auth.error = nil

        let trimmedFirst = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLast = lastName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedFirst.isEmpty, !trimmedLast.isEmpty else {
            localError = "Veuillez renseigner votre prénom et votre nom."
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            step = .credentials
        }
    }

    private func continueFromCredentials() {
        focusedField = nil
        localError = nil
        auth.error = nil

        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedEmail.isEmpty else {
            localError = "Veuillez saisir votre adresse email."
            return
        }

        guard isValidEmail(trimmedEmail) else {
            localError = "Adresse email invalide."
            return
        }

        guard !password.isEmpty, !confirmPassword.isEmpty else {
            localError = "Veuillez renseigner et confirmer votre mot de passe."
            return
        }

        guard password == confirmPassword else {
            localError = "Les mots de passe ne correspondent pas."
            return
        }

        guard password.count >= 6 else {
            localError = "Le mot de passe doit contenir au moins 6 caractères."
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            step = .profile
        }
    }

    private func submit() async {
        focusedField = nil
        localError = nil
        auth.error = nil

        guard rgpd.isAccepted else {
            localError = "Vous devez accepter notre politique de confidentialité pour créer un compte."
            rgpd.requestShowBanner()
            return
        }

        guard !gender.isEmpty, !departementCode.isEmpty else {
            localError = "Veuillez renseigner votre genre et votre département."
            return
        }

        guard let birthDate = composedBirthDate else {
            localError = "Date de naissance invalide."
            return
        }

        guard age(from: birthDate) >= 13 else {
            localError = "Vous devez avoir au moins 13 ans."
            return
        }

        let trimmedFirst = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLast = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let birthDateString = String(format: "%04d-%02d-%02d", birthYear, birthMonth, birthDay)

        let profile = SupabaseService.SignUpProfileData(
            firstName: trimmedFirst,
            lastName: trimmedLast,
            birthDate: birthDateString,
            gender: gender,
            departement: departementCode
        )

        await auth.signUp(email: trimmedEmail, password: password, profile: profile)

        guard auth.isAuthenticated else { return }

        withAnimation(.easeInOut(duration: 0.22)) {
            step = .success
        }

        try? await Task.sleep(nanoseconds: 1_400_000_000)
        if auth.isAuthenticated {
            NotificationRouter.shared.selectedTab = 0
            dismiss()
        }
    }

    private func isValidEmail(_ value: String) -> Bool {
        let pattern = #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    private var composedBirthDate: Date? {
        var components = DateComponents()
        components.year = birthYear
        components.month = birthMonth
        components.day = birthDay
        components.calendar = Calendar(identifier: .gregorian)
        return components.date
    }

    private func age(from birthDate: Date) -> Int {
        Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year ?? 0
    }

    private func clampBirthDay() {
        if birthDay > daysInSelectedMonth {
            birthDay = daysInSelectedMonth
        }
    }

    private func frenchMonthName(_ month: Int) -> String {
        switch month {
        case 1: return "Janv."
        case 2: return "Févr."
        case 3: return "Mars"
        case 4: return "Avr."
        case 5: return "Mai"
        case 6: return "Juin"
        case 7: return "Juil."
        case 8: return "Août"
        case 9: return "Sept."
        case 10: return "Oct."
        case 11: return "Nov."
        case 12: return "Déc."
        default: return ""
        }
    }
}
