import SwiftUI
import AVFoundation
import UIKit

public struct CameraPreviewView: UIViewRepresentable {
    public let session: AVCaptureSession
    public let orientation: StreamOrientation
    public let currentZoomFactor: CGFloat
    public let onTapToFocus: ((CGPoint, CGPoint) -> Void)?
    public let onPinchZoomChanged: ((CGFloat) -> Void)?

    public init(
        session: AVCaptureSession,
        orientation: StreamOrientation,
        currentZoomFactor: CGFloat = 1.0,
        onTapToFocus: ((CGPoint, CGPoint) -> Void)? = nil,
        onPinchZoomChanged: ((CGFloat) -> Void)? = nil
    ) {
        self.session = session
        self.orientation = orientation
        self.currentZoomFactor = currentZoomFactor
        self.onTapToFocus = onTapToFocus
        self.onPinchZoomChanged = onPinchZoomChanged
    }

    public func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.backgroundColor = .black
        view.previewLayer.videoGravity = .resizeAspectFill
        view.previewLayer.session = session
        view.currentZoomFactor = currentZoomFactor
        view.onTapToFocus = onTapToFocus
        view.onPinchZoomChanged = onPinchZoomChanged
        view.applyRotation(orientation.videoRotationAngle)
        return view
    }

    public func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.currentZoomFactor = currentZoomFactor
        uiView.onTapToFocus = onTapToFocus
        uiView.onPinchZoomChanged = onPinchZoomChanged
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

    public var currentZoomFactor: CGFloat = 1.0
    public var onTapToFocus: ((CGPoint, CGPoint) -> Void)?
    public var onPinchZoomChanged: ((CGFloat) -> Void)?

    private var pinchBaseZoom: CGFloat = 1.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        installGestures()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        installGestures()
    }

    public func applyRotation(_ angle: CGFloat) {
        guard let connection = previewLayer.connection else { return }
        if connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private func installGestures() {
        isUserInteractionEnabled = true

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tapGesture.numberOfTapsRequired = 1
        addGestureRecognizer(tapGesture)

        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinchGesture)
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let layerPoint = recognizer.location(in: self)
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
        onTapToFocus?(layerPoint, devicePoint)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            pinchBaseZoom = max(1.0, currentZoomFactor)
        case .changed:
            let desiredZoom = pinchBaseZoom * recognizer.scale
            onPinchZoomChanged?(desiredZoom)
        default:
            break
        }
    }
}
