import AuthenticationServices
import CryptoKit
import SwiftUI

struct LoginView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @State private var appleNonce = ""
    @State private var showScanner = false
    @State private var showEmail = false
    @State private var email = ""
    @State private var password = ""
    @FocusState private var focused: Field?
    @Namespace private var namespace

    private enum Field { case email, password }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header
                    .padding(.top, 64)

                VStack(spacing: 12) {
                    if showEmail {
                        emailForm
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        SignInWithAppleButton(.continue) { request in
                            appleNonce = Self.randomNonce()
                            request.requestedScopes = [.email]
                            request.nonce = Self.sha256(appleNonce)
                        } onCompletion: { result in
                            switch result {
                            case .success(let authorization):
                                guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                                      let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) })
                                else { return }
                                let nonce = appleNonce
                                Task { await session.signInWithApple(identityToken: token, nonce: nonce) }
                            case .failure(let error):
                                session.signInWithAppleFailed(error)
                            }
                        }
                        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                        .frame(height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                        Button {
                            Task { await session.signInWithWeb(.google) }
                        } label: {
                            Label("Continue with Google", systemImage: "g.circle.fill")
                        }
                        .buttonStyle(PrimaryButtonStyle())

                        Button {
                            session.errorMessage = nil
                            showScanner = true
                        } label: {
                            Label("Scan QR code from slashloop", systemImage: "qrcode.viewfinder")
                        }
                        .buttonStyle(SecondaryButtonStyle())

                        Button {
                            session.errorMessage = nil
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showEmail = true }
                            focused = .email
                        } label: {
                            Label("Sign in with email", systemImage: "envelope.fill")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .matchedGeometryEffect(id: "email", in: namespace)

                        Button("More sign-in options") {
                            Task { await session.signInWithWeb(.any) }
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)

                        Button("No account? Try the demo") {
                            withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) { session.startDemo() }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.brand)
                    }
                }

                if let notice = session.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let error = session.errorMessage, !showScanner {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 24)
            .animation(.snappy, value: session.errorMessage)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .overlay {
            if session.isWorking && !showScanner {
                ProgressView()
                    .controlSize(.large)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .sheet(isPresented: $showScanner) {
            QRScanSheet()
                .presentationDetents([.large])
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            Text("slashloop")
                .font(.system(size: 40, weight: .heavy, design: .rounded))
            + Text("/")
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .foregroundColor(.brand)
            Text("Post your scheduled reels from your iPhone.\nSave, paste the caption, add audio, post.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var emailForm: some View {
        VStack(spacing: 12) {
            TextField("Email", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused, equals: .email)
                .submitLabel(.next)
                .onSubmit { focused = .password }
                .fieldStyle()
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($focused, equals: .password)
                .submitLabel(.go)
                .onSubmit(submit)
                .fieldStyle()
            Button("Sign in", action: submit)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(email.isEmpty || password.isEmpty || session.isWorking)
                .matchedGeometryEffect(id: "email", in: namespace)
            Button("Back") {
                focused = nil
                withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showEmail = false }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
        }
    }

    /// A fresh random value per Apple sign-in; Apple only ever sees its hash.
    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func submit() {
        guard !email.isEmpty, !password.isEmpty else { return }
        focused = nil
        Task { await session.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
    }
}

// MARK: - Shared styles

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(.white)
            .background(Color.brand.opacity(isEnabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(.primary)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(.separator).opacity(0.5)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

private extension View {
    func fieldStyle() -> some View {
        padding(.horizontal, 16)
            .frame(minHeight: 52)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
