#!/usr/bin/env python3
"""Restrict visible discovery controls in the pinned upstream iOS client.

This is a UX change only. QR/deep-link handling, incoming messages, account
recovery and server authorization are deliberately not replaced. Never use
this patch as evidence of an enforced two-person access policy.
"""
import argparse
from pathlib import Path
import subprocess
from prepare_no_calls import disable_calls

BASELINE = "889c4b1356244fb4bf9425fa5a1c254dee4b7ae9"

def replace_once(text, old, new, label):
    if text.count(old) != 1:
        raise SystemExit(f"Upstream anchor changed: {label}")
    return text.replace(old, new, 1)

def prepare(root):
    actual = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
    if actual != BASELINE:
        raise SystemExit("Unexpected upstream revision")
    path = root / "deltachat-ios/Controller/NewChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "private let sectionsCount = 3", "private let sectionsCount = 1", "hide contacts and invites sections")
    src = replace_once(src, """        var newOptions: [NewOption]
        newOptions = [.scanQRCode, .newGroup, .newBroadcastList]
        if self.dcContext.forceEncryption == false {
            newOptions.append(.newEmail)
        }
        self.newOptions = newOptions""", """        // PChat retains only the upstream QR pairing entry point.
        self.newOptions = [.scanQRCode]""", "remove group, channel and email creation")
    src = replace_once(src, '        title = String.localized("menu_new_chat")', '        title = "安全配对"', "pairing title")
    src = replace_once(src, '        navigationItem.searchController = searchController', '        // Contact discovery is not exposed in the PChat pairing screen.\n        navigationItem.searchController = nil', "hide contact search")
    src = replace_once(src, '                actionCell.actionTitle = String.localized("menu_new_contact")', '                actionCell.actionTitle = "扫描配对二维码"', "pairing action")
    path.write_text(src)

    # Preserve account/recovery settings and connectivity warnings. Redirect
    # the chat-list avatar from profile switching to the existing settings UI.
    path = root / "deltachat-ios/Controller/ChatListViewController.swift"
    src = path.read_text()
    old = """        let viewController = ProfileSwitchViewController(dcAccounts: dcAccounts)
        viewController.onUnreadIndicatorsChanged = { [weak self] in
            self?.refreshUnreadIndicators()
        }
        let accountSwitchNavigationController = UINavigationController(rootViewController: viewController)
        accountSwitchNavigationController.sheetPresentationController?.detents = [.medium(), .large()]
        self.present(accountSwitchNavigationController, animated: true)"""
    new = """        let viewController = SettingsViewController(dcAccounts: dcAccounts)
        viewController.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(viewController, animated: true)"""
    src = replace_once(src, old, new, "chat-list avatar settings route")
    src = replace_once(src, 'InitialsBadge(size: 37, accessibilityLabel: String.localized("switch_account"))', 'InitialsBadge(size: 37, accessibilityLabel: String.localized("menu_settings"))', "avatar accessibility")
    src = replace_once(src, "        let unreadMessages = dcAccounts.getFreshMessagesCount(skipCurrent: true)\n        accountButtonAvatar.setUnreadMessageCount(unreadMessages)\n        if unreadMessages > 0 {\n            accountButtonAvatar.accessibilityLabel = \"\\(String.localized(\"switch_account\")): \\(String.localized(stringID: \"n_messages\", parameter: unreadMessages))\"\n        } else {\n            accountButtonAvatar.accessibilityLabel = \"\\(String.localized(\"switch_account\"))\"\n        }", """        accountButtonAvatar.setUnreadMessageCount(0)
        accountButtonAvatar.accessibilityLabel = String.localized("menu_settings")""", "remove multi-account badge")
    # Store a deliberately chosen, currently verified single peer, scoped to
    # the selected account. Never bind automatically from an inbound event.
    src = replace_once(src, "    private weak var timer: Timer?", """    private weak var timer: Timer?
    private var pchatDidAttemptResume = false

    private var pchatPeerKey: String {
        return "PChat.boundPeer." + String(dcContext.id) + "." + (dcContext.addr ?? "")
    }

    private func pchatVerifiedPeer(chatId: Int) -> String? {
        let chat = dcContext.getChat(chatId: chatId)
        guard chat.isValid, !chat.isMultiUser, !chat.isSelfTalk, !chat.isDeviceTalk,
              !chat.isContactRequest, chat.isEncrypted, chat.canSend else { return nil }
        let peers = chat.getContactIds(dcContext).filter { $0 != Int(DC_CONTACT_ID_SELF) }
        guard peers.count == 1 else { return nil }
        let peer = dcContext.getContact(id: peers[0])
        guard peer.isVerified, !peer.isBlocked, !peer.isBot, !peer.email.isEmpty else { return nil }
        return peer.email
    }

    private func pchatOpenSelectedPeer(chatId: Int, highlightedMsg: Int?) {
        guard !isArchive, let peer = pchatVerifiedPeer(chatId: chatId) else {
            showChat(chatId: chatId, highlightedMsg: highlightedMsg)
            return
        }
        if let binding = UserDefaults.standard.dictionary(forKey: pchatPeerKey),
           binding["address"] as? String == peer,
           binding["chatId"] as? Int == chatId {
            showChat(chatId: chatId, highlightedMsg: highlightedMsg)
            return
        }
        let alert = UIAlertController(title: "确认专属聊天",
                                      message: "将此已验证的联系人设为启动时打开的对话？",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "仅打开", style: .cancel) { [weak self] _ in
            self?.showChat(chatId: chatId, highlightedMsg: highlightedMsg)
        })
        alert.addAction(UIAlertAction(title: "确认", style: .default) { [weak self] _ in
            guard let self, self.pchatVerifiedPeer(chatId: chatId) == peer else { return }
            UserDefaults.standard.set(["address": peer, "chatId": chatId], forKey: self.pchatPeerKey)
            self.showChat(chatId: chatId, highlightedMsg: highlightedMsg)
        })
        present(alert, animated: true)
    }

    private func pchatResumeBoundPeer() {
        guard !isArchive, !pchatDidAttemptResume,
              navigationController?.topViewController === self,
              presentedViewController == nil,
              !RelayHelper.shared.isForwarding(), !RelayHelper.shared.isSharing() else { return }
        pchatDidAttemptResume = true
        guard let binding = UserDefaults.standard.dictionary(forKey: pchatPeerKey),
              let chatId = binding["chatId"] as? Int,
              let address = binding["address"] as? String,
              pchatVerifiedPeer(chatId: chatId) == address else { return }
        showChat(chatId: chatId, animated: false)
    }""", "explicit verified peer binding")
    src = replace_once(src, """        super.viewDidAppear(animated)
        startTimer()
    }""", """        super.viewDidAppear(animated)
        startTimer()
        pchatResumeBoundPeer()
    }""", "resume chosen peer on first appearance")
    src = replace_once(src, "                showChat(chatId: chatId, highlightedMsg: chatData.highlightMsgId)", "                pchatOpenSelectedPeer(chatId: chatId, highlightedMsg: chatData.highlightMsgId)", "bind only explicit chat-list selection")
    path.write_text(src)
    # Keep the original Delta Chat composer design, with just the new hold-to-talk switch.
    path = root / "deltachat-ios/Chat/InputBarAccessoryView/InputBarView.swift"
    src = path.read_text()
    src = replace_once(src, "import DcCore\n", "import AVFoundation\nimport DcCore\n", "AVFoundation for direct voice recording")
    src = replace_once(src, "    @FocusState private var textEditorFocus: Bool\n", "    @FocusState private var textEditorFocus: Bool\n    @State private var pchatVoiceMode = false\n    @StateObject private var pchatHoldRecorder = PChatHoldAudioRecorder()\n", "voice/text mode state")
    src = replace_once(src, "            HStack(alignment: .bottom, spacing: 4) {\n                UncachedMenu", "            HStack(alignment: .bottom, spacing: 4) {\n                Button(action: {\n                    pchatToggleVoiceMode()\n                }, label: {\n                    Image(systemName: pchatVoiceMode ? \"keyboard\" : \"waveform\")\n                        .renderingMode(.template)\n                        .resizable()\n                        .scaledToFit()\n                        .frame(width: 19, height: 19)\n                        .frame(width: 30, height: 30)\n                        .modifier { icon in\n                            if #available(iOS 26.0, *) { icon.glassEffect(.regular.interactive(true), in: Circle()) }\n                            else { icon.background(.thinMaterial, in: Circle()) }\n                        }\n                        .frame(width: 44, height: 44)\n                        .contentShape(Rectangle())\n                })\n                .buttonStyle(.plain)\n                .frame(height: buttonSize)\n                .fixedSize(horizontal: true, vertical: false)\n                .disabled(!pchatVoiceMode && (draft.attachment != nil || draft.sendEditRequestForMsg != nil))\n                .accessibilityLabel(pchatVoiceMode ? \"切换到文字\" : \"切换到语音\")\n                UncachedMenu", "add one matching native glass voice toggle")
    src = replace_once(src, "                VStack {\n                    InputBarTextView(\n                        text: $draft.text,\n                        imagePasteDelegate: chatViewController,\n                        textContainerInset: UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12),\n                        maxHeight: 150\n                    )\n                    .focused($textEditorFocus)\n                    .background(alignment: .leading) {\n                        if draft.text.isEmpty && !textEditorFocus {\n                            Text(String.localized(\"chat_input_placeholder\"))\n                                .foregroundColor(Color(uiColor: DcColors.placeholderColor))\n                                .accessibilityHidden(true)\n                                .padding(.horizontal, 12)\n                        }\n                    }\n                    .modifier { glassEffect(view: $0, padding: 0, minHeight: buttonSize, interactive: true) }\n                    .accessibilityLabel(String.localized(\"write_message_desktop\"))\n                }.frame(maxHeight: .infinity)\n                Button(action: {\n                    draft.send()\n                }, label: {\n                    Image(\"paper_plane\", label: Text(String.localized(\"menu_send\")))\n                        .renderingMode(.template)\n                        .resizable()\n                        .scaledToFit()\n                        .padding(2)\n                })\n                .frame(height: buttonSize)\n                .disabled(!draft.canSend())", "                if pchatVoiceMode {\n                    Text(pchatHoldRecorder.title)\n                        .font(.body.weight(.medium))\n                        .foregroundStyle(pchatHoldRecorder.isCancelPending ? Color.red : Color.primary)\n                        .lineLimit(1)\n                        .minimumScaleFactor(0.7)\n                        .frame(maxWidth: .infinity, minHeight: buttonSize)\n                        .modifier { glassEffect(view: $0, padding: 0, minHeight: buttonSize, interactive: true) }\n                        .accessibilityHidden(true)\n                        .overlay {\n                            PChatHoldTouchView(\n                                label: pchatHoldRecorder.title,\n                                down: {\n                                    guard chatViewController?.dcChat.canSend == true else { return }\n                                    pchatHoldRecorder.begin(quality: Int(draft.dcContext.getConfigInt(\"media_quality\")))\n                                },\n                                move: { pchatHoldRecorder.updateCancel(distance: $0) },\n                                up: {\n                                    pchatHoldRecorder.finish { url in\n                                        guard let controller = chatViewController, controller.dcChat.canSend else {\n                                            try? FileManager.default.removeItem(at: url)\n                                            return\n                                        }\n                                        controller.onVoiceMessageRecorded(url: url as NSURL)\n                                    }\n                                },\n                                cancel: { pchatHoldRecorder.cancel() },\n                                accessibleRecord: { chatViewController?.showVoiceMessageRecorder() }\n                            )\n                        }\n                } else {\n                    VStack {\n                        InputBarTextView(\n                            text: $draft.text,\n                            imagePasteDelegate: chatViewController,\n                            textContainerInset: UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12),\n                            maxHeight: 150\n                        )\n                        .focused($textEditorFocus)\n                        .background(alignment: .leading) {\n                            if draft.text.isEmpty && !textEditorFocus {\n                                Text(String.localized(\"chat_input_placeholder\"))\n                                    .foregroundColor(Color(uiColor: DcColors.placeholderColor))\n                                    .accessibilityHidden(true)\n                                    .padding(.horizontal, 12)\n                            }\n                        }\n                        .modifier { glassEffect(view: $0, padding: 0, minHeight: buttonSize, interactive: true) }\n                        .accessibilityLabel(String.localized(\"write_message_desktop\"))\n                    }.frame(maxHeight: .infinity)\n                    Button(action: {\n                        draft.send()\n                    }, label: {\n                        Image(\"paper_plane\", label: Text(String.localized(\"menu_send\")))\n                            .renderingMode(.template)\n                            .resizable()\n                            .scaledToFit()\n                            .padding(2)\n                    })\n                    .frame(height: buttonSize)\n                    .disabled(!draft.canSend())\n                }", "preserve native text field and send button; replace only input in voice mode")
    src = replace_once(src, "        .onChange(of: draft.attachment, perform: _updateIntrinsicContentSize)", "        .onChange(of: draft.attachment) { attachment in\n            if attachment != nil && pchatVoiceMode {\n                pchatHoldRecorder.cancel()\n                pchatVoiceMode = false\n            }\n            _updateIntrinsicContentSize(attachment)\n        }\n        .onChange(of: draft.sendEditRequestForMsg?.id) { edit in\n            if edit != nil && pchatVoiceMode {\n                pchatHoldRecorder.cancel()\n                pchatVoiceMode = false\n            }\n            _updateIntrinsicContentSize(edit)\n        }\n        .onChange(of: pchatVoiceMode, perform: _updateIntrinsicContentSize)", "return to text for attachments and edit drafts")
    src = replace_once(src, "        .onChange(of: draft.isFieldFocused) {\n            if textEditorFocus != $0 {\n                textEditorFocus = $0\n            }\n        }", "        .onChange(of: draft.isFieldFocused) { focused in\n            if focused && pchatVoiceMode {\n                pchatHoldRecorder.cancel()\n                pchatVoiceMode = false\n                DispatchQueue.main.async { textEditorFocus = draft.isFieldFocused }\n            } else if textEditorFocus != focused {\n                textEditorFocus = focused\n            }\n        }", "keep original draft focus synchronization")
    src = replace_once(src, "        .onWillDisappear {\n            if textEditorFocus {", "        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in\n            pchatHoldRecorder.cancel()\n        }\n        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { notification in\n            if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,\n               type == AVAudioSession.InterruptionType.began.rawValue {\n                pchatHoldRecorder.cancel()\n            }\n        }\n        .onWillDisappear {\n            pchatHoldRecorder.cancel()\n            if textEditorFocus {", "cancel on interruption or disappearance")
    src = replace_once(src, "    @ViewBuilder var attachmentPreview: some View {", "    private func pchatToggleVoiceMode() {\n        if pchatVoiceMode {\n            pchatHoldRecorder.cancel()\n            pchatVoiceMode = false\n            DispatchQueue.main.async {\n                textEditorFocus = true\n                draft.isFieldFocused = true\n            }\n        } else {\n            guard draft.attachment == nil, draft.sendEditRequestForMsg == nil else { return }\n            textEditorFocus = false\n            draft.isFieldFocused = false\n            UIResponder.currentFirstResponder?.resignFirstResponder()\n            pchatVoiceMode = true\n        }\n    }\n\n    @ViewBuilder var attachmentPreview: some View {", "switch without deleting draft text")
    src = replace_once(src, "        if chatViewController?.dcChat.isOutBroadcast == false {\n            Button(String.localized(\"webxdc_app\"), systemImage: \"square.grid.2x2\") {\n                chatViewController?.showAppPicker()\n            }\n        }\n        Button(String.localized(\"voice_message\"), systemImage: \"mic\") {\n            chatViewController?.showVoiceMessageRecorder()\n        }\n        if UserDefaults.standard.bool(forKey: \"location_streaming\") {\n            let isLocationStreaming = chatViewController?.isLocationStreaming ?? false\n            Button(\n                String.localized(isLocationStreaming ? \"stop_sharing_location\" : \"location\"),\n                systemImage: isLocationStreaming ? \"location.slash\" : \"location\"\n            ) {\n                chatViewController?.locationStreamingButtonPressed()\n            }\n        }\n        Button(String.localized(\"contact\"), systemImage: \"person.crop.circle\") {\n            chatViewController?.showContactList()\n        }", "        // Voice recording is available through the dedicated text/voice switch.\n        // Preserve the original attachment menu style without contacts, apps or location sharing.", "retain original allowed attachment menu")
    src = replace_once(src, "                    Image(systemName: pchatVoiceMode ? \"keyboard\" : \"waveform\")\n                        .renderingMode(.template)\n                        .resizable()\n                        .scaledToFit()\n                        .frame(width: 19, height: 19)\n                        .frame(width: 30, height: 30)\n                        .modifier { icon in\n                            if #available(iOS 26.0, *) { icon.glassEffect(.regular.interactive(true), in: Circle()) }\n                            else { icon.background(.thinMaterial, in: Circle()) }\n                        }\n                        .frame(width: 44, height: 44)\n                        .contentShape(Rectangle())\n                })\n                .buttonStyle(.plain)\n                .frame(height: buttonSize)\n", "                    pchatInputCircle(Image(systemName: pchatVoiceMode ? \"keyboard\" : \"waveform\"))\n                })\n                .buttonStyle(.plain)\n", "voice circle matches attachment and send")
    src = replace_once(src, "                    Image(\"ic_attach_file_36pt\", label: Text(String.localized(\"menu_add_attachment\")))\n                        .renderingMode(.template)\n                        .resizable()\n                        .scaledToFit()\n                        .padding(2)\n                })\n                .frame(height: buttonSize)\n", "                    pchatInputCircle(Image(\"ic_attach_file_36pt\", label: Text(String.localized(\"menu_add_attachment\"))))\n                })\n                .buttonStyle(.plain)\n", "attachment circle matches voice and send")
    src = replace_once(src, "                        Image(\"paper_plane\", label: Text(String.localized(\"menu_send\")))\n                            .renderingMode(.template)\n                            .resizable()\n                            .scaledToFit()\n                            .padding(2)\n                    })\n                    .frame(height: buttonSize)\n", "                        pchatInputCircle(Image(\"paper_plane\", label: Text(String.localized(\"menu_send\"))))\n                    })\n                    .buttonStyle(.plain)\n", "send circle matches attachment and voice")
    src = replace_once(src, "    private func pchatToggleVoiceMode() {", "    @ViewBuilder private func pchatInputCircle(_ image: Image) -> some View {\n        image.renderingMode(.template)\n            .resizable()\n            .scaledToFit()\n            .frame(width: 19, height: 19)\n            .frame(width: 34, height: 34)\n            .modifier { glyph in\n                if #available(iOS 26.0, *) {\n                    glyph.glassEffect(.regular.interactive(true), in: Circle())\n                } else {\n                    glyph.background(.thinMaterial, in: Circle())\n                }\n            }\n            .frame(width: 44, height: 44)\n            .contentShape(Rectangle())\n    }\n\n    private func pchatToggleVoiceMode() {", "shared 34-point circle and 44-point tap target")
    src = replace_once(src, "        Button(String.localized(\"camera\"), systemImage: \"camera\") {\n            chatViewController?.showCameraViewController()\n        }\n        Button(String.localized(\"gallery\"), systemImage: \"photo.on.rectangle\") {\n            chatViewController?.showPhotoVideoLibrary()\n        }\n        Divider()\n        Button(String.localized(\"file\"), systemImage: \"doc\") {\n            chatViewController?.showFilesLibrary()\n        }\n", "        Button(\"图片\", systemImage: \"photo.on.rectangle\") {\n            chatViewController?.showPhotoVideoLibrary()\n        }\n        Button(\"文件\", systemImage: \"doc\") {\n            chatViewController?.showFilesLibrary()\n        }\n", "only photos and files in chat attachment menu")
    src += "\n\n// PChat's direct press-to-record path. The upstream modal recorder remains as\n// an accessibility alternative. The same DC_MSG_VOICE send handler is used.\nprivate final class PChatHoldAudioRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {\n    @Published private(set) var isRecording = false\n    @Published private(set) var isCancelPending = false\n    @Published private var hint: String?\n    private var recorder: AVAudioRecorder?\n    private var sessionSnapshot: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?\n\n    var title: String {\n        if isRecording { return isCancelPending ? \"松开取消\" : \"松开发送 · 上滑取消\" }\n        return hint ?? \"按住说话\"\n    }\n\n    func begin(quality: Int) {\n        guard recorder == nil else { return }\n        hint = nil\n        guard !CallManager.shared.isCalling() else {\n            hint = \"通话中无法录音\"\n            return\n        }\n        let session = AVAudioSession.sharedInstance()\n        // Permission dialogs can outlive the original touch. Never initiate\n        // a recording from the permission callback; require a new press.\n        switch session.recordPermission {\n        case .undetermined:\n            hint = \"授权后再按住\"\n            session.requestRecordPermission { [weak self] granted in\n                DispatchQueue.main.async {\n                    self?.hint = granted ? nil : \"请允许麦克风\"\n                }\n            }\n            return\n        case .denied:\n            hint = \"请允许麦克风\"\n            return\n        case .granted:\n            break\n        @unknown default:\n            hint = \"无法使用麦克风\"\n            return\n        }\n\n        let url = FileManager.default.temporaryDirectory\n            .appendingPathComponent(\"pchat-voice-\" + UUID().uuidString)\n            .appendingPathExtension(\"m4a\")\n        AudioController.stopBackgroundPlayback()\n        sessionSnapshot = (session.category, session.mode, session.categoryOptions)\n        do {\n            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])\n            try session.setActive(true)\n            let settings: [String: Any] = [\n                AVFormatIDKey: kAudioFormatMPEG4AAC_HE,\n                AVSampleRateKey: 44100.0,\n                AVEncoderBitRateKey: quality == 1 ? 24000 : 32000,\n                AVNumberOfChannelsKey: 1\n            ]\n            let audio = try AVAudioRecorder(url: url, settings: settings)\n            audio.delegate = self\n            guard audio.prepareToRecord(), audio.record() else {\n                audio.delegate = nil\n                audio.stop()\n                try? FileManager.default.removeItem(at: url)\n                restoreSession()\n                hint = \"录音失败，请重试\"\n                return\n            }\n            recorder = audio\n            isCancelPending = false\n            isRecording = true\n        } catch {\n            try? FileManager.default.removeItem(at: url)\n            restoreSession()\n            hint = \"录音失败，请重试\"\n        }\n    }\n\n    func updateCancel(distance: CGFloat) {\n        guard isRecording else { return }\n        isCancelPending = distance <= -60\n    }\n\n    func finish(send: (URL) -> Void) {\n        guard let audio = recorder else { return }\n        let duration = audio.currentTime\n        let shouldCancel = isCancelPending || !audio.isRecording || CallManager.shared.isCalling()\n        recorder = nil\n        audio.delegate = nil\n        audio.stop()\n        isRecording = false\n        isCancelPending = false\n        restoreSession()\n        let url = audio.url\n        guard !shouldCancel else {\n            try? FileManager.default.removeItem(at: url)\n            return\n        }\n        guard duration >= 0.35,\n              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),\n              let bytes = attributes[.size] as? NSNumber, bytes.intValue > 0 else {\n            try? FileManager.default.removeItem(at: url)\n            hint = \"录音太短，请重试\"\n            return\n        }\n        hint = nil\n        send(url)\n    }\n\n    func cancel() {\n        guard let audio = recorder else { return }\n        recorder = nil\n        audio.delegate = nil\n        audio.stop()\n        isRecording = false\n        isCancelPending = false\n        try? FileManager.default.removeItem(at: audio.url)\n        restoreSession()\n    }\n\n    func audioRecorderDidFinishRecording(_ audio: AVAudioRecorder, successfully flag: Bool) {\n        // An unexpected stop is not an intentional release. Do not send.\n        DispatchQueue.main.async { [weak self, weak audio] in\n            guard let self, let audio, self.recorder === audio else { return }\n            self.cancel()\n            self.hint = \"录音中断，请重试\"\n        }\n    }\n\n    func audioRecorderEncodeErrorDidOccur(_ audio: AVAudioRecorder, error: Error?) {\n        DispatchQueue.main.async { [weak self, weak audio] in\n            guard let self, let audio, self.recorder === audio else { return }\n            self.cancel()\n            self.hint = \"录音失败，请重试\"\n        }\n    }\n\n    private func restoreSession() {\n        guard let snapshot = sessionSnapshot else { return }\n        sessionSnapshot = nil\n        guard !CallManager.shared.isCalling() else { return }\n        let session = AVAudioSession.sharedInstance()\n        try? session.setActive(false, options: .notifyOthersOnDeactivation)\n        try? session.setCategory(snapshot.0, mode: snapshot.1, options: snapshot.2)\n    }\n\n    deinit {\n        if let recorder {\n            recorder.delegate = nil\n            recorder.stop()\n            try? FileManager.default.removeItem(at: recorder.url)\n        }\n    }\n}\n\n// UIControl tracking reports genuine touch down, drag, release and cancellation.\n// Unlike a tap/long-press gesture sequence, there is no delayed release callback.\nprivate final class PChatHoldTouchControl: UIControl {\n    var down: (() -> Void)?\n    var move: ((CGFloat) -> Void)?\n    var up: (() -> Void)?\n    var cancel: (() -> Void)?\n    var accessibleRecord: (() -> Void)?\n    private var originY: CGFloat = 0\n\n    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {\n        originY = touch.location(in: window).y\n        down?()\n        return true\n    }\n\n    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {\n        move?(touch.location(in: window).y - originY)\n        return true\n    }\n\n    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {\n        guard let touch else {\n            cancel?()\n            return\n        }\n        move?(touch.location(in: window).y - originY)\n        up?()\n    }\n\n    override func cancelTracking(with event: UIEvent?) {\n        cancel?()\n        super.cancelTracking(with: event)\n    }\n\n    override func accessibilityActivate() -> Bool {\n        accessibleRecord?()\n        return true\n    }\n}\n\nprivate struct PChatHoldTouchView: UIViewRepresentable {\n    let label: String\n    let down: () -> Void\n    let move: (CGFloat) -> Void\n    let up: () -> Void\n    let cancel: () -> Void\n    let accessibleRecord: () -> Void\n\n    func makeUIView(context: Context) -> PChatHoldTouchControl {\n        let control = PChatHoldTouchControl()\n        control.isAccessibilityElement = true\n        control.accessibilityTraits = .button\n        return control\n    }\n\n    func updateUIView(_ control: PChatHoldTouchControl, context: Context) {\n        control.accessibilityLabel = label\n        control.down = down\n        control.move = move\n        control.up = up\n        control.cancel = cancel\n        control.accessibleRecord = accessibleRecord\n    }\n}\n"
    src = replace_once(src, "                UncachedMenu(content: { clipperMenu }, label: {\n                    pchatInputCircle(Image(\"ic_attach_file_36pt\", label: Text(String.localized(\"menu_add_attachment\"))))\n                })\n                .buttonStyle(.plain)\n                // This fixes the attach button being hidden sometimes on iOS 15\n                .fixedSize(horizontal: true, vertical: false)\n", "                pchatInputCircle(Image(systemName: \"paperclip\"))\n                    .accessibilityHidden(true)\n                    .allowsHitTesting(false)\n                    .overlay {\n                        PChatComposerAttachmentButton(\n                            photos: { chatViewController?.showPhotoVideoLibrary() },\n                            files: { chatViewController?.showFilesLibrary() }\n                        )\n                    }\n", "matched PChat composer")
    src = replace_once(src, "    @ViewBuilder var clipperMenu: some View {\n        Button(\"图片\", systemImage: \"photo.on.rectangle\") {\n            chatViewController?.showPhotoVideoLibrary()\n        }\n        Button(\"文件\", systemImage: \"doc\") {\n            chatViewController?.showFilesLibrary()\n        }\n        // Voice recording is available through the dedicated text/voice switch.\n        // Preserve the original attachment menu style without contacts, apps or location sharing.\n    }\n\n", "", "matched PChat composer")
    src = replace_once(src, "pchatInputCircle(Image(\"paper_plane\", label: Text(String.localized(\"menu_send\"))))", "pchatInputCircle(Image(systemName: \"paperplane\"))", "matched PChat composer")
    src = replace_once(src, "                    .buttonStyle(.plain)\n                    .disabled(!draft.canSend())", "                    .buttonStyle(.plain)\n                    .accessibilityLabel(Text(String.localized(\"menu_send\")))\n                    .disabled(!draft.canSend())", "matched PChat composer")
    src = replace_once(src, "        image.renderingMode(.template)\n            .resizable()\n            .scaledToFit()\n            .frame(width: 19, height: 19)", "        image\n            .font(.system(size: 19, weight: .medium))\n            .frame(width: 22, height: 22)", "matched PChat composer")
    src = replace_once(src, "// PChat's direct press-to-record path.", "private struct PChatComposerAttachmentButton: UIViewRepresentable {\n    @Environment(\\.isEnabled) private var isEnabled\n    var photos: () -> Void\n    var files: () -> Void\n\n    func makeUIView(context: Context) -> UIButton {\n        let button = UIButton(type: .custom)\n        button.backgroundColor = .clear\n        button.showsMenuAsPrimaryAction = true\n        button.accessibilityLabel = String.localized(\"menu_add_attachment\")\n        return button\n    }\n\n    func updateUIView(_ button: UIButton, context: Context) {\n        button.isEnabled = isEnabled\n        button.menu = UIMenu(children: [\n            UIAction(title: \"图片\", image: UIImage(systemName: \"photo.on.rectangle\")) { _ in photos() },\n            UIAction(title: \"文件\", image: UIImage(systemName: \"doc\")) { _ in files() }\n        ])\n    }\n}\n\n// PChat's direct press-to-record path.", "matched PChat composer")
    path.write_text(src)

    # Restore the original three product tabs. The two non-chat screens
    # are the Morrow feature port, not Delta Chat pages or placeholder routes.
    feature_source = Path(__file__).with_name("PChatPrivateFeatures.swift")
    (root / "deltachat-ios/Coordinator/PChatPrivateFeatures.swift").write_text(feature_source.read_text())

    path = root / "deltachat-ios/Coordinator/AppCoordinator.swift"
    src = path.read_text()
    src = replace_once(src, "import UIKit\n", "import UIKit\nimport SwiftUI\n", "hosting feature tabs")
    src = replace_once(src, "    // the order below is important as well - and there are two enums, here and at\n    // AppStateRestorer (this is error prone and could probably be merged)\n    private let qrTab = 0\n    public  let chatsTab = 1\n    private let settingsTab = 2\n\n", "    public let chatsTab = 0\n    private let dailyTab = 1\n    private let footprintsTab = 2\n\n", "original three tab indices")
    src = replace_once(src, "        let qrNavController = createQrNavigationController()\n        let chatsNavController = createChatsNavigationController()\n        let settingsNavController = createSettingsNavigationController()\n        let tabBarController = UITabBarController()\n        tabBarController.delegate = self\n        tabBarController.viewControllers = [qrNavController, chatsNavController, settingsNavController]\n", "        let tabBarController = UITabBarController()\n        tabBarController.delegate = self\n        tabBarController.viewControllers = [\n            createChatsNavigationController(),\n            createPChatFeatureNavigationController(isDaily: true),\n            createPChatFeatureNavigationController(isDaily: false)\n        ]\n", "original three tab roots")
    src = replace_once(src, "    private func createQrNavigationController() -> UINavigationController {\n        let root = QrPageController(dcAccounts: dcAccounts)\n        let nav = UINavigationController(rootViewController: root)\n        let qrCodeTabImage: UIImage?\n        qrCodeTabImage = UIImage(systemName: \"qrcode\")\n        nav.tabBarItem = UITabBarItem(title: String.localized(\"qr_code\"), image: qrCodeTabImage, tag: qrTab)\n        return nav\n    }\n\n", "", "remove public QR tab")
    src = replace_once(src, "        let chatTabImage = UIImage(named: \"ic_chat\")\n        nav.tabBarItem = UITabBarItem(title: String.localized(\"pref_chats\"), image: chatTabImage, tag: chatsTab)", "        let chatTabImage = UIImage(systemName: \"message\")\n        nav.tabBarItem = UITabBarItem(title: \"消息\", image: chatTabImage, tag: chatsTab)", "restore message tab")
    src = replace_once(src, "    private func createSettingsNavigationController() -> UINavigationController {\n        let root = SettingsViewController(dcAccounts: dcAccounts)\n        let nav = UINavigationController(rootViewController: root)\n        let settingsImage: UIImage?\n        settingsImage = UIImage(systemName: \"gear\")\n        nav.tabBarItem = UITabBarItem(title: String.localized(\"menu_settings\"), image: settingsImage, tag: settingsTab)\n        return nav\n    }\n\n", "    private func createPChatFeatureNavigationController(isDaily: Bool) -> UINavigationController {\n        let title = isDaily ? \"日常\" : \"时光\"\n        let controller: UIViewController\n        if #available(iOS 17.0, *) {\n            controller = MainActor.assumeIsolated {\n                let runtime = PChatFeatureRuntime.shared\n                runtime.reconcile()\n                return UIHostingController(rootView: PChatFeatureRoot(\n                    isDaily: isDaily, store: runtime.store, locator: runtime.locator,\n                    localProfiles: { [weak self] in\n                        self?.pchatLocalDailyProfiles() ?? PChatLocalDailyProfiles()\n                    }\n                ))\n            }\n        } else {\n            let fallback = UIViewController()\n            let label = UILabel()\n            label.text = \"此功能需要 iOS 17 或更新版本\"\n            label.textAlignment = .center\n            label.numberOfLines = 0\n            fallback.view.backgroundColor = .systemBackground\n            fallback.view.addSubview(label)\n            label.translatesAutoresizingMaskIntoConstraints = false\n            NSLayoutConstraint.activate([\n                label.centerXAnchor.constraint(equalTo: fallback.view.centerXAnchor),\n                label.centerYAnchor.constraint(equalTo: fallback.view.centerYAnchor)\n            ])\n            controller = fallback\n        }\n        let nav = UINavigationController(rootViewController: controller)\n        nav.setNavigationBarHidden(true, animated: false)\n        nav.tabBarItem = UITabBarItem(title: title,\n            image: UIImage(systemName: isDaily ? \"circle.dashed\" : \"map\"),\n            tag: isDaily ? dailyTab : footprintsTab)\n        return nav\n    }\n\n", "host original daily and time")
    src = replace_once(src, "        let lastActiveTab = appStateRestorer.restoreLastActiveTab()\n        if lastActiveTab == -1 {\n            // no stored tab\n            showTab(index: chatsTab)\n        } else {\n            showTab(index: lastActiveTab)\n        }", "        // PChat always opens the chat surface at launch.\n        showTab(index: chatsTab)", "start at chat")
    src = replace_once(src, "            showTab(index: qrTab)\n            if let navController", "            presentQrCodeController()\n            if let navController", "legacy QR link compatibility")
    src = replace_once(src, "        popTabsToRootViewControllers()\n        window.rootViewController = tabBarController\n        showTab(index: qrTab)\n        window.makeKeyAndVisible()", "        // Legacy pairing can still be reached internally during migration.\n        popTabsToRootViewControllers()\n        window.rootViewController = tabBarController\n        showTab(index: chatsTab)\n        if let nav = tabBarController.selectedViewController as? UINavigationController {\n            let qr = QrPageController(dcAccounts: dcAccounts)\n            qr.hidesBottomBarWhenPushed = true\n            nav.pushViewController(qr, animated: false)\n        }\n        window.makeKeyAndVisible()", "legacy pairing off tab bar")
    src = replace_once(src, "                    showTab(index: settingsTab)\n                    guard let root = tabBarController.selectedViewController as? UINavigationController else { return }\n                    let advancedViewController = AdvancedViewController(dcAccounts: dcAccounts)\n                    let transportViewController = TransportListViewController(dcContext: dcContext, dcAccounts: dcAccounts, continueQrScan: code)\n                    root.setViewControllers([root.viewControllers[0], advancedViewController, transportViewController], animated: true)", "                    showTab(index: chatsTab)\n                    guard let root = tabBarController.selectedViewController as? UINavigationController,\n                          let chatRoot = root.viewControllers.first else { return }\n                    let advancedViewController = AdvancedViewController(dcAccounts: dcAccounts)\n                    advancedViewController.hidesBottomBarWhenPushed = true\n                    let transportViewController = TransportListViewController(dcContext: dcContext, dcAccounts: dcAccounts, continueQrScan: code)\n                    root.setViewControllers([chatRoot, advancedViewController, transportViewController], animated: true)", "internal transport recovery off tab bar")
    src = replace_once(src, "        self.tabBarController.setViewControllers([createQrNavigationController(),\n                                                  createChatsNavigationController(),\n                                                  createSettingsNavigationController()], animated: false)", "        self.tabBarController.setViewControllers([\n            createChatsNavigationController(),\n            createPChatFeatureNavigationController(isDaily: true),\n            createPChatFeatureNavigationController(isDaily: false)\n        ], animated: false)", "restore three tabs after account reset")
    path.write_text(src)

    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "        hidesBottomBarWhenPushed = true", "        hidesBottomBarWhenPushed = false", "keep original three tabs visible in conversation")
    src = replace_once(src, "            toolbarContainerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),", "            toolbarContainerView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),", "composer above tab bar")
    src = replace_once(src, "        toolbarHeight = toolbarContainerView.frame.height - view.keyboardLayoutGuide.layoutFrame.height", "        let keyboardOverlap = max(0, view.keyboardLayoutGuide.layoutFrame.height - view.safeAreaInsets.bottom)\n        toolbarHeight = max(0, toolbarContainerView.frame.height - keyboardOverlap)", "keyboard overlap above safe area")
    src = replace_once(src, "        let topInset = max(toolbarContainerView.frame.height, view.safeAreaInsets.bottom)", "        let topInset = toolbarContainerView.frame.height + view.safeAreaInsets.bottom", "keep last message above composer and tabs")
    src = replace_once(src, "        let bottomHeight = max(toolbarContainerView.frame.height, view.safeAreaInsets.bottom) + edgeEffectExtension.bottom", "        let bottomHeight = toolbarContainerView.frame.height + view.safeAreaInsets.bottom + edgeEffectExtension.bottom", "edge effect includes bottom bar")
    path.write_text(src)

    path = root / "deltachat-ios.xcodeproj/project.pbxproj"
    src = path.read_text()
    src = replace_once(src, "\t\t7A451DB01FB1F84900177250 /* AppCoordinator.swift in Sources */ = {isa = PBXBuildFile; fileRef = 7A451DAF1FB1F84900177250 /* AppCoordinator.swift */; };", "\t\t7A451DB01FB1F84900177250 /* AppCoordinator.swift in Sources */ = {isa = PBXBuildFile; fileRef = 7A451DAF1FB1F84900177250 /* AppCoordinator.swift */; };\n\t\tF3A180DCE000000000000002 /* PChatPrivateFeatures.swift in Sources */ = {isa = PBXBuildFile; fileRef = F3A180DCE000000000000001 /* PChatPrivateFeatures.swift */; };", "feature build entry")
    src = replace_once(src, "\t\t7A451DAF1FB1F84900177250 /* AppCoordinator.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppCoordinator.swift; sourceTree = \"<group>\"; };", "\t\t7A451DAF1FB1F84900177250 /* AppCoordinator.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AppCoordinator.swift; sourceTree = \"<group>\"; };\n\t\tF3A180DCE000000000000001 /* PChatPrivateFeatures.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = PChatPrivateFeatures.swift; sourceTree = \"<group>\"; };", "feature source file")
    src = replace_once(src, "\t\t\t\t7A451DAF1FB1F84900177250 /* AppCoordinator.swift */,", "\t\t\t\t7A451DAF1FB1F84900177250 /* AppCoordinator.swift */,\n\t\t\t\tF3A180DCE000000000000001 /* PChatPrivateFeatures.swift */,", "feature source group")
    src = replace_once(src, "\t\t\t\t7A451DB01FB1F84900177250 /* AppCoordinator.swift in Sources */,", "\t\t\t\t7A451DB01FB1F84900177250 /* AppCoordinator.swift in Sources */,\n\t\t\t\tF3A180DCE000000000000002 /* PChatPrivateFeatures.swift in Sources */,", "feature in main application target")
    path.write_text(src)

    path = root / "deltachat-ios/Handler/AppStateRestorer.swift"
    src = path.read_text()
    src = replace_once(src, "private let lastActiveTabKey = \"last_active_tab3\"", "private let lastActiveTabKey = \"pchat_last_active_tab\"", "isolate old navigation preference")
    src = replace_once(src, "case qrTab = 11", "case chatTab = 11", "new chat index")
    src = replace_once(src, "case chatTab = 12", "case dailyTab = 12", "new daily index")
    src = replace_once(src, "case settingsTab = 13", "case footprintsTab = 13", "new time index")
    src = replace_once(src, "case .qrTab, .chatTab, .settingsTab:", "case .chatTab, .dailyTab, .footprintsTab:", "new tab restoration enum")
    path.write_text(src)

    # Use a conversation as the message tab root instead of a conversation list.
    path = root / "deltachat-ios/Coordinator/AppCoordinator.swift"
    src = path.read_text()
    src = replace_once(src, "    private func createChatsNavigationController() -> UINavigationController {\n        let root = ChatListViewController(dcContext: dcAccounts.getSelected(), dcAccounts: dcAccounts, isArchive: false)\n        let nav = UINavigationController(rootViewController: root)\n        let chatTabImage = UIImage(systemName: \"message\")\n        nav.tabBarItem = UITabBarItem(title: \"消息\", image: chatTabImage, tag: chatsTab)\n        return nav\n    }\n\n", "    // An invalid saved binding must never cause selection of a different peer.\n    private func pchatVerifiedAddress(_ chatId: Int, context: DcContext) -> String? {\n        let chat = context.getChat(chatId: chatId)\n        guard chat.isValid, !chat.isMultiUser, !chat.isSelfTalk, !chat.isDeviceTalk,\n              !chat.isMailinglist, !chat.isOutBroadcast, !chat.isInBroadcast,\n              !chat.isContactRequest, chat.isEncrypted, chat.canSend else { return nil }\n        let ids = chat.getContactIds(context).filter { $0 != Int(DC_CONTACT_ID_SELF) }\n        guard ids.count == 1 else { return nil }\n        let peer = context.getContact(id: ids[0])\n        guard peer.isVerified, peer.isKeyContact, !peer.isBlocked, !peer.isBot, !peer.email.isEmpty else { return nil }\n        return peer.email\n    }\n\n    private func pchatBoundChatId(allowMigration: Bool = false) -> Int? {\n        let context = dcAccounts.getSelected()\n        guard context.isConfigured(), let ownAddress = context.addr, !ownAddress.isEmpty else { return nil }\n        let key = \"PChat.boundPeer.\" + String(context.id) + \".\" + ownAddress\n        let defaults = UserDefaults.standard\n        if defaults.object(forKey: key) != nil {\n            guard let binding = defaults.dictionary(forKey: key),\n                  let chatId = binding[\"chatId\"] as? Int,\n                  let address = binding[\"address\"] as? String,\n                  pchatVerifiedAddress(chatId, context: context) == address else { return nil }\n            return chatId\n        }\n        // Migrate only an existing, unambiguous locally verified peer.\n        // Notification and link navigation never create a binding.\n        guard allowMigration else { return nil }\n        let verifiedContacts = context.getContacts(flags: 0).filter { id in\n            guard id != Int(DC_CONTACT_ID_SELF), id != Int(DC_CONTACT_ID_DEVICE) else { return false }\n            let contact = context.getContact(id: id)\n            return contact.isVerified && contact.isKeyContact && !contact.isBlocked && !contact.isBot\n        }\n        guard verifiedContacts.count == 1 else { return nil }\n        let chatId = context.getChatIdByContactId(verifiedContacts[0])\n        guard chatId != 0, let address = pchatVerifiedAddress(chatId, context: context) else { return nil }\n        defaults.set([\"address\": address, \"chatId\": chatId], forKey: key)\n        return chatId\n    }\n\n    func pchatAcceptsChat(accountId: Int, chatId: Int) -> Bool {\n        accountId == dcAccounts.getSelected().id && pchatBoundChatId() == chatId\n    }\n\n    private func pchatRefreshChatRoot() {\n        guard let nav = tabBarController.viewControllers?[chatsTab] as? UINavigationController else { return }\n        if let chatId = pchatBoundChatId(allowMigration: true) {\n            if let root = nav.viewControllers.first as? ChatViewController, root.chatId == chatId { return }\n            let root = ChatViewController(dcContext: dcAccounts.getSelected(), chatId: chatId)\n            nav.setViewControllers([root], animated: false)\n        } else if !(nav.viewControllers.first is PChatWaitingConversationController) {\n            nav.setViewControllers([PChatWaitingConversationController(onRetry: { [weak self] in self?.pchatRefreshChatRoot() })], animated: false)\n        }\n    }\n\n    private func createChatsNavigationController() -> UINavigationController {\n        let root: UIViewController\n        if let chatId = pchatBoundChatId(allowMigration: true) {\n            root = ChatViewController(dcContext: dcAccounts.getSelected(), chatId: chatId)\n        } else {\n            root = PChatWaitingConversationController(onRetry: { [weak self] in self?.pchatRefreshChatRoot() })\n        }\n        let nav = UINavigationController(rootViewController: root)\n        let chatTabImage = UIImage(systemName: \"message\")\n        nav.tabBarItem = UITabBarItem(title: \"消息\", image: chatTabImage, tag: chatsTab)\n        return nav\n    }\n\n", "direct root conversation and verified binding")
    src = replace_once(src, "    func showChat(chatId: Int, msgId: Int? = nil, openHighlightedMsg: Bool = false, animated: Bool = true, clearViewControllerStack: Bool = false) {\n        showTab(index: chatsTab)\n        if let rootController = self.tabBarController.selectedViewController as? UINavigationController,\n           let chatListViewController = rootController.viewControllers.first as? ChatListViewController {\n            chatListViewController.setLongTapEditing(false)\n            if let msgId, openHighlightedMsg {\n                let dcContext = dcAccounts.getSelected()\n                let chatViewController = ChatViewController(dcContext: dcContext, chatId: chatId, highlightedMsg: msgId)\n                chatListViewController.backButtonUpdateableDataSource = chatViewController\n                let webxdcVC = WebxdcViewController(dcContext: dcContext, messageId: msgId)\n                let controllers: [UIViewController] = [chatListViewController, chatViewController, webxdcVC]\n                rootController.setViewControllers(controllers, animated: animated)\n            } else {\n                if clearViewControllerStack {\n                    rootController.popToRootViewController(animated: false)\n                }\n                chatListViewController.showChat(chatId: chatId, highlightedMsg: msgId, animated: animated)\n            }\n        }\n    }\n\n", "    func showChat(chatId: Int, msgId: Int? = nil, openHighlightedMsg: Bool = false, animated: Bool = true, clearViewControllerStack: Bool = false) {\n        guard !openHighlightedMsg,\n              pchatAcceptsChat(accountId: dcAccounts.getSelected().id, chatId: chatId),\n              let nav = tabBarController.viewControllers?[chatsTab] as? UINavigationController else { return }\n        showTab(index: chatsTab)\n        if msgId == nil, let root = nav.viewControllers.first as? ChatViewController, root.chatId == chatId {\n            if clearViewControllerStack || nav.topViewController !== root {\n                nav.popToRootViewController(animated: animated)\n            }\n            return\n        }\n        let root = ChatViewController(dcContext: dcAccounts.getSelected(), chatId: chatId, highlightedMsg: msgId)\n        nav.setViewControllers([root], animated: animated)\n    }\n\n", "route only bound chat without list stack")
    src = replace_once(src, "    func handleDeepLinkURL(_ url: URL) -> Bool {\n        if url.absoluteString.starts(with: \"chat.delta.deeplink://webxdc?\") {\n            return handleWebxdcDeeplink(url: url)\n        } else if url.absoluteString.starts(with: \"chat.delta.deeplink://chat?\") {\n            return handleOpenChatDeeplink(url: url)\n        } else if url.absoluteString.starts(with: \"chat.delta.deeplink://share?\") {\n            return handleShareDeeplink(url: url)\n        } else {\n            return false\n        }\n    }\n\n", "    func handleDeepLinkURL(_ url: URL) -> Bool {\n        guard url.absoluteString.starts(with: \"chat.delta.deeplink://chat?\") else { return false }\n        return handleOpenChatDeeplink(url: url)\n    }\n\n", "disable unrelated message routes")
    src = replace_once(src, "    private func handleOpenChatDeeplink(url: URL) -> Bool {\n        guard let appDelegate = UIApplication.shared.delegate as? AppDelegate,\n              let parameters = url.queryParameters,\n              let accountIdString = parameters[\"accountId\"],\n              let accountId = Int(accountIdString),\n              let chatIdString = parameters[\"chatId\"],\n              let chatId = Int(chatIdString) else {\n            logger.error(\"Missing parameters in URL \\(url)\")\n            return false\n        }\n\n        if dcAccounts.getSelected().id != accountId {\n            if !dcAccounts.select(id: accountId) {\n                return false\n            }\n            appDelegate.reloadDcContext()\n        } else {\n            // check if chat is already opened\n            if let navController = self.tabBarController.selectedViewController as? UINavigationController,\n               let topViewController = navController.topViewController,\n               let chatViewController = topViewController as? ChatViewController,\n               chatViewController.chatId == chatId {\n                // do nothing, the app shows the correct view\n                return true\n            }\n        }\n\n        let chat = dcAccounts.getSelected().getChat(chatId: chatId)\n        if chat.isValid {\n            showChat(chatId: chatId, animated: false, clearViewControllerStack: true)\n        } else {\n            showChats()\n        }\n        return true\n    }\n    \n", "    private func handleOpenChatDeeplink(url: URL) -> Bool {\n        guard let parameters = url.queryParameters,\n              let accountId = parameters[\"accountId\"].flatMap(Int.init),\n              let chatId = parameters[\"chatId\"].flatMap(Int.init),\n              pchatAcceptsChat(accountId: accountId, chatId: chatId) else { return false }\n        if !isShowingChat(chatId: chatId) {\n            showChat(chatId: chatId, animated: false, clearViewControllerStack: true)\n        }\n        return true\n    }\n\n", "prevent deep link account switching")
    src = replace_once(src, "    func handleMailtoURL(_ url: URL, askToChat: Bool = true) -> Bool {\n        if RelayHelper.shared.parseMailtoUrl(url) {\n            showTab(index: chatsTab)\n            if let rootController = self.tabBarController.selectedViewController as? UINavigationController {\n                rootController.popToRootViewController(animated: false)\n                if let controller = rootController.viewControllers.first as? ChatListViewController {\n                    controller.handleMailto(askToChat: askToChat)\n                    return true\n                }\n            }\n        } else {\n            logger.warning(\"Could not parse mailto: URL\")\n        }\n        RelayHelper.shared.finishRelaying()\n        return false\n    }\n\n", "    func handleMailtoURL(_ url: URL, askToChat: Bool = true) -> Bool {\n        // No arbitrary recipient selection in the private conversation product.\n        return false\n    }\n\n", "remove arbitrary recipient selection")
    src = replace_once(src, "    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {\n        // if the chatlist is already visible when tapping, scroll chatlist to top\n        if let navigationController = viewController as? UINavigationController,\n           let chatListViewController = navigationController.viewControllers.first as? ChatListViewController,\n           let viewModel = chatListViewController.viewModel,\n           let chatsTab = tabBarController.selectedViewController as? UINavigationController,\n           chatsTab.topViewController == chatListViewController {\n            if viewModel.searchActive {\n                chatListViewController.quitSearch(animated: true) // this includes scrollToTop()\n            } else {\n                chatListViewController.tableView.scrollToTop(animated: true)\n            }\n        }\n\n        return true\n    }\n\n", "    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {\n        if viewController === tabBarController.viewControllers?[chatsTab] {\n            pchatRefreshChatRoot()\n        }\n        return true\n    }\n\n", "refresh the one conversation on tab selection")
    src += "\n\n// This is an activation status, never a chat/contact list.\nprivate final class PChatWaitingConversationController: UIViewController {\n    private let onRetry: () -> Void\n\n    init(onRetry: @escaping () -> Void) {\n        self.onRetry = onRetry\n        super.init(nibName: nil, bundle: nil)\n    }\n\n    required init?(coder: NSCoder) { fatalError(\"init(coder:) has not been implemented\") }\n\n    override func viewDidLoad() {\n        super.viewDidLoad()\n        title = \"消息\"\n        view.backgroundColor = .systemBackground\n        let label = UILabel()\n        label.text = \"等待专属聊天激活\"\n        label.font = .preferredFont(forTextStyle: .body)\n        label.textColor = .secondaryLabel\n        label.textAlignment = .center\n        label.numberOfLines = 0\n        let retry = UIButton(type: .system)\n        retry.setTitle(\"重新检查\", for: .normal)\n        retry.addTarget(self, action: #selector(retryPressed), for: .touchUpInside)\n        let stack = UIStackView(arrangedSubviews: [label, retry])\n        stack.axis = .vertical\n        stack.spacing = 12\n        stack.translatesAutoresizingMaskIntoConstraints = false\n        view.addSubview(stack)\n        NSLayoutConstraint.activate([\n            stack.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),\n            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),\n            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),\n            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24)\n        ])\n    }\n\n    @objc private func retryPressed() { onRetry() }\n}\n"
    path.write_text(src)

    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "        titleView.addTarget(self, action: #selector(chatProfilePressed), for: .primaryActionTriggered)", "        // The private conversation title is display-only. No account/contact settings route.", "make partner header display only")
    src = replace_once(src, "            let button = UIBarButtonItem(image: UIImage(systemName: \"square.grid.2x2\"), style: .plain, target: self, action: #selector(appsAndMediaPressed))\n            button.accessibilityLabel = String.localized(\"apps_and_media\")\n            rightBarButtonItems.append(button)\n", "            // No private-app or all-media navigation menu in the direct conversation.\n", "remove unrelated top-right app menu")
    path.write_text(src)

    path = root / "deltachat-ios/AppDelegate.swift"
    src = path.read_text()
    src = replace_once(src, "            let prevAccountId = dcAccounts.getSelected().id\n            if accountId != prevAccountId {\n                if !dcAccounts.select(id: accountId) {\n                    completionHandler()\n                    return\n                }\n                UserDefaults.standard.setValue(prevAccountId, forKey: Constants.Keys.lastSelectedAccountKey)\n                reloadDcContext()\n            }", "            // Never switch accounts or open an unrelated chat from a notification.\n            guard accountId == dcAccounts.getSelected().id else {\n                completionHandler()\n                return\n            }\n            if let chatId, !appCoordinator.pchatAcceptsChat(accountId: accountId, chatId: chatId) {\n                completionHandler()\n                return\n            }", "notification account and peer routing guard")
    path.write_text(src)


    # PChat personalization: only a chat background and the bound account's own name/avatar.
    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "        // The private conversation title is display-only. No account/contact settings route.", "        titleView.addTarget(self, action: #selector(pchatShowPersonalization), for: .primaryActionTriggered)\n        titleView.accessibilityHint = \"聊天背景、我的昵称和头像\"", "personalization menu entry")
    src = replace_once(src, "        let traitCollection = traitCollection\n        func setDefaultBackgroundImage() {\n            view.image = UIImage(named: traitCollection.userInterfaceStyle == .light ? \"background_light\" : \"background_dark\")\n        }\n        if let backgroundImageName = UserDefaults.standard.string(forKey: Constants.Keys.backgroundImageName) {\n            view.sd_setImage(with: Utils.getBackgroundImageURL(name: backgroundImageName),\n                             placeholderImage: nil,\n                             options: [.retryFailed]) { (_, error, _, _) in\n                if let error = error {\n                    logger.error(\"Error loading background image: \\(error.localizedDescription)\" )\n                    DispatchQueue.main.async {\n                        setDefaultBackgroundImage()\n                    }\n                }\n            }\n        } else {\n            setDefaultBackgroundImage()\n        }\n", "        view.image = UIImage(named: traitCollection.userInterfaceStyle == .light ? \"background_light\" : \"background_dark\")\n", "avoid stale async wallpaper from old cache")
    src = replace_once(src, "        super.viewWillAppear(animated)\n        updateTitle()", "        super.viewWillAppear(animated)\n        pchatRefreshWallpaper()\n        updateTitle()", "reload local wallpaper on returning to the conversation")
    src = replace_once(src, "    private func updateTitle() {", "    // The only user-facing settings in PChat's single conversation.\n    @objc private func pchatShowPersonalization() {\n        guard presentedViewController == nil else { return }\n        let menu = UIAlertController(title: \"个性化\", message: nil, preferredStyle: .safeActionSheet)\n        menu.addAction(UIAlertAction(title: \"聊天背景\", style: .default) { [weak self] _ in\n            guard let self else { return }\n            self.navigationController?.pushViewController(WallpaperViewController(dcContext: self.dcContext), animated: true)\n        })\n        menu.addAction(UIAlertAction(title: \"我的昵称\", style: .default) { [weak self] _ in\n            self?.pchatEditNickname()\n        })\n        menu.addAction(UIAlertAction(title: \"我的头像\", style: .default) { [weak self] _ in\n            guard let self else { return }\n            self.navigationController?.pushViewController(SelfProfileViewController(pchatAvatarContext: self.dcContext), animated: true)\n        })\n        menu.addAction(UIAlertAction(title: \"取消\", style: .cancel))\n        if let popover = menu.popoverPresentationController {\n            popover.sourceView = titleView\n            popover.sourceRect = titleView.bounds\n        }\n        present(menu, animated: true)\n    }\n\n    private func pchatEditNickname() {\n        let alert = UIAlertController(title: \"我的昵称\", message: nil, preferredStyle: .alert)\n        alert.addTextField { [weak self] field in\n            field.text = self?.dcContext.displayname\n            field.placeholder = \"输入昵称\"\n            field.clearButtonMode = .whileEditing\n        }\n        alert.addAction(UIAlertAction(title: \"取消\", style: .cancel))\n        alert.addAction(UIAlertAction(title: \"保存\", style: .default) { [weak self, weak alert] _ in\n            guard let self, let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }\n            self.dcContext.displayname = name\n            self.tableView.reloadData()\n        })\n        present(alert, animated: true)\n    }\n\n    private func pchatRefreshWallpaper() {\n        // Read the current local file, not the cached image for a previously selected wallpaper.\n        if let name = UserDefaults.standard.string(forKey: Constants.Keys.backgroundImageName),\n           let url = Utils.getBackgroundImageURL(name: name),\n           let image = UIImage(contentsOfFile: url.path) {\n            backgroundContainer.image = image\n        } else {\n            backgroundContainer.image = UIImage(named: traitCollection.userInterfaceStyle == .light ? \"background_light\" : \"background_dark\")\n        }\n    }\n\n    private func updateTitle() {", "personalization routes and immediate wallpaper update")
    path.write_text(src)

    path = root / "deltachat-ios/Controller/Settings/SelfProfileViewController.swift"
    src = path.read_text()
    src = replace_once(src, "    private let dcContext: DcContext", "    private let dcContext: DcContext\n    private var pchatAvatarOnly = false", "avatar-only profile mode")
    src = replace_once(src, "    private lazy var sections: [SectionConfigs] = {\n        let nameSection", "    private lazy var sections: [SectionConfigs] = {\n        if pchatAvatarOnly {\n            return [SectionConfigs(headerTitle: nil, footerTitle: nil, cells: [avatarSelectionCell])]\n        }\n        let nameSection", "show only the existing avatar picker")
    src = replace_once(src, "    required init?(coder aDecoder: NSCoder) {", "    init(pchatAvatarContext: DcContext) {\n        self.dcContext = pchatAvatarContext\n        super.init(style: .insetGrouped)\n        pchatAvatarOnly = true\n        hidesBottomBarWhenPushed = true\n    }\n\n    required init?(coder aDecoder: NSCoder) {", "initialize avatar editor for the bound account")
    src = replace_once(src, "        title = String.localized(dcContext.isTeamProfile ? \"team_profile\" : \"pref_profile_info_headline\")", "        title = pchatAvatarOnly ? \"我的头像\" : String.localized(dcContext.isTeamProfile ? \"team_profile\" : \"pref_profile_info_headline\")", "avatar editor title")
    src = replace_once(src, "        doneButton.isEnabled = !(nameCell.textField.text?.isEmpty ?? true)", "        doneButton.isEnabled = pchatAvatarOnly || !(nameCell.textField.text?.isEmpty ?? true)", "avatar save does not require nickname")
    src = replace_once(src, "        dcContext.selfstatus = statusCell.getText()\n        dcContext.displayname = nameCell.getText()", "        if !pchatAvatarOnly {\n            dcContext.selfstatus = statusCell.getText()\n            dcContext.displayname = nameCell.getText()\n        }", "avatar-only changes preserve existing nickname and status")
    path.write_text(src)


    # Native tab bar badge for the one bound conversation only.
    path = root / "deltachat-ios/Coordinator/AppCoordinator.swift"
    src = path.read_text()
    src = replace_once(src, "    private let appStateRestorer = AppStateRestorer.shared", "    private let appStateRestorer = AppStateRestorer.shared\n    static let pchatUnreadCountChanged = Notification.Name(\"PChat.boundPeerUnreadCountChanged\")", "private unread refresh notification")
    src = replace_once(src, "    private func pchatRefreshChatRoot() {\n        guard let nav = tabBarController.viewControllers?[chatsTab] as? UINavigationController else { return }", "    private func pchatRefreshChatRoot() {\n        guard let nav = tabBarController.viewControllers?[chatsTab] as? UINavigationController else { return }\n        defer { pchatRefreshMessageBadge() }", "refresh badge when the bound chat root is checked")
    src = replace_once(src, "        nav.tabBarItem = UITabBarItem(title: \"消息\", image: chatTabImage, tag: chatsTab)\n        return nav", "        nav.tabBarItem = UITabBarItem(title: \"消息\", image: chatTabImage, tag: chatsTab)\n        pchatSetMessageBadge(on: nav.tabBarItem)\n        return nav", "show existing unread count on initial tab creation")
    src = replace_once(src, "    private func createPChatFeatureNavigationController(isDaily: Bool) -> UINavigationController {", "    // The number is read from the bound Delta Chat conversation, never incremented\n    // manually and never aggregated across accounts or other conversations.\n    private func pchatSetMessageBadge(on item: UITabBarItem) {\n        let count = pchatBoundChatId().map { dcAccounts.getSelected().getUnreadMessages(chatId: $0) } ?? 0\n        switch count {\n        case 1...: item.badgeValue = String(count)\n        default: item.badgeValue = nil\n        }\n        item.badgeColor = .systemRed\n    }\n\n    private func pchatRefreshMessageBadge() {\n        guard let tabs = window.rootViewController as? UITabBarController,\n              tabs === tabBarController,\n              let item = tabs.viewControllers?[chatsTab].tabBarItem else { return }\n        pchatSetMessageBadge(on: item)\n    }\n\n    @objc private func pchatUnreadEvent(_ notification: Notification) {\n        // Core notifications can arrive on a background thread. Re-read the actual\n        // count on the main thread after delivery, rather than counting notifications.\n        DispatchQueue.main.async { [weak self] in self?.pchatRefreshMessageBadge() }\n    }\n\n    private func pchatObserveUnreadEvents() {\n        let center = NotificationCenter.default\n        for event in [Event.incomingMessage, Event.messagesChanged, Event.messagesNoticed,\n                      Event.chatModified, Event.contactsChanged,\n                      UIApplication.didBecomeActiveNotification, Self.pchatUnreadCountChanged] {\n            center.addObserver(self, selector: #selector(pchatUnreadEvent(_:)), name: event, object: nil)\n        }\n    }\n\n    private func createPChatFeatureNavigationController(isDaily: Bool) -> UINavigationController {", "read actual peer unread count and observe core events")
    src = replace_once(src, "        super.init()\n        initializeRootController()", "        super.init()\n        pchatObserveUnreadEvents()\n        initializeRootController()", "attach badge observers once")
    src = replace_once(src, "    func showTab(index: Int) {\n        tabBarController.selectedIndex = index\n    }", "    deinit {\n        NotificationCenter.default.removeObserver(self)\n    }\n\n    func showTab(index: Int) {\n        tabBarController.selectedIndex = index\n        pchatRefreshMessageBadge()\n    }", "refresh badge after programmatic tab selection")
    src = replace_once(src, "        appStateRestorer.tabBarController(tabBarController, didSelect: viewController)\n    }", "        appStateRestorer.tabBarController(tabBarController, didSelect: viewController)\n        pchatRefreshMessageBadge()\n    }", "refresh badge on user tab change")
    path.write_text(src)

    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "            self.dcContext.marknoticedChat(chatId: self.chatId)\n        }\n\n        handleUserVisibility(isVisible: true)", "            self.dcContext.marknoticedChat(chatId: self.chatId)\n            NotificationCenter.default.post(name: AppCoordinator.pchatUnreadCountChanged, object: nil)\n        }\n\n        handleUserVisibility(isVisible: true)", "refresh count after core notices conversation")
    src = replace_once(src, "    @objc func applicationDidBecomeActive(_ notification: NSNotification) {\n        if navigationController?.visibleViewController == self {\n            handleUserVisibility(isVisible: true)\n        }", "    // A navigation controller can report a visibleViewController in a background\n    // tab. Only the actual selected and displayed conversation may mark messages seen.\n    private var pchatConversationIsDisplayed: Bool {\n        guard let nav = navigationController, nav.visibleViewController === self,\n              viewIfLoaded?.window != nil else { return false }\n        if let tabs = tabBarController {\n            return tabs.selectedViewController === nav\n        }\n        return true\n    }\n\n    @objc func applicationDidBecomeActive(_ notification: NSNotification) {\n        handleUserVisibility(isVisible: pchatConversationIsDisplayed)", "do not mark hidden messages seen when returning to app")
    src = replace_once(src, "    func markSeenMessagesInVisibleArea() {\n        if isVisibleToUser,\n           let indexPaths = tableView.indexPathsForVisibleRows {", "    func markSeenMessagesInVisibleArea() {\n        if isVisibleToUser, pchatConversationIsDisplayed,\n           UIApplication.shared.applicationState == .active,\n           let indexPaths = tableView.indexPathsForVisibleRows {", "only actual visible active conversation can mark messages seen")
    src = replace_once(src, "                    self?.dcContext.markSeenMessages(messageIds: visibleMessagesIds)", "                    guard let self else { return }\n                    self.dcContext.markSeenMessages(messageIds: visibleMessagesIds)\n                    NotificationCenter.default.post(name: AppCoordinator.pchatUnreadCountChanged, object: nil)", "refresh badge after visible messages marked seen")
    path.write_text(src)

    # Keep the upstream bubbles and status symbols. Only change the clock
    # shown inside the conversation; date separators still show the day.
    path = root / "deltachat-ios/Chat/Views/StatusView.swift"
    src = path.read_text()
    src = replace_once(src, "    public func prepareForReuse() {", """    private static func pchatClock(_ date: Date) -> String {
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    public func prepareForReuse() {""", "add fixed local 24-hour chat clock")
    src = replace_once(src, "dateLabel.text = message.formattedSentDate()", "dateLabel.text = Self.pchatClock(message.sentDate)", "display chat clock")
    src = replace_once(src, "message.formattedSentDate()", "pchatClock(message.sentDate)", "use the same time for VoiceOver")
    path.write_text(src)

    path = root / "deltachat-ios/Chat/Views/Cells/BaseMessageCell.swift"
    src = path.read_text()
    src = replace_once(src, "    private var timer: Timer?\n", "", "remove relative timestamp timer storage")
    src = replace_once(src, """            let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                guard let self else { return }

                self.statusView.dateLabel.text = msg.formattedSentDate()
            }

            self.timer = timer
""", "", "stop replacing the clock with relative time")
    src = replace_once(src, "        timer?.invalidate()\n        timer = nil\n", "", "remove unused relative timestamp cleanup")
    path.write_text(src)

    # The direct conversation already uses native Quick Look for image previews
    # and the existing secure call/navigation actions. Reuse the same message ID
    # for retries; do not create a new outgoing message or change its encryption.
    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, """        if message.state == DC_STATE_OUT_FAILED {
            info(for: message.id)
        } else if message.type == DC_MSG_VCARD {""", """        if message.state == DC_STATE_OUT_FAILED {
            pchatOfferRetry(message.id)
        } else if message.type == DC_MSG_VCARD {""", "offer retry when failed text is tapped")
    src = replace_once(src, """        if message.state == DC_STATE_OUT_FAILED {
            info(for: message.id)
        }
    }
}

// MARK: - MediaPickerDelegate""", """        if message.state == DC_STATE_OUT_FAILED {
            pchatOfferRetry(message.id)
        }
    }

    private func pchatOfferRetry(_ id: Int) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "发送失败", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "重发", style: .default) { [weak self] _ in
            guard let self, self.dcChat.canSend, self.dcChat.isEncrypted else { return }
            let msg = self.dcContext.getMessage(id: id)
            guard msg.isValid, msg.chatId == self.chatId,
                  msg.isFromCurrentSender, msg.state == DC_STATE_OUT_FAILED else { return }
            self.resendSingle(id)
        })
        alert.addAction(UIAlertAction(title: "查看详情", style: .default) { [weak self] _ in
            self?.info(for: id)
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - MediaPickerDelegate""", "retry the same failed encrypted message, preserving failure details")
    path.write_text(src)

    path = root / "deltachat-ios/Chat/Views/Cells/TextMessageCell.swift"
    src = path.read_text()
    src = replace_once(src, """        if msg.type == DC_MSG_CALL {
            msg.text = "📞 " + (msg.text ?? "")
        }""", """        // Delta Chat supplies this exact localized stock string. Do not infer
        // missed calls from arbitrary user text or tint other call outcomes.
        let isMissed = msg.type == DC_MSG_CALL && msg.text == String.localized("missed_call")
        if msg.type == DC_MSG_CALL {
            msg.text = "📞 " + (msg.text ?? "")
        }""", "identify only native missed call events")
    src = replace_once(src, """                     highlight: highlight)
    }
}""", """                     highlight: highlight)
        if isMissed, let text = messageLabel.attributedText {
            let colored = NSMutableAttributedString(attributedString: text)
            colored.addAttribute(.foregroundColor, value: UIColor.systemRed, range: NSRange(location: 0, length: colored.length))
            messageLabel.attributedText = colored
        }
    }
}""", "mark missed call text without changing normal call styling")
    path.write_text(src)

    # Restrict only this chat's photo chooser; leave avatar/wallpaper pickers unchanged.
    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "        mediaPicker?.showGallery()",
                       "        mediaPicker?.showGallery(imagesOnly: true)", "chat gallery allows only photos")
    path.write_text(src)

    path = root / "deltachat-ios/Helper/MediaPicker.swift"
    src = path.read_text()
    src = replace_once(src, "func showGallery(allowCropping: Bool = false, sendAsFile: Bool = false)",
                       "func showGallery(allowCropping: Bool = false, sendAsFile: Bool = false, imagesOnly: Bool = false)",
                       "optional photos-only filter")
    src = replace_once(src, "            configuration.filter = nil",
                       "            configuration.filter = imagesOnly ? .images : nil", "set chat photo filter")
    path.write_text(src)

    path = root / "deltachat-ios/Coordinator/AppCoordinator.swift"
    src = path.read_text()
    src = replace_once(src, "    private func createPChatFeatureNavigationController(isDaily: Bool) -> UINavigationController {",
                       """    @available(iOS 17.0, *)
    @MainActor private func pchatLocalDailyProfiles() -> PChatLocalDailyProfiles {
        let context = dcAccounts.getSelected()
        guard context.isConfigured() else { return PChatLocalDailyProfiles() }
        let own = PChatLocalDailyProfile(name: context.displayname, avatar: context.getSelfAvatarImage())
        guard let chatId = pchatBoundChatId() else { return PChatLocalDailyProfiles(own: own) }
        let chat = context.getChat(chatId: chatId)
        let other = PChatLocalDailyProfile(name: chat.name, avatar: chat.profileImage)
        return PChatLocalDailyProfiles(own: own, other: other)
    }

    private func createPChatFeatureNavigationController(isDaily: Bool) -> UINavigationController {""",
                       "read already available local chat avatars for Daily")
    path.write_text(src)

    path = root / "deltachat-ios/AppDelegate.swift"
    src = path.read_text()
    src = replace_once(src, """        logger.info("➡️ open url")

        switch url.scheme?.lowercased() {""", """        logger.info("➡️ open url")

        // The reminder page can only bring the app forward, not select a peer or send data.
        if let launchScheme = Bundle.main.object(forInfoDictionaryKey: "PChatLaunchScheme") as? String,
           url.scheme?.lowercased() == launchScheme {
            guard url.absoluteString == launchScheme + "://open", let appCoordinator else { return false }
            appCoordinator.showTab(index: appCoordinator.chatsTab)
            return true
        }

        switch url.scheme?.lowercased() {""", "read-only exact URL from PChat reminder")
    path.write_text(src)

    # Keep server/other devices untouched: the pinned dc_delete_msgs API also deletes from IMAP.
    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "import CallKit\n", "import CallKit\nimport Reachability\n", "check network availability for sync")
    src = replace_once(src,
                       'titleView.accessibilityHint = "聊天背景、我的昵称和头像"',
                       'titleView.accessibilityHint = "同步消息、删除记录及个性化"', "advertise avatar menu")
    src = replace_once(src,
                       '        let menu = UIAlertController(title: "个性化", message: nil, preferredStyle: .safeActionSheet)',
                       """        let app = UIApplication.shared.delegate as? AppDelegate
        let reachable = app?.reachability
        let online = reachable.map { $0.connection != .unavailable } ?? false
        let detail = online ? "同步仅检查服务器仍可下载的消息，不会恢复本机隐藏的记录。" : "当前网络不可用。"
        let menu = UIAlertController(title: "聊天选项", message: detail, preferredStyle: .safeActionSheet)
        let sync = UIAlertAction(title: "同步消息", style: .default) { [weak self] _ in
            self?.pchatRequestMessageSync()
        }
        sync.isEnabled = online
        menu.addAction(sync)
        menu.addAction(UIAlertAction(title: "删除记录", style: .default) { [weak self] _ in
            self?.pchatConfirmClearLocalHistory()
        })""", "put message sync and local removal in the existing avatar menu")
    src = replace_once(src, "    private var refreshMessagesAfterEditing = false", r"""    private var pchatHiddenMessagesKey: String {
        "PChat.hiddenMessages.\(dcContext.id).\(chatId)"
    }

    private var pchatHiddenMessageIDs: Set<Int> {
        Set(UserDefaults.standard.array(forKey: pchatHiddenMessagesKey) as? [Int] ?? [])
    }

    private func pchatVisibleTimeline() -> [(id: Int, timestamp: TimeInterval)] {
        let timeline = dcContext.getChatMsgsAndTimestamps(chatId: chatId, flags: DC_GCM_ADDDAYMARKER)
        let hidden = pchatHiddenMessageIDs
        guard !hidden.isEmpty else { return timeline }
        // Drop a date separator when all visible messages for that date were removed.
        var result: [(id: Int, timestamp: TimeInterval)] = []
        var dayMarker: (id: Int, timestamp: TimeInterval)?
        for item in timeline {
            if item.0 == Int(DC_MSG_ID_DAYMARKER) {
                dayMarker = item
            } else if !hidden.contains(item.0) {
                if let marker = dayMarker {
                    result.append(marker)
                    dayMarker = nil
                }
                result.append(item)
            }
        }
        return result
    }

    private var pchatLastSyncRequestUptime: TimeInterval?
    private func pchatRequestMessageSync() {
        guard dcContext.isConfigured(), let app = UIApplication.shared.delegate as? AppDelegate,
              let reachability = app.reachability, reachability.connection != .unavailable else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = pchatLastSyncRequestUptime, now - last < 5 { return }
        pchatLastSyncRequestUptime = now
        // Upstream calls this on its worker queue; delivery remains event-driven.
        DispatchQueue.global(qos: .userInitiated).async {
            DcAccounts.shared.maybeNetwork()
        }
        UIAccessibility.post(notification: .announcement, argument: "已请求同步消息")
    }

    private func pchatConfirmClearLocalHistory() {
        guard !tableView.isEditing else { return }
        // Present once the avatar action sheet has dismissed.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let showConfirmation: () -> Void = { [weak self] in self?.pchatShowClearLocalHistoryAlert() }
            guard let sheet = self.presentedViewController as? UIAlertController else {
                showConfirmation()
                return
            }
            if sheet.isBeingDismissed, let transition = sheet.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { _ in showConfirmation() }
            } else {
                sheet.dismiss(animated: true, completion: showConfirmation)
            }
        }
    }

    private func pchatShowClearLocalHistoryAlert() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: "清除本机聊天记录？",
            message: "清除当前对话在这台设备上显示的全部记录。服务器和对方设备不受影响，新消息仍会正常接收。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清除本机记录", style: .destructive) { [weak self] _ in
            guard let self else { return }
            let hidden = self.pchatHiddenMessageIDs
            let local = self.dcContext.getChatMsgs(chatId: self.chatId, flags: 0)
            let current = Set(local.lazy.filter { $0 > Int(DC_MSG_ID_LAST_SPECIAL) }).subtracting(hidden)
            guard !current.isEmpty else { return }
            UserDefaults.standard.set(hidden.union(current).sorted(), forKey: self.pchatHiddenMessagesKey)
            AudioController.stopPlaybackForDeletedMessages(messageIds: Array(current), contextId: self.dcContext.id)
            self.refreshMessages()
        })
        present(alert, animated: true, completion: nil)
    }

    private var refreshMessagesAfterEditing = false""", "clear all current visible records locally without calling delete or sync")
    src = replace_once(src, "messages = dcContext.getChatMsgsAndTimestamps(chatId: chatId, flags: DC_GCM_ADDDAYMARKER).reversed()",
                       "messages = pchatVisibleTimeline().reversed()", "apply local visibility on chat refresh")
    src = replace_once(src, "var msgs = dcContext.getChatMsgsAndTimestamps(chatId: chatId, flags: DC_GCM_ADDDAYMARKER)",
                       "var msgs = pchatVisibleTimeline()", "apply local visibility on initial load")
    src = replace_once(src, "        let msgIds = dcContext.getChatMedia(chatId: chatId, messageType: Int32(message.type), messageType2: 0, messageType3: 0)",
                       """        let hidden = pchatHiddenMessageIDs
        let msgIds = dcContext.getChatMedia(chatId: chatId, messageType: Int32(message.type), messageType2: 0, messageType3: 0)
            .filter { !hidden.contains($0) }""", "exclude locally removed media from the gallery")
    path.write_text(src)

    # Put a same-size smiley next to attachments. Unlike message reactions,
    # this picker only appends the chosen emoji to the unsent draft.
    path = root / "deltachat-ios/Chat/InputBarAccessoryView/InputBarView.swift"
    src = path.read_text()
    src = replace_once(src, """                    }
                if pchatVoiceMode {
                    Text(pchatHoldRecorder.title)""", """                    }
                Button {
                    guard let controller = chatViewController, controller.dcChat.canSend else { return }
                    pchatHoldRecorder.cancel()
                    pchatVoiceMode = false
                    textEditorFocus = false
                    controller.pchatShowComposerEmojiPicker { [weak draft] emoji in
                        draft?.text.append(contentsOf: emoji)
                    }
                } label: {
                    pchatInputCircle(Image(systemName: "face.smiling"))
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("表情")
                .disabled(pchatHoldRecorder.isRecording || chatViewController?.dcChat.canSend != true)
                if pchatVoiceMode {
                    Text(pchatHoldRecorder.title)""", "add composer emoji without replacing attachments")
    path.write_text(src)

    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "    private var reactionMessageId: Int?\n", """    private var reactionMessageId: Int?
    private var pchatComposerEmojiCompletion: ((String) -> Void)?

    func pchatShowComposerEmojiPicker(onPick: @escaping (String) -> Void) {
        guard presentedViewController == nil, dcChat.canSend else { return }
        reactionMessageId = nil
        pchatComposerEmojiCompletion = onPick
        let picker = MCEmojiPickerViewController()
        picker.navigationItem.title = "表情"
        picker.delegate = self
        let navigation = UINavigationController(rootViewController: picker)
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        present(navigation, animated: true)
    }
""", "present existing emoji picker for the composer")
    src = replace_once(src, "                reactionMessageId = messageId\n", """                pchatComposerEmojiCompletion = nil
                reactionMessageId = messageId
""", "keep original long-press reactions independent")
    src = replace_once(src, "    func didGetEmoji(emoji: String) {\n", """    func didGetEmoji(emoji: String) {
        if let onPick = pchatComposerEmojiCompletion {
            pchatComposerEmojiCompletion = nil
            guard dcChat.canSend else { return }
            onPick(emoji)
            return
        }
""", "put composer emoji into draft without sending")
    path.write_text(src)

    # Remove only the selected actions from the message long-press menu.
    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    start = src.index("    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt")
    end = src.index("                return UIMenu(children: children)", start)
    menu = src[start:end]
    original_menu = menu
    menu = replace_once(menu, "                var moreOptions: [UIMenuElement] = []\n", "", "remove hidden submenu storage")
    def remove_menu_range(begin, after, label):
        nonlocal menu
        i = menu.index(begin)
        j = menu.index(after, i + len(begin))
        menu = replace_once(menu, menu[i:j], "", label)
    remove_menu_range("                if canReplyPrivately(to: message) {", "                if message.isFromCurrentSender && message.hasText", "remove forward and private-reply submenu")
    remove_menu_range("                if !dcChat.isSelfTalk && message.canSave {", "                if let link = isLinkTapped", "remove save and unsave")
    remove_menu_range("                if message.image != nil {", "                children.append(\n                    UIAction.menuAction(localizationKey: \"delete\"", "remove attachment submenu actions")
    tail = menu.index("                if dcChat.canSend && message.isFromCurrentSender {")
    menu = menu[:tail]
    for kept in ("appendReactionItems(", '"notify_reply_button"', '"global_menu_edit_copy_desktop"', '"delete"'):
        if kept not in menu:
            raise SystemExit(f"Message context menu lost expected item: {kept}")
    src = replace_once(src, original_menu, menu, "simplify the message context menu")
    path.write_text(src)

    disable_calls(root, replace_once)

    print("PCHAT_PRIVATE_UI_PREPARED (UI only; authorization not enforced)")


def bump_device_build(root, build):
    project = root / "deltachat-ios.xcodeproj/project.pbxproj"
    project_src = project.read_text()
    if project_src.count("CURRENT_PROJECT_VERSION = 182;") != 2:
        raise SystemExit("Unexpected device bundle version anchors")
    project.write_text(project_src.replace("CURRENT_PROJECT_VERSION = 182;", f"CURRENT_PROJECT_VERSION = {build};"))


def enable_purple_activation(root):
    """Allow the existing purple account to send SecureJoin invitations."""
    enable_pairing(root, build=184)
    path = root / "deltachat-ios/Coordinator/AppCoordinator.swift"
    src = path.read_text()
    src = replace_once(src,
                       "        DispatchQueue.main.async { [weak self] in self?.pchatRefreshMessageBadge() }",
                       """        let event = notification.name
        let shouldCheckPairing = event == Event.contactsChanged || event == Event.chatModified
            || event == UIApplication.didBecomeActiveNotification
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if shouldCheckPairing,
               let nav = self.tabBarController.viewControllers?[self.chatsTab] as? UINavigationController,
               nav.viewControllers.first is PChatWaitingConversationController {
                self.pchatRefreshChatRoot()
            } else {
                self.pchatRefreshMessageBadge()
            }
        }""", "refresh purple waiting chat only after normal verification")
    path.write_text(src)


def enable_pairing(root, build=183):
    """Expose the pinned core's SecureJoin for this app variant."""
    bump_device_build(root, build)

    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, 'titleView.accessibilityHint = "同步消息、删除记录及个性化"',
                       'titleView.accessibilityHint = "邀请配对、同步消息、删除记录及个性化"', "advertise green pairing")
    src = replace_once(src, "        menu.addAction(sync)\n", """        menu.addAction(sync)
        menu.addAction(UIAlertAction(title: "邀请配对", style: .default) { [weak self] _ in
            guard let self, let app = UIApplication.shared.delegate as? AppDelegate else { return }
            app.appCoordinator.pchatPresentPairing(from: self)
        })
""", "green avatar pairing entry")
    path.write_text(src)

    path = root / "deltachat-ios/Coordinator/AppCoordinator.swift"
    src = path.read_text()
    src = replace_once(src, "    func pchatAcceptsChat(accountId: Int, chatId: Int) -> Bool {", r"""    func pchatPresentPairing(from presenter: UIViewController) {
        let context = dcAccounts.getSelected()
        guard context.isConfigured(), presenter.presentedViewController == nil else { return }
        let menu = UIAlertController(title: "安全配对", message: "邀请只私发给对方。对方确认后，选「切换已验证联系人」。旧聊天不会删除。", preferredStyle: .alert)
        menu.addAction(UIAlertAction(title: "分享邀请链接", style: .default) { [weak self, weak presenter] _ in
            guard let self, let presenter, let invite = Utils.getInviteLink(context: context, chatId: 0),
                  let link = self.pchatInviteURL(invite, direct: false) else { return }
            let share = UIActivityViewController(activityItems: [link], applicationActivities: nil)
            if let popover = share.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            }
            presenter.present(share, animated: true)
        })
        menu.addAction(UIAlertAction(title: "复制备用配对码", style: .default) { [weak self] _ in
            guard let self, let invite = context.getSecurejoinQr(chatId: 0),
                  let code = self.pchatInviteURL(invite, direct: true)?.absoluteString else { return }
            // The code is a capability. Keep it local and short-lived until explicitly shared.
            UIPasteboard.general.setItems([["public.utf8-plain-text": code]], options: [
                .localOnly: true, .expirationDate: Date().addingTimeInterval(300)
            ])
        })
        menu.addAction(UIAlertAction(title: "切换已验证联系人", style: .default) { [weak self, weak presenter] _ in
            guard let self, let presenter else { return }
            self.pchatChooseVerifiedPeer(from: presenter)
        })
        menu.addAction(UIAlertAction(title: "取消", style: .cancel))
        presenter.present(menu, animated: true)
    }

    private func pchatInviteURL(_ code: String, direct: Bool) -> URL? {
        let web = "https://i.delta.chat/#"
        let scheme = "openpgp4fpr:"
        let prefix: String
        if code.hasPrefix(web) {
            prefix = web
        } else if code.lowercased().hasPrefix(scheme) {
            prefix = scheme
        } else {
            return nil
        }
        let unchangedPayload = code.dropFirst(prefix.count)
        guard !unchangedPayload.isEmpty else { return nil }
        return URL(string: (direct ? scheme : web) + unchangedPayload)
    }

    private func pchatChooseVerifiedPeer(from presenter: UIViewController) {
        let context = dcAccounts.getSelected()
        guard context.isConfigured(), let ownAddress = context.addr, !ownAddress.isEmpty else { return }
        let accountID = context.id
        let current = pchatBoundChatId()
        let candidates = context.getContacts(flags: 0).compactMap { id -> (Int, String)? in
            guard id != Int(DC_CONTACT_ID_SELF), id != Int(DC_CONTACT_ID_DEVICE) else { return nil }
            let chatId = context.getChatIdByContactId(id)
            guard chatId != 0, chatId != current,
                  let address = pchatVerifiedAddress(chatId, context: context) else { return nil }
            return (chatId, address)
        }.sorted { $0.1 < $1.1 }
        let message = candidates.isEmpty ? "没找到其他已验证联系人。请等对方确认邀请后再回来检查。" : "请核对对方的新聊天地址。旧聊天不会删除。"
        let menu = UIAlertController(title: "切换专属聊天", message: message, preferredStyle: .alert)
        for (chatId, address) in candidates {
            menu.addAction(UIAlertAction(title: address, style: .default) { [weak self, weak presenter] _ in
                guard let self, let presenter else { return }
                let confirm = UIAlertController(title: "确认切换专属聊天？", message: address, preferredStyle: .alert)
                confirm.addAction(UIAlertAction(title: "取消", style: .cancel))
                confirm.addAction(UIAlertAction(title: "确认切换", style: .default) { [weak self] _ in
                    guard let self else { return }
                    let selected = self.dcAccounts.getSelected()
                    guard selected.id == accountID, selected.addr == ownAddress,
                          self.pchatVerifiedAddress(chatId, context: selected) == address else { return }
                    // This modifies only the active binding, never any timeline or core contact.
                    let key = "PChat.boundPeer." + String(accountID) + "." + ownAddress
                    UserDefaults.standard.set(["address": address, "chatId": chatId], forKey: key)
                    self.pchatRefreshChatRoot()
                })
                presenter.present(confirm, animated: true)
            })
        }
        menu.addAction(UIAlertAction(title: candidates.isEmpty ? "知道了" : "取消", style: .cancel))
        presenter.present(menu, animated: true)
    }

    func pchatAcceptsChat(accountId: Int, chatId: Int) -> Bool {""", "green invitation and explicit verified replacement")

    old = "PChatWaitingConversationController(onRetry: { [weak self] in self?.pchatRefreshChatRoot() })"
    new = """PChatWaitingConversationController(
                onRetry: { [weak self] in self?.pchatRefreshChatRoot() },
                onPairing: { [weak self] controller in
                    self?.pchatPresentPairing(from: controller)
                }
            )"""
    if src.count(old) != 2:
        raise SystemExit("Unexpected PChat waiting screen anchors")
    src = src.replace(old, new)
    src = replace_once(src, "    init(onRetry: @escaping () -> Void) {\n        self.onRetry = onRetry", """    private let onPairing: (UIViewController) -> Void

    init(onRetry: @escaping () -> Void, onPairing: @escaping (UIViewController) -> Void) {
        self.onRetry = onRetry
        self.onPairing = onPairing""", "green waiting controller action")
    src = replace_once(src, "        let stack = UIStackView(arrangedSubviews: [label, retry])", """        let pairing = UIButton(type: .system)
        pairing.setTitle("邀请配对", for: .normal)
        pairing.addTarget(self, action: #selector(pairingPressed), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, retry, pairing])""", "green first contact button")
    src = replace_once(src, "    @objc private func retryPressed() { onRetry() }", """    @objc private func retryPressed() { onRetry() }
    @objc private func pairingPressed() { onPairing(self) }""", "green waiting action handler")
    path.write_text(src)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    variant = parser.add_mutually_exclusive_group()
    variant.add_argument("--green-pairing", action="store_true")
    variant.add_argument("--purple-activation", action="store_true")
    args = parser.parse_args()
    prepare(args.upstream)
    if args.green_pairing:
        enable_pairing(args.upstream)
    elif args.purple_activation:
        enable_purple_activation(args.upstream)
