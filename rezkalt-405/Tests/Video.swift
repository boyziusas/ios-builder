import AVFoundation
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let step = output.lastPathComponent == "feature.mp4" ? 30 : 1
let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264,
    AVVideoHeightKey: 360,
    AVVideoWidthKey: 640
])
let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: 640,
    kCVPixelBufferHeightKey as String: 360
])
writer.add(input)
guard writer.startWriting() else { exit(1) }
writer.startSession(atSourceTime: .zero)
for frame in 0..<120 {
    let end = Date().addingTimeInterval(6)
    while !input.isReadyForMoreMediaData && Date() < end { Thread.sleep(forTimeInterval: 0.01) }
    guard input.isReadyForMoreMediaData, let pool = frames.pixelBufferPool else { exit(1) }
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
    guard let buffer else { exit(1) }
    CVPixelBufferLockBaseAddress(buffer, [])
    let start = CVPixelBufferGetBaseAddress(buffer)!
    for y in 0..<360 {
        memset(start.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)), (y + frame * 3) % 180 < 8 ? 180 : 68, 640 * 4)
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    guard frames.append(buffer, withPresentationTime: CMTime(value: Int64(frame * step), timescale: 10)) else { exit(1) }
}
writer.endSession(atSourceTime: CMTime(value: Int64(120 * step), timescale: 10))
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
guard done.wait(timeout: .now()+10) == .success, writer.status == .completed else { exit(1) }
