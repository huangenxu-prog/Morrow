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
    # Keep the attachment menu focused on private conversation. Remove only
    # the contact-card and webxdc app picker entries; existing message rendering,
    # gallery, camera, files, and voice recording remain unchanged.
    path = root / "deltachat-ios/Chat/InputBarAccessoryView/InputBarView.swift"
    src = path.read_text()
    src = replace_once(src, """        if chatViewController?.dcChat.isOutBroadcast == false {
            Button(String.localized("webxdc_app"), systemImage: "square.grid.2x2") {
                chatViewController?.showAppPicker()
            }
        }
""", "", "hide private app attachment picker")
    src = replace_once(src, """        Button(String.localized("contact"), systemImage: "person.crop.circle") {
            chatViewController?.showContactList()
        }
""", "", "hide contact attachment picker")
    path.write_text(src)

    print("PCHAT_PRIVATE_UI_PREPARED (UI only; authorization not enforced)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    args = parser.parse_args()
    prepare(args.upstream)
