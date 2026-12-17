import SwiftUI
import UIKit
import MessageKit
import InputBarAccessoryView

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
    let submit: (String) async -> Bool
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
    MessagesLayoutDelegate, MessagesDisplayDelegate, InputBarAccessoryViewDelegate {
    private var rows: [NativeMessage] = []
    private var entries: [Entry] = []
    private var signature: [String] = []
    private var me = NativeSender(senderId: "", displayName: "")
    private var submit: ((String) async -> Bool)?
    private var visible: ((Entry) -> Void)?
    private var sending = false
    private var receipts: Set<String> = []
    var currentSender: SenderType { me }

    override func viewDidLoad() {
        super.viewDidLoad()
        messagesCollectionView.messagesDataSource = self
        messagesCollectionView.messagesLayoutDelegate = self
        messagesCollectionView.messagesDisplayDelegate = self
        messagesCollectionView.backgroundColor = UIColor(red: 0.937, green: 0.918, blue: 0.886, alpha: 1)
        messagesCollectionView.keyboardDismissMode = .interactive
        messageInputBar.delegate = self
        messageInputBar.inputTextView.placeholder = "发送消息"
        messageInputBar.sendButton.setTitle("发送", for: .normal)
        messageInputBar.sendButton.tintColor = UIColor(red: 0.145, green: 0.827, blue: 0.4, alpha: 1)
        messagesCollectionView.reloadData()
        if !rows.isEmpty { messagesCollectionView.scrollToLastItem(animated: false) }
    }

    func apply(_ model: PChatMessageKitTranscript) {
        me = NativeSender(senderId: model.user, displayName: model.names[model.user] ?? "我")
        submit = model.submit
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
            let saved = await submit(text)
            if saved && inputBar.inputTextView.text == text { inputBar.inputTextView.text = "" }
            sending = false
        }
    }
}
