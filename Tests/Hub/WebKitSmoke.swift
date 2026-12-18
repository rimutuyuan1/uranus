// Run against the packaged UI with a synthetic reply handler. No Codex installation required.
import AppKit
import WebKit

@MainActor
final class Fixture: NSObject, WKScriptMessageHandlerWithReply {
    private var dismissed = false
    private var enabled = false
    private var installed = false
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, let data = message.body as? [String: Any] else {
            replyHandler(nil, "Unexpected frame")
            return
        }
        switch data["method"] as? String {
        case "context","dismissGuide","finishNew":
            if data["method"] as? String == "dismissGuide" { dismissed = true }
            replyHandler(#"{"value":{"current":"lead","pending":false,"dismissed":\#(dismissed)}}"#, nil)
        case "skill":
            if data["action"] as? String == "install" { installed = true }
            let state = installed ? "current" : "absent"
            replyHandler(#"{"value":{"state":"\#(state)","version":"1.1.0"}}"#,nil)
        case "hubStatus":
            replyHandler(#"{"value":{"state":"replied","kind":"init","skill":true}}"#,nil)
        case "reinitialize":
            replyHandler(#"{"value":{"state":"replied","kind":"reinit","skill":true}}"#,nil)
        case "holdInit":
            replyHandler(#"{"value":{}}"#,nil)
        case "summarize":
            replyHandler(#"{"value":{"state":"queued"}}"#, nil)
        case "summaryStatus":
            replyHandler(#"{"value":{"state":"replied"}}"#, nil)
        case "copyPrompt":
            replyHandler(#"{"value":true}"#,nil)
        case "tree":
            if let action = data["action"] as? [String:Any], action["op"] as? String == "setHub" {
                precondition(action["notifyHub"] as? Bool == true && action["groupOnly"] as? Bool == false)
                enabled = true
            }
            replyHandler(#"{"value":{"revision":0,"pins":["lead"],"rows":[{"id":"lead","title":"Lead <b>text</b>","projectName":"Fixture","folder":"local","hub":\#(enabled),"status":"completed","children":[{"id":"worker","parent":"lead","title":"Child","folder":"local","agent":true,"status":"completed","children":[]}]}]}}"#, nil)
        case "archives":
            replyHandler(#"{"value":[{"id":"other","title":"History","folder":"local","updated":1,"archived":true}]}"#, nil)
        default:
            replyHandler(nil, "Unexpected method")
        }
    }
}

@main
struct WebKitSmoke {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(Fixture(), contentWorld: .page, name: "sessionHub")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 348, height: 425), configuration: config)
        let page = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        view.loadHTMLString(page, baseURL: nil)
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 100_000_000)
            if (try? await view.evaluateJavaScript("!!document.querySelector('#pinned .branch')")) as? Bool == true {
                break
            }
        }
        func expect(_ code: String) async throws {
            let value = try await view.evaluateJavaScript(code)
            precondition(value as? Bool == true, "Failed UI step " + code)
        }
        func until(_ code: String) async throws {
            for _ in 0..<100 {
                if (try await view.evaluateJavaScript(code)) as? Bool == true { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            fatalError("Timed out " + code)
        }
        try await expect("!!$('welcome') && !document.querySelector('#pinned b') && document.documentElement.scrollWidth <= innerWidth")
        try await expect("progressLabel({state:'running',inherited:true}) === t('Child running','子会话运行中') && progressLabel({state:'running'}) === t('Running','进行中')")
        try await expect("progressLabel({state:'updated',inherited:true}) === t('Child updated','子会话更新')")
        try await expect("$('skip').click(); !$('welcome')")
        try await expect("context.pending='waiting'; showWelcome(); $('welcome').nextElementSibling === $('pinned') && $('welcome').textContent.includes(t('website redesign','网站改版'))")
        try await expect("$('cancel-new').click(); !$('welcome')")
        try await expect("context.pending='saving'; showWelcome(); !$('cancel-new') && !$('skip')")
        try await expect("context.pending='manual'; showWelcome(); !!$('continue-new')")
        try await expect("$('skip').click(); !$('welcome')")
        try await expect("window.openHub(); true")
        try await until("!!$('offer-install') && !!$('skip-install')")
        try await expect("$('skip-install').click(); !$('flow').open")
        try await expect("$('guide').click(); $('flow').open")
        try await expect("document.querySelectorAll('.guide-steps li').length === 3 && $('guide-create').textContent === t('Create a Hub','创建 Hub')")
        try await expect("$('guide-create').click(); $('new-chat').href === 'sessionhub://new/init/'+t('en','zh')")
        try await expect("$('auto-init').checked && $('new-chat').textContent.includes(t('project','项目'))")
        try await expect("$('auto-init').click(); $('new-chat').href === 'sessionhub://new/group/'+t('en','zh')")
        try await expect("$('auto-init').click(); $('auto-init').checked")
        try await until("!$('use-current').disabled")
        try await expect("$('use-current').textContent === t('Convert “Lead <b>text</b>” to a Hub','将「Lead <b>text</b>」转换为 Hub') && !$('use-current').children.length")
        try await expect("$('choose-existing').click(); $('editor').open && $('choices').childElementCount === 1")
        try await expect("$('editor').close(); window.openHub(); true")
        try await until("!!$('offer-install')")
        try await expect("$('flow-close').click(); $('new-hub').click(); true")
        try await until("!!$('offer-install') && $('flow').open && !$('new-chat')")
        try await expect("$('offer-install').click(); $('offer-install').disabled")
        try await until("!!$('new-chat') && !$('offer-install')")
        try await until("!$('use-current').disabled")
        try await expect("$('use-current').click(); true")
        try await until("!!$('open-lead') && !!$('add-existing') && !!$('enable-skill')")
        try await until("!!$('reinitialize') && !$('reinitialize').disabled && $('hub-sync').textContent === t('Hub ready','Hub 已就绪')")
        try await expect("$('reinitialize').click(); $('reinitialize').disabled")
        try await until("!$('reinitialize').disabled")
        try await expect("$('add-existing').firstChild.textContent === t('Add child chats','添加子会话')")
        try await expect("$('add-existing').click(); $('editor').open && $('edit-title').textContent === t('Add child chats','添加子会话') && $('description').textContent.includes('Lead <b>text</b>')")
        try await expect("$('editor').close(); $('new-hub').click(); true")
        try await until("!!$('use-current') && !$('use-current').disabled && !$('offer-install')")
        try await expect("$('use-current').textContent === t('Manage Hub “Lead <b>text</b>”','管理 Hub「Lead <b>text</b>」')")
        try await expect("$('use-current').click(); !!$('enable-skill')")
        try await expect("$('enable-skill').click(); true")
        try await until("!!$('copy-prompt') && !!$('uninstall-skill') && !$('install-skill')")
        try await expect("$('copy-prompt').click(); true")
        try await expect("collaboration({...rows[0],children:[...rows[0].children,{title:'Existing',id:'child-01'},{title:'Other',id:'child-02'}]},['child-01','child-02']); true")
        try await expect("!!$('summarize') && !$('copy-prompt') && !!$('return-lead')")
        try await expect("$('summarize').click(); $('summarize').disabled")
        try await until("$('summarize').lastChild.textContent.includes(t('Reply received','主会话已回复'))")
        try await expect("$('setup-collaboration').click(); true")
        try await until("!!$('copy-prompt') && !!$('return-lead')")
        try await expect("!document.querySelector('#flow select') && $('return-lead').href==='codex://threads/lead'")
        try await expect("[...document.querySelectorAll('.prompts .tabs button')].find(b=>b.textContent===t('New topic','新方向')).click(); document.querySelector('.prompt').textContent.includes(t('wait for my approval','我同意后再建'))")
        try await expect("[...document.querySelectorAll('.prompts .tabs button')].every(tab=>{tab.click();const text=document.querySelector('.prompt').textContent;return text.startsWith('$hub ') && !/child-01|child-02|Existing|Other/.test(text)})")
        try await expect("document.querySelector('.prompt').textContent.startsWith('$hub todo') && !$('dispatch-target')")
        try await expect("$('flow').close();window.enableDock();window.enableDock();document.querySelectorAll('#return-projects').length === 1")
        try await expect("window.dockSelect('worker'); !!$('worker')?.closest('.row').classList.contains('current')")
        try await expect("window.dockHover([20,80]);window.dockHover(null);document.querySelector('#pinned .branch').click();!!document.querySelector('#pinned a[data-chat=worker]')")
        try await expect("$('archive').click(); true")
        for _ in 0..<50 {
            try await Task.sleep(nanoseconds: 100_000_000)
            let ready = try await view.evaluateJavaScript("!!document.querySelector('.archive-item')")
            if ready as? Bool == true {
                print("WebKit onboarding, dismissal, new/current/existing paths, setup, copy, pins and archives passed")
                return
            }
        }
        fatalError("No archive response")
    }
}
