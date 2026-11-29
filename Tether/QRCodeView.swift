import UIKit
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

/// A SwiftUI view that generates and displays a QR code image from arbitrary data.
///
/// Use this view to render a QR code representing the provided `Data`.
/// The QR code is generated using Core Image's `CIQRCodeGenerator` filter with
/// error correction level "M".
///
/// - Parameters:
///   - data: The input data to be encoded as a QR code.
///   - scale: The scale factor for the QR code image. Defaults to 8 for crisp rendering.
///
/// ```swift
/// let qrData = "Hello, world!".data(using: .utf8)!
/// QRCodeView(data: qrData)
/// ```
public struct QRCodeView: View {
    private let data: Data
    private let scale: CGFloat
    private let context = CIContext()
    private let filter = CIFilter.qrCodeGenerator()

    /// Creates a new QRCodeView.
    /// - Parameters:
    ///   - data: The data to encode into the QR code.
    ///   - scale: The scale factor to apply to the generated QR code image.
    public init(data: Data, scale: CGFloat = 8) {
        self.data = data
        self.scale = scale
    }

    public var body: some View {
        Group {
            if let qrImage = generateQRCodeImage() {
                Image(uiImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
            } else {
                Label("Failed to generate QR code", systemImage: "qrcode")
                    .foregroundColor(.secondary)
            }
        }
    }

    private func generateQRCodeImage() -> UIImage? {
        filter.message = data
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else {
            return nil
        }

        let scaledImage = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        guard let cgImage = context.createCGImage(scaledImage, from: scaledImage.extent) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }
}
