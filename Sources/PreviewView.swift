import AppKit
import AVFoundation
import AVKit
import CoreMedia

final class PreviewView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    private let sampleLock = NSLock()
    private var pendingSample: CMSampleBuffer?
    private var presentationSize = CGSize.zero

    var displayedVideoRect: CGRect {
        guard presentationSize.width > 0, presentationSize.height > 0 else { return .zero }
        return AVMakeRect(aspectRatio: presentationSize, insideRect: bounds)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        layer?.addSublayer(displayLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func enqueue(_ sample: CMSampleBuffer) {
        sampleLock.lock()
        let schedule = pendingSample == nil
        pendingSample = sample
        sampleLock.unlock()
        guard schedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sampleLock.lock()
            let latest = self.pendingSample
            self.pendingSample = nil
            self.sampleLock.unlock()
            guard let latest, let format = CMSampleBufferGetFormatDescription(latest) else { return }
            let renderer = self.displayLayer.sampleBufferRenderer
            if renderer.status == .failed {
                renderer.flush(removingDisplayedImage: true, completionHandler: nil)
                return
            }
            guard renderer.isReadyForMoreMediaData else { return }
            var copy: CMSampleBuffer?
            guard CMSampleBufferCreateCopy(allocator: kCFAllocatorDefault, sampleBuffer: latest, sampleBufferOut: &copy) == noErr, let copy else { return }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(copy, createIfNecessary: true) as? [NSMutableDictionary] {
                attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
            }
            self.presentationSize = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true)
            renderer.enqueue(copy)
        }
    }

    func setMirrored(_ enabled: Bool) {
        displayLayer.setAffineTransform(enabled ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
    }

    func reset() {
        sampleLock.lock()
        pendingSample = nil
        sampleLock.unlock()
        presentationSize = .zero
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}
