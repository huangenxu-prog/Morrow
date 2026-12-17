import SwiftUI
import UserNotifications
import UIKit
import PhotosUI
import MapKit
import Security
import CoreLocation
import AVKit
import UniformTypeIdentifiers
import Kingfisher

private let ink = Color(red: 0.027, green: 0.478, blue: 0.333)
private let paper = Color.white
private let leaf = Color(red: 0.851, green: 0.992, blue: 0.827)
struct Entry: Codable, Identifiable { var id: String; var author: String; var kind: String; var body: String; var created: String; var replyTo: String? = nil }
struct FeedMedia: Codable, Identifiable { var id: String; var kind: String }
struct FeedComment: Codable, Identifiable { var id: String; var author: String; var text: String; var created: String }
struct FeedPost: Codable, Identifiable { var id: String; var author: String; var created: String; var text: String; var media: [FeedMedia]; var likes: [String]; var comments: [FeedComment] }
struct FeedDraft: Codable { var id: String; var text: String; var media: [FeedMedia] }
struct LikeInput: Codable { var post: String; var liked: Bool }
struct CommentInput: Codable { var id: String; var post: String; var text: String }
struct MessagePage: Codable { var items: [Entry]; var next: Int64; var more: Bool }
struct City: Codable, Identifiable { var id: String; var name: String; var first: String; var source: String }
struct Credentials: Codable { var endpoint: String; var token: String; var user: String }
func keychain(_ value: Data? = nil) -> Data? {
    let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"Morrow",kSecAttrAccount as String:"device"]
    if let value { SecItemDelete(q as CFDictionary); var insert = q; insert[kSecValueData as String] = value; insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; SecItemAdd(insert as CFDictionary,nil); return nil }
    var query = q; query[kSecReturnData as String] = true; var result: CFTypeRef?; SecItemCopyMatching(query as CFDictionary,&result); return result as? Data
}
@MainActor final class Store: ObservableObject {
    let outbox = PChatOutbox()
    @Published var credentials: Credentials? = keychain().flatMap { try? JSONDecoder().decode(Credentials.self,from:$0) }
    @Published var messages: [Entry] = []; @Published var posts: [FeedPost] = []; @Published var cities: [City] = []; @Published var error = ""
    @Published var busy = false
    @Published var profiles: [PersonProfile] = []
    @Published private(set) var voiceFiles: [String: URL] = [:]
    @Published private(set) var chatMedia: [String: PrivateChatMedia] = [:]
    private var loadingChatMedia: Set<String> = []
    private var chatMediaDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("PChatMedia-" + UUID().uuidString, isDirectory: true)
    private var loadingVoice: Set<String> = []
    private var voiceDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("PChatVoice-" + UUID().uuidString, isDirectory: true)
    @Published private(set) var historyEpoch = 0
    @Published private(set) var readByPeer: Set<String> = []
    @Published private(set) var replyTargets: [String: String] = [:]
    private var readByMe: Set<String> = []
    private var markingRead: Set<String> = []
    private var generation = 0
    private var refreshSerial = 0
    private var appliedSerial = 0
    private var pendingText: [Bool: Entry] = [:]
    // The cursor is an immutable server sequence. It is independent of local clock skew.
    private var messageCursor: Int64 = 0
    private var clearSequence: Int64 {
        get { Int64(UserDefaults.standard.string(forKey: "messageClearSequence") ?? "") ?? 0 }
        set { UserDefaults.standard.set(String(newValue), forKey: "messageClearSequence") }
    }
    private var lastKnownSequence: Int64 {
        get { Int64(UserDefaults.standard.string(forKey: "messageLastKnownSequence") ?? "") ?? 0 }
        set { UserDefaults.standard.set(String(newValue), forKey: "messageLastKnownSequence") }
    }
    private var cutoff: String { get { UserDefaults.standard.string(forKey:"messageCutoff") ?? "" } set { UserDefaults.standard.set(newValue,forKey:"messageCutoff") } }
    private let session = URLSession(configuration:.ephemeral)
    init() {
        // The app owns this image cache. Do not persist a second copy of
        // decrypted chat images in Kingfisher's disk cache.
        ImageCache.default.diskStorage.config.expiration = .expired
        ImageCache.default.clearCache()
        // A new process never needs the previous process's decrypted media files.
        let root = FileManager.default.temporaryDirectory
        if let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for url in entries where url.lastPathComponent.hasPrefix("PChatMedia-") || url.lastPathComponent.hasPrefix("PChatVoice-") || url.lastPathComponent.hasPrefix("PChatFeed-") {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
    func configure(_ c: Credentials) { guard let data = try? JSONEncoder().encode(c) else {return}; _ = keychain(data); credentials = c }
    func request(_ path: String, method: String = "GET", body: Data? = nil, contentType: String = "application/json", timeout: TimeInterval = 60) async throws -> Data {
        guard let c = credentials, let url = URL(string:c.endpoint.trimmingCharacters(in:CharacterSet(charactersIn:"/"))+path),url.scheme == "https" else {throw URLError(.badURL)}
        var r = URLRequest(url:url, timeoutInterval: timeout); r.httpMethod = method; r.setValue("Bearer \(c.token)",forHTTPHeaderField:"Authorization"); r.setValue(contentType,forHTTPHeaderField:"Content-Type"); r.httpBody = body
        let (data,response) = try await session.data(for:r); guard let http = response as? HTTPURLResponse,(200..<300).contains(http.statusCode) else {throw URLError(.badServerResponse)}; return data
    }
    func displayName(_ id: String) -> String {
        if let p = profiles.first(where: { $0.id == id }), !p.name.isEmpty { return p.name }
        return id == credentials?.user ? "我" : "对方"
    }
    private func applyProfiles(_ snapshot: ProfileSnapshot, for token: String) {
        guard let c = credentials, c.token == token,
              ["1", "2"].contains(snapshot.me),
              snapshot.profiles.count == 2, Set(snapshot.profiles.map(\.id)) == Set(["1", "2"]) else { return }
        profiles = snapshot.profiles
        if c.user != snapshot.me {
            configure(Credentials(endpoint: c.endpoint, token: c.token, user: snapshot.me))
        }
    }
    func refreshProfiles() async {
        guard let token = credentials?.token else { return }
        if let data = try? await request("/v1/profiles"),
           let result = try? JSONDecoder().decode(ProfileSnapshot.self, from: data),
           !Task.isCancelled {
            applyProfiles(result, for: token)
        }
    }
    func saveProfile(name: String, avatar: String) async throws {
        guard let token = credentials?.token else { throw URLError(.userAuthenticationRequired) }
        let body = try JSONEncoder().encode(["name": name, "avatar": avatar])
        let result = try JSONDecoder().decode(ProfileSnapshot.self, from: await request("/v1/profiles", method: "POST", body: body))
        applyProfiles(result, for: token)
    }
    func uploadChatData(_ data: Data, kind: String) async throws -> String {
        guard !data.isEmpty, data.count <= 50 * 1024 * 1024,
              ["image", "video", "audio"].contains(kind), kind != "audio" || data.count <= 10 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let reply = try JSONDecoder().decode([String: String].self, from: await request("/v1/media?kind=\(kind)", method: "POST", body: data, contentType: "application/octet-stream"))
        guard let id = reply["id"], id.count == 32 else { throw URLError(.cannotParseResponse) }
        return id
    }
    func loadChatMedia(_ entry: Entry) async {
        let id = entry.body
        guard ["image", "video"].contains(entry.kind), id.count == 32,
              id.allSatisfy({ "0123456789abcdef".contains($0) }),
              chatMedia[id] == nil, loadingChatMedia.insert(id).inserted else { return }
        defer { loadingChatMedia.remove(id) }
        let g = generation
        let directory = chatMediaDirectory
        var files: [URL] = []
        do {
            let data = try await request("/v1/media/\(id)")
            guard !data.isEmpty, data.count <= 50 * 1024 * 1024, !Task.isCancelled, g == generation else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let ext: String
            if entry.kind == "image" {
                guard UIImage(data: data) != nil else { throw URLError(.cannotDecodeContentData) }
                let magic = String(decoding: data.prefix(6), as: UTF8.self)
                ext = magic == "GIF87a" || magic == "GIF89a" ? "gif" : "img"
            } else {
                ext = "mov"
            }
            let full = directory.appendingPathComponent(id + "." + ext)
            try data.write(to: full, options: [.atomic, .completeFileProtection])
            files.append(full)
            var thumbnail = full
            if entry.kind == "video" {
                let asset = AVURLAsset(url: full)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 512, height: 512)
                let (frame, _) = try await generator.image(at: .zero)
                guard let jpeg = UIImage(cgImage: frame).jpegData(compressionQuality: 0.8) else {
                    throw URLError(.cannotDecodeContentData)
                }
                guard !Task.isCancelled, g == generation else { throw CancellationError() }
                thumbnail = directory.appendingPathComponent(id + "-thumb.jpg")
                try jpeg.write(to: thumbnail, options: [.atomic, .completeFileProtection])
                files.append(thumbnail)
            }
            guard !Task.isCancelled, g == generation else { throw CancellationError() }
            chatMedia[id] = PrivateChatMedia(full: full, thumbnail: thumbnail)
        } catch {
            for file in files { try? FileManager.default.removeItem(at: file) }
        }
    }
    func loadVoice(_ payload: VoiceMessagePayload) async {
        guard voiceFiles[payload.media] == nil, loadingVoice.insert(payload.media).inserted else { return }
        defer { loadingVoice.remove(payload.media) }
        let g = generation
        let directory = voiceDirectory
        do {
            let data = try await request("/v1/media/\(payload.media)")
            guard !data.isEmpty, data.count <= 10 * 1024 * 1024, !Task.isCancelled, g == generation else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(payload.media + ".m4a")
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            voiceFiles[payload.media] = file
        } catch { /* the message offers an explicit retry */ }
    }
    private func clearVoiceCache() {
        let old = voiceDirectory
        voiceFiles = [:]
        voiceDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("PChatVoice-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: old)
    }
    private func clearChatMediaCache() {
        let old = chatMediaDirectory
        chatMedia = [:]
        chatMediaDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("PChatMedia-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: old)
    }
    private struct ReplyRelation: Codable {
        let id: String
        let replyTo: String
    }
    func refreshReplies() async {
        guard let c = credentials else { return }
        let g = generation
        if let data = try? await request("/v1/messages/replies"),
           let result = try? JSONDecoder().decode([ReplyRelation].self, from: data),
           credentials?.token == c.token, !Task.isCancelled, g == generation {
            let visible = Set(messages.map(\.id))
            for relation in result where visible.contains(relation.id) {
                replyTargets[relation.id] = relation.replyTo
            }
        }
    }
    private struct ReadSnapshot: Codable {
        let readByPeer: [String]
        let readByMe: [String]
    }
    func refreshReceipts() async {
        guard let c = credentials else { return }
        if let data = try? await request("/v1/messages/read"),
           let result = try? JSONDecoder().decode(ReadSnapshot.self, from: data),
           credentials?.token == c.token, !Task.isCancelled {
            readByPeer.formUnion(result.readByPeer)
            readByMe.formUnion(result.readByMe)
        }
    }
    func markRead(_ id: String) async {
        guard let c = credentials,
              messages.contains(where: { $0.id == id && $0.author != c.user }),
              !readByMe.contains(id), markingRead.insert(id).inserted else { return }
        defer { markingRead.remove(id) }
        do {
            _ = try await request("/v1/messages/read", method: "POST", body: JSONEncoder().encode(["id": id]))
            if credentials?.token == c.token { readByMe.insert(id) }
        } catch { /* retry when the message becomes visible again */ }
    }
    func refresh(silent: Bool = false) async {
        guard credentials != nil else { return }
        let g = generation
        refreshSerial += 1
        let serial = refreshSerial
        do {
            var next = max(messageCursor, clearSequence)
            var staged = messages
            var seen = Set(staged.map(\.id))
            repeat {
                let page = try JSONDecoder().decode(MessagePage.self, from: await request("/v1/messages?after=\(next)"))
                guard !Task.isCancelled, g == generation else { return }
                guard page.next >= next, !page.more || page.next > next else { throw URLError(.cannotParseResponse) }
                for item in page.items where item.created > cutoff {
                    if seen.insert(item.id).inserted { staged.append(item) }
                }
                next = page.next
                if !page.more { break }
            } while !Task.isCancelled
            // A newer request can finish with an older server snapshot. Never
            // replace already committed history or move the cursor backwards.
            guard !Task.isCancelled, g == generation, serial > appliedSerial, next >= messageCursor else { return }
            appliedSerial = serial
            messages = staged
            messageCursor = next
            lastKnownSequence = max(lastKnownSequence, next)
            await refreshProfiles()
            await refreshReceipts()
            await refreshReplies()
            // A feed or city failure must never block committed chat history.
            if let data = try? await request("/v1/feed"), let p = try? JSONDecoder().decode([FeedPost].self, from: data),
               !Task.isCancelled, g == generation, serial == appliedSerial { posts = p }
            if let data = try? await request("/v1/cities"), let c = try? JSONDecoder().decode([City].self, from: data),
               !Task.isCancelled, g == generation, serial == appliedSerial { cities = c }
        } catch {
            if !silent && !Task.isCancelled { self.error = "同步失败，请检查网络。" }
        }
    }
    func liveSync() async {
        var delay = 1
        while !Task.isCancelled {
            guard let c = credentials else { return }
            await refresh(silent: true)
            guard !Task.isCancelled,
                  var components = URLComponents(string: c.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/events"),
                  components.scheme == "https" else { return }
            components.scheme = "wss"
            guard let url = components.url else { return }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(c.token)", forHTTPHeaderField: "Authorization")
            let socket = session.webSocketTask(with: request)
            socket.resume()
            var firstSync = true
            do {
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let event = try await socket.receive()
                        if case .string("sync") = event {
                            delay = 1
                            await refresh(silent: true)
                            if firstSync {
                                firstSync = false
                                Task { await self.outbox.resume(self) }
                            }
                        }
                    }
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
            } catch {}
            socket.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 15)
        }
    }
    func send(_ body:String, kind:String = "text", post:Bool = false) async { guard !body.isEmpty,!busy else {return}; busy = true; defer {busy = false}; do { let e = Entry(id:UUID().uuidString,author:"",kind:kind,body:body,created:""); _ = try await request(post ? "/v1/posts":"/v1/messages",method:"POST",body:JSONEncoder().encode(e)); await refresh() } catch {self.error = "发送失败，请重试。"} }
    @discardableResult func sendText(_ value: String, post: Bool) async -> Bool {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !busy else { return false }
        busy = true
        defer { busy = false }
        do {
            let e = pendingText[post].flatMap { $0.body == value ? $0 : nil } ?? Entry(id: UUID().uuidString, author: "", kind: "text", body: value, created: "")
            pendingText[post] = e
            _ = try await request(post ? "/v1/posts" : "/v1/messages", method: "POST", body: JSONEncoder().encode(e))
            pendingText.removeValue(forKey: post)
            await refresh(silent: true)
            return true
        } catch { self.error = "发送失败，请重试。"; return false }
    }
    func upload(_ item:PhotosPickerItem, post:Bool) async { guard !busy else {return}; busy = true; defer {busy = false}; do { guard let data = try await item.loadTransferable(type:Data.self), data.count <= 50*1024*1024 else {self.error = "文件读取失败或超过50 MB";return}; let kind = item.supportedContentTypes.contains(where:{$0.conforms(to:.movie)}) ? "video":"image"; let reply = try JSONDecoder().decode([String:String].self,from:await request("/v1/media?kind=\(kind)",method:"POST",body:data,contentType:"application/octet-stream")); guard let id = reply["id"] else {throw URLError(.cannotParseResponse)}; let e = Entry(id:UUID().uuidString,author:"",kind:kind,body:id,created:""); _ = try await request(post ? "/v1/posts":"/v1/messages",method:"POST",body:JSONEncoder().encode(e)); await refresh() } catch {self.error = "媒体发送失败。"} }
    func uploadFeedMedia(_ item: PhotosPickerItem) async throws -> FeedMedia {
        guard let data = try await item.loadTransferable(type: Data.self), data.count <= 50 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let kind = item.supportedContentTypes.contains { $0.conforms(to: .movie) } ? "video" : "image"
        let uploadData: Data
        if kind == "image" {
            uploadData = try await Task.detached(priority: .userInitiated) {
                try FeedPhotoPreparation.prepare(data)
            }.value
        } else {
            uploadData = data
        }
        let id = try await uploadChatData(uploadData, kind: kind)
        return FeedMedia(id: id, kind: kind)
    }
    func publishFeed(_ draft: FeedDraft) async -> Bool {
        do {
            _ = try await request("/v1/feed", method: "POST", body: JSONEncoder().encode(draft))
            await refresh(silent: true)
            return true
        } catch { self.error = "发布失败，请保留草稿重试。"; return false }
    }
    func setLike(_ post: FeedPost) async {
        guard let user = credentials?.user else { return }
        do {
            _ = try await request("/v1/feed/like", method: "POST", body: JSONEncoder().encode(LikeInput(post: post.id, liked: !post.likes.contains(user))))
            await refresh(silent: true)
        } catch { self.error = "操作失败，请重试。" }
    }
    func comment(_ input: CommentInput) async -> Bool {
        do {
            _ = try await request("/v1/feed/comment", method: "POST", body: JSONEncoder().encode(input))
            await refresh(silent: true)
            return true
        } catch { self.error = "评论发送失败，请重试。"; return false }
    }
    func clear() async {
        generation += 1
        historyEpoch += 1
        // Clear the already-synced history even offline. Unseen server messages
        // beyond this cursor can arrive at the next sync. Never delete remote data.
        let boundary = max(clearSequence, max(messageCursor, lastKnownSequence))
        clearSequence = boundary
        messageCursor = boundary
        pendingText.removeValue(forKey: false)
        messages = []
        clearVoiceCache()
        clearChatMediaCache()
        replyTargets = [:]
        URLCache.shared.removeAllCachedResponses()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ImageCache.default.clearCache { continuation.resume() }
        }
    }
    func restore() async {
        generation += 1
        cutoff = ""
        clearSequence = 0
        messageCursor = 0
        messages = []
        replyTargets = [:]
        await refresh()
    }
    func report(_ c:City) async { do { _ = try await request("/v1/presence",method:"POST",body:JSONEncoder().encode(c)); await refresh() } catch {self.error = "城市同步失败。"} }
}
@MainActor final class Locator: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var active = false
    private var revision = 0
    var onCity: ((City) -> Void)?
    var onRevoked: (() -> Void)?
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }
    func locate() {
        active = true
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: onRevoked?()
        @unknown default: break
        }
    }
    func stop() {
        active = false
        revision += 1
        manager.stopUpdatingLocation()
        geocoder.cancelGeocode()
    }
    private var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.active else { return }
            if self.authorized { self.manager.requestLocation() }
            else if self.manager.authorizationStatus != .notDetermined {
                self.stop()
                self.onRevoked?()
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 15000,
              abs(loc.timestamp.timeIntervalSinceNow) <= 120 else { return }
        Task { @MainActor in
            guard self.active, self.authorized else { return }
            self.revision += 1
            let revision = self.revision
            self.geocoder.cancelGeocode()
            guard let p = try? await self.geocoder.reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "zh_CN")).first,
                  let country = p.isoCountryCode, let area = p.administrativeArea, let name = p.locality,
                  self.active, self.authorized, revision == self.revision else { return }
            self.onCity?(City(id: [country, area, name].joined(separator: "/"), name: name, first: "", source: "automatic"))
        }
    }
}
enum PChatBuild {
    #if PCHAT_TEST_COPY
    static let isTestCopy = true
    #else
    static let isTestCopy = false
    #endif
}
@MainActor final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @Published var token = ""
    @Published private(set) var notificationTap = 0
    @Published private(set) var registrationFailed = false
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { notificationTap += 1 }
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        registrationFailed = false
        token = deviceToken.map { String(format: "%02x", $0) }.joined()
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Messaging works without notification permission or an APNs entitlement.
        registrationFailed = true
        token = ""
    }
    func activate() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral
        if settings.authorizationStatus == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
        if allowed { registrationFailed = false; UIApplication.shared.registerForRemoteNotifications() }
        else { UIApplication.shared.unregisterForRemoteNotifications(); token = "" }
        return allowed
    }
}
@main struct MorrowApp: App {
    @StateObject private var store=Store()
    @UIApplicationDelegateAdaptor(PushDelegate.self) private var push
    var body: some Scene { WindowGroup { Root().environmentObject(store).environmentObject(push).tint(Color(red: 0.145, green: 0.827, blue: 0.4)).preferredColorScheme(.light) } }
}
struct Root: View {
    @EnvironmentObject var push: PushDelegate
    @EnvironmentObject var store:Store; @Environment(\.scenePhase) var scene; @State private var tab=0; @StateObject private var locator=Locator(); @AppStorage("cityEnabled") private var cityEnabled=false
    var body:some View { Group { if store.credentials == nil {Setup()} else {TabView(selection:$tab){ NavigationStack{PChatConversation(outbox: store.outbox)}.tabItem{Label("消息",systemImage:"message")}.tag(0); NavigationStack{Daily()}.tabItem{Label("日常",systemImage:"circle.dashed")}.tag(1); NavigationStack{Footprints().environmentObject(locator)}.tabItem{Label("时光",systemImage:"map")}.tag(2)}} }.task(id:"\(scene)-\(store.credentials?.user ?? "")"){guard scene == .active, store.credentials != nil else{return}; await store.liveSync()}
        .task(id: "outbox-\(scene)-\(store.credentials?.user ?? "")") {
            guard scene == .active, store.credentials != nil else { return }
            await store.outbox.resume(store)
        }
        .task(id: "city-\(scene)-\(store.credentials?.user ?? "")-\(cityEnabled)") {
            guard scene == .active, store.credentials != nil else { locator.stop(); return }
            locator.onCity = { city in
                guard UserDefaults.standard.bool(forKey: "cityEnabled") else { return }
                Task { await store.report(city) }
            }
            locator.onRevoked = {
                cityEnabled = false
            }
            guard cityEnabled else {
                locator.stop()
                // Retry revocation on network failure while the app is active.
                while !Task.isCancelled {
                    do { _ = try await store.request("/v1/presence", method: "DELETE"); return }
                    catch { try? await Task.sleep(for: .seconds(15)) }
                }
                return
            }
            while !Task.isCancelled {
                locator.locate()
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .task(id: "\(scene)-\(store.credentials?.user ?? "")") {
            guard !PChatBuild.isTestCopy, scene == .active, store.credentials != nil else { return }
            if !(await push.activate()), !Task.isCancelled {
                _ = try? await store.request("/v1/push/device", method: "DELETE")
            }
        }
        .task(id: "\(scene)-\(store.credentials?.user ?? "")-\(push.token)") {
            guard !PChatBuild.isTestCopy, scene == .active, store.credentials != nil, !push.token.isEmpty else { return }
            let token = push.token
            let data = try? JSONEncoder().encode(["token":token])
            while !Task.isCancelled {
                do { _ = try await store.request("/v1/push/device", method:"POST", body:data); return }
                catch { try? await Task.sleep(for: .seconds(15)) }
            }
        }
        .onChange(of: push.notificationTap, initial: true) { _, value in
            if value > 0 { tab = 0; Task { await store.refresh(silent: true) } }
        }.alert("PChat",isPresented:Binding(get:{!store.error.isEmpty},set:{if !$0{store.error=""}})){Button("好",role:.cancel){store.error=""}}message:{Text(store.error)} }
}
struct Setup: View { @EnvironmentObject var store:Store; @State var endpoint=""; @State var token=""; @State var user="1"; var body:some View { Form {Section("PChat") {Text("仅首次设备配置，不开放注册。") ; TextField("HTTPS 服务地址",text:$endpoint).textInputAutocapitalization(.never).autocorrectionDisabled(); SecureField("设备访问密钥",text:$token); Picker("设备",selection:$user){Text("我的设备").tag("1");Text("她的设备").tag("2")}; Button("进入 PChat"){store.configure(Credentials(endpoint:endpoint,token:token,user:user));Task{await store.refresh()}}.disabled(!endpoint.hasPrefix("https://") || token.count<32)}}.scrollContentBackground(.hidden).background(paper)} }
// MARK: - Approved visual system
private let warmPaper = Color(red: 0.965, green: 0.969, blue: 0.973)
private let forest = Color(red: 0.067, green: 0.106, blue: 0.129)
private let sage = Color(red: 0.145, green: 0.827, blue: 0.4)
private let gold = Color(red: 0.145, green: 0.827, blue: 0.4)
private let quiet = Color(red: 0.4, green: 0.467, blue: 0.506)

private struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 32, weight: .bold)).foregroundStyle(forest)
            if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(quiet) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}
private struct Avatar: View {
    @EnvironmentObject var store: Store
    let mine: Bool
    var body: some View {
        PChatAvatar(id: mine ? (store.credentials?.user ?? "1") : (store.credentials?.user == "1" ? "2" : "1"))
    }
}
private func shortTime(_ value: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = parser.date(from: value) else { return String(value.prefix(10)) }
    return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
}

struct MediaView: View {
    @EnvironmentObject var store: Store
    var entry: Entry
    var compact = false
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var loading = false
    @State private var failed = false
    @State private var videoRequested = false
    @State private var retry = 0
    @State private var loadGeneration = UUID()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 260, maxHeight: 260)
            } else if let player {
                VideoPlayer(player: player).frame(width: compact ? nil : 240, height: compact ? 130 : 175)
            } else {
                Button {
                    failed = false
                    videoRequested = true
                    retry += 1
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(leaf.opacity(0.65))
                        if loading { ProgressView().tint(ink) }
                        else {
                            VStack(spacing: 7) {
                                Image(systemName: entry.kind == "video" ? "play.circle.fill" : "photo").font(.title)
                                Text(failed ? "加载失败，点击重试" : (entry.kind == "video" ? "播放视频" : "加载图片")).font(.caption)
                            }.foregroundStyle(forest)
                        }
                    }.frame(width: compact ? nil : 220, height: compact ? 110 : 140)
                }.buttonStyle(.plain).disabled(loading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: "\(entry.body)-\(retry)") {
            if entry.kind == "image" || videoRequested { await load() }
        }
        .onDisappear {
            // Invalidate the previous asynchronous request before releasing files.
            loadGeneration = UUID()
            loading = false
            player?.pause()
            player = nil
            if let file { try? FileManager.default.removeItem(at: file) }
            file = nil
            videoRequested = false
        }
    }
    private func load() async {
        guard image == nil, player == nil else { return }
        let generation = UUID()
        loadGeneration = generation
        loading = true
        failed = false
        defer { if loadGeneration == generation { loading = false } }
        var staged: URL?
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        do {
            let data = try await store.request("/v1/media/\(entry.body)", timeout: entry.kind == "image" ? 30 : 60)
            try Task.checkCancellation()
            guard loadGeneration == generation, !data.isEmpty, data.count <= 50 * 1024 * 1024 else { throw URLError(.cannotDecodeContentData) }
            if entry.kind == "image" {
                guard let decoded = UIImage(data: data) else { throw URLError(.cannotDecodeContentData) }
                image = decoded
            } else {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("PChatFeed-" + UUID().uuidString + ".mov")
                staged = url
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                let asset = AVURLAsset(url: url)
                guard try await asset.load(.isPlayable) else { throw URLError(.cannotDecodeContentData) }
                try Task.checkCancellation()
                guard loadGeneration == generation else { return }
                file = url
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                staged = nil
            }
        } catch {
            if !Task.isCancelled, loadGeneration == generation { failed = true; videoRequested = false }
        }
    }
}

struct EntryBody: View {
    var e: Entry
    var compact = false
    var body: some View {
        if e.kind == "image" || e.kind == "video" { MediaView(entry: e, compact: compact) }
        else { Text(e.body).textSelection(.enabled) }
    }
}

struct Chat: View {
    @EnvironmentObject var store: Store
    @State private var draft = ""
    @State private var photo: PhotosPickerItem?
    @State private var confirm = false
    @State private var settings = false
    @FocusState private var typing: Bool
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 15) {
                        if store.messages.isEmpty {
                            Text("从一句问候开始。").font(.subheadline).foregroundStyle(quiet).padding(.top, 48)
                        }
                        ForEach(Array(store.messages.enumerated()), id: \.element.id) { index, message in
                            if index == 0 || String(message.created.prefix(16)) != String(store.messages[index - 1].created.prefix(16)) {
                                Text(shortTime(message.created)).font(.caption2).foregroundStyle(quiet).padding(.top, 3)
                            }
                            messageRow(message).id(message.id)
                        }
                    }.padding(.horizontal, 14).padding(.vertical, 14)
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: store.messages.last?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            composer
        }
        .background(warmPaper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(warmPaper, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("朝暮 · Morrow").font(.system(size: 22, weight: .semibold, design: .serif)).foregroundStyle(forest)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Image(systemName: "gearshape").foregroundStyle(forest) }.accessibilityLabel("设置")
            }
        }
        .sheet(isPresented: $settings) {
            NavigationStack {
                Form {
                    Section("本机聊天记录") {
                        Button("一键清除本机聊天记录", role: .destructive) { confirm = true }
                        Button("恢复服务器记录") { Task { await store.restore() } }
                    }
                    Section { Text("清除只影响当前手机，服务器及对方记录继续保留。").font(.footnote) }
                }
                .navigationTitle("设置")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { settings = false } } }
                .confirmationDialog("清除本机聊天记录？", isPresented: $confirm, titleVisibility: .visible) {
                    Button("清除", role: .destructive) { Task { await store.clear() } }
                } message: { Text("服务器保留历史记录。本机清除已同步消息，尚未同步的消息将在联网后接收。") }
            }
        }
        .onChange(of: photo) { _, selected in
            if let selected { Task { await store.upload(selected, post: false); photo = nil } }
        }
    }
    private func messageRow(_ m: Entry) -> some View {
        let mine = m.author == store.credentials?.user
        let isMedia = m.kind == "image" || m.kind == "video"
        return HStack(alignment: .top, spacing: 8) {
            if mine { Spacer(minLength: 36) } else { Avatar(mine: false) }
            EntryBody(e: m)
                .font(.body)
                .foregroundStyle(mine && !isMedia ? Color.white : Color.primary)
                .padding(isMedia ? 0 : 12)
                .background(isMedia ? Color.clear : (mine ? sage : Color.white), in: RoundedRectangle(cornerRadius: 17))
            if mine { Avatar(mine: true) } else { Spacer(minLength: 36) }
        }
    }
    private var composer: some View {
        HStack(alignment: .bottom, spacing: 9) {
            PhotosPicker(selection: $photo, matching: .any(of: [.images, .videos])) {
                Image(systemName: "plus.circle").font(.title2).frame(width: 44, height: 44)
            }.accessibilityLabel("发送图片或视频").disabled(store.busy)
            TextField("发送消息", text: $draft, axis: .vertical)
                .focused($typing).lineLimit(1...4).padding(.horizontal, 14).padding(.vertical, 11)
                .background(.white, in: RoundedRectangle(cornerRadius: 22))
                .accessibilityLabel("消息输入框")
            Button {
                let value = draft
                Task {
                    if await store.sendText(value, post: false), draft == value { draft = "" }
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 30)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("发送").disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.busy)
        }
        .foregroundStyle(forest)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(warmPaper)
    }
}

struct Daily: View {
    @EnvironmentObject var store: Store
    @State private var editing = false
    @State private var text = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var prepared: [FeedMedia] = []
    @State private var draftID = UUID().uuidString
    @State private var sending = false
    @State private var attempted = false
    @State private var interactionBusy = false
    @State private var commentPost: FeedPost?
    @State private var commentText = ""
    @State private var commentID = UUID().uuidString
    private var validDraft: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    PageHeading(title: "日常", subtitle: "")
                    Button { editing = true } label: {
                        Label("记录", systemImage: "plus").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).frame(height: 38)
                            .background(sage, in: Capsule())
                    }.buttonStyle(.plain).foregroundStyle(.white)
                }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 20)
                if store.posts.isEmpty {
                    Text("还没有日常动态").font(.subheadline).foregroundStyle(quiet)
                        .frame(maxWidth: .infinity).padding(.vertical, 42)
                }
                ForEach(store.posts.reversed()) { post in
                    let mine = post.author == store.credentials?.user
                    let liked = post.likes.contains(store.credentials?.user ?? "")
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 9) {
                            Avatar(mine: mine)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(store.displayName(post.author)).font(.subheadline.weight(.semibold)).foregroundStyle(forest)
                                Text(shortTime(post.created)).font(.caption2).foregroundStyle(quiet)
                            }
                            Spacer()
                        }
                        if !post.text.isEmpty {
                            Text(post.text).font(.body).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                        if !post.media.isEmpty {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: post.media.count == 1 ? 1 : 2), spacing: 8) {
                                ForEach(post.media) { media in
                                    EntryBody(e: Entry(id: media.id, author: post.author, kind: media.kind, body: media.id, created: post.created), compact: true)
                                        .frame(maxWidth: .infinity)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                }
                            }
                        }
                        HStack(spacing: 24) {
                            Button {
                                interactionBusy = true
                                Task { await store.setLike(post); interactionBusy = false }
                            } label: {
                                Label(post.likes.isEmpty ? "赞" : String(post.likes.count), systemImage: liked ? "heart.fill" : "heart")
                                    .foregroundStyle(liked ? ink : quiet)
                            }.disabled(interactionBusy)
                            Button {
                                if commentPost?.id != post.id { commentText = ""; commentID = UUID().uuidString }
                                commentPost = post
                            } label: {
                                Label(post.comments.isEmpty ? "评论" : String(post.comments.count), systemImage: "bubble")
                            }
                        }.font(.subheadline).foregroundStyle(ink).buttonStyle(.plain)
                        if !post.comments.isEmpty {
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(post.comments) { comment in
                                    Text(store.displayName(comment.author) + "：" + comment.text).foregroundStyle(.primary)
                                }
                            }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10).background(warmPaper, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 16)
                    .background(.white)
                    Divider().padding(.leading, 16)
                }
            }
        }
        .background(.white)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $editing) {
            NavigationStack {
                Form {
                    Section {
                        TextField("分享日常…", text: $text, axis: .vertical).lineLimit(3...8).disabled(sending || attempted)
                        PhotosPicker(selection: $photos, maxSelectionCount: 9, matching: .any(of: [.images, .videos])) {
                            Label(photos.isEmpty ? "选择图片或视频" : "已选 \(photos.count) 项", systemImage: "photo")
                        }.disabled(sending || attempted)
                    }
                    if sending { ProgressView("正在发布…") }
                    if attempted && !sending {
                        Section {
                            Text("上次提交结果未确认。可重试相同草稿，避免重复发布。").font(.footnote)
                            Button("放弃草稿", role: .destructive) { resetDraft() }
                        }
                    }
                }
                .navigationTitle("记录")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = false }.disabled(sending) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("发布") { Task { await publish() } }.disabled(!validDraft || sending)
                    }
                }
                .interactiveDismissDisabled(sending)
            }
        }
        .sheet(item: $commentPost) { post in
            NavigationStack {
                Form {
                    TextField("写下评论…", text: $commentText, axis: .vertical).lineLimit(2...5).disabled(interactionBusy)
                }
                .navigationTitle("评论")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { commentPost = nil }.disabled(interactionBusy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("发送") {
                            let input = CommentInput(id: commentID, post: post.id, text: commentText)
                            interactionBusy = true
                            Task {
                                if await store.comment(input) { commentText = ""; commentID = UUID().uuidString; commentPost = nil }
                                interactionBusy = false
                            }
                        }.disabled(interactionBusy || commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .interactiveDismissDisabled(interactionBusy)
                .onChange(of: commentText) { _, _ in commentID = UUID().uuidString }
            }.presentationDetents([.medium])
        }
    }
    @MainActor private func publish() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        do {
            // Keep already uploaded media IDs on failure, so retry uses the same draft.
            while prepared.count < photos.count {
                prepared.append(try await store.uploadFeedMedia(photos[prepared.count]))
            }
            attempted = true
            if await store.publishFeed(FeedDraft(id: draftID, text: text, media: prepared)) {
                resetDraft()
                editing = false
            }
        } catch {
            attempted = true
            store.error = "图片或视频上传失败（每项不超过 50 MB），请重试。"
        }
    }
    private func resetDraft() {
        text = ""; photos = []; prepared = []; attempted = false; draftID = UUID().uuidString
    }
}

struct Footprints: View {
    @EnvironmentObject var store: Store
    @State private var pins: [CityPin] = []
    @State private var cityCenters: [String: CLLocationCoordinate2D] = [:]
    @State private var mapInitialized = false
    @State private var position: MapCameraPosition = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 34.5, longitude: 104), span: MKCoordinateSpan(latitudeDelta: 45, longitudeDelta: 55)))
    @State private var selectedCity: City?
    @AppStorage("cityEnabled") private var cityEnabled = false
    @EnvironmentObject private var locator: Locator
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                PageHeading(title: "时光", subtitle: "我们一起走过的城市")
                Map(position: $position) {
                    ForEach(pins) { pin in
                        Annotation(pin.name, coordinate: pin.coordinate) {
                            Button {
                                selectedCity = store.cities.first { $0.id == pin.id }
                            } label: {
                                ZStack {
                                    Circle().fill(gold.opacity(0.20)).frame(width: 32, height: 32).blur(radius: 4)
                                    Circle().fill(gold.opacity(0.55)).frame(width: 20, height: 20)
                                    Circle().fill(gold).frame(width: 10, height: 10).overlay(Circle().stroke(.white, lineWidth: 1.5))
                                }
                            }.buttonStyle(.plain).accessibilityLabel(pin.name)
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false))
                .frame(height: 310)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("我们一起去过").font(.subheadline).foregroundStyle(quiet)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(store.cities.count.formatted()).font(.system(size: 38, weight: .bold)).foregroundStyle(ink)
                            Text("个城市").font(.subheadline).foregroundStyle(forest)
                        }
                    }
                    Spacer()
                }.padding(16).background(.white, in: RoundedRectangle(cornerRadius: 19))
                if !store.cities.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(store.cities) { c in
                            Button { selectedCity = c } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 12).fill(leaf).frame(width: 48, height: 48)
                                        Image(systemName: "mappin").foregroundStyle(ink)
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(c.name).font(.body.weight(.medium)).foregroundStyle(forest)
                                        Text(c.first.isEmpty ? "历史足迹 · 日期待补录" : String(c.first.prefix(10))).font(.caption).foregroundStyle(quiet)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(quiet)
                                }.padding(12)
                            }.buttonStyle(.plain)
                            if c.id != store.cities.last?.id { Divider().padding(.leading, 72) }
                        }
                    }.background(.white, in: RoundedRectangle(cornerRadius: 19))
                } else {
                    Text("还没有共同城市足迹").font(.subheadline).foregroundStyle(quiet).frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                Toggle("授权同城点亮", isOn: $cityEnabled).tint(sage)
                    .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 12))
                if cityEnabled {
                    Button("更新当前城市") { locator.locate() }.font(.subheadline.weight(.medium)).foregroundStyle(ink)
                }
            }.padding(16)
        }
        .background(warmPaper)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $selectedCity) { city in
            VStack(alignment: .leading, spacing: 12) {
                PageHeading(title: city.name, subtitle: city.first.isEmpty ? "历史足迹 · 日期待补录" : "首次点亮 · " + String(city.first.prefix(10)))
                Text("我们一起走过的城市").font(.subheadline).foregroundStyle(quiet)
                Spacer()
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading).background(warmPaper).presentationDetents([.medium])
        }
        .task(id: store.cities.map(\.id).joined(separator: "|")) {
            var result: [CityPin] = []
            for city in store.cities {
                if Task.isCancelled { return }
                if let coordinate = cityCenters[city.id] {
                    result.append(CityPin(id: city.id, name: city.name, coordinate: coordinate))
                    continue
                }
                let address = city.id.contains("/") ? city.id.replacingOccurrences(of: "/", with: " ") : city.name
                if let p = try? await CLGeocoder().geocodeAddressString(address).first, let coordinate = p.location?.coordinate, !Task.isCancelled {
                    cityCenters[city.id] = coordinate
                    result.append(CityPin(id: city.id, name: city.name, coordinate: coordinate))
                }
            }
            guard !Task.isCancelled else { return }
            pins = result
            if !mapInitialized, !result.isEmpty {
                mapInitialized = true
                if result.count == 1, let coordinate = result.first?.coordinate {
                    position = .region(MKCoordinateRegion(center: coordinate, span: MKCoordinateSpan(latitudeDelta: 8, longitudeDelta: 8)))
                } else { position = .automatic }
            }
        }
    }
}
struct CityPin: Identifiable { var id: String; var name: String; var coordinate: CLLocationCoordinate2D }
