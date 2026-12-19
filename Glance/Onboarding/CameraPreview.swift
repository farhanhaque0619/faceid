@preconcurrency import AVFoundation
import SwiftUI

/// The live picture, mirrored like a bathroom mirror.
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView(), layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer = layer
        view.wantsLayer = true
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Camera preview")
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        // The connection appears only once the camera is open.
        guard let connection = (view.layer as? AVCaptureVideoPreviewLayer)?.connection, connection.isVideoMirroringSupported, !connection.isVideoMirrored else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }
}

/// A camera picker's preview. The camera runs only while this is on screen.
struct LiveCameraView: View {
    let scanner: FaceScanner
    let cameraID: String?
    @State private var problem: String?
    @State private var lease = CameraLease(.preview)
    @State private var attempt = 0

    var body: some View {
        ZStack {
            Color.black
            CameraPreview(session: scanner.camera.session)
            if let problem {
                VStack(spacing: 10) {
                    Text(problem).font(.callout).foregroundStyle(.white).multilineTextAlignment(.center)
                    Button("Try Again") { attempt += 1 }
                }
                .environment(\.colorScheme, .dark)
                .padding()
            }
        }
        .task(id: "\(cameraID ?? "") \(attempt)") {
            guard !Task.isCancelled else { return }
            scanner.camera.stop(lease)
            lease = CameraLease(.preview)
            problem = nil
            scanner.camera.start(CameraPreference(primaryID: cameraID, externalID: cameraID), lease: lease) { _ in } onFailure: { error in
                DispatchQueue.main.async { MainActor.assumeIsolated { problem = error.localizedDescription } }
            }
        }
        .onDisappear { scanner.camera.stop(lease) }
    }
}
