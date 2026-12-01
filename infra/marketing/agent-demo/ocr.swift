// aidemo8: on-screen text of video frames (Vision, accurate, en-GB), for the demo's caption check.
// Usage: ocr <png>... -> one JSON object per line: {"file": ..., "lines": [...]}
import Foundation
import Vision
import AppKit

// Each image is read twice, as is and scaled up 2x, and the lines of both reads are kept (aidemo9): at 1x Vision often
// reads the closing quote of `"Pay €79.00".` in Airc's question as a full stop; at 2x it reads it right, but the 1x read
// is still kept for text the 2x read misses. Both reads are of the same pixels, so neither adds words that aren't there.
func read(_ cg: CGImage) -> [String] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    req.recognitionLanguages = ["en-GB"]
    try? VNImageRequestHandler(cgImage: cg).perform([req])
    return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

func scaled(_ cg: CGImage, _ f: Int) -> CGImage? {
    let w = cg.width * f, h = cg.height * f
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()
}

for path in CommandLine.arguments.dropFirst() {
    guard let img = NSImage(contentsOfFile: path), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("{\"file\": \"\(path)\", \"error\": \"unreadable\"}")
        continue
    }
    var lines = read(cg)
    if let big = scaled(cg, 2) {
        for l in read(big) where !lines.contains(l) { lines.append(l) }
    }
    let o: [String: Any] = ["file": path, "lines": lines]
    let d = try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])
    print(String(data: d, encoding: .utf8)!)
}
