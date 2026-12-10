import SwiftUI

/// The inspector's Security section: how the document is protected, and
/// buttons to change that.
struct SecurityInspector: View {
    let c: EditorController

    var body: some View {
        let _ = c.revision
        let s = c.effectiveSecurity
        Section(title: "Security") {
            Text(Self.summary(s)).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let p = s.permissions {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(p.summary, id: \.0) { item in
                        HStack(alignment: .firstTextBaseline) {
                            Text(item.0).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                            Text(item.1)
                        }
                        .font(.caption)
                    }
                }
            }
            if c.canChangeSecurity {
                HStack {
                    Button("Change…") { c.onShowSecurity?() }
                    if s.protected {
                        Button("Remove Protection") { c.setSecurity(.unprotected) }
                    }
                }
            } else {
                Button("Enter Owner Password…") { c.onNeedsOwnerPassword?() }
                Text("The owner password lifts these limits, so you can edit the PDF or change its security.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if c.securityPending {
                Text("Takes effect when you save.").font(.caption).foregroundStyle(Color.brandBlue)
            }
        }
    }

    static func summary(_ s: (protected: Bool, needsOpenPassword: Bool, permissions: Permissions?)) -> String {
        switch (s.needsOpenPassword, s.permissions != nil) {
        case (false, false): return s.protected ? "Encrypted, but anyone can open and change it." : "Not protected."
        case (true, false): return "Needs a password to open."
        case (false, true): return "Opens without a password, but limits what people can do:"
        case (true, true): return "Needs a password to open, and limits what people can do:"
        }
    }
}

/// Sets the password to open, the owner password and the limits.
struct SecuritySheet: View {
    let c: EditorController
    let close: () -> Void

    @State private var requireOpen = false
    @State private var openPassword = ""
    @State private var openVerify = ""
    @State private var limit = false
    @State private var ownerPassword = ""
    @State private var ownerVerify = ""
    @State private var permissions = Permissions.all
    @State private var showPasswords = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Security").font(.headline)

            Toggle("Require a password to open", isOn: $requireOpen)
            if requireOpen {
                passwordRows(password: $openPassword, verify: $openVerify)
            }

            Toggle("Limit printing, changes and copying", isOn: $limit)
            if limit {
                passwordRows(label: "Owner password", password: $ownerPassword, verify: $ownerVerify)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Printing").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Picker("", selection: $permissions.printing) {
                            ForEach(Permissions.Printing.allCases) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text("Changes").foregroundStyle(.secondary)
                        Picker("", selection: $permissions.changes) {
                            ForEach(Permissions.Changes.allCases) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Copying text and images", isOn: $permissions.copying)
                            Toggle("Text for screen readers", isOn: Binding(
                                get: { permissions.copying || permissions.accessibility },
                                set: { permissions.accessibility = $0 }))
                                .disabled(permissions.copying)
                        }
                    }
                }
                .padding(.leading, 20)
                Text("The owner password lifts these limits. Keep it somewhere safe: without it, nobody can change them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            if requireOpen || limit {
                Toggle("Show passwords", isOn: $showPasswords).font(.caption)
            }

            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            } else {
                Text("Takes effect when you save. Undo puts the previous settings back.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("OK") {
                    c.setSecurity(result)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .tint(.brandBlue)
        .onAppear(perform: load)
    }

    private func passwordRows(label: String = "Password", password: Binding<String>, verify: Binding<String>) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                secure(password)
            }
            GridRow {
                Text("Verify").foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                secure(verify)
            }
        }
        .padding(.leading, 20)
    }

    @ViewBuilder private func secure(_ text: Binding<String>) -> some View {
        if showPasswords {
            TextField("", text: text).textFieldStyle(.roundedBorder)
        } else {
            SecureField("", text: text).textFieldStyle(.roundedBorder)
        }
    }

    /// Why OK can't be pressed yet, if it can't.
    private var problem: String? {
        if requireOpen {
            if openPassword.isEmpty { return "Enter a password to open the PDF." }
            if openPassword != openVerify { return "The passwords to open don't match." }
        }
        if limit {
            if ownerPassword.isEmpty { return "Enter an owner password, which lifts the limits." }
            if ownerPassword != ownerVerify { return "The owner passwords don't match." }
            if requireOpen && ownerPassword == openPassword {
                return "Use a different owner password: the password to open would lift the limits."
            }
        }
        return nil
    }

    private var result: SecuritySettings {
        SecuritySettings(openPassword: requireOpen ? openPassword : "",
                         ownerPassword: limit ? ownerPassword : "",
                         permissions: limit ? permissions : .all)
    }

    /// Starts from the current protection, with the passwords already known.
    private func load() {
        let d = c.document
        if let s = d.newSecurity {
            requireOpen = !s.openPassword.isEmpty
            openPassword = s.openPassword
            limit = s.limits
            ownerPassword = s.limits ? s.ownerPassword : ""
            permissions = s.permissions
        } else {
            let current = c.effectiveSecurity
            requireOpen = current.needsOpenPassword
            openPassword = d.openPassword ?? ""
            limit = current.permissions != nil
            ownerPassword = limit ? d.ownerPassword ?? "" : ""
            permissions = current.permissions ?? .all
        }
        openVerify = openPassword
        ownerVerify = ownerPassword
    }
}
