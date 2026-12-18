"""Disable live calls in PChat without removing historical messages or voice clips."""
import plistlib


def disable_calls(root, replace_once):
    chat = root / "deltachat-ios/Chat/ChatViewController.swift"
    app = root / "deltachat-ios/AppDelegate.swift"
    composer = root / "deltachat-ios/Chat/InputBarAccessoryView/InputBarView.swift"
    info = root / "deltachat-ios/Info.plist"

    chat_src = chat.read_text()
    mark = "    private lazy var callButton = UIBarButtonItem"
    start = chat_src.index(mark)
    end = chat_src.index("    /// Context menu previews", start)
    assert chat_src[start:end].count("CallManager.shared.placeOutgoingCall") == 2
    chat_src = replace_once(chat_src, chat_src[start:end], "", "remove live call menu")
    chat_src = replace_once(chat_src, """
                if !dcChat.isMultiUser && dcChat.canSend, let dcContact, dcContact.isKeyContact {
                    rightBarButtonItems.append(callButton)
                }
""", "", "remove header call item")
    chat_src = replace_once(chat_src, """        case (DC_MSG_CALL, _):
            CallManager.shared.answerIncomingCall(forMessage: messageId, chatId: chatId, contextId: dcContext.id)
""", """        case (DC_MSG_CALL, _):
            // Historical call records are display-only in PChat.
            break
""", "disable historical call bubble action")
    chat_src = replace_once(chat_src, """        } else if message.type == DC_MSG_CALL {
            CallManager.shared.answerIncomingCall(forMessage: message.id, chatId: chatId, contextId: dcContext.id)
""", "", "remove live action from historical call text")

    app_src = replace_once(app.read_text(), "    var callWindow: CallWindow!\n", "    var callWindow: CallWindow?\n",
                           "leave unused upstream call window nil")
    for old, label in [
        ("    var callManager: CallManager?\n", "remove manager reference"),
        ("        callManager = CallManager.shared\n", "do not register incoming calls or VoIP push"),
        ("        callWindow = CallWindow(frame: UIScreen.main.bounds)\n", "do not initialize call UI"),
        ("""        if callManager?.isCalling() == true {
            callManager?.endCallControllerAndHideUI()
            // We need to block here because otherwise the io will stop
            // before letting the other participant know the call ended.
            // Our implementation of the applicationWillTerminate method
            // has approximately five seconds to perform any tasks
            // and return according to the doc so this safely blocks termination.
            sleep(1)
        }
""", "remove call-specific termination delay"),
        ("""            if userInfo["answer_call"] != nil, let chatId, let msgId {
                CallManager.shared.answerIncomingCall(forMessage: msgId, chatId: chatId, contextId: accountId)
            }
""", "remove notification answer action"),
    ]:
        app_src = replace_once(app_src, old, "", label)
    app_src = replace_once(app_src, '        let isCallNotification = notification.request.content.userInfo["answer_call"] != nil\n',
                           """        if notification.request.content.userInfo["answer_call"] != nil {
            completionHandler([])
            return
        }
""", "ignore any stale incoming-call notification")
    app_src = replace_once(app_src, " && !isCallNotification && callManager?.isCalling() != true", "", "keep regular chat notification styling")
    app_src = replace_once(app_src, '        let userInfo = response.notification.request.content.userInfo\n',
                           """        let userInfo = response.notification.request.content.userInfo
        guard userInfo["answer_call"] == nil else {
            completionHandler()
            return
        }
""", "ignore taps on old call notifications")

    voice_src = composer.read_text()
    voice_src = replace_once(voice_src, """        guard !CallManager.shared.isCalling() else {
            hint = "通话中无法录音"
            return
        }
""", "", "keep recording without starting the call manager")
    voice_src = replace_once(voice_src, " || CallManager.shared.isCalling()", "", "keep existing recording cancellation")
    voice_src = replace_once(voice_src, "        guard !CallManager.shared.isCalling() else { return }\n", "", "restore audio after voice messages")

    data = plistlib.loads(info.read_bytes())
    assert data["UIBackgroundModes"].count("voip") == 1
    data["UIBackgroundModes"].remove("voip")
    assert "audio" in data["UIBackgroundModes"]

    chat.write_text(chat_src)
    app.write_text(app_src)
    composer.write_text(voice_src)
    info.write_bytes(plistlib.dumps(data, sort_keys=False))
