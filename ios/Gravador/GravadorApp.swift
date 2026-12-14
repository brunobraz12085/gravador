import SwiftUI
import AVFoundation
import Photos

@main struct GravadorApp: App { var body: some Scene { WindowGroup { ContentView() } } }

final class Camera: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate {
    let session = AVCaptureSession()
    let output = AVCaptureMovieFileOutput()
    var configured = false
    @Published var recording = false
    @Published var mic = ""
    @Published var status = ""

    func start() {
        if configured { DispatchQueue.global().async { self.session.startRunning() }; return }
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
    func toggle() {
        if output.isRecording { output.stopRecording(); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        output.startRecording(to: url, recordingDelegate: self)
        recording = true; status = ""; updateMic()
    }
    func fileOutput(_ o: AVCaptureFileOutput, didFinishRecordingTo url: URL, from c: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async {
            self.recording = false
            if FileManager.default.fileExists(atPath: url.path) { self.parts.append(url); self.status = "Trecho \(self.parts.count) gravado. Respira e continua." }
            else { self.status = "Erro no trecho" }
        }
    }
    func deleteLast() {
        guard !recording, let u = parts.popLast() else { return }
        try? FileManager.default.removeItem(at: u)
        status = "Ultimo trecho apagado. Sobraram \(parts.count)."
    }
    func finish() {
        let urls = parts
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
                if ex.status == .completed { self.save(out, n: urls.count); urls.forEach { try? FileManager.default.removeItem(at: $0) }; self.parts.removeAll() }
                else { self.status = "Erro ao juntar: \(ex.error?.localizedDescription ?? "")" }
            }
        }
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
    @State var aberta = false
    @State var idx = 0
    @State var off: CGFloat = 0
    @State var rolando = false
    let tick = Timer.publish(every: 1.0/30, on: .main, in: .common).autoconnect()

    var mats: [String] {
        pauta.components(separatedBy: "---").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    var body: some View {
        if !aberta {
            NavigationView {
                Form {
                    Section(header: Text("Pauta (separe as materias com ---)")) {
                        TextEditor(text: $pauta).frame(minHeight: 280)
                    }
                    Section(header: Text("Teleprompter")) {
                        HStack { Text("Velocidade"); Slider(value: $vel, in: 10...150) }
                        HStack { Text("Letra"); Slider(value: $fonte, in: 18...56) }
                    }
                    Button("Abrir camera") { cam.start(); idx = 0; off = 0; rolando = false; aberta = true }
                }.navigationTitle("Gravador")
            }
        } else {
            ZStack {
                Preview(session: cam.session).ignoresSafeArea()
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
                            Button("■ Finalizar") { rolando = false; cam.finish() }.btn(Color.green.opacity(0.8))
                        } else {
                            Button("Sair") { if !cam.recording { cam.stop(); aberta = false } }.btn()
                        }
                    }.padding(10)
                }
            }
            .onReceive(tick) { _ in if rolando { off += CGFloat(vel / 30) } }
        }
    }
}
