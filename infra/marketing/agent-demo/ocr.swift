// aidemo8: on-screen text of video frames (Vision, accurate, en-GB), for the demo's caption check.
// Usage: ocr <png>... -> one JSON object per line: {"file": ..., "lines": [...]}
import Foundation
import Vision
import AppKit

for path in CommandLine.arguments.dropFirst() {
    guard let img = NSImage(contentsOfFile: path), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("{\"file\": \"\(path)\", \"error\": \"unreadable\"}")
        continue
    }
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    req.recognitionLanguages = ["en-GB"]
    try? VNImageRequestHandler(cgImage: cg).perform([req])
    let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    let o: [String: Any] = ["file": path, "lines": lines]
    let d = try! JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])
    print(String(data: d, encoding: .utf8)!)
}
