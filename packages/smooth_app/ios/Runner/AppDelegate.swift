import UIKit
import Flutter
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = self.registrar(forPlugin: "OwnedVision") {
      OwnedVision.register(messenger: registrar.messenger())
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

/// 9/12 2026: Apple Vision's barcode reader on the live camera's grey
/// pixels (the same reader shop scanning apps use), next to zxing-cpp.
/// Dart sends one byte per pixel, row by row; the answer is the codes read.
enum OwnedVision {
  static let queue = DispatchQueue(label: "owned.vision", qos: .userInitiated)

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "owned/vision", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "barcodes",
            let args = call.arguments as? [String: Any],
            let bytes = args["bytes"] as? FlutterStandardTypedData,
            let width = args["width"] as? Int,
            let height = args["height"] as? Int,
            width > 0, height > 0, bytes.data.count >= width * height
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      queue.async {
        let codes = read(bytes.data, width: width, height: height)
        DispatchQueue.main.async { result(codes) }
      }
    }
  }

  static func read(_ data: Data, width: Int, height: Int) -> [String] {
    var pb: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_OneComponent8, attrs, &pb)
    guard let buf = pb else { return [] }
    CVPixelBufferLockBaseAddress(buf, [])
    if let base = CVPixelBufferGetBaseAddress(buf) {
      let bpr = CVPixelBufferGetBytesPerRow(buf)
      data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
        guard let s = src.baseAddress else { return }
        for row in 0..<height {
          memcpy(base + row * bpr, s + row * width, width)
        }
      }
    }
    CVPixelBufferUnlockBaseAddress(buf, [])
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.ean13, .ean8, .upce]
    let handler = VNImageRequestHandler(cvPixelBuffer: buf, orientation: .up, options: [:])
    do {
      try handler.perform([request])
    } catch {
      return []
    }
    return (request.results ?? []).compactMap { $0.payloadStringValue }
  }
}
