import AuthenticationServices
import SwiftUI

/// Native sign-in with username and password, including the two-factor step, and sign-in through the
/// server's OAuth 2.0 / OIDC provider (such as Pocket ID) in a web authentication session.
struct LoginView: View {
    let server: Server

    @EnvironmentObject private var appState: AppState

    @State private var loginName = ""
    @State private var password = ""
    @State private var passcode = ""
    @State private var twoFactorToken: String?
    @State private var busy = false
    @State private var error: String?
    @State private var internalAuth = true
    @State private var showingWebSignIn = false
    /// The provider's name when the server signs in through one, such as Pocket ID
    @State private var oauth2Name: String?
    /// The provider's sign-in, waiting for the password of the account it matches
    @State private var link: (signIn: OAuth2SignIn, token: String, userName: String)?
    @State private var linkPassword = ""
    @State private var linkPasscode = ""
    @FocusState private var focused: Field?
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    private enum Field {
        case loginName
        case password
        case passcode
        case linkPassword
        case linkPasscode
    }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sign in to \(server.displayName)")
                        .font(.title2.bold())
                    NavigationLink {
                        ServersView(firstRun: false)
                    } label: {
                        Label(server.hostLabel, systemImage: "server.rack")
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("server_chip")
                }
                .padding(.vertical, 6)
            }

            if let link, let oauth2Name {
                Section {
                    SecureField("Password", text: $linkPassword)
                        .textContentType(.password)
                        .focused($focused, equals: .linkPassword)
                        .submitLabel(.next)
                        .onSubmit { focused = .linkPasscode }
                        .accessibilityIdentifier("link_password")

                    SecureField("Two-factor code (if turned on)", text: $linkPasscode)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focused, equals: .linkPasscode)
                        .accessibilityIdentifier("link_passcode")
                } header: {
                    Text("Link your account")
                } footer: {
                    Text("\(oauth2Name) matches the account \(link.userName) on this server. Enter that account's password once to link them.")
                        .accessibilityIdentifier("link_description")
                }
            } else if twoFactorToken != nil {
                Section {
                    SecureField("Passcode", text: $passcode)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .focused($focused, equals: .passcode)
                        .submitLabel(.done)
                        .onSubmit(submit)
                        .accessibilityIdentifier("passcode")
                } header: {
                    Text("Two-factor authentication")
                } footer: {
                    Text("Enter the 6-digit code from your authenticator app.")
                }
            } else if internalAuth {
                Section {
                    TextField("Username or email", text: $loginName)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused, equals: .loginName)
                        .submitLabel(.next)
                        .onSubmit { focused = .password }
                        .accessibilityIdentifier("login_name")

                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focused, equals: .password)
                        .submitLabel(.done)
                        .onSubmit(submit)
                        .accessibilityIdentifier("password")
                }
            } else {
                Section {
                    Text("This server only allows single sign-on. Use \"Sign in on the web page\".")
                }
            }

            if let error {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("sign_in_error")
                }
            }

            if internalAuth || twoFactorToken != nil || link != nil {
                Section {
                    HStack {
                        Button(action: submit) {
                            Text(link != nil ? String(localized: "Link and sign in") : twoFactorToken == nil ? String(localized: "Sign in") : String(localized: "Verify"))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                        .accessibilityIdentifier("sign_in_button")

                        if busy {
                            ProgressView()
                                .padding(.leading, 8)
                        }
                    }
                }
            }

            if let oauth2Name, link == nil, twoFactorToken == nil {
                Section {
                    Button {
                        startOAuth2SignIn()
                    } label: {
                        Label("Sign in with \(oauth2Name)", systemImage: "person.badge.key")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    .accessibilityIdentifier("oauth2_sign_in_button")
                }
            }

            Section {
                Button("Sign in on the web page") {
                    showingWebSignIn = true
                }
                .accessibilityIdentifier("web_sign_in_button")
            } footer: {
                Text("Use this for single sign-on or to create an account.")
            }
        }
        .navigationTitle("Sign in")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingWebSignIn) {
            WebSignInScreen(server: server) { token, user in
                appState.finishSignIn(server, token: token, userJson: user)
            }
        }
        .task {
            let lastLoginName = server.user.string("username")

            if loginName.isEmpty && !lastLoginName.isEmpty {
                loginName = lastLoginName
            }

            if let info = try? await APIClient.checkServer(server.url) {
                internalAuth = info.internalAuth
                oauth2Name = info.oauth2 ? info.oauth2Name(languageTag: LoginView.serverLanguageTag) : nil
            }
        }
    }

    /// The app's language as the server names it, for the provider's display name.
    private static var serverLanguageTag: String {
        let tag = Bundle.main.preferredLocalizations.first ?? "en"
        return tag == "pt" ? "pt-BR" : tag
    }

    private func startOAuth2SignIn() {
        guard !busy else {
            return
        }

        let signIn = OAuth2SignIn(serverURL: server.url)
        busy = true
        error = nil

        Task {
            do {
                // an ephemeral session asks no "wants to sign in" question; passkeys work in it
                let callback = try await webAuthenticationSession.authenticate(
                    using: signIn.loginURL,
                    callbackURLScheme: OAuth2SignIn.callbackScheme,
                    preferredBrowserSession: .ephemeral)

                switch OAuth2SignIn.Answer(url: callback, expecting: signIn) {
                case .signedIn(let token):
                    authorizeOAuth2(signIn: signIn, token: token, password: nil, passcode: nil)
                case .link(let token, let userName):
                    busy = false
                    link = (signIn, token, userName)
                    focused = .linkPassword
                case .failed(let message):
                    busy = false
                    error = message
                case .notStartedHere:
                    busy = false
                    error = String(localized: "This sign-in wasn't started here or took too long. Please try again.")
                }
            } catch let sessionError as ASWebAuthenticationSessionError where sessionError.code == .canceledLogin {
                busy = false
            } catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }

    private func submitLink() {
        guard let link else {
            return
        }

        let code = linkPasscode.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !linkPassword.isEmpty else {
            error = String(localized: "Enter your password")
            return
        }

        guard code.isEmpty || code.count == 6 else {
            error = String(localized: "Enter the 6-digit code from your authenticator app.")
            return
        }

        authorizeOAuth2(signIn: link.signIn, token: link.token, password: linkPassword, passcode: code.isEmpty ? nil : code)
    }

    private func authorizeOAuth2(signIn: OAuth2SignIn, token: String, password: String?, passcode: String?) {
        busy = true
        error = nil
        let client = APIClient(baseURL: server.url, token: token, bookId: nil)
        var body: [String: Any] = ["appVerifier": signIn.verifier]
        body["password"] = password
        body["passcode"] = passcode

        Task {
            do {
                let response = try await client.post("oauth2/authorize.json", body: body)
                busy = false
                finish(JSONObject(response))
            } catch {
                busy = false
                // the server takes one try per sign-in: start again from the provider
                link = nil
                linkPassword = ""
                linkPasscode = ""
                self.error = error.localizedDescription
            }
        }
    }

    private func submit() {
        guard !busy else {
            return
        }

        if link != nil {
            submitLink()
            return
        }

        if let twoFactorToken {
            submitPasscode(twoFactorToken)
            return
        }

        let name = loginName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty, !password.isEmpty else {
            error = name.isEmpty ? String(localized: "Enter your username or email") : String(localized: "Enter your password")
            return
        }

        busy = true
        error = nil
        let client = APIClient(baseURL: server.url, token: "", bookId: nil)
        let password = self.password

        Task {
            do {
                let response = try await client.post("authorize.json", body: ["loginName": name, "password": password])
                let result = JSONObject(response)
                busy = false

                if result.bool("need2FA") {
                    twoFactorToken = result.string("token")
                    focused = .passcode
                    return
                }

                finish(result)
            } catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }

    private func submitPasscode(_ token: String) {
        let code = passcode.trimmingCharacters(in: .whitespacesAndNewlines)

        guard code.count == 6 else {
            error = String(localized: "Enter the 6-digit code from your authenticator app.")
            return
        }

        busy = true
        error = nil
        let client = APIClient(baseURL: server.url, token: token, bookId: nil)

        Task {
            do {
                let response = try await client.post("2fa/authorize.json", body: ["passcode": code])
                let result = JSONObject(response)
                busy = false
                finish(result)
            } catch {
                busy = false
                self.error = error.localizedDescription
            }
        }
    }

    private func finish(_ result: JSONObject) {
        let token = result.string("token")

        guard !token.isEmpty else {
            error = String(localized: "Unexpected response from the server")
            return
        }

        appState.finishSignIn(server, token: token, userJson: result.object("user")?.jsonText())
    }
}
