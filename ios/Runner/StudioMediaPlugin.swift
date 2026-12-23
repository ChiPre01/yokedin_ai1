import AVFoundation
import CoreGraphics
import Flutter
import UIKit

/// Device-side media access for Yoked In Studio.
///
/// AVFoundation reads the local file the user picked: duration and track
/// information, single frames through AVAssetImageGenerator, and the audio
/// track as 16-bit PCM WAV through AVAssetReader. Nothing is uploaded and no
/// third-party codec is linked; AVFoundation ships with iOS.
class StudioMediaPlugin: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "studio-media", qos: .userInitiated)

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "yoked_in/studio_media",
      binaryMessenger: registrar.messenger()
    )
    let instance = StudioMediaPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any] ?? [:]

    queue.async {
      do {
        let value: Any?
        switch call.method {
        case "probe":
          value = try self.probe(arguments)
        case "frame":
          value = try self.frame(arguments)
        case "pcm":
          value = try self.pcm(arguments)
        default:
          DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          return
        }
        DispatchQueue.main.async { result(value) }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "STUDIO_MEDIA",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
      }
    }
  }

  // MARK: - Probe

  private func probe(_ arguments: [String: Any]) throws -> [String: Any] {
    let path = arguments["path"] as? String ?? ""
    let kind = arguments["kind"] as? String ?? "video"
    guard !path.isEmpty else { throw StudioMediaError.message("No file path was given.") }
    guard FileManager.default.fileExists(atPath: path) else {
      throw StudioMediaError.message("That file is no longer on this device.")
    }

    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let durationMs = Int((CMTimeGetSeconds(asset.duration) * 1000).rounded())

    var width = 0
    var height = 0
    if let track = asset.tracks(withMediaType: .video).first {
      let size = track.naturalSize.applying(track.preferredTransform)
      width = Int(abs(size.width).rounded())
      height = Int(abs(size.height).rounded())
    }

    let hasAudio = kind == "audio" || !asset.tracks(withMediaType: .audio).isEmpty

    return [
      "durationMs": max(0, durationMs),
      "width": width,
      "height": height,
      "hasAudio": hasAudio,
    ]
  }

  // MARK: - One frame

  private func frame(_ arguments: [String: Any]) throws -> [String: Any] {
    let path = arguments["path"] as? String ?? ""
    let timeMs = (arguments["timeMs"] as? NSNumber)?.intValue ?? 0
    let targetWidth = (arguments["width"] as? NSNumber)?.intValue ?? 0
    let targetHeight = (arguments["height"] as? NSNumber)?.intValue ?? 0

    guard !path.isEmpty else { throw StudioMediaError.message("No file path was given.") }
    guard targetWidth > 0, targetHeight > 0 else {
      throw StudioMediaError.message("Invalid frame size.")
    }

    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: targetWidth, height: targetHeight)
    generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
    generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)

    let requested = CMTime(value: CMTimeValue(max(0, timeMs)), timescale: 1000)
    let image = try generator.copyCGImage(at: requested, actualTime: nil)

    let bytesPerRow = targetWidth * 4
    var data = Data(count: bytesPerRow * targetHeight)

    let drawn: Bool = data.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress,
            let context = CGContext(
              data: base,
              width: targetWidth,
              height: targetHeight,
              bitsPerComponent: 8,
              bytesPerRow: bytesPerRow,
              space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
      else { return false }

      context.clear(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
      context.interpolationQuality = .high

      let imageWidth = CGFloat(image.width)
      let imageHeight = CGFloat(image.height)
      let scale = min(
        CGFloat(targetWidth) / imageWidth,
        CGFloat(targetHeight) / imageHeight
      )
      let drawWidth = imageWidth * scale
      let drawHeight = imageHeight * scale
      let rect = CGRect(
        x: (CGFloat(targetWidth) - drawWidth) / 2,
        y: (CGFloat(targetHeight) - drawHeight) / 2,
        width: drawWidth,
        height: drawHeight
      )

      context.draw(image, in: rect)
      return true
    }

    guard drawn else {
      throw StudioMediaError.message("The frame could not be drawn.")
    }

    return [
      "bytes": FlutterStandardTypedData(bytes: data),
      "width": targetWidth,
      "height": targetHeight,
    ]
  }

  // MARK: - Audio track to PCM WAV

  private func pcm(_ arguments: [String: Any]) throws -> String {
    let path = arguments["path"] as? String ?? ""
    guard !path.isEmpty else { throw StudioMediaError.message("No file path was given.") }

    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    guard let track = asset.tracks(withMediaType: .audio).first else {
      throw StudioMediaError.message("This file has no audio track.")
    }

    let reader = try AVAssetReader(asset: asset)
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
      AVSampleRateKey: 44100,
      AVNumberOfChannelsKey: 2,
    ]

    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
      throw StudioMediaError.message("The audio track cannot be read.")
    }
    reader.add(output)

    guard reader.startReading() else {
      throw StudioMediaError.message(reader.error?.localizedDescription ?? "Audio reading failed.")
    }

    var pcm = Data()
    while reader.status == .reading {
      if let sample = output.copyNextSampleBuffer() {
        if let block = CMSampleBufferGetDataBuffer(sample) {
          var length = 0
          var pointer: UnsafeMutablePointer<Int8>?
          CMBlockBufferGetDataPointer(
            block,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &length,
            dataPointerOut: &pointer
          )
          if let pointer = pointer, length > 0 {
            pcm.append(UnsafeBufferPointer(start: pointer, count: length))
          }
        }
      } else {
        break
      }
    }

    if reader.status == .failed {
      throw StudioMediaError.message(reader.error?.localizedDescription ?? "Audio reading failed.")
    }
    guard !pcm.isEmpty else {
      throw StudioMediaError.message("The audio track decoded to silence.")
    }

    let fileName = "studio_pcm_\(Int(Date().timeIntervalSince1970 * 1000)).wav"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

    var wav = Data()
    wav.append(Self.ascii("RIFF"))
    wav.append(Self.uint32(UInt32(36 + pcm.count)))
    wav.append(Self.ascii("WAVE"))
    wav.append(Self.ascii("fmt "))
    wav.append(Self.uint32(16))
    wav.append(Self.uint16(1)) // PCM
    wav.append(Self.uint16(2)) // stereo
    wav.append(Self.uint32(44100))
    wav.append(Self.uint32(44100 * 2 * 2))
    wav.append(Self.uint16(4))
    wav.append(Self.uint16(16))
    wav.append(Self.ascii("data"))
    wav.append(Self.uint32(UInt32(pcm.count)))
    wav.append(pcm)

    try wav.write(to: url, options: .atomic)
    return url.path
  }

  // MARK: - Helpers

  private static func ascii(_ value: String) -> Data {
    Data(value.utf8)
  }

  private static func uint16(_ value: UInt16) -> Data {
    var little = value.littleEndian
    return Data(bytes: &little, count: MemoryLayout<UInt16>.size)
  }

  private static func uint32(_ value: UInt32) -> Data {
    var little = value.littleEndian
    return Data(bytes: &little, count: MemoryLayout<UInt32>.size)
  }
}

private enum StudioMediaError: LocalizedError {
  case message(String)

  var errorDescription: String? {
    switch self {
    case .message(let text): return text
    }
  }
}
