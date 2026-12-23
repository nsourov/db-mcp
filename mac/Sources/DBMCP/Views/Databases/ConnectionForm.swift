import SwiftUI

struct ConnectionForm: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var existing: Connection?
    var onSaved: (Connection) -> Void

    @State private var name = ""
    @State private var engine: Engine = .postgres
    @State private var host = "localhost"
    @State private var port = 5432
    @State private var database = ""
    @State private var user = ""
    @State private var password = ""
    @State private var ssl: SslMode = .prefer
    @State private var mode: Mode = .ask

    @State private var testing = false
    @State private var saving = false
    @State private var testResult: Result<String, CoreError>?
    @State private var saveError: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Orders staging"))
                    Picker("Type", selection: $engine) {
                        ForEach(Engine.allCases) { e in
                            Text(e.label).tag(e)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(existing == nil ? "Add a database" : "Edit \(existing!.name)")
                        .font(.headline)
                } footer: {
                    Text("Agents use this name to pick the database.")
                        .foregroundStyle(.secondary)
                }

                Section("Server") {
                    TextField("Host", text: $host, prompt: Text("localhost"))
                    TextField("Port", value: $port, format: .number.grouping(.never))
                    TextField("Database", text: $database, prompt: Text("shop"))
                    TextField("User", text: $user, prompt: Text("agent_reader"))
                    SecureField("Password", text: $password, prompt: Text(passwordPrompt))
                    Picker("SSL", selection: $ssl) {
                        ForEach(SslMode.allCases) { s in
                            Text(s.label).tag(s)
                        }
                    }
                }

                Section {
                    Picker("Agents can", selection: $mode) {
                        ForEach(Mode.allCases) { m in
                            Label(m.label, systemImage: m.symbol).tag(m)
                        }
                    }
                } footer: {
                    Text(mode.help).foregroundStyle(.secondary)
                }

                if let testResult {
                    Section {
                        switch testResult {
                        case .success(let msg):
                            Callout(kind: .success, title: "Connected", message: msg)
                        case .failure(let err):
                            Callout(kind: .danger, title: "Could not connect", message: err.message)
                        }
                    }
                }
                if let saveError {
                    Section {
                        Callout(kind: .danger, title: "Could not save", message: saveError)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button {
                    Task { await test() }
                } label: {
                    HStack(spacing: 6) {
                        if testing { ProgressView().controlSize(.small) }
                        Text("Test Connection")
                    }
                }
                .disabled(testing || host.isEmpty)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add Database" : "Save") {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || host.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 500, height: 620)
        .onAppear(perform: load)
        .onChange(of: engine) { old, new in
            if port == old.defaultPort { port = new.defaultPort }
        }
    }

    private var passwordPrompt: String {
        existing?.hasPassword == true ? "Saved. Leave empty to keep it." : "Stored in your keychain"
    }

    private var input: ConnectionInput {
        ConnectionInput(
            id: existing?.id, name: name, engine: engine, host: host, port: port,
            database: database, user: user, ssl: ssl, mode: mode
        )
    }

    private func load() {
        guard let c = existing else { return }
        name = c.name
        engine = c.engine
        host = c.host
        port = c.port
        database = c.database
        user = c.user
        ssl = c.ssl
        mode = c.mode
    }

    private func test() async {
        testing = true
        defer { testing = false }
        do {
            testResult = .success(try await store.test(input, password: password.isEmpty ? nil : password))
        } catch {
            testResult = .failure(CoreError(message: error.localizedDescription))
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            let saved = try await store.save(input, password: password.isEmpty ? nil : password)
            store.show(existing == nil ? "\(saved.name) was added." : "Saved.")
            onSaved(saved)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
