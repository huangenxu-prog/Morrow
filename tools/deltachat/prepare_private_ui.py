#!/usr/bin/env python3
"""Restrict visible discovery controls in the pinned upstream iOS client.

This is a UX change only. QR/deep-link handling, incoming messages, account
recovery and server authorization are deliberately not replaced. Never use
this patch as evidence of an enforced two-person access policy.
"""
import argparse
from pathlib import Path
import subprocess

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
    # PChat's own inline composer, keeping the original media and call handlers.
    path = root / "deltachat-ios/Chat/InputBarAccessoryView/InputBarView.swift"
    src = path.read_text()
    src = replace_once(src, "    @FocusState private var textEditorFocus: Bool\n", "    @FocusState private var textEditorFocus: Bool\n    private enum PChatPanel: Equatable { case none, attachments, emoji }\n    @State private var pchatPanel: PChatPanel = .none\n    @State private var pchatVoiceMode = false\n", "composer state")
    src = replace_once(src, "            HStack(alignment: .bottom, spacing: 4) {\n                UncachedMenu(content: { clipperMenu }, label: {\n                    Image(\"ic_attach_file_36pt\", label: Text(String.localized(\"menu_add_attachment\")))\n                        .renderingMode(.template)\n                        .resizable()\n                        .scaledToFit()\n                        .padding(2)\n                })\n                .frame(height: buttonSize)\n                // This fixes the attach button being hidden sometimes on iOS 15\n                .fixedSize(horizontal: true, vertical: false)\n                VStack {\n                    InputBarTextView(\n                        text: $draft.text,\n                        imagePasteDelegate: chatViewController,\n                        textContainerInset: UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12),\n                        maxHeight: 150\n                    )\n                    .focused($textEditorFocus)\n                    .background(alignment: .leading) {\n                        if draft.text.isEmpty && !textEditorFocus {\n                            Text(String.localized(\"chat_input_placeholder\"))\n                                .foregroundColor(Color(uiColor: DcColors.placeholderColor))\n                                .accessibilityHidden(true)\n                                .padding(.horizontal, 12)\n                        }\n                    }\n                    .modifier { glassEffect(view: $0, padding: 0, minHeight: buttonSize, interactive: true) }\n                    .accessibilityLabel(String.localized(\"write_message_desktop\"))\n                }.frame(maxHeight: .infinity)\n                Button(action: {\n                    draft.send()\n                }, label: {\n                    Image(\"paper_plane\", label: Text(String.localized(\"menu_send\")))\n                        .renderingMode(.template)\n                        .resizable()\n                        .scaledToFit()\n                        .padding(2)\n                })\n                .frame(height: buttonSize)\n                .disabled(!draft.canSend())\n            }", "            HStack(alignment: .bottom, spacing: 6) {\n                pchatIcon(pchatVoiceMode ? \"keyboard\" : \"waveform\",\n                          label: pchatVoiceMode ? \"切换到文字\" : \"切换到语音\",\n                          active: pchatVoiceMode) {\n                    if pchatVoiceMode {\n                        pchatVoiceMode = false\n                        pchatPanel = .none\n                        DispatchQueue.main.async {\n                            textEditorFocus = true\n                            draft.isFieldFocused = true\n                        }\n                    } else {\n                        pchatDismissKeyboard()\n                        pchatPanel = .none\n                        pchatVoiceMode = true\n                    }\n                }\n                if pchatVoiceMode {\n                    Button {\n                        chatViewController?.showVoiceMessageRecorder()\n                    } label: {\n                        Label(\"录制语音\", systemImage: \"mic.fill\")\n                            .font(.body.weight(.medium))\n                            .foregroundStyle(Color.accentColor)\n                            .frame(maxWidth: .infinity, minHeight: buttonSize)\n                            .background(pchatInputBackground, in: RoundedRectangle(cornerRadius: 14))\n                    }\n                    .buttonStyle(.plain)\n                } else {\n                    VStack {\n                        InputBarTextView(\n                            text: $draft.text,\n                            imagePasteDelegate: chatViewController,\n                            textContainerInset: UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12),\n                            maxHeight: 150\n                        )\n                        .focused($textEditorFocus)\n                        .background(alignment: .leading) {\n                            if draft.text.isEmpty && !textEditorFocus {\n                                Text(String.localized(\"chat_input_placeholder\"))\n                                    .foregroundColor(Color(uiColor: DcColors.placeholderColor))\n                                    .accessibilityHidden(true)\n                                    .padding(.horizontal, 12)\n                            }\n                        }\n                        .frame(minHeight: buttonSize)\n                        .background(pchatInputBackground, in: RoundedRectangle(cornerRadius: 14))\n                        .accessibilityLabel(String.localized(\"write_message_desktop\"))\n                    }\n                    .frame(maxWidth: .infinity)\n                }\n                pchatIcon(\"face.smiling\", label: \"表情\", active: pchatPanel == .emoji) {\n                    pchatTogglePanel(.emoji)\n                }\n                pchatIcon(pchatPanel == .attachments ? \"xmark\" : \"plus\",\n                          label: \"附件\", active: pchatPanel == .attachments) {\n                    pchatTogglePanel(.attachments)\n                }\n                if !pchatVoiceMode && draft.canSend() {\n                    Button {\n                        draft.send()\n                    } label: {\n                        Image(systemName: \"arrow.up\")\n                            .font(.system(size: 17, weight: .semibold))\n                            .foregroundStyle(.white)\n                            .frame(width: 34, height: buttonSize)\n                            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))\n                    }\n                    .buttonStyle(.plain)\n                    .accessibilityLabel(String.localized(\"menu_send\"))\n                }\n            }\n            if pchatPanel == .attachments {\n                pchatAttachmentPanel\n            } else if pchatPanel == .emoji {\n                pchatEmojiPanel\n            }", "composer row")
    src = replace_once(src, "        .onChange(of: textEditorFocus) {\n            if draft.isFieldFocused != $0 {\n                draft.isFieldFocused = $0\n            }\n        }", "        .onChange(of: textEditorFocus) {\n            if $0 {\n                pchatPanel = .none\n                pchatVoiceMode = false\n            }\n            if draft.isFieldFocused != $0 {\n                draft.isFieldFocused = $0\n            }\n        }\n        .onChange(of: pchatPanel, perform: _updateIntrinsicContentSize)\n        .onChange(of: pchatVoiceMode, perform: _updateIntrinsicContentSize)", "panel and keyboard focus")
    src = replace_once(src, "    @ViewBuilder var clipperMenu: some View {\n        Button(String.localized(\"camera\"), systemImage: \"camera\") {\n            chatViewController?.showCameraViewController()\n        }\n        Button(String.localized(\"gallery\"), systemImage: \"photo.on.rectangle\") {\n            chatViewController?.showPhotoVideoLibrary()\n        }\n        Divider()\n        Button(String.localized(\"file\"), systemImage: \"doc\") {\n            chatViewController?.showFilesLibrary()\n        }\n        if chatViewController?.dcChat.isOutBroadcast == false {\n            Button(String.localized(\"webxdc_app\"), systemImage: \"square.grid.2x2\") {\n                chatViewController?.showAppPicker()\n            }\n        }\n        Button(String.localized(\"voice_message\"), systemImage: \"mic\") {\n            chatViewController?.showVoiceMessageRecorder()\n        }\n        if UserDefaults.standard.bool(forKey: \"location_streaming\") {\n            let isLocationStreaming = chatViewController?.isLocationStreaming ?? false\n            Button(\n                String.localized(isLocationStreaming ? \"stop_sharing_location\" : \"location\"),\n                systemImage: isLocationStreaming ? \"location.slash\" : \"location\"\n            ) {\n                chatViewController?.locationStreamingButtonPressed()\n            }\n        }\n        Button(String.localized(\"contact\"), systemImage: \"person.crop.circle\") {\n            chatViewController?.showContactList()\n        }\n    }\n", "    private var pchatInputBackground: Color {\n        Color(uiColor: .secondarySystemGroupedBackground)\n    }\n\n    private func pchatDismissKeyboard() {\n        textEditorFocus = false\n        draft.isFieldFocused = false\n        UIResponder.currentFirstResponder?.resignFirstResponder()\n    }\n\n    private func pchatTogglePanel(_ panel: PChatPanel) {\n        let next: PChatPanel = pchatPanel == panel ? .none : panel\n        pchatDismissKeyboard()\n        pchatVoiceMode = false\n        pchatPanel = next\n    }\n\n    private func pchatIcon(_ icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {\n        Button(action: action) {\n            Image(systemName: icon)\n                .font(.system(size: 20, weight: .medium))\n                .foregroundStyle(active ? Color.accentColor : Color.primary)\n                .frame(width: buttonSize, height: buttonSize)\n                .background(active ? Color.accentColor.opacity(0.13) : pchatInputBackground,\n                            in: RoundedRectangle(cornerRadius: 14))\n        }\n        .buttonStyle(.plain)\n        .accessibilityLabel(label)\n    }\n\n    private func pchatTile(_ title: String, icon: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {\n        Button {\n            pchatPanel = .none\n            action()\n        } label: {\n            VStack(spacing: 5) {\n                Image(systemName: icon)\n                    .font(.system(size: 23, weight: .medium))\n                    .frame(width: 48, height: 44)\n                    .foregroundStyle(Color.accentColor)\n                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))\n                Text(title)\n                    .font(.caption)\n                    .foregroundStyle(Color.primary)\n                    .lineLimit(1)\n            }\n            .frame(maxWidth: .infinity)\n            .padding(.vertical, 5)\n            .contentShape(Rectangle())\n        }\n        .buttonStyle(.plain)\n        .disabled(!enabled)\n        .opacity(enabled ? 1 : 0.40)\n    }\n\n    private var pchatAttachmentPanel: some View {\n        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {\n            pchatTile(String.localized(\"gallery\"), icon: \"photo.on.rectangle\") {\n                chatViewController?.showPhotoVideoLibrary()\n            }\n            pchatTile(String.localized(\"camera\"), icon: \"camera\") {\n                chatViewController?.showCameraViewController()\n            }\n            pchatTile(String.localized(\"file\"), icon: \"doc\") {\n                chatViewController?.showFilesLibrary()\n            }\n            pchatTile(String.localized(\"start_audio_call\"), icon: \"phone\", enabled: chatViewController?.pchatCanCall == true) {\n                chatViewController?.pchatPlaceCall(video: false)\n            }\n            pchatTile(String.localized(\"start_video_call\"), icon: \"video\", enabled: chatViewController?.pchatCanCall == true) {\n                chatViewController?.pchatPlaceCall(video: true)\n            }\n        }\n        .padding(12)\n        .background(pchatInputBackground, in: RoundedRectangle(cornerRadius: 20))\n    }\n\n    private let pchatEmoji = [\n        \"😀\", \"😊\", \"😂\", \"🥰\", \"😍\", \"😘\", \"😉\", \"🤗\",\n        \"😋\", \"😎\", \"🤔\", \"🥺\", \"😢\", \"😭\", \"😴\", \"😅\",\n        \"❤️\", \"💚\", \"💜\", \"💕\", \"💗\", \"💖\", \"💋\", \"🫶\",\n        \"👍\", \"👏\", \"🙏\", \"🤝\", \"🎉\", \"✨\", \"🌹\", \"☕\"\n    ]\n\n    private var pchatEmojiPanel: some View {\n        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 8), spacing: 8) {\n            ForEach(pchatEmoji, id: \\.self) { emoji in\n                Button {\n                    draft.text.append(contentsOf: emoji)\n                } label: {\n                    Text(verbatim: emoji)\n                        .font(.system(size: 25))\n                        .frame(maxWidth: .infinity, minHeight: 36)\n                        .contentShape(Rectangle())\n                }\n                .buttonStyle(.plain)\n                .accessibilityLabel(emoji)\n            }\n            Button {\n                if !draft.text.isEmpty { draft.text.removeLast() }\n            } label: {\n                Image(systemName: \"delete.left\")\n                    .frame(maxWidth: .infinity, minHeight: 36)\n            }\n            .buttonStyle(.plain)\n            .accessibilityLabel(\"删除\")\n        }\n        .padding(10)\n        .background(pchatInputBackground, in: RoundedRectangle(cornerRadius: 20))\n    }\n", "inline attachment and emoji panels")
    path.write_text(src)

    path = root / "deltachat-ios/Chat/ChatViewController.swift"
    src = path.read_text()
    src = replace_once(src, "    func showVoiceMessageRecorder() {\n        mediaPicker?.showVoiceRecorder()\n    }", "    func showVoiceMessageRecorder() {\n        mediaPicker?.showVoiceRecorder()\n    }\n\n    // Preserve the upstream call button's key-contact eligibility.\n    var pchatCanCall: Bool {\n        guard !dcChat.isSelfTalk, !dcChat.isDeviceTalk, !dcChat.isMultiUser,\n              !dcChat.isMailinglist, !dcChat.isInBroadcast, !dcChat.isOutBroadcast,\n              dcChat.canSend,\n              let contactId = dcChat.getContactIds(dcContext).first else { return false }\n        return dcContext.getContact(id: contactId).isKeyContact\n    }\n\n    func pchatPlaceCall(video: Bool) {\n        guard pchatCanCall else { return }\n        CallManager.shared.placeOutgoingCall(dcContext: dcContext, dcChat: dcChat, hasVideoInitially: video)\n    }", "reuse existing call engine from composer")
    path.write_text(src)

    print("PCHAT_PRIVATE_UI_PREPARED (UI only; authorization not enforced)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    args = parser.parse_args()
    prepare(args.upstream)
