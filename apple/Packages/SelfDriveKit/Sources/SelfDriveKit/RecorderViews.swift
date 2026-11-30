// The recording controls, the drawing layer and the review sheet for recorded feedback
// (SelfDriveRecorder). Ported from Panther, in monochrome. The controls are a capsule at the top:
// a recording mark and the time, Draw, Clear and Stop, each at least 44 pt. Drag the capsule to
// move it out of the way; it stays on screen. Strokes fade a few seconds after the finger lifts,
// and every tap that goes through to the app leaves a brief ring, so the video shows what was
// pointed at.
import AVKit
import SwiftUI

private let tapSize: CGFloat = 44

struct RecorderOverlay: View {
    let recorder: SelfDriveRecorder
    /// Where the controls were moved to, from the top centre.
    @State private var moved: CGSize = .zero
    @GestureState private var dragging: CGSize = .zero
    @State private var area: CGSize = .zero

    var body: some View {
        let quiet = recorder.strokes.isEmpty && recorder.taps.isEmpty
        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: quiet)) { context in
                Canvas { gc, _ in
                    Self.draw(strokes: recorder.strokes, taps: recorder.taps, now: context.date, in: &gc)
                }
            }
            .allowsHitTesting(false)
            if recorder.drawing {
                Color.white.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { recorder.draw(to: $0.location) }
                        .onEnded { _ in recorder.endStroke() })
            }
        }
        .ignoresSafeArea()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { area = $0 }
        .overlay(alignment: .top) {
            RecorderControls(recorder: recorder)
                // Inside the offset, so the frame the window lets touches through moves too.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { recorder.controlFrame = $0 }
                .offset(x: moved.width + dragging.width, y: moved.height + dragging.height)
                .gesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
                    .updating($dragging) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        moved = clamped(CGSize(width: moved.width + value.translation.width,
                                               height: moved.height + value.translation.height))
                    })
                .padding(.top, 4)
        }
    }

    /// Keeps the controls on screen: at most half the width away from the centre, and between
    /// the top and about 90 pt from the bottom.
    private func clamped(_ offset: CGSize) -> CGSize {
        guard area.width > 0, area.height > 0 else { return offset }
        let side = max(0, area.width / 2 - 80)
        return CGSize(width: min(side, max(-side, offset.width)), height: min(max(0, area.height - 90), max(0, offset.height)))
    }

    static func draw(strokes: [SelfDriveRecorder.Stroke], taps: [SelfDriveRecorder.Tap], now: Date, in gc: inout GraphicsContext) {
        for stroke in strokes {
            var alpha = 1.0
            if let ended = stroke.ended {
                let age = now.timeIntervalSince(ended) - SelfDriveRecorder.strokeHold
                alpha = age <= 0 ? 1 : max(0, 1 - age / SelfDriveRecorder.strokeFade)
            }
            guard alpha > 0, let first = stroke.points.first else { continue }
            var path = Path()
            path.move(to: first)
            for p in stroke.points.dropFirst() { path.addLine(to: p) }
            if stroke.points.count == 1 { path.addEllipse(in: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6)) }
            gc.stroke(path, with: .color(.black.opacity(0.6 * alpha)), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
            gc.stroke(path, with: .color(.white.opacity(alpha)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        }
        for tap in taps {
            let t = now.timeIntervalSince(tap.at) / SelfDriveRecorder.tapLife
            guard t >= 0, t < 1 else { continue }
            let r = 14 + 26 * t
            let ring = Path(ellipseIn: CGRect(x: tap.point.x - r, y: tap.point.y - r, width: r * 2, height: r * 2))
            gc.stroke(ring, with: .color(.black.opacity(0.6 * (1 - t))), lineWidth: 7)
            gc.stroke(ring, with: .color(.white.opacity(1 - t)), lineWidth: 4)
        }
    }
}

private struct RecorderControls: View {
    let recorder: SelfDriveRecorder

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "record.circle")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
                if let start = recorder.startedAt {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 44)
                } else {
                    Text("\u{2026}").font(.subheadline.weight(.semibold))
                }
            }
            .padding(.leading, 12)
            Button { recorder.drawing.toggle() } label: {
                Image(systemName: recorder.drawing ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                    .font(.title2)
                    .frame(width: tapSize, height: tapSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(recorder.drawing ? "Stop Drawing" : "Draw")
            if !recorder.strokes.isEmpty {
                Button { recorder.clear() } label: {
                    Image(systemName: "eraser")
                        .font(.title3)
                        .frame(width: tapSize, height: tapSize)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear Drawing")
            }
            Button { recorder.stop() } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.title)
                    .frame(width: tapSize, height: tapSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Stop Recording")
            .disabled(recorder.phase != .recording)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
    }
}

/// After stopping: the video, what was said (editable), Send or Discard.
struct RecordedFeedbackSheet: View {
    let recorder: SelfDriveRecorder
    @State private var player: AVPlayer?

    var body: some View {
        @Bindable var bound = recorder
        NavigationStack {
            Form {
                if let player {
                    Section {
                        VideoPlayer(player: player)
                            .frame(height: 320)
                            .listRowInsets(EdgeInsets())
                    } footer: {
                        Text("A \(Self.duration(recorder.duration)) recording. It shows whatever was on screen, including your notes. It is stored privately and only used to work on your feedback.")
                    }
                }
                Section {
                    TextField("What you said", text: $bound.transcript, axis: .vertical)
                        .lineLimit(3...10)
                } header: {
                    Text("What You Said")
                } footer: {
                    Text(recorder.transcript.isEmpty
                         ? "Couldn't write out the audio on this device. Add a line if you like; the video is sent either way."
                         : "Written out on this device. Fix anything it misheard.")
                }
                if let error = recorder.error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Recorded Feedback")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive) { recorder.discard() }
                        .disabled(recorder.phase == .sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(recorder.phase == .sending ? "Sending\u{2026}" : "Send") {
                        Task { await recorder.send() }
                    }
                    .disabled(recorder.phase != .review)
                }
            }
            .interactiveDismissDisabled(recorder.phase == .sending)
            .onAppear { if let url = recorder.video { player = AVPlayer(url: url) } }
            .onDisappear { player?.pause() }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    /// "0:42", "3:05".
    static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let rest = total % 60
        return "\(total / 60):" + (rest < 10 ? "0" : "") + "\(rest)"
    }
}

/// While the video is being made smaller and written out.
struct RecorderFinishingBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Preparing your recording\u{2026}").font(.subheadline.weight(.medium))
        }
        .padding(.horizontal, 18)
        .frame(minHeight: tapSize)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
    }
}
