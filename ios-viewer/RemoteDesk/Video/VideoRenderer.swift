import AVFoundation
import CoreMedia
import Foundation

/// Turns H.264 access units (Annex B, from the host) into frames on an AVSampleBufferDisplayLayer.
/// The layer does the hardware decoding; frames are shown as soon as they arrive.
final class VideoRenderer {
    let layer = AVSampleBufferDisplayLayer()

    /// Called (main queue) when the picture size changes.
    var onSizeChange: ((CGSize) -> Void)?
    /// Called (main queue) when the decoder needs a fresh keyframe (e.g. after an error).
    var onNeedKeyframe: (() -> Void)?

    private var format: CMVideoFormatDescription?
    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var waitingForKey = true

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColorBlack
    }

    /// Clear everything; the next frame shown will be a keyframe.
    func reset() {
        layer.flushAndRemoveImage()
        waitingForKey = true
        // Forget the old stream's parameters so the size is reported again for the new one.
        sps = nil
        pps = nil
        format = nil
    }

    func enqueue(_ accessUnit: Data, isKey: Bool) {
        if layer.status == .failed {
            layer.flush()
            waitingForKey = true
            onNeedKeyframe?()
        }

        let bytes = [UInt8](accessUnit)
        var avcc = [UInt8]()
        avcc.reserveCapacity(bytes.count + 16)
        var hasIDR = false
        var newSPS: [UInt8]?
        var newPPS: [UInt8]?

        for nal in Self.splitNALs(bytes) {
            guard let first = nal.first else { continue }
            switch first & 0x1F {
            case 7: newSPS = nal
            case 8: newPPS = nal
            case 9: continue // access unit delimiter
            case 5:
                hasIDR = true
                Self.appendLengthPrefixed(nal, to: &avcc)
            default:
                Self.appendLengthPrefixed(nal, to: &avcc)
            }
        }

        if let s = newSPS, let p = newPPS, s != sps || p != pps {
            sps = s
            pps = p
            format = Self.makeFormat(sps: s, pps: p)
            if let format {
                let dims = CMVideoFormatDescriptionGetDimensions(format)
                onSizeChange?(CGSize(width: Int(dims.width), height: Int(dims.height)))
            }
        }

        guard let format, !avcc.isEmpty else { return }
        if waitingForKey {
            guard hasIDR else { return }
            waitingForKey = false
        }

        guard let sample = Self.makeSample(avcc, format: format) else { return }
        layer.enqueue(sample)
    }

    // MARK: - H.264 helpers

    /// Splits an Annex B byte stream into NAL units (start codes removed).
    static func splitNALs(_ b: [UInt8]) -> [[UInt8]] {
        var nals: [[UInt8]] = []
        var i = 0
        var start = -1
        let n = b.count
        while i + 2 < n {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    if end > start, b[end - 1] == 0 { end -= 1 } // 4-byte start code
                    if end > start { nals.append(Array(b[start..<end])) }
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start >= 0, start < n { nals.append(Array(b[start..<n])) }
        return nals
    }

    private static func appendLengthPrefixed(_ nal: [UInt8], to out: inout [UInt8]) {
        let len = UInt32(nal.count)
        out.append(UInt8((len >> 24) & 0xFF))
        out.append(UInt8((len >> 16) & 0xFF))
        out.append(UInt8((len >> 8) & 0xFF))
        out.append(UInt8(len & 0xFF))
        out.append(contentsOf: nal)
    }

    private static func makeFormat(sps: [UInt8], pps: [UInt8]) -> CMVideoFormatDescription? {
        var format: CMFormatDescription?
        let status: OSStatus = sps.withUnsafeBufferPointer { spsPtr in
            pps.withUnsafeBufferPointer { ppsPtr in
                let pointers: [UnsafePointer<UInt8>] = [spsPtr.baseAddress!, ppsPtr.baseAddress!]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &format)
            }
        }
        return status == noErr ? format : nil
    }

    private static func makeSample(_ avcc: [UInt8], format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }

        let copied = avcc.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr, let sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

private let UIColorBlack: CGColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
