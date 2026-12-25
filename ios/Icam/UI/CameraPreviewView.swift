import SwiftUI
import AVFoundation
import UIKit

public struct CameraPreviewView: UIViewRepresentable {
    public let session: AVCaptureSession
    public let orientation: StreamOrientation

    public init(session: AVCaptureSession, orientation: StreamOrientation) {
        self.session = session
        self.orientation = orientation
    }

    public func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = session
        view.applyRotation(orientation.videoRotationAngle)
        return view
    }

    public func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.applyRotation(orientation.videoRotationAngle)
    }
}

public final class PreviewContainerView: UIView {
    public override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    public var previewLayer: AVCaptureVideoPreviewLayer {
        // Safe because `layerClass` returns `AVCaptureVideoPreviewLayer.self`.
        layer as! AVCaptureVideoPreviewLayer
    }

    public func applyRotation(_ angle: CGFloat) {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }
}
