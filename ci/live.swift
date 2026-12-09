// 9/12: Apple Vision on live-camera-like frames: each photo made grey,
// scaled so its long side is 4032 (a 12 MP camera frame), then read as a
// one-byte-per-pixel CVPixelBuffer the way the app's live reader does:
// whole frame 2 and 3 times smaller, and the middle 75 % at full size.
// Prints one JSON line per photo.
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Vision

let dir = CommandLine.arguments[1]

func grey(_ url: URL, long: Int) -> (Data, Int, Int)? {
    let opts = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let src = CGImageSourceCreateWithURL(url as CFURL, opts) else { return nil }
    let thumbOpts = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 100000,
    ] as CFDictionary
    guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts) else { return nil }
    let f = Double(long) / Double(max(img.width, img.height))
    let w = Int((Double(img.width) * f).rounded()), h = Int((Double(img.height) * f).rounded())
    var data = Data(count: w * h)
    data.withUnsafeMutableBytes { p in
        let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (data, w, h)
}

func box(_ d: Data, _ w: Int, _ h: Int, _ k: Int) -> (Data, Int, Int) {
    let w2 = w / k, h2 = h / k
    var out = Data(count: w2 * h2)
    d.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            for y in 0..<h2 { for x in 0..<w2 {
                var sum = 0
                for dy in 0..<k { let row = (y * k + dy) * w + x * k
                    for dx in 0..<k { sum += Int(s[row + dx]) } }
                o[y * w2 + x] = UInt8(sum / (k * k))
            } }
        }
    }
    return (out, w2, h2)
}

func crop75(_ d: Data, _ w: Int, _ h: Int) -> (Data, Int, Int) {
    let cw = Int((Double(w) * 0.75).rounded()), ch = Int((Double(h) * 0.75).rounded())
    let x0 = (w - cw) / 2, y0 = (h - ch) / 2
    var out = Data(count: cw * ch)
    d.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
        out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            for r in 0..<ch { for x in 0..<cw { o[r * cw + x] = s[(y0 + r) * w + x0 + x] } }
        }
    }
    return (out, cw, ch)
}

/// The same as the app: grey bytes -> OneComponent8 pixel buffer -> Vision.
func vision(_ d: Data, _ w: Int, _ h: Int) -> [String] {
    var pb: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_OneComponent8, nil, &pb)
    guard let buf = pb else { return [] }
    CVPixelBufferLockBaseAddress(buf, [])
    let base = CVPixelBufferGetBaseAddress(buf)!.assumingMemoryBound(to: UInt8.self)
    let bpr = CVPixelBufferGetBytesPerRow(buf)
    d.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
        for r in 0..<h { memcpy(base + r * bpr, s.baseAddress! + r * w, w) }
    }
    CVPixelBufferUnlockBaseAddress(buf, [])
    let req = VNDetectBarcodesRequest()
    req.symbologies = [.ean13, .ean8, .upce]
    let handler = VNImageRequestHandler(cvPixelBuffer: buf, orientation: .up, options: [:])
    do { try handler.perform([req]) } catch { return [] }
    return (req.results ?? []).compactMap { $0.payloadStringValue }
}

struct Item: Decodable { let file: String; let code: String; let kind: String }
struct Manifest: Decodable { let items: [Item] }
let items = try! JSONDecoder().decode(Manifest.self, from: Data(contentsOf: URL(fileURLWithPath: dir + "/manifest.json"))).items
for it in items where it.kind != "front" {
    guard let (d, w, h) = grey(URL(fileURLWithPath: dir + "/" + it.file), long: 4032) else { continue }
    var res: [String: [String]] = [:]
    var ms: [String: Int] = [:]
    for (name, f) in [("vbox2", { box(d, w, h, 2) }), ("vbox3", { box(d, w, h, 3) }), ("vcrop75", { crop75(d, w, h) })] as [(String, () -> (Data, Int, Int))] {
        let (dd, ww, hh) = f()
        let t = Date()
        res[name] = vision(dd, ww, hh)
        ms[name] = Int(Date().timeIntervalSince(t) * 1000)
    }
    let line = try! JSONSerialization.data(withJSONObject: ["file": it.file, "code": it.code, "res": res, "ms": ms])
    print(String(data: line, encoding: .utf8)!)
}
