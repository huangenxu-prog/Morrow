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
    path.write_text(src)
    print("PCHAT_PRIVATE_UI_PREPARED (UI only; authorization not enforced)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    args = parser.parse_args()
    prepare(args.upstream)
