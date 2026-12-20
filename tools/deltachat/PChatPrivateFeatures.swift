// PChat private feature port from ios/Morrow/MorrowApp.swift.
// PChatFeatureDaily and PChatFeatureFootprints preserve the original layout and service API.
// This module does not read or write the retired Morrow chat endpoints.
import SwiftUI
import UIKit
import PhotosUI
import MapKit
import Security
import CoreLocation
import AVKit
import UniformTypeIdentifiers
import CoreGraphics
import ImageIO
import Combine

struct PChatFeatureEntry: Codable, Identifiable { var id: String; var author: String; var kind: String; var body: String; var created: String; var replyTo: String? = nil }
struct PChatFeatureFeedMedia: Codable, Identifiable { var id: String; var kind: String }
struct PChatFeatureFeedComment: Codable, Identifiable { var id: String; var author: String; var text: String; var created: String }
struct PChatFeatureFeedPost: Codable, Identifiable {
    var id: String
    var author: String
    var created: String
    var text: String
    var media: [PChatFeatureFeedMedia]
    var likes: [String]
    var comments: [PChatFeatureFeedComment]
}
struct PChatFeatureFeedDraft: Codable { var id: String; var text: String; var media: [PChatFeatureFeedMedia] }
struct PChatFeatureLikeInput: Codable { var post: String; var liked: Bool }
struct PChatFeatureCommentInput: Codable { var id: String; var post: String; var text: String }
struct PChatFeatureCity: Codable, Identifiable { var id: String; var name: String; var first: String; var source: String }
struct PChatFeatureCredentials: Codable, Equatable { var endpoint: String; var token: String; var user: String }
struct PChatFeaturePersonProfile: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let avatar: String
}
struct PChatFeatureProfileSnapshot: Codable {
    let me: String
    let profiles: [PChatFeaturePersonProfile]
}

private let pchatBusinessSlot = Bundle.main.object(forInfoDictionaryKey: "PChatBusinessAccountSlot") as? String

private let pchatFeatureService = pchatBusinessSlot == "2" ? "Morrow.PChat.Business.2" : "Morrow"

private func featureReadCredentials() -> PChatFeatureCredentials? {
    guard pchatFeatureService != "Morrow" else { return featureReadCredentials(service: "Morrow") }
    // Keep the legacy identity usable until a server-verified replacement has been saved.
    return featureReadCredentials(service: pchatFeatureService) ?? featureReadCredentials(service: "Morrow")
}

private func featureReadCredentials(service: String) -> PChatFeatureCredentials? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: "device",
        kSecReturnData as String: true
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let data = result as? Data else { return nil }
    return try? JSONDecoder().decode(PChatFeatureCredentials.self, from: data)
}
private func featureWriteCredentials(_ value: PChatFeatureCredentials) throws {
    guard let url = URL(string: value.endpoint), url.scheme == "https", url.host != nil,
          value.token.count >= 32, ["1", "2"].contains(value.user) else { throw URLError(.badURL) }
    let data = try JSONEncoder().encode(value)
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: pchatFeatureService,
        kSecAttrAccount as String: "device"
    ]
    let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if update == errSecItemNotFound {
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else { throw URLError(.cannotWriteToFile) }
    } else if update != errSecSuccess { throw URLError(.cannotWriteToFile) }
}


private final class PChatActivationTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private func featureActivationEndpoint(_ input: String) -> URL? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var parts = URLComponents(string: trimmed), parts.scheme == "https",
          let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
          parts.query == nil, parts.fragment == nil else { return nil }
    while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
    return parts.url
}

@available(iOS 17.0, *)
@MainActor final class PChatFeatureStore: ObservableObject {
    @Published private(set) var credentials: PChatFeatureCredentials? = featureReadCredentials()
    @Published var posts: [PChatFeatureFeedPost] = []
    @Published var cities: [PChatFeatureCity] = []
    @Published var profiles: [PChatFeaturePersonProfile] = []
    @Published var error = ""
    private let session = URLSession(configuration: .ephemeral)
    private let photoSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 45
        return URLSession(configuration: config)
    }()
    private var refreshSerial = 0
    private var appliedSerial = 0

    // Called by the eventual private activation flow, never by a public sign-up.
    func activate(_ c: PChatFeatureCredentials) throws {
        try featureWriteCredentials(c)
        credentials = c
        posts = []; cities = []; profiles = []
        refreshSerial += 1
        appliedSerial = refreshSerial
    }

    func bindPurpleBusinessAccount(_ secret: String, firstInstallEndpoint: String? = nil) async throws {
        let previous = credentials
        guard pchatBusinessSlot == "2", previous?.user != "2" else {
            throw URLError(.userAuthenticationRequired)
        }
        let token = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (32...256).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) }),
              let endpoint = featureActivationEndpoint(previous?.endpoint ?? firstInstallEndpoint ?? "") else {
            throw URLError(.userAuthenticationRequired)
        }
        let url = endpoint.appendingPathComponent("v1").appendingPathComponent("profiles")
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // Refuse redirects so the private account token cannot be forwarded.
        let verification = URLSession(configuration: .ephemeral, delegate: PChatActivationTransport(), delegateQueue: nil)
        defer { verification.finishTasksAndInvalidate() }
        let (data, response) = try await verification.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url == url, credentials == previous,
              let profile = try? JSONDecoder().decode(PChatFeatureProfileSnapshot.self, from: data),
              profile.me == "2", profile.profiles.count == 2,
              Set(profile.profiles.map(\.id)) == Set(["1", "2"]) else {
            throw URLError(.userAuthenticationRequired)
        }
        try activate(PChatFeatureCredentials(endpoint: endpoint.absoluteString, token: token, user: "2"))
        profiles = profile.profiles
    }

    private func configure(_ c: PChatFeatureCredentials) {
        do { try featureWriteCredentials(c); credentials = c }
        catch { self.error = "专属身份无法保存，请重试。" }
    }
    func request(_ path: String, method: String = "GET", body: Data? = nil, contentType: String = "application/json",
                 timeout: TimeInterval = 60, photo: Bool = false) async throws -> Data {
        guard let c = credentials, let url = URL(string:c.endpoint.trimmingCharacters(in:CharacterSet(charactersIn:"/"))+path),url.scheme == "https" else {throw URLError(.badURL)}
        var r = URLRequest(url:url, timeoutInterval: timeout)
        r.httpMethod = method
        r.setValue("Bearer \(c.token)",forHTTPHeaderField:"Authorization")
        r.setValue(contentType,forHTTPHeaderField:"Content-Type")
        r.httpBody = body
        let (data, response) = try await (photo ? photoSession : session).data(for: r)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
    func displayName(_ id: String, fallback: String? = nil) -> String {
        if let p = profiles.first(where: { $0.id == id }), !p.name.isEmpty { return p.name }
        if let fallback, !fallback.isEmpty { return fallback }
        return id == credentials?.user ? "我" : "对方"
    }
    private func applyProfiles(_ snapshot: PChatFeatureProfileSnapshot, for token: String) {
        guard let c = credentials, c.token == token,
              ["1", "2"].contains(snapshot.me),
              snapshot.profiles.count == 2, Set(snapshot.profiles.map(\.id)) == Set(["1", "2"]) else { return }
        profiles = snapshot.profiles
        if c.user != snapshot.me {
            configure(PChatFeatureCredentials(endpoint: c.endpoint, token: c.token, user: snapshot.me))
        }
    }
    func refreshProfiles() async {
        guard let token = credentials?.token else { return }
        if let data = try? await request("/v1/profiles"),
           let result = try? JSONDecoder().decode(PChatFeatureProfileSnapshot.self, from: data),
           !Task.isCancelled {
            applyProfiles(result, for: token)
        }
    }
    func uploadFeatureData(_ data: Data, kind: String) async throws -> String {
        guard !data.isEmpty, data.count <= 50 * 1024 * 1024,
              ["image", "video"].contains(kind) else { throw URLError(.dataLengthExceedsMaximum) }
        let reply = try JSONDecoder().decode([String: String].self, from: await request("/v1/media?kind=\(kind)", method: "POST", body: data, contentType: "application/octet-stream"))
        guard let id = reply["id"], id.count == 32 else { throw URLError(.cannotParseResponse) }
        return id
    }

    func refresh(silent: Bool = false) async {
        guard let c = credentials else { return }
        refreshSerial += 1
        let serial = refreshSerial
        await refreshProfiles()
        async let feedData = request("/v1/feed")
        async let cityData = request("/v1/cities")
        let feed = try? await JSONDecoder().decode([PChatFeatureFeedPost].self, from: feedData)
        let cities = try? await JSONDecoder().decode([PChatFeatureCity].self, from: cityData)
        guard !Task.isCancelled, credentials?.token == c.token,
              serial > appliedSerial else { return }
        appliedSerial = serial
        if let feed { posts = feed }
        if let cities { self.cities = cities }
        if !silent && (feed == nil || cities == nil) { error = "日常或时光同步失败，请重试。" }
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
            do {
                try await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        let event = try await socket.receive()
                        guard credentials?.token == c.token else { return }
                        if case .string("sync") = event {
                            delay = 1
                            await refresh(silent: true)
                        }
                    }
                } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
            } catch {}
            socket.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { return }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 15)
        }
    }
    func uploadFeedMedia(_ item: PhotosPickerItem) async throws -> PChatFeatureFeedMedia {
        guard let data = try await item.loadTransferable(type: Data.self), data.count <= 50 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        let kind = item.supportedContentTypes.contains { $0.conforms(to: .movie) } ? "video" : "image"
        let uploadData: Data
        if kind == "image" {
            uploadData = try await Task.detached(priority: .userInitiated) {
                try PChatFeaturePhotoPreparation.prepare(data)
            }.value
        } else {
            uploadData = data
        }
        let id = try await uploadFeatureData(uploadData, kind: kind)
        return PChatFeatureFeedMedia(id: id, kind: kind)
    }
    func publishFeed(_ draft: PChatFeatureFeedDraft) async -> Bool {
        do {
            _ = try await request("/v1/feed", method: "POST", body: JSONEncoder().encode(draft))
            await refresh(silent: true)
            return true
        } catch { self.error = "发布失败，请保留草稿重试。"; return false }
    }
    func canDelete(_ post: PChatFeatureFeedPost) -> Bool {
        guard let current = credentials?.user, current == pchatBusinessSlot else { return false }
        return post.author == current
    }

    func deletePost(_ post: PChatFeatureFeedPost) async {
        guard canDelete(post), let token = credentials?.token else { return }
        do {
            _ = try await request("/v1/feed", method: "DELETE",
                                  body: JSONEncoder().encode(["id": post.id]), timeout: 15)
            guard credentials?.token == token else { return }
            // A poll begun before the deletion was acknowledged must not restore this row.
            appliedSerial = refreshSerial
            posts.removeAll { $0.id == post.id }
            await refresh(silent: true)
        } catch {
            guard credentials?.token == token else { return }
            self.error = "未确认删除。请刷新日常后再试。"
        }
    }

    func setLike(_ post: PChatFeatureFeedPost) async {
        guard let user = credentials?.user else { return }
        do {
            _ = try await request("/v1/feed/like", method: "POST", body: JSONEncoder().encode(PChatFeatureLikeInput(post: post.id, liked: !post.likes.contains(user))))
            await refresh(silent: true)
        } catch { self.error = "操作失败，请重试。" }
    }
    func comment(_ input: PChatFeatureCommentInput) async -> Bool {
        do {
            _ = try await request("/v1/feed/comment", method: "POST", body: JSONEncoder().encode(input))
            await refresh(silent: true)
            return true
        } catch { self.error = "评论发送失败，请重试。"; return false }
    }
    func report(_ city: PChatFeatureCity) async -> Bool {
        do {
            _ = try await request("/v1/presence", method: "POST", body: JSONEncoder().encode(city), timeout: 12)
            await refresh(silent: true)
            return true
        } catch {
            return false
        }
    }
}
@available(iOS 17.0, *)
@MainActor final class PChatFeatureLocator: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var active = false
    private var resolving = false
    private var revision = 0
    @Published private(set) var status = ""
    private var localDeadline: Task<Void, Never>?
    var onCity: ((PChatFeatureCity) -> Void)?
    var onRevoked: (() -> Void)?
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }
    func locate() {
        active = true
        switch manager.authorizationStatus {
        case .notDetermined:
            status = "请允许 App 使用定位。"
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            requestCity()
        case .denied, .restricted:
            onRevoked?()
        @unknown default:
            status = "当前无法使用定位。"
        }
    }

    private func requestCity() {
        guard !resolving else { return }
        resolving = true
        status = "正在识别当前城市…"
        revision += 1
        let expected = revision
        localDeadline?.cancel()
        localDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, self.revision == expected else { return }
            self.revision += 1
            self.resolving = false
            self.manager.stopUpdatingLocation()
            self.geocoder.cancelGeocode()
            self.status = "定位超时，点「更新当前城市」重试。"
        }
        manager.requestLocation()
    }

    private func finishLocation() {
        localDeadline?.cancel()
        localDeadline = nil
        resolving = false
    }

    func showWrongBusinessAccount() {
        status = "请先校正紫版身份，再上报城市。"
    }

    func showReportResult(_ city: PChatFeatureCity, sent: Bool) {
        guard active, authorized, !resolving, status == "已识别：\(city.name)，正在同步…" else { return }
        status = sent ? "已上报：\(city.name)。双方同城才会点亮。" : "城市同步失败，点「更新当前城市」重试。"
    }

    func stop() {
        active = false
        revision += 1
        finishLocation()
        status = ""
        manager.stopUpdatingLocation()
        geocoder.cancelGeocode()
    }
    private var authorized: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.active else { return }
            if self.authorized { self.requestCity() }
            else if self.manager.authorizationStatus != .notDetermined {
                self.stop()
                self.onRevoked?()
            }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.active, self.resolving else { return }
            self.revision += 1
            self.geocoder.cancelGeocode()
            self.finishLocation()
            self.status = "没取得定位，点「更新当前城市」重试。"
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard self.active, self.authorized, self.resolving else { return }
            let revision = self.revision
            guard let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 15000,
                  abs(loc.timestamp.timeIntervalSinceNow) <= 120 else {
                self.finishLocation()
                self.status = "定位范围太大，暂时不能确认城市。"
                return
            }
            let placemark = try? await self.geocoder.reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "zh_CN")).first
            guard self.active, self.authorized, revision == self.revision else { return }
            self.finishLocation()
            guard let p = placemark, let country = p.isoCountryCode, let area = p.administrativeArea else {
                self.status = "没识别到城市，点「更新当前城市」重试。"
                return
            }
            var name = p.locality
            // Use an explicit city returned by the geocoder, never guess from a district name.
            if country == "CN", let parent = p.subAdministrativeArea, parent.hasSuffix("市"),
               name == nil || name?.hasSuffix("区") == true || name?.hasSuffix("县") == true {
                name = parent
            }
            guard let name, !name.isEmpty else {
                self.status = "没识别到城市，点「更新当前城市」重试。"
                return
            }
            self.status = "已识别：\(name)，正在同步…"
            self.onCity?(PChatFeatureCity(id: [country, area, name].joined(separator: "/"), name: name, first: "", source: "automatic"))
        }
    }
}

private let ink = Color(red: 0.027, green: 0.478, blue: 0.333)
private let leaf = Color(red: 0.851, green: 0.992, blue: 0.827)
private let pchatMuted = Color(red: 0.4, green: 0.467, blue: 0.506)
// MARK: - Approved visual system
private let warmPaper = Color(red: 0.965, green: 0.969, blue: 0.973)
private let forest = Color(red: 0.067, green: 0.106, blue: 0.129)
private let sage = Color(red: 0.145, green: 0.827, blue: 0.4)
private let gold = Color(red: 0.145, green: 0.827, blue: 0.4)
private let quiet = Color(red: 0.4, green: 0.467, blue: 0.506)

private struct PChatFeaturePageHeading: View {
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
struct PChatLocalDailyProfile {
    var name: String? = nil
    var avatar: UIImage? = nil
}

struct PChatLocalDailyProfiles {
    var own = PChatLocalDailyProfile()
    var other = PChatLocalDailyProfile()
}
private func shortTime(_ value: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = parser.date(from: value) else { return String(value.prefix(10)) }
    return Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(date: .abbreviated, time: .shortened)
}

@available(iOS 17.0, *)
struct PChatFeatureMediaView: View {
    @EnvironmentObject var store: PChatFeatureStore
    var entry: PChatFeatureEntry
    var compact = false
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var loading = false
    @State private var loadError: String?
    @State private var videoRequested = false
    @State private var retry = 0
    @State private var loadGeneration = UUID()

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: compact ? 180 : 260, maxHeight: compact ? 180 : 260)
            } else if let player {
                VideoPlayer(player: player).frame(width: compact ? nil : 240, height: compact ? 130 : 175)
            } else {
                Button {
                    loadError = nil
                    videoRequested = true
                    retry += 1
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(leaf.opacity(0.65))
                        if loading { ProgressView().tint(ink) }
                        else {
                            VStack(spacing: 7) {
                                Image(systemName: entry.kind == "video" ? "play.circle.fill" : "photo").font(.title)
                                Text(loadError ?? (entry.kind == "video" ? "播放视频" : "加载图片")).font(.caption)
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
        loadError = nil
        let photo = entry.kind == "image"
        // Keep the spinner deadline independent of the transport and decoder.
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(photo ? 46 : 65))
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loadGeneration = UUID()
            loading = false
            loadError = "加载超时，点此重试"
            videoRequested = false
        }
        defer {
            watchdog.cancel()
            if loadGeneration == generation { loading = false }
        }
        var staged: URL?
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        do {
            let isPhoto = entry.kind == "image"
            let data = try await store.request("/v1/media/\(entry.body)", timeout: isPhoto ? 12 : 60, photo: isPhoto)
            try Task.checkCancellation()
            guard loadGeneration == generation, !data.isEmpty, data.count <= 50 * 1024 * 1024 else { throw URLError(.cannotDecodeContentData) }
            if entry.kind == "image" {
                let preview = await Task.detached(priority: .userInitiated) {
                    PChatFeaturePhotoPreparation.preview(data)
                }.value
                try Task.checkCancellation()
                guard loadGeneration == generation, let preview else { throw URLError(.cannotDecodeContentData) }
                image = UIImage(cgImage: preview)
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
            guard !Task.isCancelled, loadGeneration == generation else { return }
            loadError = switch (error as? URLError)?.code {
            case .timedOut, .networkConnectionLost, .notConnectedToInternet:
                "网络不稳，点此重试"
            case .cannotDecodeContentData:
                photo ? "照片无法读取，点此重试" : "视频无法读取，点此重试"
            default:
                "下载失败，点此重试"
            }
            videoRequested = false
        }
    }
}

@available(iOS 17.0, *)
struct PChatFeatureEntryBody: View {
    var e: PChatFeatureEntry
    var compact = false
    var body: some View {
        if e.kind == "image" || e.kind == "video" { PChatFeatureMediaView(entry: e, compact: compact) }
        else { Text(e.body).textSelection(.enabled) }
    }
}

@available(iOS 17.0, *)
@MainActor
struct PChatFeatureProfileAvatar: View {
    @EnvironmentObject private var store: PChatFeatureStore
    let id: String
    var size: CGFloat = 34
    var fallback: UIImage? = nil
    @State private var image: UIImage?
    private var avatar: String { store.profiles.first { $0.id == id }?.avatar ?? "" }
    var body: some View {
        Group {
            if let image = image ?? fallback {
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

@available(iOS 17.0, *)
struct PChatFeatureDaily: View {
    @EnvironmentObject var store: PChatFeatureStore
    let localProfiles: @MainActor () -> PChatLocalDailyProfiles
    @State private var profileFallbacks = PChatLocalDailyProfiles()

    private func fallback(for author: String) -> PChatLocalDailyProfile {
        guard let current = store.credentials?.user, current == pchatBusinessSlot,
              ["1", "2"].contains(author) else { return PChatLocalDailyProfile() }
        return author == current ? profileFallbacks.own : profileFallbacks.other
    }
    @State private var editing = false
    @State private var text = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var prepared: [PChatFeatureFeedMedia] = []
    @State private var draftID = UUID().uuidString
    @State private var sending = false
    @State private var attempted = false
    @State private var interactionBusy = false
    @State private var deleteCandidate: PChatFeatureFeedPost?
    @State private var deletePrompt = false
    @State private var commentPost: PChatFeatureFeedPost?
    @State private var commentText = ""
    @State private var commentID = UUID().uuidString
    private var validDraft: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    PChatFeaturePageHeading(title: "日常", subtitle: "")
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
                    let local = fallback(for: post.author)
                    let liked = post.likes.contains(store.credentials?.user ?? "")
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 9) {
                            PChatFeatureProfileAvatar(id: post.author, fallback: local.avatar)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(store.displayName(post.author, fallback: local.name))
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(forest)
                                Text(shortTime(post.created)).font(.caption2).foregroundStyle(quiet)
                            }
                            Spacer()
                            if store.canDelete(post) {
                                Button {
                                    deleteCandidate = post
                                    deletePrompt = true
                                } label: {
                                    Text("删除记录").font(.caption)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(quiet)
                                .disabled(interactionBusy)
                            }
                        }
                        if !post.text.isEmpty {
                            Text(post.text).font(.body).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                        if !post.media.isEmpty {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: post.media.count == 1 ? 1 : 2), spacing: 8) {
                                ForEach(post.media) { media in
                                    PChatFeatureEntryBody(e: PChatFeatureEntry(id: media.id, author: post.author, kind: media.kind, body: media.id, created: post.created), compact: true)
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
                                    let name = store.displayName(comment.author, fallback: fallback(for: comment.author).name)
                                    Text(name + "：" + comment.text).foregroundStyle(.primary)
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
        .onAppear { profileFallbacks = localProfiles() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            profileFallbacks = localProfiles()
        }
        .confirmationDialog("删除这条日常？", isPresented: $deletePrompt, titleVisibility: .visible, presenting: deleteCandidate) { post in
            Button("取消", role: .cancel) { deleteCandidate = nil }
            Button("删除", role: .destructive) {
                deleteCandidate = nil
                interactionBusy = true
                Task {
                    await store.deletePost(post)
                    interactionBusy = false
                }
            }
        } message: { _ in
            Text("删除后，这条记录会从双方的日常里消失。")
        }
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
                            let input = PChatFeatureCommentInput(id: commentID, post: post.id, text: commentText)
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
            if await store.publishFeed(PChatFeatureFeedDraft(id: draftID, text: text, media: prepared)) {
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

@available(iOS 17.0, *)
struct PChatFeatureFootprints: View {
    @EnvironmentObject var store: PChatFeatureStore
    @State private var pins: [PChatFeatureCityPin] = []
    @State private var cityCenters: [String: CLLocationCoordinate2D] = [:]
    @State private var mapInitialized = false
    @State private var position: MapCameraPosition = .region(MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 34.5, longitude: 104),
        span: MKCoordinateSpan(latitudeDelta: 45, longitudeDelta: 55)
    ))
    @State private var selectedCity: PChatFeatureCity?
    @State private var correctingPurpleAccount = false
    @AppStorage("cityEnabled") private var cityEnabled = false
    @EnvironmentObject private var locator: PChatFeatureLocator
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                PChatFeaturePageHeading(title: "时光", subtitle: "我们一起走过的城市")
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
                if pchatBusinessSlot == "2", store.credentials?.user == "1" {
                    Button("校正紫版身份") { correctingPurpleAccount = true }
                        .font(.subheadline.weight(.medium)).foregroundStyle(ink)
                    Text("紫版目前使用账号 1；请绑定账号 2。").font(.footnote).foregroundStyle(quiet)
                }
                if cityEnabled {
                    Button("更新当前城市") { locator.locate() }.font(.subheadline.weight(.medium)).foregroundStyle(ink)
                    if !locator.status.isEmpty {
                        Text(locator.status).font(.footnote).foregroundStyle(quiet)
                    }
                }
            }.padding(16)
        }
        .background(warmPaper)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $correctingPurpleAccount) {
            PChatPurpleBusinessRepair(store: store)
        }
        .sheet(item: $selectedCity) { city in
            VStack(alignment: .leading, spacing: 12) {
                PChatFeaturePageHeading(title: city.name, subtitle: city.first.isEmpty ? "历史足迹 · 日期待补录" : "首次点亮 · " + String(city.first.prefix(10)))
                Text("我们一起走过的城市").font(.subheadline).foregroundStyle(quiet)
                Spacer()
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading).background(warmPaper).presentationDetents([.medium])
        }
        .task(id: store.cities.map(\.id).joined(separator: "|")) {
            var result: [PChatFeatureCityPin] = []
            for city in store.cities {
                if Task.isCancelled { return }
                if let coordinate = cityCenters[city.id] {
                    result.append(PChatFeatureCityPin(id: city.id, name: city.name, coordinate: coordinate))
                    continue
                }
                let address = city.id.contains("/") ? city.id.replacingOccurrences(of: "/", with: " ") : city.name
                if let p = try? await CLGeocoder().geocodeAddressString(address).first, let coordinate = p.location?.coordinate, !Task.isCancelled {
                    cityCenters[city.id] = coordinate
                    result.append(PChatFeatureCityPin(id: city.id, name: city.name, coordinate: coordinate))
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
@available(iOS 17.0, *)
@MainActor private struct PChatPurpleBusinessRepair: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PChatFeatureStore
    @State private var endpoint = "https://8.153.96.190/morrow"
    @State private var secret = ""
    @State private var busy = false
    @State private var message = ""
    private var firstInstall: Bool { store.credentials == nil }

    var body: some View {
        NavigationStack {
            Form {
                Text("只启用日常和时光，不更换聊天账号。")
                if firstInstall {
                    TextField("HTTPS 服务地址", text: $endpoint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .disabled(busy)
                }
                SecureField("账号 2 的访问密钥", text: $secret)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(busy)
                if !message.isEmpty { Text(message).foregroundStyle(.red) }
                Button(busy ? "正在核对…" : "核对并绑定") {
                    busy = true
                    message = ""
                    Task {
                        defer { busy = false }
                        do {
                            try await store.bindPurpleBusinessAccount(secret, firstInstallEndpoint: endpoint)
                            secret = ""
                            dismiss()
                        } catch let error as URLError where error.code == .userAuthenticationRequired {
                            message = "请核对 HTTPS 服务地址和账号 2 的访问密钥；未保存。"
                        } catch {
                            message = "暂时无法核对或保存，原身份未更改。"
                        }
                    }
                }.disabled(busy || secret.isEmpty || (firstInstall && featureActivationEndpoint(endpoint) == nil))
            }
            .navigationTitle(firstInstall ? "激活专属账户" : "校正紫版身份")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { secret = "" }
    }
}

struct PChatFeatureCityPin: Identifiable { var id: String; var name: String; var coordinate: CLLocationCoordinate2D }


// PChatFeatureDaily photos are viewing copies, not original-photo archives.
// Re-encode pixels rather than copying source metadata.
enum PChatFeaturePhotoPreparation {
    static let maximumDimension = 1920
    static let preferredBytes = 768 * 1024
    static let maximumUploadBytes = 50 * 1024 * 1024

    static func preview(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1200,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func prepare(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= maximumUploadBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else {
            throw URLError(.cannotDecodeContentData)
        }
        // Preserve animated GIFs rather than silently flattening their frames.
        // Their original bytes and metadata are not sanitized by this path.
        if (type as String) == UTType.gif.identifier && CGImageSourceGetCount(source) > 1 {
            return data
        }
        var last: Data?
        for dimension in [maximumDimension, 1600, 1280] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: dimension,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw URLError(.cannotDecodeContentData)
            }
            for quality in [0.84, 0.74, 0.64] {
                let buffer = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw URLError(.cannotDecodeContentData)
                }
                CGImageDestinationAddImage(destination, image, [
                    kCGImageDestinationLossyCompressionQuality: quality
                ] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else {
                    throw URLError(.cannotDecodeContentData)
                }
                let jpeg = buffer as Data
                last = jpeg
                if jpeg.count <= preferredBytes { return jpeg }
            }
        }
        // The size target is a preference, not a reason to drop a valid photo.
        guard let last, !last.isEmpty, last.count <= maximumUploadBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return last
    }
}


// A single feature runtime belongs to both tabs. It keeps the old service's
// realtime feed and opted-in city reporting active even while chat is shown.
@available(iOS 17.0, *)
@MainActor final class PChatFeatureRuntime {
    static let shared = PChatFeatureRuntime()
    let store = PChatFeatureStore()
    let locator = PChatFeatureLocator()
    private var syncTask: Task<Void, Never>?
    private var cityTask: Task<Void, Never>?
    private var syncIdentity: String?
    private var cityIdentity: String?
    private var subscriptions = Set<AnyCancellable>()

    private init() {
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification, UserDefaults.didChangeNotification] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] notification in
                let forceInactive = notification.name == UIApplication.willResignActiveNotification
                Task { @MainActor in self?.reconcile(forceInactive: forceInactive) }
            }.store(in: &subscriptions)
        }
        store.$credentials.sink { [weak self] _ in
            Task { @MainActor in self?.reconcile() }
        }.store(in: &subscriptions)
        locator.onCity = { [weak self] city in
            guard let self, UserDefaults.standard.bool(forKey: "cityEnabled"),
                  UIApplication.shared.applicationState == .active else { return }
            if pchatBusinessSlot == "2", self.store.credentials?.user != "2" {
                self.locator.showWrongBusinessAccount()
                return
            }
            Task {
                let sent = await self.store.report(city)
                self.locator.showReportResult(city, sent: sent)
            }
        }
        locator.onRevoked = {
            UserDefaults.standard.set(false, forKey: "cityEnabled")
        }
    }

    func reconcile(forceInactive: Bool = false) {
        let active = !forceInactive && UIApplication.shared.applicationState == .active
        let identity = active ? store.credentials.map { $0.endpoint + "|" + $0.token } : nil
        if identity != syncIdentity {
            syncTask?.cancel()
            syncTask = nil
            syncIdentity = identity
            if identity != nil { syncTask = Task { await store.liveSync() } }
        }

        let enabled = UserDefaults.standard.bool(forKey: "cityEnabled")
        let canUseCity = pchatBusinessSlot != "2" || store.credentials?.user == "2"
        let nextCityIdentity = canUseCity ? identity.map { $0 + (enabled ? "|on" : "|off") } : nil
        if nextCityIdentity != cityIdentity {
            cityTask?.cancel()
            cityTask = nil
            locator.stop()
            cityIdentity = nextCityIdentity
            guard identity != nil, canUseCity else { return }
            if enabled {
                cityTask = Task {
                    while !Task.isCancelled {
                        locator.locate()
                        try? await Task.sleep(for: .seconds(300))
                    }
                }
            } else {
                cityTask = Task {
                    while !Task.isCancelled {
                        do { _ = try await store.request("/v1/presence", method: "DELETE"); return }
                        catch { try? await Task.sleep(for: .seconds(15)) }
                    }
                }
            }
        }
    }
}

@available(iOS 17.0, *)
@MainActor struct PChatFeatureRoot: View {
    let isDaily: Bool
    @ObservedObject var store: PChatFeatureStore
    let locator: PChatFeatureLocator
    let localProfiles: @MainActor () -> PChatLocalDailyProfiles
    @State private var activatingPurple = false

    var body: some View {
        Group {
            if store.credentials == nil {
                // First-install recovery of the existing account, never public sign-up.
                VStack(alignment: .leading, spacing: 12) {
                    PChatFeaturePageHeading(title: isDaily ? "日常" : "时光", subtitle: "")
                    Text("等待专属账户激活").font(.subheadline).foregroundStyle(quiet)
                    if pchatBusinessSlot == "2" {
                        Button("激活日常和时光") { activatingPurple = true }
                            .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(warmPaper)
            } else {
                NavigationStack {
                    if isDaily {
                        PChatFeatureDaily(localProfiles: localProfiles)
                    } else {
                        PChatFeatureFootprints().environmentObject(locator)
                    }
                }
                .environmentObject(store)
            }
        }
        .tint(sage)
        .preferredColorScheme(.light)
        .sheet(isPresented: $activatingPurple) { PChatPurpleBusinessRepair(store: store) }
        .task(id: store.credentials?.token) {
            if store.credentials != nil { await store.refresh(silent: false) }
        }
        .alert("PChat", isPresented: Binding(get: { !store.error.isEmpty }, set: { if !$0 { store.error = "" } })) {
            Button("好", role: .cancel) { store.error = "" }
        } message: { Text(store.error) }
    }
}
