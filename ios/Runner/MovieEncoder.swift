import AVFoundation
import CoreVideo
import Flutter
import UIKit

/// Device-side movie encoder for iOS.
///
/// The Flutter renderer sends raw RGBA frames at an exact timeline position.
/// This class writes them as H.264 with `AVAssetWriter`, then muxes the already
/// mixed dialogue WAV alongside the video in one MP4 using an
/// `AVAssetExportSession` composition.
///
/// Nothing leaves the device: the file is written to the app's cache directory
/// and the Dart layer saves it to Photos or Files.
///
/// No FFmpeg and no bundled codecs: the platform encoder is used, so there is no
/// extra binary and no GPL component on this path.
final class MovieEncoder: NSObject {
  static let shared = MovieEncoder()

  private let channelName = "yoked_in/movie_encoder"

  private var channel: FlutterMethodChannel?
  private var writer: AVAssetWriter?
  private var videoInput: AVAssetWriterInput?
  private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

  private var outputPath = ""
  private var audioPath = ""
  private var width = 0
  private var height = 0
  private var fps = 24
  private var frameCount = 0
  private var lastPresentationTime = CMTime.zero

  private var isRunning = false
  private var isCancelled = false

  func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
  }

  // MARK: - Channel

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      do {
        try start(call.arguments as? [String: Any] ?? [:])
        result(nil)
      } catch {
        result(FlutterError(code: "MOVIE_ENCODER", message: message(for: error), details: nil))
      }

    case "addFrame":
      do {
        try addFrame(call.arguments as? [String: Any] ?? [:])
        result(nil)
      } catch {
        result(FlutterError(code: "MOVIE_ENCODER", message: message(for: error), details: nil))
      }

    case "finish":
      finish(result: result)

    case "cancel":
      cancel()
      result(nil)

    case "freeBytes":
      let url = URL(fileURLWithPath: NSHomeDirectory())
      let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      result(values?.volumeAvailableCapacityForImportantUsage ?? 0)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func message(for error: Error) -> String {
    let text = (error as NSError).localizedDescription
    return text.isEmpty ? "The device video encoder failed." : text
  }

  // MARK: - Start

  private func start(_ args: [String: Any]) throws {
    cancel()

    width = args["width"] as? Int ?? 0
    height = args["height"] as? Int ?? 0
    fps = args["fps"] as? Int ?? 24
    outputPath = args["outputPath"] as? String ?? ""
    audioPath = args["audioPath"] as? String ?? ""
    let bitrateKbps = args["bitrateKbps"] as? Int ?? 4000

    guard width > 0, height > 0, width % 2 == 0, height % 2 == 0 else {
      throw NSError(
        domain: "MovieEncoder",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Invalid frame size for the video encoder."]
      )
    }

    guard !outputPath.isEmpty else {
      throw NSError(
        domain: "MovieEncoder",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "An output path is required."]
      )
    }

    let url = URL(fileURLWithPath: outputPath)
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    if FileManager.default.fileExists(atPath: outputPath) {
      try? FileManager.default.removeItem(at: url)
    }

    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

    let compression: [String: Any] = [
      AVVideoAverageBitRateKey: max(500, bitrateKbps) * 1000,
      AVVideoMaxKeyFrameIntervalKey: max(1, fps),
      AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
      // Reordering off keeps every frame's timestamp identical to the timeline
      // position it was rendered for, which is what makes subtitles line up.
      AVVideoAllowFrameReorderingKey: false
    ]

    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: compression
    ]

    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    input.mediaTimeScale = CMTimeScale(max(1, fps))

    let attributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: width,
      kCVPixelBufferHeightKey as String: height,
      kCVPixelBufferIOSurfacePropertiesKey as String: [:]
    ]

    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: attributes
    )

    guard writer.canAdd(input) else {
      throw NSError(
        domain: "MovieEncoder",
        code: 3,
        userInfo: [NSLocalizedDescriptionKey: "This device cannot encode H.264 at this size."]
      )
    }

    writer.add(input)

    guard writer.startWriting() else {
      throw writer.error ?? NSError(
        domain: "MovieEncoder",
        code: 4,
        userInfo: [NSLocalizedDescriptionKey: "The video writer could not start."]
      )
    }

    writer.startSession(atSourceTime: .zero)

    self.writer = writer
    self.videoInput = input
    self.adaptor = adaptor

    frameCount = 0
    lastPresentationTime = .zero
    isRunning = true
    isCancelled = false
  }

  // MARK: - Frames

  private func addFrame(_ args: [String: Any]) throws {
    guard isRunning, !isCancelled else { return }
    guard
      let writer = writer,
      let input = videoInput,
      let adaptor = adaptor
    else {
      throw NSError(
        domain: "MovieEncoder",
        code: 5,
        userInfo: [NSLocalizedDescriptionKey: "The encoder is not running."]
      )
    }

    guard writer.status == .writing else {
      throw writer.error ?? NSError(
        domain: "MovieEncoder",
        code: 6,
        userInfo: [NSLocalizedDescriptionKey: "The video writer stopped early."]
      )
    }

    guard let data = args["bytes"] as? FlutterStandardTypedData else {
      throw NSError(
        domain: "MovieEncoder",
        code: 7,
        userInfo: [NSLocalizedDescriptionKey: "No frame data was sent."]
      )
    }

    let timestampMs = (args["timestampMs"] as? NSNumber)?.int64Value ?? 0
    let expected = width * height * 4

    guard data.data.count == expected else {
      throw NSError(
        domain: "MovieEncoder",
        code: 8,
        userInfo: [
          NSLocalizedDescriptionKey:
            "Frame data was \(data.data.count) bytes, expected \(expected)."
        ]
      )
    }

    // The writer applies backpressure when it cannot keep up; waiting here is
    // cheaper than dropping frames and losing sync with the audio.
    var waited = 0
    while !input.isReadyForMoreMediaData && waited < 2_000 {
      usleep(5_000)
      waited += 1
    }

    guard let pool = adaptor.pixelBufferPool else {
      throw NSError(
        domain: "MovieEncoder",
        code: 9,
        userInfo: [NSLocalizedDescriptionKey: "The video writer has no pixel buffer pool."]
      )
    }

    var bufferOut: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &bufferOut)

    guard status == kCVReturnSuccess, let buffer = bufferOut else {
      throw NSError(
        domain: "MovieEncoder",
        code: 10,
        userInfo: [NSLocalizedDescriptionKey: "A frame buffer could not be allocated."]
      )
    }

    CVPixelBufferLockBaseAddress(buffer, [])

    if let base = CVPixelBufferGetBaseAddress(buffer) {
      let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
      let destination = base.assumingMemoryBound(to: UInt8.self)

      data.data.withUnsafeBytes { raw in
        guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { return }

        for y in 0..<height {
          let destinationRow = destination.advanced(by: y * bytesPerRow)
          var sourceIndex = y * width * 4

          for x in 0..<width {
            // The renderer produces RGBA; CoreVideo wants BGRA.
            destinationRow[x * 4 + 0] = source[sourceIndex + 2]
            destinationRow[x * 4 + 1] = source[sourceIndex + 1]
            destinationRow[x * 4 + 2] = source[sourceIndex + 0]
            destinationRow[x * 4 + 3] = source[sourceIndex + 3]
            sourceIndex += 4
          }
        }
      }
    }

    CVPixelBufferUnlockBaseAddress(buffer, [])

    let presentationTime = CMTime(
      value: CMTimeValue(max(0, timestampMs)),
      timescale: 1000
    )

    if presentationTime > lastPresentationTime {
      lastPresentationTime = presentationTime
    }

    guard adaptor.append(buffer, withPresentationTime: presentationTime) else {
      throw writer.error ?? NSError(
        domain: "MovieEncoder",
        code: 11,
        userInfo: [NSLocalizedDescriptionKey: "The video writer rejected a frame."]
      )
    }

    frameCount += 1
  }

  // MARK: - Finish

  private func finish(result: @escaping FlutterResult) {
    guard isRunning, let writer = writer, let input = videoInput else {
      result(
        FlutterError(
          code: "MOVIE_ENCODER",
          message: "Nothing was rendered, so there is nothing to encode.",
          details: nil
        )
      )
      return
    }

    isRunning = false
    input.markAsFinished()

    let durationMs = frameCount == 0
      ? 0
      : Int((Double(lastPresentationTime.value) / Double(lastPresentationTime.timescale) * 1000).rounded())

    if frameCount == 0 {
      writer.cancelWriting()
      studioReset(deleteFile: true)
      result(
        FlutterError(
          code: "MOVIE_ENCODER",
          message: "The encoder did not receive any frames.",
          details: nil
        )
      )
      return
    }

    writer.finishWriting { [weak self] in
      guard let self = self else { return }

      if writer.status != .completed {
        let message = writer.error?.localizedDescription
          ?? "The device video encoder could not finish the file."
        DispatchQueue.main.async {
          self.studioReset(deleteFile: true)
          result(FlutterError(code: "MOVIE_ENCODER", message: message, details: nil))
        }
        return
      }

      self.mux(withAudio: self.audioPath, hasVideoAt: self.outputPath) { outcome in
        DispatchQueue.main.async {
          switch outcome {
          case .success(let hasAudio):
            let attributes = try? FileManager.default.attributesOfItem(
              atPath: self.outputPath
            )
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            result([
              "path": self.outputPath,
              "sizeBytes": size,
              "durationMs": durationMs,
              "hasAudio": hasAudio,
              "width": self.width,
              "height": self.height,
              "container": "mp4"
            ])
          case .failure(let error):
            result(
              FlutterError(
                code: "MOVIE_ENCODER",
                message: error.localizedDescription,
                details: nil
              )
            )
          }

          self.studioReset(deleteFile: false)
        }
      }
    }
  }

  /// Adds the mixed dialogue track to the finished video.
  ///
  /// Done as a composition export rather than a second AVAssetWriter input:
  /// AVFoundation then encodes the WAV to AAC itself, and the video track is
  /// copied without being rendered twice.
  private func mux(
    withAudio audioPath: String,
    hasVideoAt videoPath: String,
    completion: @escaping (Result<Bool, Error>) -> Void
  ) {
    guard !audioPath.isEmpty, FileManager.default.fileExists(atPath: audioPath) else {
      completion(.success(false))
      return
    }

    let videoURL = URL(fileURLWithPath: videoPath)
    let audioURL = URL(fileURLWithPath: audioPath)
    let videoAsset = AVURLAsset(url: videoURL)
    let audioAsset = AVURLAsset(url: audioURL)

    guard let sourceVideoTrack = videoAsset.tracks(withMediaType: .video).first else {
      completion(.success(false))
      return
    }

    let composition = AVMutableComposition()

    do {
      let videoTrack = composition.addMutableTrack(
        withMediaType: .video,
        preferredTrackID: kCMPersistentTrackID_Invalid
      )
      try videoTrack?.insertTimeRange(
        CMTimeRange(start: .zero, duration: videoAsset.duration),
        of: sourceVideoTrack,
        at: .zero
      )
      videoTrack?.preferredTransform = sourceVideoTrack.preferredTransform
    } catch {
      completion(.success(false))
      return
    }

    var hasAudio = false

    if let sourceAudioTrack = audioAsset.tracks(withMediaType: .audio).first {
      let audioTrack = composition.addMutableTrack(
        withMediaType: .audio,
        preferredTrackID: kCMPersistentTrackID_Invalid
      )

      let audioDuration = CMTimeMinimum(audioAsset.duration, videoAsset.duration)

      do {
        try audioTrack?.insertTimeRange(
          CMTimeRange(start: .zero, duration: audioDuration),
          of: sourceAudioTrack,
          at: .zero
        )
        hasAudio = true
      } catch {
        hasAudio = false
      }
    }

    guard hasAudio else {
      completion(.success(false))
      return
    }

    let muxedURL = URL(fileURLWithPath: videoPath + ".muxed.mp4")
    try? FileManager.default.removeItem(at: muxedURL)

    guard let export = AVAssetExportSession(
      asset: composition,
      presetName: AVAssetExportPresetHighestQuality
    ) else {
      completion(.success(false))
      return
    }

    export.outputURL = muxedURL
    export.outputFileType = .mp4
    export.shouldOptimizeForNetworkUse = true

    export.exportAsynchronously {
      guard export.status == .completed else {
        try? FileManager.default.removeItem(at: muxedURL)
        completion(.success(false))
        return
      }

      do {
        try? FileManager.default.removeItem(at: videoURL)
        try FileManager.default.moveItem(at: muxedURL, to: videoURL)
        completion(.success(true))
      } catch {
        completion(.success(false))
      }
    }
  }

  // MARK: - Cancel

  private func cancel() {
    isCancelled = true
    isRunning = false

    if let writer = writer, writer.status == .writing {
      writer.cancelWriting()
    }

    studioReset(deleteFile: true)
  }

  private func studioReset(deleteFile: Bool) {
    writer = nil
    videoInput = nil
    adaptor = nil
    frameCount = 0
    lastPresentationTime = .zero

    if deleteFile, !outputPath.isEmpty {
      try? FileManager.default.removeItem(atPath: outputPath)
    }
  }
}
