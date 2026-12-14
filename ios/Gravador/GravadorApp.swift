import SwiftUI
import AVFoundation
import Photos
import PhotosUI
import Vision
import CoreImage

@main struct GravadorApp: App { var body: some Scene { WindowGroup { ContentView() } } }

final class Camera: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    let output = AVCaptureMovieFileOutput()
    var configured = false
    @Published var recording = false
    @Published var mic = ""
    @Published var status = ""

    func start() {
        if configured {
            let s = AVAudioSession.sharedInstance()
            if let ext = s.availableInputs?.first(where: { $0.portType != .builtInMic }) { try? s.setPreferredInput(ext) } else { try? s.setPreferredInput(nil) }
            DispatchQueue.global().async { self.session.startRunning(); DispatchQueue.main.async { self.updateMic() } }
            return
        }
        configured = true
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .videoRecording, options: [.allowBluetooth, .defaultToSpeaker])
        try? s.setActive(true)
        if let ext = s.availableInputs?.first(where: { $0.portType != .builtInMic }) { try? s.setPreferredInput(ext) }
        session.beginConfiguration()
        session.automaticallyConfiguresApplicationAudioSession = false
        session.sessionPreset = .high
        if let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
           let i = try? AVCaptureDeviceInput(device: cam), session.canAddInput(i) { session.addInput(i) }
        if let m = AVCaptureDevice.default(for: .audio),
           let i = try? AVCaptureDeviceInput(device: m), session.canAddInput(i) { session.addInput(i) }
        if session.canAddOutput(output) { session.addOutput(output) }
        if let c = output.connection(with: .video) {
            if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
            if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = false }
        }
        session.commitConfiguration()
        DispatchQueue.global().async {
            self.session.startRunning()
            DispatchQueue.main.async { self.updateMic() }
        }
    }
    func stop() { DispatchQueue.global().async { self.session.stopRunning() } }
    func updateMic() { mic = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "?" }
    @Published var parts: [URL] = []
    var acc: Double = 0
    var segT0: CFTimeInterval = 0
    var partDur: [Double] = []
    var eventos: [(t: Double, i: Int)] = []
    var curIdx = 0
    func nowT() -> Double { acc + (output.isRecording ? CACurrentMediaTime() - segT0 : 0) }
    func mark(_ i: Int) {
        curIdx = i; let t = nowT()
        eventos.removeAll { abs($0.t - t) < 0.001 }
        eventos.append((t: t, i: i))
    }
    func toggle() {
        if output.isRecording { output.stopRecording(); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        output.startRecording(to: url, recordingDelegate: self)
        segT0 = CACurrentMediaTime(); mark(curIdx)
        recording = true; status = ""; updateMic()
    }
    func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo url: URL, from c: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            self.recording = false
            if FileManager.default.fileExists(atPath: url.path) { let d = AVURLAsset(url: url).duration.seconds; self.partDur.append(d); self.acc += d; self.parts.append(url); self.status = "Trecho \(self.parts.count) gravado. Respira e continua." }
            else { self.status = "Erro no trecho" }
        }
    }
    func deleteLast() {
        guard !recording, let u = parts.popLast() else { return }
        try? FileManager.default.removeItem(at: u)
        if let d = partDur.popLast() { acc -= d }
        eventos.removeAll { $0.t >= acc - 0.001 }
        status = "Ultimo trecho apagado. Sobraram \(parts.count)."
    }
    func finish(mats: [String]) {
        let urls = parts
        let ev = eventos
        guard !recording, !urls.isEmpty else { return }
        status = "Juntando \(urls.count) trecho(s)..."
        let comp = AVMutableComposition()
        guard let vt = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let at = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
        var cur = CMTime.zero
        for u in urls {
            let a = AVURLAsset(url: u)
            let r = CMTimeRange(start: .zero, duration: a.duration)
            if let v = a.tracks(withMediaType: .video).first { try? vt.insertTimeRange(r, of: v, at: cur); vt.preferredTransform = v.preferredTransform }
            if let s = a.tracks(withMediaType: .audio).first { try? at.insertTimeRange(r, of: s, at: cur) }
            cur = CMTimeAdd(cur, a.duration)
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        guard let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else { status = "Erro ao juntar"; return }
        ex.outputURL = out; ex.outputFileType = .mov
        ex.exportAsynchronously {
            DispatchQueue.main.async {
                if ex.status == .completed { self.save(out, n: urls.count); if UserDefaults.standard.bool(forKey: "fundoOn") || UserDefaults.standard.bool(forKey: "matOn") { self.trocaFundo(out, mats: mats, ev: ev) }; self.acc = 0; self.partDur = []; self.eventos = []; urls.forEach { try? FileManager.default.removeItem(at: $0) }; self.parts.removeAll() }
                else { self.status = "Erro ao juntar: \(ex.error?.localizedDescription ?? "")" }
            }
        }
    }
    static let fundoURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("fundo.img")
    func trocaFundo(_ url: URL, mats: [String], ev: [(t: Double, i: Int)], tentativa: Int = 1) {
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = true }
        if session.isRunning { session.stopRunning() }
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(bgTask) }
        let fundoOn = UserDefaults.standard.bool(forKey: "fundoOn"), matOn = UserDefaults.standard.bool(forKey: "matOn"), matBaixo = UserDefaults.standard.bool(forKey: "matBaixo")
        let asset = AVURLAsset(url: url)
        guard let vt = asset.tracks(withMediaType: .video).first else { return }
        DispatchQueue.main.async { self.status = "Montando o video final... aguarde, pode demorar uns minutos" }
        let t = vt.preferredTransform
        let sz = vt.naturalSize.applying(t); let W = abs(sz.width), H = abs(sz.height)
        let ext = CGRect(x: 0, y: 0, width: W, height: H)
        var bg = CIImage(color: CIColor(red: 0.05, green: 0.12, blue: 0.28)).cropped(to: ext)
        let cen = UserDefaults.standard.integer(forKey: "cenario")
        let cores: [(CIColor, CIColor)] = [
            (CIColor(red: 0.02, green: 0.07, blue: 0.20), CIColor(red: 0.10, green: 0.32, blue: 0.65)),
            (CIColor(red: 0.08, green: 0.01, blue: 0.03), CIColor(red: 0.45, green: 0.03, blue: 0.08)),
            (CIColor(red: 0.04, green: 0.04, blue: 0.05), CIColor(red: 0.24, green: 0.24, blue: 0.28))]
        if cen >= 6, cen <= 8, let g = CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: W, y: H), "inputColor0": cores[cen - 6].0, "inputColor1": cores[cen - 6].1])?.outputImage {
            bg = g.cropped(to: ext)
        }
        var imgURL: URL? = cen == 9 ? Camera.fundoURL : nil
        if cen < 6 { imgURL = Bundle.main.url(forResource: "cen\(cen + 1)", withExtension: "jpg") }
        if let u = imgURL, let d = try? Data(contentsOf: u), let i = CIImage(data: d, options: [.applyOrientationProperty: true]) {
            let s = max(W / i.extent.width, H / i.extent.height)
            let sc = i.transformed(by: CGAffineTransform(scaleX: s, y: s))
            bg = sc.transformed(by: CGAffineTransform(translationX: -sc.extent.minX - (sc.extent.width - W) / 2, y: -sc.extent.minY - (sc.extent.height - H) / 2)).cropped(to: ext)
        }
        let half = (H / 2).rounded()
        let cards = mats.enumerated().map { Camera.card($0.element, $0.offset, CGSize(width: W, height: half)) }
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let comp = AVMutableVideoComposition(asset: asset) { r in
            var src = r.sourceImage
            if src.extent.size != ext.size {
                src = src.transformed(by: t)
                src = src.transformed(by: CGAffineTransform(translationX: -src.extent.minX, y: -src.extent.minY))
            }
            var outImg = src
            let hd = VNImageRequestHandler(ciImage: src, options: [:])
            if fundoOn, (try? hd.perform([req])) != nil, let mb = req.results?.first?.pixelBuffer {
                var mask = CIImage(cvPixelBuffer: mb)
                mask = mask.transformed(by: CGAffineTransform(scaleX: W / mask.extent.width, y: H / mask.extent.height))
                if let f = CIFilter(name: "CIBlendWithMask", parameters: [kCIInputImageKey: src, kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: mask]), let o = f.outputImage {
                    outImg = o.cropped(to: ext)
                }
            }
            if matOn, !cards.isEmpty {
                let tt = r.compositionTime.seconds
                let mi = min(ev.last(where: { $0.t <= tt + 0.05 })?.i ?? 0, cards.count - 1)
                let card = cards[mi].transformed(by: CGAffineTransform(translationX: 0, y: matBaixo ? 0 : H - half))
                let pessoa = matBaixo
                    ? outImg.transformed(by: CGAffineTransform(translationX: 0, y: H - half - H * 0.3)).cropped(to: CGRect(x: 0, y: H - half, width: W, height: half))
                    : outImg.transformed(by: CGAffineTransform(translationX: 0, y: -H * 0.3)).cropped(to: CGRect(x: 0, y: 0, width: W, height: half))
                outImg = card.composited(over: pessoa).composited(over: CIImage(color: .black).cropped(to: ext)).cropped(to: ext)
            }
            r.finish(with: outImg, context: nil)
        }
        comp.renderSize = CGSize(width: W, height: H)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return }
        ex.videoComposition = comp; ex.outputURL = out; ex.outputFileType = .mov
        ex.exportAsynchronously {
            defer { UIApplication.shared.endBackgroundTask(bgTask) }
            guard ex.status == .completed else {
                if tentativa < 3 {
                    DispatchQueue.main.async { self.status = "Interrompido, tentando de novo (\(tentativa + 1)/3)..." }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.trocaFundo(url, mats: mats, ev: ev, tentativa: tentativa + 1) }
                    return
                }
                DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false; self.status = "Erro no video final (o original foi salvo): \(ex.error?.localizedDescription ?? "")"; DispatchQueue.global().async { self.session.startRunning() } }; return
            }
            DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false; DispatchQueue.global().async { self.session.startRunning() } }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: out)
            }) { ok, _ in DispatchQueue.main.async { self.status = ok ? "Pronto! Original + video final salvos na galeria" : "Erro ao salvar o fundo" } }
        }
    }
    static func card(_ texto: String, _ i: Int, _ size: CGSize) -> CIImage {
        let titulo = texto.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespaces) ?? ""
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        let pal: [(UIColor, UIColor, UIColor)] = [
            (UIColor(red: 0.04, green: 0.09, blue: 0.24, alpha: 1), .systemRed, .white),
            (UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1), UIColor(red: 0.78, green: 0.08, blue: 0.1, alpha: 1), .black),
            (UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1), .systemYellow, .white),
            (UIColor(red: 0.36, green: 0.02, blue: 0.07, alpha: 1), .white, .white),
            (UIColor(red: 0.02, green: 0.24, blue: 0.2, alpha: 1), .systemYellow, .white)]
        let (bg, ac, fg) = pal[i % pal.count]
        let numero = titulo.range(of: #"R\$ ?[0-9\.,]+( mil| milh[õo]es| milh[ãa]o| bilh[õo]es| bilh[ãa]o)?|[0-9]+ ?%"#, options: .regularExpression).map { String(titulo[$0]) }
        let cit = titulo.hasPrefix("\"") || titulo.hasPrefix("“")
        let estilo = numero != nil ? 1 : (cit ? 2 : (i % 2 == 0 ? 0 : 3))
        let img = UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            bg.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
            let W = size.width, H = size.height, m = W * 0.07
            func d(_ s: String, _ fo: UIFont, _ c: UIColor, _ r: CGRect, _ al: NSTextAlignment = .left) {
                let p = NSMutableParagraphStyle(); p.alignment = al
                (s as NSString).draw(with: r, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: fo, .foregroundColor: c, .paragraphStyle: p], context: nil)
            }
            func centro(_ s: String, _ fo: UIFont, _ c: UIColor, _ x: CGFloat, _ w: CGFloat, _ top: CGFloat, _ bot: CGFloat, _ al: NSTextAlignment = .left) {
                let p = NSMutableParagraphStyle(); p.alignment = al; p.lineSpacing = fo.pointSize * 0.08
                let at: [NSAttributedString.Key: Any] = [.font: fo, .foregroundColor: c, .paragraphStyle: p]
                let hh = (s as NSString).boundingRect(with: CGSize(width: w, height: bot - top), options: .usesLineFragmentOrigin, attributes: at, context: nil).height
                (s as NSString).draw(with: CGRect(x: x, y: top + max(0, (bot - top - hh) / 2), width: w, height: bot - top), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: at, context: nil)
            }
            let fx = H * 0.13
            ac.setFill(); ctx.fill(CGRect(x: 0, y: H - fx, width: W, height: fx))
            d("FALA BRUNO BRAZ", .systemFont(ofSize: fx * 0.42, weight: .black), ac == .white || ac == .systemYellow ? .black : .white, CGRect(x: m, y: H - fx * 0.75, width: W - 2 * m, height: fx), .center)
            switch estilo {
            case 1:
                d(numero ?? "", .systemFont(ofSize: W * 0.15, weight: .black), ac, CGRect(x: m, y: H * 0.1, width: W - 2 * m, height: H * 0.3), .center)
                centro(titulo, .systemFont(ofSize: W * 0.07, weight: .heavy), fg, m, W - 2 * m, H * 0.42, H - fx - H * 0.03, .center)
            case 2:
                d("“", .systemFont(ofSize: W * 0.3, weight: .black), ac, CGRect(x: m, y: -H * 0.04, width: W * 0.4, height: H * 0.4))
                centro(titulo.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")), .systemFont(ofSize: W * 0.085, weight: .heavy), fg, m, W - 2 * m, H * 0.25, H - fx - H * 0.04)
            case 3:
                ac.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: W * 0.04, height: H))
                d("ENTENDA", .systemFont(ofSize: W * 0.045, weight: .heavy), ac, CGRect(x: m + W * 0.02, y: H * 0.1, width: W, height: H * 0.1))
                centro(titulo.uppercased(), .systemFont(ofSize: W * 0.1, weight: .black), fg, m + W * 0.02, W - 2 * m - W * 0.02, H * 0.2, H - fx - H * 0.04)
            default:
                ac.setFill(); ctx.fill(CGRect(x: m, y: H * 0.1, width: W * 0.34, height: H * 0.1))
                d("NOTICIA", .systemFont(ofSize: W * 0.045, weight: .heavy), ac == .white ? .black : .white, CGRect(x: m + W * 0.03, y: H * 0.118, width: W * 0.32, height: H * 0.08))
                centro(titulo.uppercased(), .systemFont(ofSize: W * 0.1, weight: .black), fg, m, W - 2 * m, H * 0.22, H - fx - H * 0.04)
            }
        }
        return CIImage(cgImage: img.cgImage!)
    }
    func save(_ url: URL, n: Int) {
        status = "Salvando..."
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { ok, _ in DispatchQueue.main.async { self.status = ok ? "Video salvo na galeria (\(n) trecho(s) juntos)" : "Erro ao salvar" } }
        }
    }
}

struct Preview: UIViewRepresentable {
    let session: AVCaptureSession
    class V: UIView { override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self } }
    func makeUIView(context: Context) -> V {
        let v = V(); let l = v.layer as! AVCaptureVideoPreviewLayer
        l.session = session; l.videoGravity = .resizeAspectFill; return v
    }
    func updateUIView(_ v: V, context: Context) {}
}

extension View {
    func btn(_ cor: Color = Color.black.opacity(0.6)) -> some View {
        self.font(.title3.bold()).foregroundColor(.white).padding(12)
            .frame(maxWidth: .infinity).background(cor).cornerRadius(12)
    }
}

struct ContentView: View {
    @AppStorage("pauta") var pauta = "Camara aprova aumento\nOlha so que beleza. Enquanto o povo aperta o cinto, a Camara votou aumento pra ela mesma.\n---\nObra parada no centro\nEssa obra era pra ficar pronta em seis meses. Ja sao dois anos."
    @AppStorage("vel") var vel = 40.0
    @AppStorage("fonte") var fonte = 30.0
    @StateObject var cam = Camera()
    @AppStorage("fundoOn") var fundoOn = false
    @AppStorage("cenario") var cenario = 0
    @AppStorage("matOn") var matOn = false
    @AppStorage("matBaixo") var matBaixo = false
    @State var fundoItem: PhotosPickerItem?
    @State var temFundo = FileManager.default.fileExists(atPath: Camera.fundoURL.path)
    @State var aberta = false
    @State var idx = 0
    @State var off: CGFloat = 0
    @State var rolando = false
    @State var dragUlt: CGFloat = 0
    let tick = Timer.publish(every: 1.0/30, on: .main, in: .common).autoconnect()

    @State var baixando = false
    @State var avisoPauta = ""
    func baixarPauta() async {
        baixando = true; defer { baixando = false }
        guard let u = URL(string: "https://raw.githubusercontent.com/brunobraz12085/gravador/main/pauta.txt?t=\(Int(Date().timeIntervalSince1970))") else { return }
        var req = URLRequest(url: u); req.cachePolicy = .reloadIgnoringLocalCacheData
        if let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200, let t = String(data: d, encoding: .utf8), !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pauta = t.trimmingCharacters(in: .whitespacesAndNewlines)
            avisoPauta = "Pauta atualizada: \(mats.count) materia(s)"
        } else { avisoPauta = "Nao consegui baixar a pauta (sem internet?). Usando a ultima." }
    }
    var mats: [String] {
        pauta.components(separatedBy: "---").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var body: some View {
        if !aberta {
            NavigationView {
                Form {
                    Section(header: Text("Pauta do dia")) {
                        Button(baixando ? "Baixando pauta..." : "Baixar pauta do dia") { Task { await baixarPauta() } }
                        if !avisoPauta.isEmpty { Text(avisoPauta).font(.caption).foregroundColor(.secondary) }
                    }
                    Section(header: Text("Pauta (separe as materias com ---)")) {
                        TextEditor(text: $pauta).frame(minHeight: 280)
                    }
                    Section(header: Text("Fundo")) {
                        Toggle("Trocar o fundo no video final", isOn: $fundoOn)
                        Picker("Cenario", selection: $cenario) {
                            Text("Estante com abajur").tag(0); Text("Escritorio com janela").tag(1); Text("Bandeira do Brasil").tag(2)
                            Text("Painel de madeira com LED").tag(3); Text("Biblioteca classica").tag(4); Text("Moderno com cidade").tag(5)
                            Text("Degrade azul").tag(6); Text("Degrade vermelho").tag(7); Text("Degrade escuro").tag(8); Text("Minha imagem da galeria").tag(9)
                        }
                        if cenario == 9 {
                            PhotosPicker(selection: $fundoItem, matching: .images) { Text(temFundo ? "Trocar imagem (ja escolhida)" : "Escolher imagem da galeria") }
                        }
                    }
                    Section(header: Text("Materia na tela")) {
                        Toggle("Mostrar a materia (tela dividida)", isOn: $matOn)
                        Picker("Posicao", selection: $matBaixo) { Text("Materia em cima").tag(false); Text("Materia embaixo").tag(true) }
                    }
                    Section(header: Text("Teleprompter")) {
                        HStack { Text("Velocidade"); Slider(value: $vel, in: 10...150) }
                        HStack { Text("Letra"); Slider(value: $fonte, in: 18...56) }
                    }
                    Button("Abrir camera") { cam.start(); idx = 0; off = 0; rolando = false; aberta = true }
                }.navigationTitle("Gravador")
                .task { await baixarPauta() }
                .onChange(of: fundoItem) { it in
                    Task { if let d = try? await it?.loadTransferable(type: Data.self) { try? d.write(to: Camera.fundoURL); temFundo = true } }
                }
            }
        } else {
            ZStack {
                Preview(session: cam.session).ignoresSafeArea()
                if matOn {
                    GeometryReader { g in
                        ZStack(alignment: .topLeading) {
                            Color.black.opacity(0.45).frame(height: g.size.height * 0.2)
                            Color.black.opacity(0.45).frame(height: g.size.height * 0.3).offset(y: g.size.height * 0.7)
                            Rectangle().stroke(Color.yellow, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                                .frame(width: g.size.width, height: g.size.height * 0.5).offset(y: g.size.height * 0.2)
                            Text("Fique dentro da faixa amarela: e o que aparece no video com a materia")
                                .font(.caption2.bold()).foregroundColor(.yellow).padding(4).background(Color.black.opacity(0.6))
                                .offset(x: 8, y: g.size.height * 0.7 - 24)
                        }
                    }.ignoresSafeArea().allowsHitTesting(false)
                }
                VStack(spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.5)
                        Text(mats.isEmpty ? "" : mats[min(idx, mats.count - 1)])
                            .font(.system(size: fonte, weight: .bold)).foregroundColor(.white)
                            .shadow(radius: 3).padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .offset(y: -off)
                    }
                    .frame(height: UIScreen.main.bounds.height * 0.36).clipped()
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 6)
                        .onChanged { v in let d = v.translation.height - dragUlt; dragUlt = v.translation.height; off = max(0, off - d) }
                        .onEnded { _ in dragUlt = 0 })
                    .onTapGesture { rolando.toggle() }
                    HStack {
                        Text("\(min(idx + 1, mats.count))/\(mats.count) · trechos: \(cam.parts.count + (cam.recording ? 1 : 0))" + (rolando ? "" : " · TEXTO PARADO"))
                        Spacer()
                        Text("Microfone: \(cam.mic)")
                    }.font(.caption.bold()).foregroundColor(.white).padding(8).background(Color.black.opacity(0.5))
                    Spacer()
                    if !cam.status.isEmpty {
                        Text(cam.status).foregroundColor(.white).padding(8).background(Color.black.opacity(0.7)).cornerRadius(8)
                    }
                    HStack(spacing: 8) {
                        Button("− Vel") { vel = max(10, vel - 5) }.btn()
                        Button("+ Vel") { vel = min(150, vel + 5) }.btn()
                        Button("A−") { fonte = max(18, fonte - 2) }.btn()
                        Button("A+") { fonte = min(56, fonte + 2) }.btn()
                    }.padding(.horizontal, 10).padding(.bottom, 8)
                    HStack(spacing: 10) {
                        Button("◀") { if idx > 0 { idx -= 1; off = 0 } }.btn()
                        Button(cam.recording ? "❚❚ Pausar" : (cam.parts.isEmpty ? "● Gravar" : "● Continuar")) {
                            let comecando = !cam.recording
                            if comecando && cam.parts.isEmpty { off = 0 }
                            cam.toggle(); rolando = comecando
                        }.btn(cam.recording ? Color.orange : Color.red)
                        Button("▶") { if idx < mats.count - 1 { idx += 1; off = 0 } }.btn()
                    }.padding(.horizontal, 10)
                    HStack(spacing: 10) {
                        Button("⏯ Texto") { rolando.toggle() }.btn()
                        if !cam.recording && !cam.parts.isEmpty {
                            Button("🗑 Último") { cam.deleteLast() }.btn()
                            Button("■ Finalizar") { rolando = false; cam.finish(mats: mats) }.btn(Color.green.opacity(0.8))
                        } else {
                            Button("Sair") { if !cam.recording { cam.stop(); aberta = false } }.btn()
                        }
                    }.padding(10)
                }
            }
            .onReceive(tick) { _ in if rolando { off += CGFloat(vel / 30) } }
            .onChange(of: idx) { cam.mark($0) }
        }
    }
}
