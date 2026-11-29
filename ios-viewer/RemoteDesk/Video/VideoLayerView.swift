import AVFoundation
import SwiftUI
import UIKit

/// Puts the renderer's display layer on screen.
struct VideoLayerView: UIViewRepresentable {
    let renderer: VideoRenderer

    func makeUIView(context: Context) -> DisplayView {
        let view = DisplayView()
        view.attach(renderer.layer)
        return view
    }

    func updateUIView(_ view: DisplayView, context: Context) {
        view.attach(renderer.layer)
    }
}

final class DisplayView: UIView {
    private weak var videoLayer: CALayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func attach(_ layer: CALayer) {
        guard videoLayer !== layer || layer.superlayer !== self.layer else { return }
        layer.removeFromSuperlayer()
        self.layer.addSublayer(layer)
        videoLayer = layer
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer?.frame = bounds
        CATransaction.commit()
    }
}
