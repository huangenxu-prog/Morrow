import SwiftUI
import UIKit
import MessageKit
import InputBarAccessoryView
import PhotosUI
import UniformTypeIdentifiers
import AVKit

private struct NativeSender: SenderType {
    let senderId: String
    let displayName: String
}

private struct NativeMessage: MessageType {
    let sender: SenderType
    let messageId: String
    let sentDate: Date
    let kind: MessageKind
}

private struct NativeMedia: MediaItem {
    let url: URL?
    let image: UIImage?
    let placeholderImage: UIImage
    let size: CGSize
}

private struct NativeAudio: AudioItem {
    let url: URL
    let duration: Float
    let size: CGSize
}

// Experimental adapter: server Entry and the durable queue remain authoritative.
// Do not replace the production engine until media composition, playback,
// quoting, scrolling and read receipts have passed device acceptance.
@MainActor
struct PChatMessageKitTranscript: UIViewControllerRepresentable {
    let entries: [Entry]
    let user: String
    let names: [String: String]
    let media: [String: PrivateChatMedia]
    let audio: [String: URL]
    let readByPeer: Set<String>
    let replyTargets: [String: String]
    let submit: (String, String?) async -> Bool
    let submitMedia: (Data, String, String?) async -> Bool
    let onVisible: (Entry) -> Void

    func makeUIViewController(context: Context) -> PChatNativeMessagesController {
        let controller = PChatNativeMessagesController()
        controller.apply(self)
        return controller
    }
    func updateUIViewController(_ controller: PChatNativeMessagesController, context: Context) {
        controller.apply(self)
    }
}

@MainActor
final class PChatNativeMessagesController: MessagesViewController, MessagesDataSource,
    MessagesLayoutDelegate, MessagesDisplayDelegate, MessageCellDelegate, InputBarAccessoryViewDelegate, PHPickerViewControllerDelegate {
    private var rows: [NativeMessage] = []
    private var entries: [Entry] = []
    private var signature: [String] = []
    private var me = NativeSender(senderId: "", displayName: "")
    private var submit: ((String, String?) async -> Bool)?
    private var submitMedia: ((Data, String, String?) async -> Bool)?
    private var replyID: String?
    private var nativeMedia: [String: PrivateChatMedia] = [:]
    private var replyTargets: [String: String] = [:]
    private var names: [String: String] = [:]
    private var mediaSelecting = false
    private var visible: ((Entry) -> Void)?
    private var sending = false
    private var receipts: Set<String> = []
    var currentSender: SenderType { me }

    override func viewDidLoad() {
        super.viewDidLoad()
        messagesCollectionView.messagesDataSource = self
        messagesCollectionView.messagesLayoutDelegate = self
        messagesCollectionView.messagesDisplayDelegate = self
        messagesCollectionView.messageCellDelegate = self
        messagesCollectionView.backgroundColor = UIColor(red: 0.937, green: 0.918, blue: 0.886, alpha: 1)
        messagesCollectionView.keyboardDismissMode = .interactive
        messageInputBar.delegate = self
        messageInputBar.inputTextView.placeholder = "发送消息"
        messageInputBar.sendButton.setTitle("发送", for: .normal)
        messageInputBar.sendButton.tintColor = UIColor(red: 0.145, green: 0.827, blue: 0.4, alpha: 1)
        let attachment = InputBarButtonItem()
        attachment.setImage(UIImage(systemName: "plus.circle"), for: .normal)
        attachment.tintColor = messageInputBar.sendButton.tintColor
        attachment.accessibilityLabel = "选择照片或视频"
        attachment.setSize(CGSize(width: 40, height: 40), animated: false)
        attachment.onTouchUpInside { [weak self] _ in self?.chooseMedia() }
        messageInputBar.setLeftStackViewWidthConstant(to: 44, animated: false)
        messageInputBar.setStackViewItems([attachment], forStack: .left, animated: false)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(showMessageActions(_:)))
        press.cancelsTouchesInView = false
        messagesCollectionView.addGestureRecognizer(press)
        messagesCollectionView.reloadData()
        if !rows.isEmpty { messagesCollectionView.scrollToLastItem(animated: false) }
    }

    func apply(_ model: PChatMessageKitTranscript) {
        me = NativeSender(senderId: model.user, displayName: model.names[model.user] ?? "我")
        submit = model.submit
        submitMedia = model.submitMedia
        nativeMedia = model.media
        replyTargets = model.replyTargets
        names = model.names
        visible = model.onVisible
        receipts = model.readByPeer
        let nextSignature = model.entries.map { e in
            let voiceURL = VoiceMessagePayload.parse(e.body).flatMap { model.audio[$0.media] }?.path ?? ""
            return [e.id, e.author, e.kind, e.body, model.names[e.author] ?? "", model.media[e.body]?.full.path ?? "", voiceURL, model.readByPeer.contains(e.id) ? "read" : "", model.replyTargets[e.id] ?? ""].joined(separator: "\u{1F}")
        }
        guard signature != nextSignature else { return }
        let oldLast = rows.last?.messageId
        let nearBottom = !isViewLoaded || messagesCollectionView.contentSize.height - messagesCollectionView.contentOffset.y - messagesCollectionView.bounds.height < 100
        signature = nextSignature
        entries = model.entries
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        rows = entries.map { entry in
            let kind: MessageKind
            switch entry.kind {
            case "image", "video":
                if let item = model.media[entry.body],
                   let thumb = UIImage(contentsOfFile: item.thumbnail.path) {
                    let value = NativeMedia(url: item.full, image: thumb, placeholderImage: thumb, size: CGSize(width: 220, height: 160))
                    kind = entry.kind == "video" ? .video(value) : .photo(value)
                } else {
                    kind = .text(entry.kind == "video" ? "正在加载视频…" : "正在加载图片…")
                }
            case "audio":
                if let voice = VoiceMessagePayload.parse(entry.body), let url = model.audio[voice.media] {
                    kind = .audio(NativeAudio(url: url, duration: Float(voice.duration), size: CGSize(width: 160, height: 44)))
                } else { kind = .text("正在加载语音…") }
            default:
                kind = .text(entry.body)
            }
            return NativeMessage(sender: NativeSender(senderId: entry.author, displayName: model.names[entry.author] ?? ""),
                                 messageId: entry.id, sentDate: parser.date(from: entry.created) ?? Date(timeIntervalSince1970: 0), kind: kind)
        }
        guard isViewLoaded else { return }
        messagesCollectionView.reloadData()
        if nearBottom || oldLast == nil {
            messagesCollectionView.scrollToLastItem(animated: false)
        }
    }

    func numberOfSections(in messagesCollectionView: MessagesCollectionView) -> Int { rows.count }
    func messageForItem(at indexPath: IndexPath, in messagesCollectionView: MessagesCollectionView) -> MessageType { rows[indexPath.section] }
    func backgroundColor(for message: MessageType, at indexPath: IndexPath, in messagesCollectionView: MessagesCollectionView) -> UIColor {
        isFromCurrentSender(message: message) ? UIColor(red: 0.851, green: 0.992, blue: 0.827, alpha: 1) : .white
    }
    func cellBottomLabelAttributedText(for message: MessageType, at indexPath: IndexPath) -> NSAttributedString? {
        let time = message.sentDate.formatted(date: .omitted, time: .shortened)
        let state = isFromCurrentSender(message: message) ? (receipts.contains(message.messageId) ? "  已读" : "  已发送") : ""
        return NSAttributedString(string: time + state, attributes: [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.secondaryLabel])
    }
    func cellBottomLabelHeight(for message: MessageType, at indexPath: IndexPath, in messagesCollectionView: MessagesCollectionView) -> CGFloat { 16 }

    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        super.collectionView(collectionView, willDisplay: cell, forItemAt: indexPath)
        guard entries.indices.contains(indexPath.section) else { return }
        visible?(entries[indexPath.section])
    }
    func inputBar(_ inputBar: InputBarAccessoryView, didPressSendButtonWith text: String) {
        guard !sending, let submit else { return }
        sending = true
        Task {
            let saved = await submit(text, replyID)
            if saved {
                if inputBar.inputTextView.text == text { inputBar.inputTextView.text = "" }
                clearReply()
            }
            sending = false
        }
    }

    private func chooseMedia() {
        guard !sending, !mediaSelecting, presentedViewController == nil else { return }
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, let submitMedia, !mediaSelecting else { return }
        let isVideo = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
        let kind = isVideo ? "video" : "image"
        let type = isVideo ? UTType.movie.identifier : UTType.image.identifier
        let target = replyID
        mediaSelecting = true
        Task {
            defer { mediaSelecting = false }
            do {
                let raw: Data = try await withCheckedThrowingContinuation { continuation in
                    provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                        do {
                            if let error { throw error }
                            guard let url else { throw URLError(.cannotOpenFile) }
                            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                            guard size > 0, size <= 50 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                            let data = try Data(contentsOf: url)
                            guard !data.isEmpty, data.count <= 50 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
                            continuation.resume(returning: data)
                        } catch { continuation.resume(throwing: error) }
                    }
                }
                let data = try await Task.detached(priority: .userInitiated) {
                    isVideo ? raw : try FeedPhotoPreparation.prepare(raw)
                }.value
                guard await submitMedia(data, kind, target) else { throw URLError(.resourceUnavailable) }
                if replyID == target { clearReply() }
            } catch {
                let alert = UIAlertController(title: "发送失败", message: "媒体尚未保存，请重试。文件最大为 50 MB。", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "确定", style: .default))
                if presentedViewController == nil { present(alert, animated: true) }
            }
        }
    }

    private func clearReply() {
        replyID = nil
        messageInputBar.inputTextView.placeholder = "发送消息"
    }

    @objc private func showMessageActions(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, presentedViewController == nil,
              let index = messagesCollectionView.indexPathForItem(at: recognizer.location(in: messagesCollectionView)),
              entries.indices.contains(index.section) else { return }
        let entry = entries[index.section]
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "引用回复", style: .default) { [weak self] _ in
            self?.replyID = entry.id
            let summary = ["text", "emoji"].contains(entry.kind) ? String(entry.body.prefix(24)) : "媒体消息"
            self?.messageInputBar.inputTextView.placeholder = "回复：" + summary
            self?.messageInputBar.inputTextView.becomeFirstResponder()
        })
        if ["text", "emoji"].contains(entry.kind) {
            sheet.addAction(UIAlertAction(title: "复制", style: .default) { _ in UIPasteboard.general.string = entry.body })
        }
        if replyID != nil { sheet.addAction(UIAlertAction(title: "取消引用", style: .default) { [weak self] _ in self?.clearReply() }) }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = messagesCollectionView
            popover.sourceRect = CGRect(origin: recognizer.location(in: messagesCollectionView), size: CGSize(width: 1, height: 1))
        }
        present(sheet, animated: true)
    }

    func messageTopLabelAttributedText(for message: MessageType, at indexPath: IndexPath) -> NSAttributedString? {
        guard let id = replyTargets[message.messageId] else { return nil }
        let target = entries.first { $0.id == id }
        let description = target.map { ["text", "emoji"].contains($0.kind) ? String($0.body.prefix(48)) : "媒体消息" } ?? "本机未保留原消息"
        let name = target.map { names[$0.author] ?? "对方" } ?? "引用"
        return NSAttributedString(string: name + "：" + description, attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.secondaryLabel])
    }

    func messageTopLabelHeight(for message: MessageType, at indexPath: IndexPath, in messagesCollectionView: MessagesCollectionView) -> CGFloat {
        replyTargets[message.messageId] == nil ? 0 : 20
    }

    func didTapImage(in cell: MessageCollectionViewCell) {
        guard let index = messagesCollectionView.indexPath(for: cell), entries.indices.contains(index.section) else { return }
        let entry = entries[index.section]
        guard let item = nativeMedia[entry.body], presentedViewController == nil else { return }
        if entry.kind == "video" {
            let controller = AVPlayerViewController()
            controller.player = AVPlayer(url: item.full)
            present(controller, animated: true) { controller.player?.play() }
        } else if let image = UIImage(contentsOfFile: item.full.path) {
            let controller = UIHostingController(rootView: NativeImagePreview(image: image))
            present(controller, animated: true)
        }
    }
}

private struct NativeImagePreview: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale = 1.0
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit().scaleEffect(scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(MagnifyGesture().onChanged { scale = min(5, max(1, $0.magnification)) })
                .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2 }
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white).padding()
            }
        }
    }
}
