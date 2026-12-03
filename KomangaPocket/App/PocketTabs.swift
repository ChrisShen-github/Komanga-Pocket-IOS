import SwiftUI

struct PocketAccountView: View {
    let connection: ConnectionModel
    let profile: ServerProfile
    @Binding var appearance: PocketAppearance
    @AppStorage("pocket.reader.rightToLeft") private var rightToLeft = true

    @State private var confirmRemoval = false
    @State private var removalError: String?

    var body: some View {
        Form {
            Section("Komga 服务器") {
                LabeledContent("地址", value: profile.baseURL.absoluteString)
                LabeledContent("账号", value: profile.account.email)
                LabeledContent("连接状态", value: connectionStatus)

                if connection.libraries != nil, !profile.account.canStreamPages {
                    Text("当前账号缺少逐页阅读权限。")
                        .foregroundStyle(PocketTheme.errorInk)
                }

                Button("检查连接", action: refreshConnection)
                    .disabled(connection.isWorking)
                Button("移除连接", role: .destructive) { confirmRemoval = true }
                    .disabled(connection.isWorking)
            }
            .listRowBackground(PocketTheme.paper)

            Section("外观") {
                Picker("主题", selection: $appearance) {
                    ForEach(PocketAppearance.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
            .listRowBackground(PocketTheme.paper)

            Section("阅读") {
                Toggle("从右往左翻页", isOn: $rightToLeft)
            }
            .listRowBackground(PocketTheme.paper)
        }
        .scrollContentBackground(.hidden)
        .background(PocketTheme.canvas)
        .navigationTitle("我的")
        .confirmationDialog("移除这个服务器连接？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除连接", role: .destructive, action: removeConnection)
            Button("取消", role: .cancel) {}
        } message: {
            Text("此设备保存的服务器连接和登录信息将被删除。")
        }
        .alert("无法移除连接", isPresented: Binding(
            get: { removalError != nil },
            set: { if !$0 { removalError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(removalError ?? "")
        }
    }

    private var connectionStatus: String {
        if connection.isWorking { return "正在检查" }
        if connection.connectionError != nil { return "需要检查" }
        if connection.libraries != nil { return "已连接" }
        return "等待检查"
    }

    private func refreshConnection() {
        Task { await connection.refresh() }
    }

    private func removeConnection() {
        do {
            try connection.disconnect()
        } catch {
            removalError = error.localizedDescription
        }
    }
}
