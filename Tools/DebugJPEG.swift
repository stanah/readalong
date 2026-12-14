import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// If VideoToolbox rejects the first frame, pass precompressed JPEG samples
// to the QuickTime muxer. No hardware encoder or pixel buffer pool required.
final class DebugJPEG {
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  let format: CMVideoFormatDescription
  init(url: URL, width: Int, height: Int) throws {
    var desc: CMVideoFormatDescription?
    guard
      CMVideoFormatDescriptionCreate(
        allocator: nil, codecType: kCMVideoCodecType_JPEG,
        width: Int32(width), height: Int32(height), extensions: nil, formatDescriptionOut: &desc)
        == noErr,
      let desc
    else { throw Problem("JPEG形式を準備できません。") }
    format = desc
    writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: desc)
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else { throw Problem("JPEG動画を作成できません。") }
    writer.add(input)
    writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
    guard writer.startWriting() else { throw Problem("動画の保存を開始できません。") }
    writer.startSession(atSourceTime: .zero)
  }
  func write(_ pixel: CVPixelBuffer, at time: CMTime) -> Bool {
    guard CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    let data = NSMutableData()
    let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    guard let address = CVPixelBufferGetBaseAddress(pixel),
      let ctx = CGContext(
        data: address, width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel),
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmap), let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(
      dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return false }
    var size = data.length
    var block: CMBlockBuffer?
    guard
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: size,
        blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
        blockBufferOut: &block) == noErr,
      let block,
      CMBlockBufferReplaceDataBytes(
        with: data.bytes, blockBuffer: block, offsetIntoDestination: 0,
        dataLength: size) == noErr
    else { return false }
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard
      CMSampleBufferCreateReady(
        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
        sampleSizeArray: &size,
        sampleBufferOut: &sample) == noErr, let sample
    else { return false }
    return input.append(sample)
  }
}
