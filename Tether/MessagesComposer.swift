import SwiftUI
import MessageUI

/// The system controls the route and recipient. A .sent callback can mean queued.
@MainActor
struct MessagesComposer: UIViewControllerRepresentable {
    let link: MessageLink
    let onResult: @MainActor (Submission) -> Void

    static var available: Bool { MFMessageComposeViewController.canSendText() }

    func makeCoordinator() -> Coordinator { Coordinator(onResult) }
    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.messageComposeDelegate = context.coordinator
        controller.body = link.body
        return controller
    }
    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        private var callback: (@MainActor (Submission) -> Void)?
        init(_ callback: @escaping @MainActor (Submission) -> Void) { self.callback = callback }

        nonisolated func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                          didFinishWith result: MessageComposeResult) {
            let value = result.rawValue
            Task { @MainActor [self] in complete(MessageComposeResult(rawValue: value) ?? .failed) }
        }

        func complete(_ result: MessageComposeResult) {
            guard let callback else { return }
            self.callback = nil
            switch result {
            case .sent: callback(.sent)
            case .cancelled: callback(.cancelled)
            case .failed: callback(.failed)
            @unknown default: callback(.failed)
            }
        }
    }
}
