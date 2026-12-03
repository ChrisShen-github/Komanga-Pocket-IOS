import Foundation
import SwiftUI
import UIKit

struct OnboardingView: View {
    private static let appIcon: UIImage? = {
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let icons = Bundle.main.object(forInfoDictionaryKey: key) as? [String: Any],
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let files = primary["CFBundleIconFiles"] as? [String] else { continue }
            for file in files.reversed() {
                if let image = UIImage(named: file) { return image }
            }
        }
        return nil
    }()

    private enum AuthenticationMethod: CaseIterable, Hashable {
        case password
        case apiKey

        var title: LocalizedStringKey {
            switch self {
            case .password: "密码登录"
            case .apiKey: "API Key"
            }
        }
    }

    private enum Field: Hashable {
        case address
        case username
        case password
        case apiKey
    }

    private let isConnecting: Bool
    private let errorMessage: String?
    private let onConnect: (String, ServerCredentials) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title3) private var brandIconSize: CGFloat = 34
    @FocusState private var focusedField: Field?
    @State private var address: String
    @State private var username = ""
    @State private var password = ""
    @State private var apiKey = ""
    @State private var method: AuthenticationMethod = .password

    init(
        initialAddress: String,
        isConnecting: Bool,
        errorMessage: String?,
        onConnect: @escaping (String, ServerCredentials) -> Void
    ) {
        _address = State(initialValue: initialAddress)
        self.isConnecting = isConnecting
        self.errorMessage = errorMessage
        self.onConnect = onConnect
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                heading
                form
                if let errorMessage, !isConnecting {
                    connectionError(errorMessage)
                }
                connectButton
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .background(PocketTheme.canvas.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .onSubmit(handleKeyboardSubmit)
        .onChange(of: method) {
            if focusedField != .address {
                focusedField = nil
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                if let icon = Self.appIcon {
                    Image(uiImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: brandIconSize, height: brandIconSize)
                        .clipShape(.rect(cornerRadius: brandIconSize * 0.22))
                        .accessibilityHidden(true)
                }
                Text("Komanga Pocket")
                    .foregroundStyle(PocketTheme.ink)
            }
            .font(.system(.title3, design: .serif, weight: .semibold))

            Rectangle()
                .fill(PocketTheme.separator)
                .frame(height: 1)
                .accessibilityHidden(true)

            Text("连接漫画库")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(PocketTheme.ink)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 18) {
            inputField("Komga 服务器地址", field: .address) {
                TextField(
                    "Komga 服务器地址",
                    text: $address,
                    prompt: Text(verbatim: "https://manga.example.com").foregroundStyle(PocketTheme.quietInk)
                )
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
            }

            methodSelection

            switch method {
            case .password:
                inputField("邮箱或用户名", field: .username) {
                    TextField("", text: $username)
                        .keyboardType(.emailAddress)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                }
                inputField("密码", field: .password) {
                    SecureField("", text: $password)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                }
            case .apiKey:
                inputField("API Key", field: .apiKey) {
                    SecureField("", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                }
            }
        }
        .textFieldStyle(.plain)
        .tint(PocketTheme.accent)
        .disabled(isConnecting)
    }

    private var methodSelection: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))

        return VStack(alignment: .leading, spacing: 8) {
            Text("认证方式")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(PocketTheme.ink)
                .accessibilityHidden(true)

            layout {
                ForEach(AuthenticationMethod.allCases, id: \.self) { choice in
                    let isSelected = method == choice
                    Button {
                        method = choice
                    } label: {
                        Text(choice.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? PocketTheme.accent : PocketTheme.secondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                isSelected ? PocketTheme.paper : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(4)
            .background(PocketTheme.subtle, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("认证方式")
        }
    }

    private var connectButton: some View {
        Button(action: connect) {
            HStack(spacing: 10) {
                if isConnecting {
                    ProgressView()
                        .tint(PocketTheme.onAccent)
                        .accessibilityHidden(true)
                    Text("正在连接…")
                } else {
                    Text("连接服务器")
                }
            }
        }
        .buttonStyle(PocketPrimaryButtonStyle(fillsWidth: true, isLoading: isConnecting))
        .disabled(!canConnect)
    }

    private func inputField<Content: View>(
        _ label: LocalizedStringKey,
        field: Field,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(PocketTheme.ink)
                .accessibilityHidden(true)

            content()
                .focused($focusedField, equals: field)
                .accessibilityLabel(Text(label))
                .font(.body)
                .foregroundStyle(PocketTheme.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background(PocketTheme.paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(
                            focusedField == field ? PocketTheme.accent : PocketTheme.controlLine,
                            lineWidth: focusedField == field ? 1.5 : 1
                        )
                        .allowsHitTesting(false)
                }
        }
    }

    private func connectionError(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(PocketTheme.errorInk)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PocketTheme.errorSurface, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var canConnect: Bool {
        guard !isConnecting, !trimmed(address).isEmpty else { return false }

        switch method {
        case .password: return !trimmed(username).isEmpty && !password.isEmpty
        case .apiKey: return !trimmed(apiKey).isEmpty
        }
    }

    private func handleKeyboardSubmit() {
        switch focusedField {
        case .address:
            focusedField = method == .password ? .username : .apiKey
        case .username:
            focusedField = .password
        case .password, .apiKey:
            connect()
        case nil:
            break
        }
    }

    private func connect() {
        guard canConnect else { return }

        let credentials: ServerCredentials
        switch method {
        case .password:
            credentials = ServerCredentials(kind: .password, username: trimmed(username), secret: password)
        case .apiKey:
            credentials = ServerCredentials(kind: .apiKey, username: "", secret: trimmed(apiKey))
        }

        focusedField = nil
        onConnect(trimmed(address), credentials)
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct PocketServerConnectionSheet: View {
    let connection: ConnectionModel
    let initialAddress: String

    @Environment(\.dismiss) private var dismiss
    @State private var attemptedConnection = false
    @State private var connecting: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            OnboardingView(initialAddress: initialAddress, isConnecting: connection.isWorking,
                           errorMessage: attemptedConnection ? connection.signInError : nil) { address, credentials in
                guard connecting == nil else { return }
                attemptedConnection = true
                connecting = Task {
                    let didConnect = await connection.connect(address: address, credentials: credentials)
                    connecting = nil
                    if didConnect, !Task.isCancelled { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        connecting?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("cancel-komga-connection")
                }
            }
        }
        .onDisappear { connecting?.cancel() }
    }
}
