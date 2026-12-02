import UIKit
import WebKit
import CoreMIDI
import CoreAudioKit
import SafariServices
import Speech
import AVFoundation
import UniformTypeIdentifiers
import LocalAuthentication
import Security

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds); w.rootViewController = AtlasController(); w.makeKeyAndVisible(); window = w; return true
    }
}
final class AtlasController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, UIDocumentPickerDelegate {
    private var web: WKWebView!
    private var client = MIDIClientRef(0), output = MIDIPortRef(0), input = MIDIPortRef(0)
    private var subscribed = Set<MIDIEndpointRef>()
    private var scanID: Int?
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = UIColor(red: 25/255, green: 31/255, blue: 43/255, alpha: 1)
        let config = WKWebViewConfiguration(); config.userContentController.add(self, name: "atlasMidi"); config.userContentController.add(self, name: "atlasYoutube"); config.userContentController.add(self, name: "atlasFiles"); config.userContentController.add(self, name: "atlasSpeech"); config.userContentController.add(self, name: "atlasAuth")
        web = WKWebView(frame: .zero, configuration: config); web.navigationDelegate = self; web.uiDelegate = self; web.translatesAutoresizingMaskIntoConstraints = false; web.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(web); let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([web.topAnchor.constraint(equalTo:g.topAnchor),web.bottomAnchor.constraint(equalTo:g.bottomAnchor),web.leadingAnchor.constraint(equalTo:g.leadingAnchor),web.trailingAnchor.constraint(equalTo:g.trailingAnchor)])
        MIDIClientCreateWithBlock("Atlas" as CFString, &client) { [weak self] _ in DispatchQueue.main.async { self?.syncInputs(); self?.emit("atlas-midi-change", [:]) } }
        if client != 0 {
            MIDIOutputPortCreate(client, "Atlas Out" as CFString, &output)
            MIDIInputPortCreateWithBlock(client, "Atlas In" as CFString, &input) { [weak self] packets, sourceRefCon in
                let sourceID = sourceRefCon.map { MIDIEndpointRef(truncatingIfNeeded: UInt(bitPattern: $0)) } ?? 0
                let sourceName = self?.endpointName(sourceID) ?? "MIDI giriş"
                var ptr = UnsafeRawPointer(packets).advanced(by: MemoryLayout<MIDIPacketList>.offset(of: \.packet)!).assumingMemoryBound(to: MIDIPacket.self)
                for _ in 0..<packets.pointee.numPackets {
                    let packet = ptr.pointee
                    let bytes = withUnsafeBytes(of: packet.data) { Array($0.prefix(Int(packet.length))) }
                    DispatchQueue.main.async {
                        self?.emit("atlas-midi-input", ["bytes":bytes.map(Int.init), "sourceID":Int(sourceID), "sourceName":sourceName])
                    }
                    ptr = UnsafePointer(MIDIPacketNext(ptr))
                }
            }
            syncInputs()
        }
        if let url = Bundle.main.url(forResource:"index",withExtension:"html",subdirectory:"Web") { web.loadFileURL(url, allowingReadAccessTo:url.deletingLastPathComponent()) }
    }
    private var exportURL: URL?
    private var engine = AVAudioEngine()
    private var speechTask: SFSpeechRecognitionTask?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var tapInstalled = false
    private var speechGeneration = 0
    func stopSpeech() {
        speechGeneration += 1
        engine.stop(); if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        speechRequest?.endAudio(); speechTask?.cancel(); speechTask = nil; speechRequest = nil; recognizer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    func startSpeech() {
        stopSpeech(); let generation = speechGeneration
        SFSpeechRecognizer.requestAuthorization { [weak self] authorization in
            DispatchQueue.main.async {
                guard let self = self, generation == self.speechGeneration else { return }
                guard authorization == .authorized else { self.emit("atlas-speech", ["message":"Konuşma tanıma izni gerekli. iPad Ayarlar → Deepertuar bölümünü kontrol edin."]); return }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        guard generation == self.speechGeneration else { return }
                        guard granted else { self.emit("atlas-speech", ["message":"Mikrofon izni kapalı. iPad Ayarlar → Deepertuar bölümünden açın."]); return }
                        self.recordSpeech(generation)
                    }
                }
            }
        }
    }
    func recordSpeech(_ generation: Int) {
        do {
            let session = AVAudioSession.sharedInstance(); try session.setCategory(.record, mode: .measurement, options: []); try session.setActive(true)
            guard let r = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR")), r.isAvailable else { throw NSError(domain:"Speech",code:1,userInfo:[NSLocalizedDescriptionKey:"Türkçe konuşma tanıma şu an kullanılamıyor."]) }
            recognizer = r; let request = SFSpeechAudioBufferRecognitionRequest(); request.shouldReportPartialResults = true; speechRequest = request
            let node = engine.inputNode; let format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw NSError(domain:"Speech",code:2,userInfo:[NSLocalizedDescriptionKey:"Mikrofon ses biçimi kullanılamıyor."]) }
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }; tapInstalled = true
            engine.prepare(); try engine.start(); emit("atlas-speech",["message":"Dinleniyor…"])
            speechTask = r.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.speechGeneration else { return }
                    if let result = result { self.emit("atlas-speech",["text":result.bestTranscription.formattedString,"final":result.isFinal]); if result.isFinal { self.stopSpeech(); return } }
                    if let error = error { self.emit("atlas-speech",["message":error.localizedDescription]); self.stopSpeech() }
                }
            }
        } catch { emit("atlas-speech",["message":error.localizedDescription]); stopSpeech() }
    }
    private var passwordQuery: [String: Any] { [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"com.gitaratlasi.app.local", kSecAttrAccount as String:"sanchez"] }
    private func localPassword() throws -> String {
        var q = passwordQuery; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { try storePassword("1234"); return "1234" }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data:data,encoding:.utf8) else { throw NSError(domain:"Keychain",code:Int(status),userInfo:[NSLocalizedDescriptionKey:"Güvenli şifre okunamadı."]) }; return value
    }
    private func storePassword(_ value: String) throws {
        let data = Data(value.utf8); let q = passwordQuery
        var status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound { var item = q; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; status = SecItemAdd(item as CFDictionary,nil) }
        guard status == errSecSuccess else { throw NSError(domain:"Keychain",code:Int(status),userInfo:[NSLocalizedDescriptionKey:"Şifre güvenli alana kaydedilemedi."]) }
    }
    func auth(_ b:[String:Any]) {
        let action = b["action"] as? String ?? ""
        func reply(_ ok:Bool,_ message:String,_ password:String? = nil) { var d:[String:Any] = ["action":action,"ok":ok,"message":message]; if let password = password { d["password"] = password }; emit("atlas-auth",d) }
        do {
            if action == "login" { let password = try localPassword(); let ok = b["user"] as? String == "sanchez" && b["password"] as? String == password; reply(ok,ok ? "Giriş başarılı." : "Kullanıcı adı veya şifre hatalı."); return }
            guard action == "reveal" || action == "change" else { return }
            if action == "change" { let password = try localPassword(); guard b["old"] as? String == password, let new = b["password"] as? String, !new.isEmpty else { reply(false,"Eski şifre yanlış veya yeni şifre boş."); return } }
            let context = LAContext(); var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication,error:&error) else { reply(false,error?.localizedDescription ?? "Cihaz parolası gerekli."); return }
            context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Deepertuar hesap bilgilerini doğrulayın.") { [weak self] ok,error in
                DispatchQueue.main.async { guard let self = self else { return }; guard ok else { reply(false,error?.localizedDescription ?? "Doğrulama başarısız."); return }; do { if action == "reveal" { reply(true,"Kimlik doğrulandı.",try self.localPassword()) } else { let current = try self.localPassword(); guard b["old"] as? String == current, let new = b["password"] as? String, !new.isEmpty else { reply(false,"Şifre değiştirilemedi."); return }; try self.storePassword(new); reply(true,"Şifre değiştirildi.") } } catch { reply(false,error.localizedDescription) } }
            }
        } catch { reply(false,error.localizedDescription) }
    }
    func files(_ body: [String:Any]) {
        guard presentedViewController == nil else { emit("atlas-files-status",["message":"Başka bir pencere açık."]); return }
        if body["action"] as? String == "export", let text = body["text"] as? String {
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
                let name = URL(fileURLWithPath:body["name"] as? String ?? "Deepertuar.json").lastPathComponent
                let url = dir.appendingPathComponent(name); try text.write(to:url,atomically:true,encoding:.utf8); exportURL = url
                let picker = UIDocumentPickerViewController(forExporting:[url],asCopy:true); picker.delegate = self; present(picker,animated:true)
            } catch { emit("atlas-files-status",["message":error.localizedDescription]) }
        } else if body["action"] as? String == "import" {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes:[.item],asCopy:true); picker.delegate = self; present(picker,animated:true)
        }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let source = exportURL { exportURL = nil; let name = urls.first?.lastPathComponent ?? source.lastPathComponent; emit("atlas-files-status",["message":"Dosya seçici kaydı tamamladı: \(name)"]); DispatchQueue.main.asyncAfter(deadline:.now()+60) { try? FileManager.default.removeItem(at:source.deletingLastPathComponent()) }; return }
        guard let url = urls.first else { return }; let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { let text = try String(contentsOf:url,encoding:.utf8); DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { [weak self] in self?.emit("atlas-files-import",["text":text]) } } catch { emit("atlas-files-status",["message":error.localizedDescription]) }
    }
    func cleanupExport() { if let url = exportURL { try? FileManager.default.removeItem(at:url.deletingLastPathComponent()) }; exportURL = nil }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { cleanupExport(); emit("atlas-files-status",["message":"Dosya seçimi iptal edildi."]) }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title:"Deepertuar",message:message,preferredStyle:.alert); alert.addAction(UIAlertAction(title:"Vazgeç",style:.cancel){_ in completionHandler(false)}); alert.addAction(UIAlertAction(title:"Onayla",style:.default){_ in completionHandler(true)}); if presentedViewController == nil { present(alert,animated:true) } else { completionHandler(false) }
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title:"Deepertuar",message:message,preferredStyle:.alert); alert.addAction(UIAlertAction(title:"Tamam",style:.default){_ in completionHandler()}); if presentedViewController == nil { present(alert,animated:true) } else { completionHandler() }
    }
    private func endpointName(_ endpoint: MIDIEndpointRef) -> String {
        guard endpoint != 0 else { return "MIDI giriş" }
        var value: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &value)
        return value?.takeRetainedValue() as String? ?? "MIDI \(endpoint)"
    }
    func syncInputs() {
        guard input != 0 else { return }
        let current = Set((0..<MIDIGetNumberOfSources()).map { MIDIGetSource($0) }.filter { $0 != 0 })
        for e in subscribed.subtracting(current) { MIDIPortDisconnectSource(input,e); subscribed.remove(e) }
        for e in current.subtracting(subscribed) {
            let ref = UnsafeMutableRawPointer(bitPattern: UInt(e))
            if MIDIPortConnectSource(input,e,ref) == noErr { subscribed.insert(e) }
        }
    }
    func endpoints() -> [[String:Any]] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { i in
            let e = MIDIGetDestination(i); guard e != 0 else { return nil }
            return ["id":String(e),"name":endpointName(e)]
        }
    }
    func sourceEndpoints() -> [[String:Any]] {
        (0..<MIDIGetNumberOfSources()).compactMap { i in
            let e = MIDIGetSource(i); guard e != 0 else { return nil }
            return ["id":String(e),"name":endpointName(e)]
        }
    }
    private func transmit(_ bytes: [UInt8], to endpoint: MIDIEndpointRef) -> OSStatus {
        var list = MIDIPacketList()
        return withUnsafeMutablePointer(to: &list) { pointer -> OSStatus in
            let packet = MIDIPacketListInit(pointer)
            return bytes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress,
                      MIDIPacketListAdd(pointer, MemoryLayout<MIDIPacketList>.size, packet, 0, buffer.count, base) != nil else { return -1 }
                return MIDISend(output, endpoint, pointer)
            }
        }
    }
    func emit(_ name:String,_ detail:[String:Any]) { guard let data = try? JSONSerialization.data(withJSONObject:detail), let json = String(data:data,encoding:.utf8) else{return}; web?.evaluateJavaScript("window.dispatchEvent(new CustomEvent('\(name)',{detail:\(json)}))") }
    func reply(_ id:Int,_ value:[String:Any] = [:],error:String? = nil) { var d = value; d["id"] = id; if let error = error { d["error"] = error }; emit("atlas-midi-reply",d) }
    @objc func finishScan() { dismiss(animated:true) { [weak self] in guard let self = self, let id = self.scanID else{return}; self.scanID=nil; self.reply(id); self.syncInputs() } }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "atlasAuth" { guard message.frameInfo.isMainFrame, let body = message.body as? [String:Any] else { return }; auth(body); return }
        if message.name == "atlasFiles" || message.name == "atlasSpeech" {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String:Any] else { return }
            if message.name == "atlasFiles" { files(body) } else if body["action"] as? String == "start" { startSpeech() } else { stopSpeech() }; return
        }
        if message.name == "atlasYoutube" {
            guard message.frameInfo.isMainFrame, presentedViewController == nil,
                  let body = message.body as? [String:Any], body["action"] as? String == "open",
                  let url = URL(string: "https://m.youtube.com/") else { return }
            let browser = SFSafariViewController(url: url)
            browser.modalPresentationStyle = .pageSheet
            browser.dismissButtonStyle = .close
            present(browser, animated: true)
            return
        }
        guard message.frameInfo.isMainFrame, let b = message.body as? [String:Any], let id = b["id"] as? Int, let action = b["action"] as? String else{return}
        switch action {
        case "scan":
            guard presentedViewController == nil else { reply(id,error:"Tarama zaten açık."); return }
            scanID=id; let picker=CABTMIDICentralViewController(); picker.navigationItem.rightBarButtonItem=UIBarButtonItem(barButtonSystemItem:.done,target:self,action:#selector(finishScan)); let nav=UINavigationController(rootViewController:picker); nav.modalPresentationStyle = .fullScreen; present(nav,animated:true)
        case "list": reply(id,["ports":endpoints(),"sources":sourceEndpoints()])
        case "send":
            guard output != 0, let ep=b["port"] as? String, let e=UInt32(ep), endpoints().contains(where:{($0["id"] as? String)==ep}), let raw=b["bytes"] as? [Int], (2...3).contains(raw.count), raw.allSatisfy({(0...255).contains($0)}), (0xB0...0xCF).contains(raw[0]), raw.dropFirst().allSatisfy({$0<128}) else { reply(id,error:"Geçerli MIDI çıkışı veya komutu yok."); return }
            let result = transmit(raw.map(UInt8.init), to: e)
            if result == noErr { reply(id) } else { reply(id,error:"CoreMIDI hatası: \(result)") }
        case "sendSysEx":
            guard output != 0, let ep=b["port"] as? String, let e=UInt32(ep), endpoints().contains(where:{($0["id"] as? String)==ep}), let raw=b["bytes"] as? [Int], (8...256).contains(raw.count), raw.first == 0xF0, raw.last == 0xF7, raw.dropFirst().dropLast().allSatisfy({(0...127).contains($0)}) else { reply(id,error:"Geçerli SysEx çıkışı veya mesajı yok."); return }
            let result = transmit(raw.map(UInt8.init), to: e)
            if result == noErr { reply(id) } else { reply(id,error:"SysEx CoreMIDI hatası: \(result)") }
        default: reply(id,error:"Bilinmeyen işlem")
        }
    }
    func webView(_ webView:WKWebView, decidePolicyFor navigationAction:WKNavigationAction, decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        if let u=navigationAction.request.url, ["http","https"].contains(u.scheme ?? "") { UIApplication.shared.open(u); decisionHandler(.cancel) } else { decisionHandler(.allow) }
    }
}
