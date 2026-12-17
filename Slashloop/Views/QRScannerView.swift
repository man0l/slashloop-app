import AVFoundation
import SwiftUI

/// Scan the sign-in QR that slashloop shows at <server>/app/pair.
struct QRScanSheet: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var cameraAllowed: Bool?
    @State private var invalidScan = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ZStack {
                    switch cameraAllowed {
                    case .some(true):
                        QRScannerView { value in accept(value) }
                    case .some(false):
                        ContentUnavailableView("Camera is off", systemImage: "camera.fill",
                                               description: Text("Allow camera access in Settings to scan, or paste the link below."))
                    case .none:
                        ProgressView()
                    }
                    ScanFrame(highlight: invalidScan)
                }
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                VStack(spacing: 6) {
                    Text("On your computer, open")
                        .foregroundStyle(.secondary)
                    Text(pairURL)
                        .font(.callout.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                    Text("and point your iPhone at the code.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .font(.callout)

                PasteButton(payloadType: String.self) { strings in
                    if let value = strings.first { accept(value) }
                }
                .labelStyle(.titleAndIcon)
                .tint(.secondary)

                if let error = session.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding()
            .overlay { if session.isWorking { ProgressView().controlSize(.large) } }
            .navigationTitle("Scan QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task { cameraAllowed = await Self.requestCamera() }
            .sensoryFeedback(.error, trigger: invalidScan)
        }
    }

    private var pairURL: String {
        let host = AppConfig.apiBase.host() ?? "mcp.slashloop.dev"
        return "\(host)/app/pair"
    }

    private func accept(_ value: String) {
        guard !session.isWorking else { return }
        guard let code = PairLink.code(from: value) else {
            invalidScan.toggle()
            return
        }
        Task {
            await session.redeem(code: code)
            if session.isSignedIn { dismiss() }
        }
    }

    private static func requestCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

private struct ScanFrame: View {
    var highlight: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .strokeBorder(highlight ? Color.red : Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 4, dash: [36, 18]))
            .frame(width: 220, height: 220)
            .shadow(color: .black.opacity(0.3), radius: 8)
            .animation(.snappy, value: highlight)
            .allowsHitTesting(false)
    }
}

/// Camera preview reporting every QR payload it reads.
struct QRScannerView: UIViewControllerRepresentable {
    var onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onScan = onScan
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {
        controller.onScan = onScan
    }

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        private let captureSession = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var lastValue: String?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  captureSession.canAddInput(input) else { return }
            captureSession.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard captureSession.canAddOutput(output) else { return }
            captureSession.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: captureSession)
            layer.videoGravity = .resizeAspectFill
            view.layer.addSublayer(layer)
            preview = layer
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            let session = captureSession
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let session = captureSession
            DispatchQueue.global(qos: .userInitiated).async { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
                  value != lastValue else { return }
            // Each distinct code once; the page re-mints every two minutes.
            lastValue = value
            onScan?(value)
        }
    }
}
