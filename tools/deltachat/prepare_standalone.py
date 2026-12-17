#!/usr/bin/env python3
"""Standalone sideload test mode, deliberately without extension sharing/push.

Keep the existing app identity but put fresh test accounts in a dedicated app
container. Use a bundle-scoped default Keychain service, not a fake team group.
Never migrate or erase existing shared account storage. Full shared mode remains
available separately and requires registered Apple capabilities.
"""
import argparse
from pathlib import Path
import plistlib
import subprocess

BASELINE = "889c4b1356244fb4bf9425fa5a1c254dee4b7ae9"

def replace(text, old, new):
    if text.count(old) != 1:
        raise SystemExit("Unexpected source anchor: " + old[:100])
    return text.replace(old, new, 1)

def prepare(root):
    if subprocess.check_output(["git","-C",str(root),"rev-parse","HEAD"],text=True).strip()!=BASELINE:
        raise SystemExit("Wrong baseline")
    p=root/"deltachat-ios/DC/DcAccount.swift"
    src=p.read_text()
    src=replace(src, """        if var sharedDbLocation = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: applicationGroupIdentifier) {
            sharedDbLocation.appendPathComponent("accounts", isDirectory: true)
            accountsPointer = dc_accounts_new(sharedDbLocation.path, writeable ? 1 : 0)
            rpcPointer = dc_jsonrpc_init(accountsPointer)
        }""", """        // Standalone build: never rely on a provisioned App Group.
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let directory = base.appendingPathComponent("PChatStandalone", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            logger.error("PChat local storage creation failed: \(error)")
            return
        }
        let accounts = directory.appendingPathComponent("accounts", isDirectory: true)
        accountsPointer = dc_accounts_new(accounts.path, writeable ? 1 : 0)
        if accountsPointer != nil {
            rpcPointer = dc_jsonrpc_init(accountsPointer)
        }""")
    src=replace(src, "    public func closeDatabase() {", """    public var isPChatDatabaseReady: Bool {\n        accountsPointer != nil && rpcPointer != nil\n    }\n\n    public func closeDatabase() {""")
    p.write_text(src)
    p=root/"DcCore/DcCore/Extensions/UserDefaults+Extensions.swift"
    src=p.read_text()
    import re
    src,count=re.subn(r'return UserDefaults\(suiteName: "group\.[^"]+"\)', 'return UserDefaults.standard',src)
    assert count==1
    p.write_text(src)
    p=root/"DcCore/DcCore/Helper/KeychainManager.swift"
    src=p.read_text()
    src,count=re.subn(r'    private static let sharedKeychainGroup = [^\n]+', '    private static let localService = (Bundle.main.bundleIdentifier ?? "PChat") + ".standalone.database"',src)
    assert count==1
    src,count=re.subn(r'kSecAttrAccessGroup as String: KcM\.sharedKeychainGroup(?: as AnyObject)?', 'kSecAttrService as String: KcM.localService',src)
    assert count==4, count
    assert "kSecAttrAccessGroup" not in src
    p.write_text(src)
    p=root/"deltachat-ios/AppDelegate.swift"
    src=p.read_text()
    src=replace(src, "        migrateToDcAccounts()", """        // Separate test storage: never migrate existing shared accounts.
        guard dcAccounts.isPChatDatabaseReady else {
            pchatShowStartupError("无法初始化本地账号数据库。")
            return true
        }""")
    src=replace(src, "    // finishes the app initialization which depends on the successful access to the keychain", """    private var pchatStartupFailed = false

    private func pchatShowStartupError(_ message: String) {
        pchatStartupFailed = true
        logger.error("PChat startup failed: \(message)")
        let errorWindow = UIWindow(frame: UIScreen.main.bounds)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        let label = UILabel()
        label.text = "PChat 启动失败\\n" + message
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -24)
        ])
        errorWindow.rootViewController = controller
        window = errorWindow
        errorWindow.makeKeyAndVisible()
    }

    // finishes the app initialization which depends on the successful access to the keychain""")
    src=replace(src, "        if let sharedUserDefaults = UserDefaults.shared, !sharedUserDefaults.bool(forKey: UserDefaults.hasSavedKeyToKeychain) {", """        guard !pchatStartupFailed else { return }
        if dcAccounts.getAll().isEmpty, let sharedUserDefaults = UserDefaults.shared, !sharedUserDefaults.bool(forKey: UserDefaults.hasSavedKeyToKeychain) {""")
    src=replace(src, '           fatalError("Could not initialize a new account.")', '            pchatShowStartupError("无法创建本地账号。")\n            return')
    # Do not register with the upstream APNs service in an app-only test build.
    src=replace(src, "                        UIApplication.shared.registerForRemoteNotifications()", '                        logger.info("PChat standalone: remote push disabled")')
    src=replace(src, "        DarwinNotificationCenter.current.addObserver(self, selector: #selector(Self.appRunningQuestion), for: .appRunningQuestion)", "        // No cross-app extension observers in the standalone test build.")
    for method in ("applicationWillEnterForeground(_: UIApplication)", "applicationDidBecomeActive(_: UIApplication)", "applicationWillResignActive(_: UIApplication)", "applicationDidEnterBackground(_: UIApplication)", "applicationWillTerminate(_: UIApplication)"):
        anchor="    func "+method+" {"
        src=replace(src,anchor,anchor+"\n        guard !pchatStartupFailed else { return }")
    p.write_text(src)
    # Minimal main app entitlements; no shared container or push in this mode.
    p=root/"deltachat-ios/deltachat-ios.entitlements"
    ent=plistlib.loads(p.read_bytes())
    for key in ("aps-environment","com.apple.security.application-groups","keychain-access-groups","com.apple.developer.associated-domains","com.apple.developer.usernotifications.filtering"):
        ent.pop(key,None)
    p.write_bytes(plistlib.dumps(ent,sort_keys=False))
    print("PCHAT_STANDALONE_PREPARED: app-local accounts, bundle-scoped Keychain, no remote push or extensions")

if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream",required=True,type=Path)
    prepare(parser.parse_args().upstream)
