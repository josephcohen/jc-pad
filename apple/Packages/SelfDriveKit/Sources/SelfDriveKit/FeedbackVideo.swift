// The recorded feedback video as it is sent. Ported from Panther. On iPhone the strokes and tap
// rings are drawn in a window of their own above the app, and ReplayKit records only the app's
// windows, so they would never reach the video: the recorder keeps each stroke and tap with its
// time and they are painted in here. A stroke draws on over the time it was drawn, holds and
// fades as it did on screen; a tap is a fading ring. The video is kept large enough to read
// (1280 px on its long side). Marks are white with a dark edge, readable on any screen.
import AVFoundation
import CoreGraphics
import Foundation
import QuartzCore

/// What was drawn and tapped during a recording: seconds from its start, window points.
struct RecordingMarks: Sendable {
    struct Line: Sendable {
        var points: [CGPoint]
        var start: Double
        var end: Double
        /// Clear was pressed before it faded.
        var clearedAt: Double?
    }

    struct Touch: Sendable {
        var point: CGPoint
        var at: Double
    }

    var lines: [Line] = []
    var touches: [Touch] = []
    /// The window's size in points; the video is the whole screen.
    var canvas: CGSize = .zero

    var isEmpty: Bool { lines.isEmpty && touches.isEmpty }
}

enum FeedbackVideo {
    static let longSide: CGFloat = 1280
    static let hold = 2.5
    static let fade = 0.8
    static let tapLife = 0.7

    /// The recording at up to 1280 px on its long side, with the marks painted in. False when it
    /// couldn't be made (the caller falls back to a plain export).
    static func export(_ input: URL, to output: URL, marks: RecordingMarks) async -> Bool {
        let asset = AVURLAsset(url: input)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return false }
            let natural = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let duration = try await asset.load(.duration)
            let box = CGRect(origin: .zero, size: natural).applying(transform)
            let upright = CGSize(width: abs(box.width), height: abs(box.height))
            guard upright.width > 0, upright.height > 0, duration.seconds > 0 else { return false }
            let scale = min(1, longSide / max(upright.width, upright.height))
            let render = CGSize(width: even(upright.width * scale), height: even(upright.height * scale))

            // The iOS 26 / macOS 26 value-type builders (the AVMutable… classes are deprecated there).
            var layerConfiguration = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
            let moved = transform.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            layerConfiguration.setTransform(moved.concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
            let instruction = AVVideoCompositionInstruction(configuration: AVVideoCompositionInstruction.Configuration(
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layerConfiguration)],
                timeRange: CMTimeRange(start: .zero, duration: duration)))
            var animationTool: AVVideoCompositionCoreAnimationTool?
            if !marks.isEmpty, marks.canvas.width > 0, marks.canvas.height > 0 {
                let (parent, video) = layers(marks, render: render, seconds: duration.seconds)
                animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)
            }
            let composition = AVVideoComposition(configuration: AVVideoComposition.Configuration(
                animationTool: animationTool, colorPrimaries: nil, colorTransferFunction: nil, colorYCbCrMatrix: nil,
                customVideoCompositorClass: nil, frameDuration: CMTime(value: 1, timescale: 30), instructions: [instruction],
                outputBufferDescription: nil, renderScale: 1, renderSize: render, sourceSampleDataTrackIDs: [],
                sourceTrackIDForFrameTiming: kCMPersistentTrackID_Invalid, spatialVideoConfigurations: []))
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return false }
            session.videoComposition = composition
            try await session.export(to: output, as: .mp4)
            return true
        } catch {
            return false
        }
    }

    /// Medium quality MP4 with no changes: the fallback when the painted export fails.
    static func compress(_ input: URL, to output: URL) async -> Bool {
        let asset = AVURLAsset(url: input)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality) else { return false }
        do {
            try await session.export(to: output, as: .mp4)
            return true
        } catch {
            return false
        }
    }

    static func seconds(of url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let time = try? await asset.load(.duration) else { return 0 }
        return time.seconds.isFinite ? time.seconds : 0
    }

    private static func even(_ value: CGFloat) -> CGFloat { max(2, (value / 2).rounded() * 2) }

    /// The video's layer, with a shape layer per stroke and tap above it.
    private static func layers(_ marks: RecordingMarks, render: CGSize, seconds: Double) -> (parent: CALayer, video: CALayer) {
        let frame = CGRect(origin: .zero, size: render)
        let parent = CALayer()
        parent.frame = frame
        parent.isGeometryFlipped = true
        let video = CALayer()
        video.frame = frame
        parent.addSublayer(video)
        let sx = render.width / marks.canvas.width, sy = render.height / marks.canvas.height
        func map(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * sx, y: p.y * sy) }
        let ink = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let edge = CGColor(red: 0, green: 0, blue: 0, alpha: 0.6)

        for line in marks.lines {
            guard let first = line.points.first else { continue }
            let path = CGMutablePath()
            path.move(to: map(first))
            for p in line.points.dropFirst() { path.addLine(to: map(p)) }
            if line.points.count == 1 {
                let c = map(first)
                path.addEllipse(in: CGRect(x: c.x - 3 * sx, y: c.y - 3 * sx, width: 6 * sx, height: 6 * sx))
            }
            let visibleUntil = min(line.end + hold, line.clearedAt ?? .infinity)
            let clearedEarly = line.clearedAt.map { $0 < line.end + hold } ?? false
            let goneAt = clearedEarly ? visibleUntil : visibleUntil + fade
            for (colour, width) in [(edge, 10 * sx), (ink, 6 * sx)] {
                let shape = CAShapeLayer()
                shape.frame = frame
                shape.path = path
                shape.fillColor = nil
                shape.strokeColor = colour
                shape.lineWidth = width
                shape.lineCap = .round
                shape.lineJoin = .round
                shape.opacity = 0
                shape.add(keyframes("opacity", [(line.start, 0), (line.start, 1), (visibleUntil, 1), (goneAt, 0)], seconds),
                          forKey: "opacity")
                shape.add(keyframes("strokeEnd", [(line.start, 0), (max(line.end, line.start + 0.05), 1)], seconds), forKey: "draw")
                parent.addSublayer(shape)
            }
        }
        for touch in marks.touches {
            let c = map(touch.point), r = 22 * sx
            for (colour, width) in [(edge, 7 * sx), (ink, 4 * sx)] {
                let ring = CAShapeLayer()
                ring.frame = frame
                ring.path = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
                ring.fillColor = nil
                ring.strokeColor = colour
                ring.lineWidth = width
                ring.opacity = 0
                ring.add(keyframes("opacity", [(touch.at, 0), (touch.at, 1), (touch.at + tapLife, 0)], seconds), forKey: "opacity")
                parent.addSublayer(ring)
            }
        }
        return (parent, video)
    }

    /// A keyframe animation over the whole video: through the points (seconds, value), holding
    /// the first value before and the last after.
    private static func keyframes(_ keyPath: String, _ points: [(Double, Double)], _ seconds: Double) -> CAKeyframeAnimation {
        var times: [NSNumber] = [0]
        var values: [NSNumber] = [NSNumber(value: points.first?.1 ?? 0)]
        var last = 0.0
        for (t, v) in points {
            let k = min(1, max(last, t / seconds))
            times.append(NSNumber(value: k))
            values.append(NSNumber(value: v))
            last = k
        }
        times.append(1)
        values.append(values.last ?? 0)
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.keyTimes = times
        animation.values = values
        animation.duration = seconds
        animation.beginTime = AVCoreAnimationBeginTimeAtZero
        animation.isRemovedOnCompletion = false
        animation.fillMode = .both
        return animation
    }
}
