// The text on every photo of the test set, read with Apple Vision text
// recognition on the upright copy (as the app makes it). One JSON line per
// photo: {"file":..,"lines":[{"t":text,"h":height in pixels}]}.
import CoreImage
import Foundation
import Vision

let dir = CommandLine.arguments[1]

struct Item: Decodable { let file: String }
struct Manifest: Decodable { let items: [Item] }
let data = try! Data(contentsOf: URL(fileURLWithPath: dir + "/manifest.json"))
let items = try! JSONDecoder().decode(Manifest.self, from: data).items

for it in items {
    let url = URL(fileURLWithPath: dir + "/" + it.file)
    guard var im = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { continue }
    let r = min(1.0, max(2400 / im.extent.width, 2400 / im.extent.height))
    if r < 1 { im = im.transformed(by: CGAffineTransform(scaleX: r, y: r)) }
    let h = im.extent.height
    let w = im.extent.width
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    req.automaticallyDetectsLanguage = true
    let handler = VNImageRequestHandler(ciImage: im, orientation: .up, options: [:])
    try? handler.perform([req])
    var lines: [[String: Any]] = []
    for o in req.results ?? [] {
        if let c = o.topCandidates(1).first {
            let b = o.boundingBox
            lines.append(["t": c.string, "h": Double(b.height * h), "x": Double(b.minX * w), "y": Double((1 - b.maxY) * h), "w": Double(b.width * w)])
        }
    }
    let row: [String: Any] = ["file": it.file, "lines": lines]
    let out = try! JSONSerialization.data(withJSONObject: row)
    print(String(data: out, encoding: .utf8)!)
}
