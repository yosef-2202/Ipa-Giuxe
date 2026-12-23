import SwiftUI
import AVFoundation
import CoreImage.CIFilterBuiltins
import UIKit

final class CameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureMetadataOutputObjectsDelegate {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.tbgroup.smartparking.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private var currentDevice: AVCaptureDevice?
    private var captureCompletion: ((UIImage?) -> Void)?
    private var qrCallback: ((String) -> Void)?
    private var qrLocked = false
    private var continuousQr = false
    private var lastQrText = ""
    private var lastQrTime: Date = .distantPast

    @Published var torchOn: Bool = false
    @Published var lensMode: String = "auto" // auto | ultrawide | wide
    @Published var zoomFactor: Double = 1.0
    @Published var permissionDenied: Bool = false

    func configure(enableQr: Bool, continuousQr: Bool = false, lens: String, zoom: Double, onQr: ((String) -> Void)? = nil) {
        self.lensMode = lens
        self.zoomFactor = zoom
        self.qrCallback = onQr
        self.continuousQr = continuousQr
        self.qrLocked = false
        self.lastQrText = ""

        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        if auth == .denied || auth == .restricted {
            DispatchQueue.main.async { self.permissionDenied = true }
            return
        }
        if auth == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                if granted {
                    self?.setupSession(enableQr: enableQr)
                } else {
                    DispatchQueue.main.async { self?.permissionDenied = true }
                }
            }
            return
        }
        setupSession(enableQr: enableQr)
    }

    private func pickCamera(mode: String) -> AVCaptureDevice? {
        if mode == "ultrawide", let uw = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) {
            return uw
        }
        if mode == "wide", let w = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) {
            return w
        }
        if let tri = AVCaptureDevice.default(.builtInTripleCamera, for: .video, position: .back) { return tri }
        if let dual = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back) { return dual }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private func setupSession(enableQr: Bool) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.session.beginConfiguration()
            if self.session.canSetSessionPreset(.hd1280x720) {
                self.session.sessionPreset = .hd1280x720
            } else {
                self.session.sessionPreset = .high
            }
            self.session.inputs.forEach { self.session.removeInput($0) }
            self.session.outputs.forEach { self.session.removeOutput($0) }

            guard let device = self.pickCamera(mode: self.lensMode),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                return
            }
            self.currentDevice = device
            self.session.addInput(input)

            if self.session.canAddOutput(self.photoOutput) {
                self.session.addOutput(self.photoOutput)
            }
            if enableQr && self.session.canAddOutput(self.metadataOutput) {
                self.session.addOutput(self.metadataOutput)
                self.metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
                if self.metadataOutput.availableMetadataObjectTypes.contains(.qr) {
                    self.metadataOutput.metadataObjectTypes = [.qr]
                }
            }
            self.session.commitConfiguration()
            self.applyZoomLocked(self.zoomFactor, device: device)
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    private func applyZoomLocked(_ factor: Double, device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            let minZ = max(1.0, Double(device.minAvailableVideoZoomFactor))
            let maxZ = min(6.0, Double(device.maxAvailableVideoZoomFactor))
            let clamped = CGFloat(max(minZ, min(maxZ, factor)))
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
        } catch {
        }
    }

    func setZoom(_ factor: Double) {
        self.zoomFactor = factor
        sessionQueue.async { [weak self] in
            guard let self = self, let dev = self.currentDevice else { return }
            self.applyZoomLocked(factor, device: dev)
        }
    }

    func cycleLens() -> String {
        let next: String
        switch lensMode {
        case "auto": next = "ultrawide"
        case "ultrawide": next = "wide"
        default: next = "auto"
        }
        lensMode = next
        setupSession(enableQr: qrCallback != nil)
        return next
    }

    func toggleTorch() {
        sessionQueue.async { [weak self] in
            guard let self = self, let dev = self.currentDevice, dev.hasTorch else { return }
            do {
                try dev.lockForConfiguration()
                let next = !self.torchOn
                dev.torchMode = next ? .on : .off
                dev.unlockForConfiguration()
                DispatchQueue.main.async { self.torchOn = next }
            } catch {
            }
        }
    }

    func capturePhoto(completion: @escaping (UIImage?) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self.captureCompletion = completion
            let settings = AVCapturePhotoSettings()
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if let dev = self.currentDevice, dev.hasTorch, self.torchOn {
                try? dev.lockForConfiguration()
                dev.torchMode = .off
                dev.unlockForConfiguration()
            }
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image: UIImage?
        if let data = photo.fileDataRepresentation(), let ui = UIImage(data: data) {
            image = ui
        } else {
            image = nil
        }
        let cb = captureCompletion
        captureCompletion = nil
        DispatchQueue.main.async {
            cb?(image)
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !qrLocked,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue,
              !value.isEmpty else { return }
        if continuousQr {
            let now = Date()
            if value == lastQrText && now.timeIntervalSince(lastQrTime) < 1.5 { return }
            lastQrText = value
            lastQrTime = now
            qrCallback?(value)
        } else {
            qrLocked = true
            qrCallback?(value)
        }
    }
}

struct LiveCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.previewLayer.session = session
    }
}

struct QrScannerSheet: View {
    @EnvironmentObject var vm: ParkingViewModel
    let mode: QrScanMode
    let initialLens: String
    let initialZoom: Double
    let onScan: (String) -> Void
    let onCancel: () -> Void

    @StateObject private var cam = CameraController()
    @State private var lastScannedLabel: String = ""

    private var titleText: String {
        switch mode {
        case .gate: return "Quét mã QR thẻ xe"
        case .audit: return "Quét kiểm kê liên tục"
        case .lanPair: return "Quét QR kết nối Máy chủ LAN"
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            LiveCameraPreview(session: cam.session)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Text(titleText)
                        .font(.system(size: 16, weight: .heavy))
                        .foregroundColor(.white)
                    Spacer()
                    Button("✕ Đóng") {
                        cam.stop()
                        onCancel()
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(AppTheme.err)
                    .clipShape(Capsule())
                }
                .padding()

                if mode == .audit {
                    Text("Tiến độ: \(vm.auditInfo.scannedCount) / \(vm.auditInfo.expectedTotal) thẻ\(lastScannedLabel.isEmpty ? "" : " • Vừa quét: \(lastScannedLabel)")")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(AppTheme.pur.opacity(0.9))
                        .clipShape(Capsule())
                }

                Spacer()

                RoundedRectangle(cornerRadius: 20)
                    .stroke(mode == .audit ? AppTheme.pur : AppTheme.shopeeLight, lineWidth: 3)
                    .frame(width: 240, height: 240)
                    .shadow(color: (mode == .audit ? AppTheme.pur : AppTheme.shopee).opacity(0.6), radius: 12)

                Text("Đưa mã QR vào giữa khung")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.top, 14)

                Spacer()

                HStack(spacing: 12) {
                    Button {
                        cam.toggleTorch()
                    } label: {
                        Label(cam.torchOn ? "Tắt đèn" : "Đèn pin", systemImage: cam.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    Button {
                        _ = cam.cycleLens()
                    } label: {
                        Label("Đổi Cam", systemImage: "camera.rotate")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding()
            }

            if cam.permissionDenied {
                VStack(spacing: 12) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 36))
                        .foregroundColor(AppTheme.warn)
                    Text("Chưa cấp quyền Camera")
                        .font(.headline)
                        .foregroundColor(.white)
                    Text("Mở Cài đặt iPhone → SmartParking → Bật Camera.")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .background(Color.black.opacity(0.82))
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
        }
        .onAppear {
            cam.configure(enableQr: true, continuousQr: mode == .audit, lens: initialLens, zoom: initialZoom) { code in
                if mode == .audit {
                    lastScannedLabel = code
                    onScan(code)
                } else {
                    cam.stop()
                    onScan(code)
                }
            }
        }
        .onDisappear {
            cam.stop()
        }
    }
}

struct PhotoZoomSheet: View {
    @EnvironmentObject var vm: ParkingViewModel
    let target: ZoomPhotoTarget
    let onClose: () -> Void

    @State private var loadedImage: UIImage?
    @State private var rotationDeg: Double = 0
    @State private var scale: CGFloat = 1.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Text(target.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer()
                    Button("✕ Đóng") { onClose() }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(AppTheme.err)
                        .clipShape(Capsule())
                }
                .padding(.horizontal)

                Spacer()
                if let img = loadedImage ?? target.image {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .rotationEffect(.degrees(rotationDeg))
                        .scaleEffect(scale)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { val in
                                    scale = max(1.0, min(4.0, val))
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation { scale = scale > 1.2 ? 1.0 : 2.2 }
                        }
                } else {
                    ProgressView("Đang tải ảnh...")
                        .tint(.white)
                        .foregroundColor(.white)
                }
                Spacer()

                HStack(spacing: 12) {
                    Button {
                        withAnimation { rotationDeg += 90 }
                    } label: {
                        Label("Xoay 90°", systemImage: "rotate.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Button {
                        withAnimation {
                            rotationDeg = 0
                            scale = 1.0
                        }
                    } label: {
                        Label("Đặt lại", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 12)
            }
            .padding(.top, 12)
        }
        .task {
            if loadedImage == nil && target.image == nil && !target.relPath.isEmpty {
                loadedImage = await vm.loadEvidenceImage(relPath: target.relPath)
            }
        }
    }
}

struct QrCodeView: View {
    let text: String
    var size: CGFloat = 190

    var body: some View {
        if let ui = makeQrImage(from: text) {
            Image(uiImage: ui)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .padding(10)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private func makeQrImage(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
