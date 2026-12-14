import Foundation
import CoreMedia
import CoreVideo
import CoreImage
import VideoToolbox
import UIKit

/// Serial software decoding. Hardware decoder sessions can be invalidated on screen lock;
/// this path also avoids Metal/MLX work while the app is backgrounded.
final class BackgroundFrameDecoder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.openvision.background-video", qos: .userInitiated)
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?
    private var needsKeyframe = true
    private var epoch = 0
    private let context = CIContext(options: [.useSoftwareRenderer: true])

    func reset() {
        queue.async {
            self.epoch += 1
            if let session = self.session { VTDecompressionSessionInvalidate(session) }
            self.session = nil; self.format = nil; self.needsKeyframe = true
        }
    }

    func decode(_ sample: CMSampleBuffer, completion: @escaping @Sendable (UIImage?) -> Void) {
        queue.async {
            if let pixels = CMSampleBufferGetImageBuffer(sample) {
                completion(self.image(pixels)); return
            }
            guard let format = CMSampleBufferGetFormatDescription(sample) else { completion(nil); return }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String: Any]]
            let keyframe = (attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool) != true
            if let session = self.session, !VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: format) {
                VTDecompressionSessionInvalidate(session)
                self.session = nil; self.format = nil; self.needsKeyframe = true; self.epoch += 1
            }
            if self.session == nil {
                guard keyframe else { completion(nil); return }
                let decoder: [String: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder as String: false]
                let pixels: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                           kCVPixelBufferCGImageCompatibilityKey as String: true]
                var created: VTDecompressionSession?
                let status = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
                    decoderSpecification: decoder as CFDictionary, imageBufferAttributes: pixels as CFDictionary,
                    outputCallback: nil, decompressionSessionOut: &created)
                guard status == noErr, let created else { completion(nil); return }
                self.session = created; self.format = format; self.needsKeyframe = false
            }
            guard !self.needsKeyframe || keyframe, let session = self.session else { completion(nil); return }
            self.needsKeyframe = false
            let epoch = self.epoch
            let result = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, buffer, _, _ in
                self.queue.async {
                    guard self.epoch == epoch else { return }
                    if status != noErr {
                        VTDecompressionSessionInvalidate(session)
                        self.session = nil; self.format = nil; self.needsKeyframe = true; self.epoch += 1
                        completion(nil)
                    } else { completion(buffer.flatMap(self.image)) }
                }
            }
            if result != noErr {
                VTDecompressionSessionInvalidate(session)
                self.session = nil; self.format = nil; self.needsKeyframe = true; self.epoch += 1
                completion(nil)
            }
        }
    }

    private func image(_ pixels: CVPixelBuffer) -> UIImage? {
        let image = CIImage(cvPixelBuffer: pixels)
        guard let cg = context.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
