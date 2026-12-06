import CoreImage
import DocWalletCore
import UIKit
import Vision

/// Four corners of a page in an image, as fractions of its width and height with the origin at the top left.
struct PageQuad: Equatable {
    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomRight: CGPoint
    var bottomLeft: CGPoint

    static let whole = PageQuad(
        topLeft: CGPoint(x: 0, y: 0), topRight: CGPoint(x: 1, y: 0), bottomRight: CGPoint(x: 1, y: 1),
        bottomLeft: CGPoint(x: 0, y: 1))

    var corners: [CGPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    var isWhole: Bool { self == .whole }

    /// Share of the image inside the corners (shoelace formula).
    var area: CGFloat {
        let c = corners
        let sum = (0..<4).reduce(CGFloat(0)) { sum, i in
            let a = c[i]
            let b = c[(i + 1) % 4]
            return sum + a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2
    }

    /// Corners the review accepts: a convex shape in clockwise order, each side at least a tenth of the
    /// image, so straightening always gives a usable page (a crossed or tiny crop would fall back to the
    /// whole image).
    var isUsable: Bool {
        let c = corners
        return (0..<4).allSatisfy { i in
            let a = c[i]
            let b = c[(i + 1) % 4]
            let next = c[(i + 2) % 4]
            let side = hypot(b.x - a.x, b.y - a.y)
            // y grows downwards, so a clockwise turn has a positive cross product.
            let cross = (b.x - a.x) * (next.y - b.y) - (b.y - a.y) * (next.x - b.x)
            return side >= 0.1 && cross > 0
        }
    }

    subscript(corner: Int) -> CGPoint {
        get { corners[corner] }
        set {
            let p = CGPoint(x: min(max(newValue.x, 0), 1), y: min(max(newValue.y, 0), 1))
            switch corner {
            case 0: topLeft = p
            case 1: topRight = p
            case 2: bottomRight = p
            default: bottomLeft = p
            }
        }
    }

    /// The same corners after the image turns a quarter clockwise: a point (x, y) moves to (1 − y, x), and
    /// the corner that was bottom left is now top left.
    func turnedClockwise() -> PageQuad {
        let turn = { (p: CGPoint) in CGPoint(x: 1 - p.y, y: p.x) }
        return PageQuad(
            topLeft: turn(bottomLeft), topRight: turn(topLeft), bottomRight: turn(topRight),
            bottomLeft: turn(bottomRight))
    }

    func turned(quarterTurns: Int) -> PageQuad {
        (0..<((quarterTurns % 4) + 4) % 4).reduce(self) { quad, _ in quad.turnedClockwise() }
    }
}

/// Straightening of imported photos and PDF pages, all in memory. Camera scans are straightened by VisionKit.
enum PageCorrection {
    /// Intermediate images are not cached; nothing here touches the disk.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// The document's edges, or `nil` when none stand out (the page then stays whole).
    static func detectEdges(in image: CGImage) -> PageQuad? {
        let request = VNDetectDocumentSegmentationRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        guard let found = request.results?.first, found.confidence >= 0.5 else { return nil }
        // Vision's origin is the bottom left.
        let flip = { (p: CGPoint) in CGPoint(x: p.x, y: 1 - p.y) }
        let quad = PageQuad(
            topLeft: flip(found.topLeft), topRight: flip(found.topRight), bottomRight: flip(found.bottomRight),
            bottomLeft: flip(found.bottomLeft))
        // A "document" filling almost all of the picture is the picture itself.
        return quad.area > 0.97 || quad.area < 0.05 ? nil : quad
    }

    /// `image` turned clockwise by `quarterTurns` quarter turns.
    static func rotated(_ image: CGImage, quarterTurns: Int) -> CGImage {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let size = turns % 2 == 0 ? CGSize(width: w, height: h) : CGSize(width: h, height: w)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let result = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: CGFloat(turns) * .pi / 2)
            UIImage(cgImage: image).draw(in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        }
        return result.cgImage ?? image
    }

    /// The part of `image` inside `quad`, made rectangular. A whole-image quad returns the image as it is.
    static func straightened(_ image: CGImage, quad: PageQuad) -> CGImage {
        guard !quad.isWhole else { return image }
        let input = CIImage(cgImage: image)
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        // Core Image's origin is the bottom left, in pixels.
        let vector = { (p: CGPoint) in CIVector(x: p.x * w, y: (1 - p.y) * h) }
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return image }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(vector(quad.topLeft), forKey: "inputTopLeft")
        filter.setValue(vector(quad.topRight), forKey: "inputTopRight")
        filter.setValue(vector(quad.bottomRight), forKey: "inputBottomRight")
        filter.setValue(vector(quad.bottomLeft), forKey: "inputBottomLeft")
        guard let output = filter.outputImage, output.extent.width >= 16, output.extent.height >= 16,
            let result = context.createCGImage(output, from: output.extent)
        else { return image }
        return result
    }

    /// The final page: turned, then cut to `quad` (which is in the turned image's coordinates).
    static func corrected(_ image: CGImage, quarterTurns: Int, quad: PageQuad) -> CGImage {
        straightened(rotated(image, quarterTurns: quarterTurns), quad: quad)
    }

    /// How many quarter turns clockwise make `image` upright. Vision reads text at any angle and reports
    /// which way each line runs, so one reading usually settles it: lines are weighted by their length and the
    /// direction most text runs in wins. With hardly any text, each turn is read in full and the best kept
    /// (a valid MRZ settles that at once), unless `thorough` is false (PDF pages, nearly always upright).
    static func bestQuarterTurns(for image: CGImage, today: IsoDate, thorough: Bool = true) -> Int {
        let small = downscaled(image, to: 1400)
        let lines = recognizedLines(in: small)
        if lines.reduce(0, { $0 + $1.text.count }) >= 12 {
            var votes = [Double](repeating: 0, count: 4)
            for line in lines { votes[line.turns] += line.weight }
            return votes.indices.max { votes[$0] < votes[$1] } ?? 0
        }
        guard thorough else { return 0 }
        var best = (turns: 0, score: -1.0)
        for turns in 0..<4 {
            let score = readability(of: rotated(small, quarterTurns: turns), today: today)
            if score >= 1_000_000 { return turns }
            // Another orientation must beat the current best clearly, so ties keep the image as it came.
            if score > best.score * 1.3 + 1 { best = (turns, score) }
        }
        return best.turns
    }

    /// Each recognised line with the quarter turns that would make it run left to right, and its weight
    /// (characters × confidence).
    static func recognizedLines(in image: CGImage) -> [(text: String, turns: Int, weight: Double)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let w = Double(image.width)
        let h = Double(image.height)
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            // Vision's origin is the bottom left, y up; compare in pixels.
            let dx = Double(observation.topRight.x - observation.topLeft.x) * w
            let dy = Double(observation.topRight.y - observation.topLeft.y) * h
            return (candidate.string, turns(forLineAngle: atan2(dy, dx)),
                    Double(candidate.confidence) * Double(candidate.string.count))
        }
    }

    /// Text running at `angle` (radians, y up: up the page is π/2) is upright after this many clockwise turns.
    static func turns(forLineAngle angle: Double) -> Int {
        let quarter = Int((angle / (.pi / 2)).rounded())  // -2...2
        // Running up the page (1) needs a clockwise turn; running down (-1) three.
        return ((quarter % 4) + 4) % 4
    }

    /// Recognised characters weighted by confidence. A parsed MRZ adds a lot; a valid one wins outright.
    static func readability(of image: CGImage, today: IsoDate) -> Double {
        let lines = recognizedLines(in: image)
        var score = lines.filter { $0.turns == 0 }.reduce(0) { $0 + $1.weight }
        if let mrz = parseMrz(text: lines.map(\.text).joined(separator: "\n"), today: today) {
            score += mrz.valid ? 1_000_000 : 10_000
        }
        return score
    }

    static func downscaled(_ image: CGImage, to dimension: CGFloat) -> CGImage {
        let longest = CGFloat(max(image.width, image.height))
        guard longest > dimension else { return image }
        let scale = dimension / longest
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }.cgImage ?? image
    }
}
