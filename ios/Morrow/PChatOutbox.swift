import Foundation
import SwiftUI
import CryptoKit
import ExyteChat

@MainActor
final class PChatOutbox: ObservableObject {
    @Published private(set) var parts: [OutboxPart] = []
    @Published private(set) var preparing = false
    @Published private(set) var sending = false
    @Published private(set) var failure: String?
    private var captures: [DraftMessage] = []
    private var captureFailed = false
    private var journal: OutboxJournal?
    private var account: String?
    var busy: Bool { preparing || sending }
    var hasPending: Bool { busy || !parts.isEmpty || !captures.isEmpty || failure != nil }

    private func open(_ store: Store) throws -> OutboxJournal {
        guard let c = store.credentials else { throw URLError(.userAuthenticationRequired) }
        let key = SHA256.hash(data: Data((c.endpoint + "\n" + c.token).utf8))
            .map { String(format: "%02x", $0) }.joined()
        if account == key, let journal { return journal }
        guard account == nil else { throw URLError(.userAuthenticationRequired) }
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let next = OutboxJournal(directory: root.appendingPathComponent("PChatOutbox", isDirectory: true).appendingPathComponent(key, isDirectory: true))
        let recovered = try next.open()
        next.cleanOrphans(keeping: recovered)
        parts = recovered
        journal = next
        account = key
        return next
    }

    // Engine-independent text input: persist before clearing the composer.
    func enqueueText(_ text: String, replyTo: String? = nil, store: Store) async -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !busy, captures.isEmpty else { return false }
        do {
            let disk = try open(store)
            let next = parts + [OutboxPart(id: UUID().uuidString, kind: "text", replyTo: replyTo, body: text)]
            try disk.write(next)
            parts = next
            Task { await self.resume(store) }
            return true
        } catch {
            failure = "消息尚未保存，请重试。"
            return false
        }
    }

    // Native picker/recorder adapter. The durable journal owns the bytes
    // before the system picker releases its temporary file.
    func enqueueMedia(_ data: Data, kind: String, replyTo: String? = nil,
                      duration: Double? = nil, samples: [Double]? = nil, store: Store) async -> Bool {
        guard ["image", "video", "audio"].contains(kind), !data.isEmpty,
              data.count <= (kind == "audio" ? 10 : 50) * 1024 * 1024,
              !busy, captures.isEmpty else { return false }
        if kind == "audio" {
            guard let duration, duration.isFinite, duration > 0, duration <= 600,
                  let samples, samples.count <= 256,
                  samples.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return false }
        }
        do {
            let disk = try open(store)
            let id = UUID().uuidString
            try disk.stage(data, id: id)
            let next = parts + [OutboxPart(id: id, kind: kind, replyTo: replyTo,
                                          body: nil, duration: duration, samples: samples)]
            do { try disk.write(next) }
            catch { disk.removeMedia(id); throw error }
            parts = next
            Task { await self.resume(store) }
            return true
        } catch {
            failure = "媒体尚未保存，请重试。"
            return false
        }
    }

    func enqueue(_ draft: DraftMessage, store: Store) async {
        captures.append(draft)
        await resume(store)
    }

    func resume(_ store: Store) async {
        guard store.credentials != nil, !preparing else { return }
        do {
            let disk = try open(store)
            if !captures.isEmpty {
                preparing = true
                captureFailed = false
                defer { preparing = false }
                while let draft = captures.first {
                    do {
                        let batch = try await stage(draft, disk: disk)
                        let next = parts + batch
                        do { try disk.write(next) }
                        catch {
                            for item in batch { disk.removeMedia(item.id) }
                            throw error
                        }
                        parts = next
                        captures.removeFirst()
                    } catch {
                        captureFailed = true
                        failure = "消息尚未保存，请重试。"
                        return
                    }
                }
            }
            guard !sending else { return }
            failure = nil
            await drain(store, disk: disk)
        } catch {
            failure = "无法读取本机发送队列，请解锁设备后重试。"
        }
    }

    private func stage(_ draft: DraftMessage, disk: OutboxJournal) async throws -> [OutboxPart] {
        var batch: [OutboxPart] = []
        let reply = draft.replyMessage?.id
        do {
            if !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                batch.append(OutboxPart(id: UUID().uuidString, kind: "text", replyTo: reply, body: draft.text))
            }
            for media in draft.medias {
                let kind = media.type == .image ? "image" : "video"
                guard let url = await media.getURL(), url.isFileURL else { throw URLError(.cannotOpenFile) }
                let id = UUID().uuidString
                let data = try await readFile(url, limit: 50 * 1024 * 1024)
                try disk.stage(data, id: id)
                batch.append(OutboxPart(id: id, kind: kind, replyTo: reply, body: nil))
            }
            if let voice = draft.recording {
                guard let url = voice.url, url.isFileURL, url.pathExtension.lowercased() == "m4a",
                      voice.duration.isFinite, voice.duration > 0, voice.duration <= 600 else { throw URLError(.cannotOpenFile) }
                let id = UUID().uuidString
                let data = try await readFile(url, limit: 10 * 1024 * 1024)
                let strideBy = max(1, (voice.waveformSamples.count + 255) / 256)
                let samples = stride(from: 0, to: voice.waveformSamples.count, by: strideBy).map {
                    let v = Double(voice.waveformSamples[$0])
                    return v.isFinite ? min(1, max(0, v)) : 0
                }
                try disk.stage(data, id: id)
                batch.append(OutboxPart(id: id, kind: "audio", replyTo: reply, body: nil,
                                        duration: voice.duration, samples: samples))
            }
            return batch
        } catch {
            for part in batch { disk.removeMedia(part.id) }
            throw error
        }
    }

    private func readFile(_ url: URL, limit: Int) async throws -> Data {
        try await Task.detached {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            let data = try Data(contentsOf: url)
            guard !data.isEmpty, data.count <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            return data
        }.value
    }

    private func drain(_ store: Store, disk: OutboxJournal) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        while var part = parts.first {
            do {
                if part.body == nil {
                    let data = try await readFile(disk.mediaURL(part.id), limit: part.kind == "audio" ? 10 * 1024 * 1024 : 50 * 1024 * 1024)
                    let id = try await store.uploadChatData(data, kind: part.kind)
                    if part.kind == "audio" {
                        guard let duration = part.duration, let samples = part.samples else { throw URLError(.cannotParseResponse) }
                        part.body = String(decoding: try JSONEncoder().encode(VoiceMessagePayload(media: id, duration: duration, samples: samples)), as: UTF8.self)
                    } else { part.body = id }
                    var next = parts
                    next[0] = part
                    try disk.write(next)
                    parts = next
                }
                guard let body = part.body else { throw URLError(.cannotParseResponse) }
                let entry = Entry(id: part.id, author: "", kind: part.kind, body: body, created: "", replyTo: part.replyTo)
                let result = try await store.request("/v1/messages", method: "POST", body: JSONEncoder().encode(entry))
                let ack = try JSONDecoder().decode(Entry.self, from: result)
                guard ack.id == part.id, ack.kind == part.kind, ack.body == body, ack.author == store.credentials?.user else {
                    throw URLError(.cannotParseResponse)
                }
                let next = Array(parts.dropFirst())
                try disk.write(next)
                parts = next
                disk.removeMedia(part.id)
                await store.refresh(silent: true)
            } catch {
                if !captureFailed { failure = "发送未完成，消息已保存在本机。" }
                return
            }
        }
    }

    func discardFirst(_ store: Store) async {
        guard !busy else { return }
        do {
            let disk = try open(store)
            if captureFailed, !captures.isEmpty {
                captures.removeFirst()
                captureFailed = false
            } else if let first = parts.first {
                let next = Array(parts.dropFirst())
                try disk.write(next)
                parts = next
                disk.removeMedia(first.id)
            } else if !captures.isEmpty { captures.removeFirst() }
            failure = nil
            await resume(store)
        } catch { failure = "无法修改本机发送队列。" }
    }

    func discardAll(_ store: Store) throws {
        guard !busy else { throw URLError(.resourceUnavailable) }
        let disk = try open(store)
        try disk.write([])
        parts = []
        captures = []
        captureFailed = false
        failure = nil
        disk.cleanOrphans(keeping: [])
    }
}
