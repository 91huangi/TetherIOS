import UIKit
import SwiftUI
import AVFoundation

public struct QRScannerView: UIViewControllerRepresentable {
    public typealias UIViewControllerType = ScannerController

    private let onFound: (String) -> Void

    public init(onFound: @escaping (String) -> Void) {
        self.onFound = onFound
    }

    public func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onFound = onFound
        return controller
    }

    public func updateUIViewController(_ uiViewController: ScannerController, context: Context) {}

    @MainActor
    public class ScannerController: UIViewController, @MainActor AVCaptureMetadataOutputObjectsDelegate {
        var onFound: ((String) -> Void)?
        private var captureSession: AVCaptureSession?
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var permissionDeniedLabel: UILabel?

        override public func viewDidLoad() {
            super.viewDidLoad()
            checkPermissionsAndSetup()
        }

        private func checkPermissionsAndSetup() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                setupCaptureSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    DispatchQueue.main.async {
                        if granted {
                            self.setupCaptureSession()
                        } else {
                            self.showPermissionDenied()
                        }
                    }
                }
            default:
                showPermissionDenied()
            }
        }

        private func setupCaptureSession() {
            let session = AVCaptureSession()

            guard let videoDevice = AVCaptureDevice.default(for: .video),
                  let videoInput = try? AVCaptureDeviceInput(device: videoDevice),
                  session.canAddInput(videoInput) else {
                showPermissionDenied()
                return
            }
            session.addInput(videoInput)

            let metadataOutput = AVCaptureMetadataOutput()
            guard session.canAddOutput(metadataOutput) else {
                showPermissionDenied()
                return
            }
            session.addOutput(metadataOutput)

            metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            metadataOutput.metadataObjectTypes = [.qr]

            previewLayer = AVCaptureVideoPreviewLayer(session: session)
            previewLayer?.videoGravity = .resizeAspectFill
            previewLayer?.frame = view.layer.bounds
            if let previewLayer = previewLayer {
                view.layer.addSublayer(previewLayer)
            }

            captureSession = session
            captureSession?.startRunning()
        }

        private func showPermissionDenied() {
            captureSession = nil
            previewLayer?.removeFromSuperlayer()

            if permissionDeniedLabel == nil {
                let label = UILabel()
                label.text = "Camera access is denied.\nPlease enable it in Settings."
                label.numberOfLines = 0
                label.textAlignment = .center
                label.textColor = .white
                label.backgroundColor = UIColor.black.withAlphaComponent(0.6)
                label.translatesAutoresizingMaskIntoConstraints = false
                permissionDeniedLabel = label
                view.addSubview(label)

                NSLayoutConstraint.activate([
                    label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                    label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20)
                ])
            }
        }

        public func metadataOutput(_ output: AVCaptureMetadataOutput,
                                   didOutput metadataObjects: [AVMetadataObject],
                                   from connection: AVCaptureConnection) {
            guard let first = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  first.type == .qr,
                  let stringValue = first.stringValue else { return }

            captureSession?.stopRunning()
            onFound?(stringValue)
        }

        override public func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }
    }
}
