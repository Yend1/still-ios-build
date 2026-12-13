import SwiftUI

/// A short performance, evaluated by time rather than chaining view animations.
/// The displayed hand and the audible transport use this same set of cues.
struct MixCue {
    static let length = 24.0
    var t: Double
    enum Part { case listen, arm, record, hold, resume, stop, play, solo, finish }
    var part: Part {
        switch t {
        case ..<3: return .listen
        case ..<6.5: return .arm
        case ..<9: return .record
        case ..<10.5: return .hold
        case ..<13: return .resume
        case ..<14.5: return .stop
        case ..<20: return .play
        case ..<22: return .solo
        default: return .finish
        }
    }
    var playing: Bool { part == .listen || t >= 14.5 }
    var recording: Bool { part == .record || part == .resume }
    var mix: Bool { (3..<4.8).contains(t) || t >= 15.5 }
    var position: Double {
        switch part {
        case .listen: return 15 + t
        case .arm, .stop: return 18
        case .record: return 18 + (t - 6.5)
        case .hold: return 20.5
        case .resume: return 20.5 + (t - 10.5)
        case .play, .solo, .finish: return 18 + (t - 14.5).truncatingRemainder(dividingBy: 6)
        }
    }
    // A single continuous playback pass through the level and solo changes.
    var segment: Int {
        if t < 3 { return 1 }
        if recording { return t < 9 ? 2 : 3 }
        if t >= 14.5 { return t < 20.5 ? 4 : 5 }
        return 0
    }
    var status: String {
        if part == .hold { return "PAUSED" }
        if recording { return "REC" }
        if (4.8..<6.5).contains(t) { return "ARMED 3" }
        return playing ? "PLAYING" : "PAUSED"
    }
    var caption: String {
        switch t {
        case ..<3: return "Start with guitar and lead."
        case ..<4.8: return "Tap the display to open Mix."
        case ..<6.5: return "Add a track. It’s armed."
        case ..<9: return "Record a harmony."
        case ..<10.5: return "Hold to pause every part."
        case ..<13: return "Lift to continue."
        case ..<14.5: return "Stop saves the take."
        case ..<15.5: return "Play them together."
        case ..<17: return "Pick Harmony in Mix."
        case ..<20: return "Turn the reel to blend it in."
        case ..<22: return "Solo the harmony."
        default: return "Tap Solo again for the full mix."
        }
    }
    private func ease(_ start: Double, _ duration: Double) -> Double {
        let p = max(0, min(1, (t - start) / duration))
        return p * p * (3 - 2 * p)
    }
    var level: Int { Int((100 - 65 * ease(17.25, 2.1)).rounded()) }
    var reel: Double {
        if mix { return Double(t >= 16.45 ? level : 80) * 3 }
        return position * 60
    }

    // Points in the same 310 x 386 design space used by DemoDeck.
    var contact: (x: Double, y: Double, pressure: Double) {
        if (17.25...19.35).contains(t) {
            let angle = (Double(level) - 100) * .pi / 60
            return (155 + 49 * cos(angle), 120 + 49 * sin(angle), 1)
        }
        let gestures: [(Double, Double, Double, Double)] = [
            (0,155,120,0), (3,155,32,0.22), (4.8,257,301,0.22),
            (6.5,59,355,0.22), (9,155,187,1.5), (13,251,355,0.22),
            (14.5,155,355,0.22), (15.5,155,32,0.2), (16.45,99,266,0.25),
            (17.25,204,120,0), (19.35,108,133,0), (20,125,302,0.25), (22,125,302,0.25)
        ]
        var last = gestures[0]
        for next in gestures.dropFirst() {
            if t < next.0 {
                let f = ease(next.0 - 0.53, 0.53)
                return (last.1 + f * (next.1 - last.1), last.2 + f * (next.2 - last.2), t < last.0 + last.3 ? 1 : 0)
            }
            last = next
        }
        return (last.1, last.2, t < last.0 + last.3 ? 1 : 0)
    }
}

struct DemoDeck: View {
    var cue: MixCue
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geo in
            let scale = min(geo.size.width / 310, geo.size.height / 386)
            board.scaleEffect(scale).position(x: geo.size.width / 2, y: geo.size.height / 2)
        }.aspectRatio(310.0 / 386, contentMode: .fit)
            .accessibilityElement(children: .ignore).accessibilityLabel(cue.caption)
    }

    private var board: some View {
        let marker = cue.contact
        let touching = marker.pressure > 0
        let count = cue.t < 6.5 ? 2 : 3
        let label = cue.t >= 16.45 ? "TRK 03  \(cue.level)" : "MIX \(count) TRK"
        return ZStack {
            RoundedRectangle(cornerRadius: 22).fill(
                LinearGradient(colors: [Color(white: 0.93), Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
            RecorderReadout(status: cue.status, seconds: cue.position, number: 1,
                            mixLabel: cue.recording || cue.part == .hold ? nil : label)
                .frame(width: 139, height: 49).position(x: 155, y: 32)
            DeckReel(angle: reduced ? 0 : cue.reel, number: 1)
                .frame(width: cue.mix ? 123 : 232, height: cue.mix ? 123 : 232)
                .position(x: 155, y: cue.mix ? 120 : 187)
            if cue.mix { panel.position(x: 155, y: 255) }
            HStack(spacing: 2) {
                key("circle.fill", "Record", cue.recording)
                key(cue.playing ? "pause.fill" : "play.fill", cue.playing ? "Pause" : "Play", cue.playing)
                key("square.fill", "Stop", cue.part == .stop)
            }.frame(width: 288, height: 49).background(.black).clipShape(RoundedRectangle(cornerRadius: 7))
                .position(x: 155, y: 355)
            if cue.t >= 2.4 && cue.t < 22.7 && (!reduced || touching) {
                Circle().fill(Color.blue.opacity(touching ? 0.53 : 0.22))
                    .overlay(Circle().stroke(.white, lineWidth: 2.5))
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
                    .frame(width: touching ? 28 : 37, height: touching ? 28 : 37)
                    .position(x: marker.x, y: marker.y)
            }
        }.frame(width: 310, height: 386).environment(\.colorScheme, .light)
    }

    private var panel: some View {
        VStack(spacing: 0) {
            row("01  Guitar", 80, cue.t < 16.45)
            row("02  Lead", 65, false)
            if cue.t > 13 { row("03  Harmony", cue.level, cue.t >= 16.45) }
            else { Color.clear.frame(height: 29) }
            HStack {
                Text("Mute").frame(maxWidth: .infinity)
                Text("Solo").frame(maxWidth: .infinity).padding(.vertical, 6)
                    .background(cue.part == .solo ? Color.orange : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                Text("•••").frame(width: 30)
                Text("+ Track").padding(7).background(.orange, in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(.black)
            }.frame(height: 39)
        }.font(.system(size: 13, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 10).frame(width: 288, height: 137)
            .foregroundStyle(.white).background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 10))
    }
    private func row(_ label: String, _ value: Int, _ selected: Bool) -> some View {
        HStack {
            Text(label)
            Spacer()
            Capsule().fill(Color.white.opacity(0.19)).frame(width: 86, height: 5)
                .overlay(alignment: .leading) { Capsule().frame(width: CGFloat(value) * 0.86, height: 5) }
            Text(String(value)).frame(width: 32)
        }.foregroundStyle(selected ? Color.orange : .white).frame(height: 29)
    }
    private func key(_ icon: String, _ title: String, _ active: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 14)).foregroundStyle(title == "Record" ? Color.orange : .black)
            Text(title).font(.system(size: 11, weight: .medium))
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: active ? 0.75 : 0.91))
    }
}
