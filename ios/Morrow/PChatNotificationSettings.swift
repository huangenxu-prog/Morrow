import SwiftUI
import UIKit
import UserNotifications

@MainActor
struct PChatNotificationSettings: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var push: PushDelegate
    @Environment(\.scenePhase) private var scene
    @State private var permission = "检查中"
    @State private var server = "检查中"
    @State private var registered = "检查中"
    @State private var loading = false
    private struct ServerStatus: Decodable {
        let enabled: Bool
        let registered: Bool
    }

    var body: some View {
        Form {
            Section("消息通知") {
                LabeledContent("系统通知权限", value: permission)
                LabeledContent("本机推送注册", value: PChatBuild.isTestCopy ? "测试版不注册" : (push.registrationFailed ? "注册失败" : (push.token.isEmpty ? "尚未获得凭据" : "已获得凭据")))
                LabeledContent("服务器推送服务", value: server)
                LabeledContent("服务器设备记录", value: registered)
                Button("重新检查") { Task { await check() } }.disabled(loading)
                Button("打开系统通知设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            Section {
                Text(PChatBuild.isTestCopy ? "测试副本不会修改正式设备的推送注册。" : "推送只包含通用的新消息提示。服务器已登记设备不代表苹果已经成功送达；需使用两部真机测试。")
                    .font(.footnote)
            }
        }
        .navigationTitle("消息通知")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scene) { if scene == .active { await check() } }
        .onChange(of: push.token) { _, _ in Task { await check() } }
    }

    private func check() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: permission = "已授权"
        case .denied: permission = "未授权"
        case .notDetermined: permission = "尚未申请"
        @unknown default: permission = "未知"
        }
        do {
            let data = try await store.request("/v1/push/device")
            let status = try JSONDecoder().decode(ServerStatus.self, from: data)
            server = status.enabled ? "已启用" : "未启用"
            registered = status.registered ? "已登记" : "未登记"
        } catch {
            server = "无法确认"
            registered = "无法确认"
        }
    }
}
