@preconcurrency import AVFoundation
import CoreImage
import CoreMedia
import ObjectiveC
import QuartzCore

/// Plays a video in a gapless loop on an AVSampleBufferDisplayLayer.
///
/// AVPlayerLayer draws nothing inside a remote CAContext, and a display layer
/// added after the context is hosted never shows up, so each surface keeps one
/// layer for its whole life and switches videos inside it (Phosphene, MIT).
///
/// Each pass over the file uses a fresh AVAssetReader whose timestamps are
/// shifted by the loop length, so the timeline only grows and the layer needs
/// no flush between passes. Compressed samples go straight to the layer, which
/// decodes them in hardware.
final class LoopingVideo: @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    private let renderer: AVSampleBufferVideoRenderer
    private let timebase: CMTimebase
    private let queue = DispatchQueue(label: "local.scenka.wallpaper.video", qos: .userInitiated)

    /// Called on the video queue once the video's display size is known.
    var onSize: ((CGSize) -> Void)?

    // Touched only on `queue`.
    private var generation = 0
    private var asset: AVURLAsset?
    private var track: AVAssetTrack?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var start = CMTime.zero
    private var loopLength = CMTime.zero
    private var offset = CMTime.zero
    private var clockStarted = false
    private var wantsPlay = true
    private var temporal = TemporalFilter()
    private var name = ""

    init() {
        layer.videoGravity = .resize
        layer.isOpaque = true
        Self.disallowCompositingBeforeFirstFrame(layer)
        renderer = layer.sampleBufferRenderer
        var created: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &created)
        timebase = created!
        CMTimebaseSetTime(timebase, time: .zero)
        CMTimebaseSetRate(timebase, rate: 0)
        layer.controlTimebase = timebase
    }

    /// Shows `still` at once, then plays `url` from the start over it.
    func load(url: URL?, still: CGImage?) {
        queue.async { [self] in
            generation += 1
            let current = generation
            resetPipeline()
            if let still, let sample = StillFrames.sample(from: still) {
                renderer.enqueue(sample)
            }
            CATransaction.flush()
            guard let url else { return }
            name = url.lastPathComponent
            let asset = AVURLAsset(url: url)
            Task { [weak self] in
                do {
                    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                        extLog("Wideo bez obrazu: \(url.lastPathComponent)")
                        return
                    }
                    let (size, transform, range, fps) = try await track.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate)
                    let shown = size.applying(transform)
                    let box = SendableBox(value: track)
                    self?.queue.async {
                        self?.begin(current, asset: asset, track: box.value,
                                    size: CGSize(width: abs(shown.width), height: abs(shown.height)),
                                    range: range, fps: Double(fps))
                    }
                } catch {
                    extLog("Wideo \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }

    private func resetPipeline() {
        renderer.stopRequestingMediaData()
        reader?.cancelReading()
        reader = nil
        output = nil
        asset = nil
        track = nil
        renderer.flush()
        CMTimebaseSetRate(timebase, rate: 0)
        CMTimebaseSetTime(timebase, time: .zero)
        clockStarted = false
        offset = .zero
        start = .zero
        loopLength = .zero
    }

    private func begin(_ current: Int, asset: AVURLAsset, track: AVAssetTrack, size: CGSize, range: CMTimeRange, fps: Double) {
        guard current == generation else { return }
        self.asset = asset
        self.track = track
        start = range.start.isNumeric ? range.start : .zero
        loopLength = range.duration
        temporal = TemporalFilter(fps: fps)
        onSize?(size)
        guard loopLength.isNumeric, loopLength.seconds > 0.2, openReader() else { return }
        CMTimebaseSetTime(timebase, time: start)
        extLog("Wideo: \(name) \(Int(size.width))×\(Int(size.height)) \(Int(fps.rounded())) kl./s, pętla \(String(format: "%.1f", loopLength.seconds)) s")
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed(current) }
    }

    private func openReader() -> Bool {
        guard let asset, let track else { return false }
        do {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return false }
            reader.add(output)
            guard reader.startReading() else {
                extLog("Wideo: czytnik nie ruszył: \(reader.error?.localizedDescription ?? "?")")
                return false
            }
            self.reader = reader
            self.output = output
            return true
        } catch {
            extLog("Wideo: \(error.localizedDescription)")
            return false
        }
    }

    private func feed(_ current: Int) {
        guard current == generation else { return }
        while renderer.isReadyForMoreMediaData {
            guard let output, let sample = output.copyNextSampleBuffer() else {
                if reader?.status == .failed {
                    extLog("Wideo: błąd odczytu: \(reader?.error?.localizedDescription ?? "?")")
                    renderer.stopRequestingMediaData()
                    return
                }
                // End of a pass: the next one continues the same timeline.
                offset = offset + loopLength
                guard openReader() else {
                    renderer.stopRequestingMediaData()
                    return
                }
                continue
            }
            guard CMSampleBufferGetNumSamples(sample) > 0, !temporal.skip(sample) else { continue }
            renderer.enqueue(offset == .zero ? sample : (Self.shifted(sample, by: offset) ?? sample))
        }
        // The queue is full: start the clock now, so the first frames are not late.
        if !clockStarted {
            clockStarted = true
            if wantsPlay { CMTimebaseSetRate(timebase, rate: 1) }
            if let note = temporal.note { extLog("Wideo: \(note)") }
        }
    }

    private static func shifted(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sample }
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in 0..<count {
            if timing[i].presentationTimeStamp.isValid { timing[i].presentationTimeStamp = timing[i].presentationTimeStamp + offset }
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp + offset }
        }
        var result: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                              sampleTimingEntryCount: count, sampleTimingArray: &timing,
                                              sampleBufferOut: &result)
        return result
    }

    func setPlaying(_ play: Bool) {
        queue.async { [self] in
            guard play != wantsPlay else { return }
            wantsPlay = play
            if clockStarted { CMTimebaseSetRate(timebase, rate: play ? 1 : 0) }
            extLog("Wideo \(name): \(play ? "gra" : "pauza")")
        }
    }

    /// The frame on screen now (for snapshots), or nil.
    func currentFrame(_ completion: @escaping @Sendable (CGImage?) -> Void) {
        queue.async { [self] in
            guard let asset, loopLength.isNumeric, loopLength.seconds > 0 else {
                completion(nil)
                return
            }
            let elapsed = max(0, CMTimebaseGetTime(timebase).seconds - start.seconds)
            let local = start.seconds + elapsed.truncatingRemainder(dividingBy: loopLength.seconds)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 3840, height: 3840)
            let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            generator.generateCGImageAsynchronously(for: CMTime(seconds: local, preferredTimescale: 600)) { image, _, _ in
                completion(image)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            generation += 1
            resetPipeline()
        }
    }

    /// Apple's own wallpapers set this private flag on every display layer, so
    /// the layer stays transparent (not black) until its first frame.
    static func disallowCompositingBeforeFirstFrame(_ layer: CALayer) {
        let selector = NSSelectorFromString("_setDisallowsVideoLayerDisplayCompositing:")
        guard layer.responds(to: selector),
              let implementation = class_getMethodImplementation(type(of: layer), selector) else { return }
        typealias SetBool = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        unsafeBitCast(implementation, to: SetBool.self)(layer, selector, ObjCBool(true))
    }
}

/// Skips the top HEVC temporal sub-layers of high-frame-rate files, so a
/// 240 fps aerial is decoded at about 60 fps. In HEVC a picture only refers to
/// pictures of its own or a lower temporal layer, so dropping every picture
/// above a cut-off leaves a stream that still decodes.
struct TemporalFilter {
    private var levelsToDrop = 0
    private var highest = -1
    private var seen = 0
    private var cutoff: Int?
    private var lengthSize = 4
    private(set) var note: String?

    init(fps: Double = 0) {
        var rate = fps
        while rate > 75 {
            rate /= 2
            levelsToDrop += 1
        }
    }

    mutating func skip(_ sample: CMSampleBuffer) -> Bool {
        guard levelsToDrop > 0 else { return false }
        if seen == 0 {
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC else {
                levelsToDrop = 0
                return false
            }
            var headerLength: Int32 = 4
            CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: nil,
                                                               nalUnitHeaderLengthOut: &headerLength)
            lengthSize = Int(headerLength)
        }
        guard let id = temporalID(sample) else { return false }
        if let cutoff { return id > cutoff }
        highest = max(highest, id)
        seen += 1
        if seen >= 48 {
            if highest > 0 {
                let value = max(0, highest - levelsToDrop)
                cutoff = value
                note = "pomijam warstwy czasowe HEVC powyżej \(value) (najwyższa \(highest))"
            } else {
                levelsToDrop = 0
                note = "plik bez warstw czasowych HEVC, dekoduję wszystkie klatki"
            }
        }
        return false
    }

    /// TemporalId from the first VCL NAL unit header of the sample.
    private func temporalID(_ sample: CMSampleBuffer) -> Int? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let total = CMBlockBufferGetDataLength(block)
        var position = 0
        for _ in 0..<16 {
            guard position + lengthSize + 2 <= total else { return nil }
            var bytes = [UInt8](repeating: 0, count: lengthSize + 2)
            guard CMBlockBufferCopyDataBytes(block, atOffset: position, dataLength: bytes.count, destination: &bytes) == kCMBlockBufferNoErr else { return nil }
            var length = 0
            for i in 0..<lengthSize { length = (length << 8) | Int(bytes[i]) }
            let type = Int(bytes[lengthSize] >> 1) & 0x3F
            let temporalPlusOne = Int(bytes[lengthSize + 1] & 0x07)
            if type < 32 { return temporalPlusOne > 0 ? temporalPlusOne - 1 : nil }
            position += lengthSize + length
        }
        return nil
    }
}

/// Still pictures as sample buffers: a display layer in a remote context
/// shows these, while plain CALayer contents stay black there.
enum StillFrames {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func sample(from image: CGImage, blurred: Bool = false) -> CMSampleBuffer? {
        var width = image.width, height = image.height
        if blurred {
            // A small blurred copy is enough for the background.
            let scale = min(1, 640 / Double(max(width, 1)))
            width = max(1, Int(Double(width) * scale))
            height = max(1, Int(Double(height) * scale))
        }
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &created) == kCVReturnSuccess,
              let buffer = created, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)

        if blurred {
            let input = CIImage(cgImage: image)
            let scale = Double(width) / Double(image.width)
            let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let soft = small.clampedToExtent().applyingGaussianBlur(sigma: 18)
                .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: -0.06])
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            context.render(soft, to: buffer, bounds: soft.extent, colorSpace: space)
        } else {
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            guard let bitmap = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                         bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                           formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // Shown the moment it is enqueued, whatever the clock says.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
