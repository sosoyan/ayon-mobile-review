import SwiftUI

struct LoginView: View {
    private enum Field { case host, port, username, password }

    @Environment(Session.self) private var session
    @Environment(Appearance.self) private var appearance
    @AppStorage("host") private var host = ""
    @AppStorage("port") private var port = ""
    @AppStorage("username") private var username = ""
    @AppStorage("savesPassword") private var savesPassword = true
    @State private var password = ""
    @State private var isConnecting = false
    @State private var error: String?
    @State private var insecureServer: URL?
    @FocusState private var focus: Field?

    private var canSubmit: Bool {
        !host.isEmpty && !username.isEmpty && !password.isEmpty && !isConnecting
    }

    var body: some View {
        Form {
            Section { logo }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            Section("Server") {
                TextField("Host", text: $host, prompt: Text("ayon.example.com"))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .focused($focus, equals: .host)
                    .submitLabel(.next)
                    .onSubmit { focus = .username }
                TextField("Port", text: $port, prompt: Text("Port (optional)"))
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .port)
            }
            Section("Account") {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .focused($focus, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { if canSubmit { connect() } }
                Toggle("Save Password", isOn: $savesPassword)
                    .onChange(of: savesPassword) { if !savesPassword { Keychain.login = nil } }
            }
            Section {
                Button(action: connect) {
                    if isConnecting {
                        ProgressView().frame(maxWidth: .infinity)
                    } else {
                        Text("Log In").bold().frame(maxWidth: .infinity)
                    }
                }
                .disabled(!canSubmit)
                .foregroundStyle(canSubmit ? .white : .secondary)
                .listRowBackground(canSubmit ? Color.accentColor.opacity(0.6) : nil)
            } footer: {
                if let text = error ?? session.message {
                    Text(text).foregroundStyle(.red)
                }
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .scrollDismissesKeyboard(.interactively)
        .listSectionSpacing(.compact)
        .contentMargins(.top, 24, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background { glow }
        .safeAreaInset(edge: .bottom) {
            // Not on top of the keyboard.
            if focus == nil {
                Text(Bundle.main.appVersion).font(.caption2).foregroundStyle(.secondary).padding(.bottom, 8)
            }
        }
        .onChange(of: [host, port, username], initial: true) { fillPassword() }
        .alert("Connection Is Not Encrypted", isPresented: insecureAlert, presenting: insecureServer) { server in
            Button("Log In Anyway") {
                acceptedServers.append(server.absoluteString)
                logIn(to: server)
            }
            Button("Cancel", role: .cancel) {}
        } message: { server in
            Text("\(server.host() ?? "This server") only answers over HTTP, so your password can be read by others on the same network.")
        }
    }

    /// The logo chosen in the settings, or else one the app was built with.
    private var logo: some View {
        VStack(spacing: 10) {
            if let logo = appearance.image(appearance.logo) {
                Image(uiImage: logo).resizable().scaledToFit().frame(maxWidth: 230, maxHeight: 110)
            }
            Text("Mobile Review").font(.title3.weight(.medium)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .accessibilityElement()
        .accessibilityLabel("Ayon Mobile Review")
        .accessibilityAddTraits(.isHeader)
    }

    /// Light in the color of AYON that falls in from the top.
    private var glow: some View {
        GeometryReader { geometry in
            RadialGradient(
                colors: [.accentColor.opacity(0.42), .accentColor.opacity(0.12), .clear], center: .top,
                startRadius: 0, endRadius: geometry.size.height * 0.62)
        }
        .background(.black)
        .ignoresSafeArea()
    }

    private var insecureAlert: Binding<Bool> {
        Binding { insecureServer != nil } set: { if !$0 { insecureServer = nil } }
    }

    /// Unencrypted servers the user was already warned about.
    private var acceptedServers: [String] {
        get { UserDefaults.standard.stringArray(forKey: "acceptedServers") ?? [] }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "acceptedServers") }
    }

    /// Fills in the saved password, but only for the server and user it belongs to.
    private func fillPassword() {
        guard let saved = Keychain.login else { return }
        if (saved.host, saved.port, saved.username) == (host, port, username) {
            if password.isEmpty { password = saved.password }
        } else if password == saved.password {
            password = ""
        }
    }

    private func connect() {
        focus = nil
        error = nil
        session.message = nil
        let candidates = ServerAddress.candidates(host: host, port: port)
        guard !candidates.isEmpty else {
            error = "Check the host and port."
            return
        }
        isConnecting = true
        Task {
            do {
                let server = try await AyonClient.findServer(candidates)
                // Someone who typed http:// already chose an unencrypted connection.
                if server.scheme == "http", candidates.count > 1, !acceptedServers.contains(server.absoluteString) {
                    isConnecting = false
                    insecureServer = server
                } else {
                    logIn(to: server)
                }
            } catch {
                fail(error)
            }
        }
    }

    private func logIn(to server: URL) {
        isConnecting = true
        let login = Keychain.SavedLogin(host: host, port: port, username: username, password: password)
        Task {
            do {
                try await session.logIn(server: server, username: login.username, password: login.password)
                Keychain.login = savesPassword ? login : nil
            } catch {
                fail(error)
            }
        }
    }

    private func fail(_ error: Error) {
        isConnecting = false
        self.error = error.localizedDescription
    }
}
