import SwiftUI
import UIKit
import PhotosUI
import ExyteChat

struct PersonProfile: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let avatar: String
}
struct PrivateChatMedia {
    let full: URL
    let thumbnail: URL
}
struct VoiceMessagePayload: Codable {
    let media: String
    let duration: Double
    let samples: [Double]
    static func parse(_ body: String) -> Self? {
        guard let data = body.data(using: .utf8),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.media.count == 32,
              value.media.allSatisfy({ "0123456789abcdef".contains($0) }),
              value.duration.isFinite, value.duration > 0, value.duration <= 600,
              value.samples.count <= 256,
              value.samples.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return nil }
        return value
    }
}
struct ProfileSnapshot: Codable {
    let me: String
    let profiles: [PersonProfile]
}

private let pchatGreen = Color(red: 0.145, green: 0.827, blue: 0.4)
private let pchatText = Color(red: 0.067, green: 0.106, blue: 0.129)
private let pchatMuted = Color(red: 0.4, green: 0.467, blue: 0.506)
private let pchatChatBG = Color(red: 0.937, green: 0.918, blue: 0.886)
private let pchatBubble = Color(red: 0.851, green: 0.992, blue: 0.827)

@MainActor
struct PChatAvatar: View {
    @EnvironmentObject private var store: Store
    let id: String
    var size: CGFloat = 34
    @State private var image: UIImage?
    private var avatar: String { store.profiles.first { $0.id == id }?.avatar ?? "" }
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Circle().fill(Color(.systemGray5))
                    .overlay { Image(systemName: "person.fill").foregroundStyle(pchatMuted) }
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .task(id: avatar) {
            image = nil
            let requested = avatar
            guard !requested.isEmpty else { return }
            if let data = try? await store.request("/v1/media/\(requested)"),
               !Task.isCancelled, avatar == requested {
                image = UIImage(data: data)
            }
        }
    }
}

@MainActor
struct PChatProfileEditor: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var photo: PhotosPickerItem?
    @State private var avatar = ""
    @State private var saving = false
    @State private var initialized = false
    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    PChatAvatar(id: store.credentials?.user ?? "1", size: 84)
                    Spacer()
                }
                TextField("昵称", text: $name)
                    .disabled(saving)
                PhotosPicker(selection: $photo, matching: .images) {
                    Label(photo == nil ? "更换头像" : "已选新头像", systemImage: "photo")
                }.disabled(saving)
                if !avatar.isEmpty || photo != nil {
                    Button("移除头像", role: .destructive) {
                        photo = nil
                        avatar = ""
                    }.disabled(saving)
                }
            }
        }
        .navigationTitle("个人资料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task {
            guard !initialized else { return }
            initialized = true
            await store.refreshProfiles()
            let mine = store.profiles.first { $0.id == store.credentials?.user }
            name = mine?.name ?? ""
            avatar = mine?.avatar ?? ""
        }
        .interactiveDismissDisabled(saving)
    }
    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            if let photo {
                guard let raw = try await photo.loadTransferable(type: Data.self),
                      let image = UIImage(data: raw), image.size.width > 0, image.size.height > 0 else {
                    throw URLError(.cannotDecodeContentData)
                }
                let factor = min(1, 768 / max(image.size.width, image.size.height))
                let target = CGSize(width: image.size.width * factor, height: image.size.height * factor)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let scaled = UIGraphicsImageRenderer(size: target, format: format).image { _ in
                    image.draw(in: CGRect(origin: .zero, size: target))
                }
                guard let jpeg = scaled.jpegData(compressionQuality: 0.82) else {
                    throw URLError(.cannotDecodeContentData)
                }
                avatar = try await store.uploadChatData(jpeg, kind: "image")
                self.photo = nil
            }
            try await store.saveProfile(name: name, avatar: avatar)
            dismiss()
        } catch { store.error = "个人资料保存失败，请重试。" }
    }
}

private enum PChatMenu: MessageMenuAction {
    case copy, reply
    func title() -> String { self == .copy ? "复制" : "回复" }
    func icon() -> Image { Image(systemName: self == .copy ? "doc.on.doc" : "arrowshape.turn.up.left") }
    static func menuItems(for message: ExyteChat.Message) -> [Self] {
        message.hasText ? [.reply, .copy] : [.reply]
    }
}

@MainActor
struct PChatConversation: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var push: PushDelegate
    @ObservedObject var outbox: PChatOutbox
    @Environment(\.scenePhase) private var scene
    @State private var chatVisible = false
    @State private var settings = false
    @State private var confirmClear = false
    @State private var keyboardVisible = false
    private var other: String { store.credentials?.user == "1" ? "2" : "1" }
    private func quoteText(_ entry: Entry) -> String {
        switch entry.kind {
        case "image": return "图片"
        case "video": return "视频"
        case "audio": return "语音消息"
        default: return String(entry.body.prefix(200))
        }
    }
    private func quote(for id: String, entries: [String: Entry], parser: ISO8601DateFormatter) -> ReplyMessage? {
        guard let target = store.replyTargets[id] else { return nil }
        if let original = entries[target] {
            return ReplyMessage(id: target,
                user: ExyteChat.User(id: original.author, name: store.displayName(original.author), avatarURL: nil, isCurrentUser: original.author == store.credentials?.user),
                createdAt: parser.date(from: original.created) ?? Date(timeIntervalSince1970: 0),
                attributedText: AttributedString(quoteText(original)))
        }
        return ReplyMessage(id: target,
            user: ExyteChat.User(id: "", name: "引用消息", avatarURL: nil, type: .system),
            createdAt: Date(timeIntervalSince1970: 0),
            attributedText: AttributedString("本机未保留原消息"))
    }
    @ViewBuilder private func quotePreview(_ message: ExyteChat.Message) -> some View {
        if let reply = message.replyMessage {
            VStack(alignment: .leading, spacing: 3) {
                Text(reply.user.name).font(.caption.weight(.semibold)).foregroundStyle(pchatGreen)
                Text(reply.text).font(.caption).lineLimit(2).foregroundStyle(pchatMuted)
            }
            .frame(maxWidth: 200, alignment: .leading)
            .padding(8)
            .background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
    }
    private var mapped: [ExyteChat.Message] {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let entries = Dictionary(store.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return store.messages.map { entry in
            let mine = entry.author == store.credentials?.user
            let voice = entry.kind == "audio" ? VoiceMessagePayload.parse(entry.body) : nil
            let recording = voice.flatMap { value in
                store.voiceFiles[value.media].map { file in
                    Recording(duration: value.duration, waveformSamples: value.samples.map { CGFloat($0) }, url: file)
                }
            }
            return ExyteChat.Message(
                id: entry.id,
                user: ExyteChat.User(id: entry.author, name: store.displayName(entry.author), avatarURL: nil, isCurrentUser: mine),
                status: mine ? (store.readByPeer.contains(entry.id) ? .readBy([other]) : .sent) : nil,
                createdAt: parser.date(from: entry.created) ?? Date(timeIntervalSince1970: 0),
                attributedText: AttributedString(entry.kind == "text" || entry.kind == "emoji" ? entry.body : ""),
                attachments: ["image", "video"].contains(entry.kind) ? (store.chatMedia[entry.body].map { media in
                    [Attachment(id: entry.id, thumbnail: media.thumbnail, full: media.full,
                                type: entry.kind == "video" ? .video : .image)]
                } ?? []) : [],
                recording: recording,
                replyMessage: quote(for: entry.id, entries: entries, parser: parser)
            )
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            ExyteChat.ChatView(messages: mapped) { draft in
                Task { @MainActor in await outbox.enqueue(draft, store: store) }
            } messageBuilder: { params in
                if let entry = store.messages.first(where: { $0.id == params.message.id }),
                   entry.kind == "audio", params.message.recording == nil {
                    HStack {
                        if params.message.user.isCurrentUser { Spacer(minLength: 28) }
                        VStack(alignment: .leading, spacing: 4) {
                            quotePreview(params.message)
                            if let voice = VoiceMessagePayload.parse(entry.body) {
                                Button {
                                    Task { await store.loadVoice(voice) }
                                } label: {
                                    Label("语音 · \(Int(voice.duration.rounded())) 秒", systemImage: "arrow.down.circle")
                                        .padding(12)
                                }
                                .task { await store.loadVoice(voice) }
                            } else {
                                Text("语音暂不可用").padding(12)
                            }
                        }
                        .padding(6)
                        .background(params.message.user.isCurrentUser ? pchatBubble : Color.white, in: RoundedRectangle(cornerRadius: 12))
                        .onLongPressGesture { params.showContextMenuClosure() }
                        if !params.message.user.isCurrentUser { Spacer(minLength: 28) }
                    }.foregroundStyle(pchatText)
                } else if let entry = store.messages.first(where: { $0.id == params.message.id }),
                   (entry.kind == "image" || entry.kind == "video"), params.message.attachments.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        if params.message.user.isCurrentUser { Spacer(minLength: 28) }
                        else { PChatAvatar(id: entry.author) }
                        VStack(alignment: .trailing, spacing: 4) {
                            quotePreview(params.message)
                            Button {
                                Task { await store.loadChatMedia(entry) }
                            } label: {
                                Label(entry.kind == "video" ? "加载视频" : "加载图片",
                                      systemImage: entry.kind == "video" ? "play.rectangle" : "photo")
                                    .frame(width: 180, height: 105)
                            }
                            .task { await store.loadChatMedia(entry) }
                            HStack(spacing: 4) {
                                Text(params.message.createdAt.formatted(date: .omitted, time: .shortened))
                                if params.message.user.isCurrentUser {
                                    Image(systemName: store.readByPeer.contains(entry.id) ? "checkmark.circle.fill" : "checkmark")
                                        .foregroundStyle(store.readByPeer.contains(entry.id) ? pchatGreen : pchatMuted)
                                }
                            }.font(.caption2).foregroundStyle(pchatMuted)
                        }
                        .padding(6)
                        .background(params.message.user.isCurrentUser ? pchatBubble : Color.white,
                                    in: RoundedRectangle(cornerRadius: 12))
                        .onLongPressGesture { params.showContextMenuClosure() }
                        if !params.message.user.isCurrentUser { Spacer(minLength: 28) }
                    }
                    .padding(.horizontal, 10)
                } else {
                    params.defaultMessageView()
                }
            } messageMenuAction: { (action: PChatMenu, perform, message) in
                switch action {
                case .copy: perform(message, .copy)
                case .reply:
                    var original = message
                    if let entry = store.messages.first(where: { $0.id == message.id }) {
                        original.attributedText = AttributedString(quoteText(entry))
                        original.recording = nil
                        original.attachments = []
                    }
                    perform(original, .reply)
                }
            }
            .onWillDisplayCell { message in
                guard !message.user.isCurrentUser, chatVisible, scene == .active, !settings else { return }
                Task { @MainActor in
                    guard chatVisible, scene == .active, !settings else { return }
                    await store.markRead(message.id)
                }
            }
            .keyboardDismissMode(.interactive)
            .showAvatar(true)
            .avatarBuilder { user in PChatAvatar(id: user.id) }
            .showUsername(false)
            .showMessageTimeView(true)
            .setAvailableInputs([.text, .media, .audio])
            .showNetworkConnectionProblem(false)
            .linkPreviewsEnabled(false)
            .chatTheme(colors: .init(
                mainBG: pchatChatBG, mainTint: pchatGreen, mainText: pchatText,
                mainCaptionText: pchatMuted, messageMyBG: pchatBubble,
                messageMyText: pchatText, messageMyTimeText: pchatMuted,
                messageFriendBG: .white, messageFriendText: pchatText,
                messageFriendTimeText: pchatMuted, inputBG: .white,
                inputText: pchatText, inputPlaceholderText: pchatMuted,
                sendButtonBackground: pchatGreen
            ))
            .id(store.historyEpoch)
            if outbox.hasPending {
                HStack {
                    if outbox.busy {
                        ProgressView()
                        Text(outbox.preparing ? "正在保存消息…" : "发送中…")
                    } else {
                        Text(outbox.failure ?? "有未发送完成的消息")
                        Spacer()
                        Button("重试") { Task { await outbox.resume(store) } }
                        Button("放弃", role: .destructive) {
                            Task { await outbox.discardFirst(store) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.footnote).padding(8).background(Color.white)
            }
        }
        .background(pchatChatBG)
        .onAppear { chatVisible = true }
        .onDisappear { chatVisible = false; keyboardVisible = false }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if chatVisible && !settings { keyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .toolbar(keyboardVisible && chatVisible ? .hidden : .visible, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.white, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    PChatAvatar(id: other)
                    Text(store.displayName(other)).font(.headline).foregroundStyle(pchatText)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: {
                    Image(systemName: "ellipsis.circle").foregroundStyle(pchatGreen)
                }.accessibilityLabel("设置")
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                Form {
                    NavigationLink {
                        PChatProfileEditor()
                    } label: {
                        HStack {
                            PChatAvatar(id: store.credentials?.user ?? "1", size: 50)
                            VStack(alignment: .leading) {
                                Text(store.displayName(store.credentials?.user ?? "1")).font(.headline)
                                Text("修改头像与昵称").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("通知") {
                        NavigationLink("消息通知") { PChatNotificationSettings() }
                    }
                    Section("本机聊天记录") {
                        Button("一键清除本机聊天记录", role: .destructive) { confirmClear = true }.disabled(outbox.busy)
                        Button("恢复服务器记录") { Task { await store.restore() } }.disabled(outbox.busy)
                        Text("仅清除本机显示，服务器和对方的记录保留。").font(.footnote)
                    }
                }
                .navigationTitle("设置")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } } }
                .confirmationDialog("清除本机聊天记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("清除", role: .destructive) {
                        guard !outbox.busy else { return }
                        do {
                            try outbox.discardAll(store)
                            Task { await store.clear() }
                        } catch { store.error = "无法清除本机发送队列，请重试。" }
                    }
                } message: {
                    Text("清除本机聊天记录及尚未发送的草稿，不会删除服务器或对方已收到的消息。")
                }
            }
        }
    }

}
