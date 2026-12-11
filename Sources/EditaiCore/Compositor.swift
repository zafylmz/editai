import Foundation
import AVFoundation
import CoreImage

/// Her zaman aralığı için hangi kaynak izlerin çözüleceğini bildiren talimat; çizim GraphBox üzerinden yapılır.
final class EditaiInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    let box: GraphBox
    init(timeRange: CMTimeRange, tracks: [CMPersistentTrackID], box: GraphBox) {
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = tracks.isEmpty ? nil : tracks.map { NSNumber(value: $0) }
        self.box = box
    }
}

/// 8-bit BGRA çıktı veren Metal tabanlı bileştirici (önizleme ve 8-bit dışa aktarma).
public class EditaiCompositor: NSObject, AVVideoCompositing {
    class var outputPixelFormat: OSType { kCVPixelFormatType_32BGRA }
    private let queue = DispatchQueue(label: "editai.compositor", qos: .userInitiated, attributes: .concurrent)
    private let cancelLock = NSLock()
    private var generation = 0

    public var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), NSNumber(value: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange),
                                                       NSNumber(value: kCVPixelFormatType_32BGRA), NSNumber(value: kCVPixelFormatType_64RGBAHalf)],
         kCVPixelBufferMetalCompatibilityKey as String: true,
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()]
    }
    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: Self.outputPixelFormat),
         kCVPixelBufferMetalCompatibilityKey as String: true,
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()]
    }
    public var supportsWideColorSourceFrames: Bool { true }
    public var supportsHDRSourceFrames: Bool { true }

    public func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    public func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        cancelLock.lock(); let gen = generation; cancelLock.unlock()
        queue.async { [self] in
            autoreleasepool {
                cancelLock.lock(); let cancelled = gen != generation; cancelLock.unlock()
                if cancelled { request.finishCancelledRequest(); return }
                guard let ins = request.videoCompositionInstruction as? EditaiInstruction, let dst = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(domain: "Editai", code: -1, userInfo: [NSLocalizedDescriptionKey: "Kare oluşturulamadı"])); return
                }
                let img = FrameRenderer.compose(ins.box.graph, time: request.compositionTime.seconds) { request.sourceFrame(byTrackID: $0) }
                FrameRenderer.render(img, to: dst, hdr: ins.box.graph.hdr)
                request.finish(withComposedVideoFrame: dst)
            }
        }
    }

    public func cancelAllPendingVideoCompositionRequests() {
        cancelLock.lock(); generation += 1; cancelLock.unlock()
    }
}

/// 16-bit yarı-kayan noktalı çıktı: 10-bit HEVC ve ProRes dışa aktarımında bantlaşmayı önler.
public final class EditaiDeepCompositor: EditaiCompositor {
    override class var outputPixelFormat: OSType { kCVPixelFormatType_64RGBAHalf }
}
