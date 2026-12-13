import SwiftUI

/// A fixed 5 × 7 dot matrix, snapped to the actual display pixels.
struct RecorderReadout: View {
    let status: String
    let seconds: Double
    let number: Int
    var mixLabel: String? = nil
    @Environment(\.displayScale) private var scale
    private static let glyphs: [Character: [UInt8]] = [
        "O":[14,17,17,17,17,17,14], "T":[31,4,4,4,4,4,4], "K":[17,18,20,24,20,18,17], "X":[17,17,10,4,10,17,17],
        "A":[14,17,17,31,17,17,17], "C":[14,17,16,16,16,17,14], "D":[30,17,17,17,17,17,30],
        "E":[31,16,16,30,16,16,31], "G":[14,17,16,23,17,17,15], "I":[14,4,4,4,4,4,14],
        "L":[16,16,16,16,16,16,31], "M":[17,27,21,21,17,17,17], "N":[17,25,25,21,19,19,17],
        "P":[30,17,17,30,16,16,16], "R":[30,17,17,30,20,18,17], "S":[15,16,16,14,1,1,30],
        "U":[17,17,17,17,17,17,14], "Y":[17,17,10,4,4,4,4],
        "F":[31,16,16,30,16,16,16], "W":[17,17,17,21,21,21,10],
        "0":[14,17,19,21,25,17,14], "1":[4,12,4,4,4,4,14], "2":[14,17,1,2,4,8,31],
        "3":[30,1,1,14,1,1,30], "4":[2,6,10,18,31,2,2], "5":[31,16,16,30,1,1,30],
        "6":[14,16,16,30,17,17,14], "7":[31,1,2,4,8,8,8], "8":[14,17,17,14,17,17,14],
        "9":[14,17,17,15,1,1,14], ":":[0,0,4,0,4,0,0]
    ]
    var body: some View {
        let time = DeckMotion.time(seconds)
        let count = String(format: "%02d", number)
        let phosphor = Color(red: 0.88, green: 0.93, blue: 0.92)
        Canvas { context, size in
            let w = size.width, h = size.height
            func snap(_ n: CGFloat) -> CGFloat { (n * scale).rounded() / scale }
            func pitch(_ value: CGFloat) -> CGFloat { max(1, floor(value * scale)) / scale }
            func draw(_ string: String, x: CGFloat, y: CGFloat, step: CGFloat, color: Color) {
                var path = Path()
                for (index, letter) in string.enumerated() {
                    for (row, bits) in (Self.glyphs[letter] ?? []).enumerated() {
                        for col in 0..<5 where (Int(bits) & (1 << (4 - col))) != 0 {
                            path.addRect(CGRect(x: snap(x + CGFloat(index * 6 + col) * step),
                                                y: snap(y + CGFloat(row) * step), width: step, height: step))
                        }
                    }
                }
                context.fill(path, with: .color(color), style: FillStyle(antialiased: false))
            }
            let margin = w * 0.085
            let top = pitch(min((w - margin * 2) / CGFloat(status.count * 6 - 1), h * (mixLabel == nil ? 0.39 : 0.25) / 7))
            draw(status, x: margin, y: h * 0.12, step: top, color: phosphor)
            if let mixLabel {
                let step = pitch(min((w - margin * 2) / CGFloat(mixLabel.count * 6 - 1), h * 0.19 / 7))
                draw(mixLabel, x: margin, y: h * 0.415, step: step, color: .orange)
            }
            let small = pitch(min(h * 0.22 / 7, (w - margin * 2) / CGFloat((time.count + count.count + 2) * 6)))
            let y = h * 0.69
            draw(time, x: margin, y: y, step: small, color: phosphor)
            let bw = CGFloat(count.count * 6 + 2) * small
            let badge = CGRect(x: snap(w - margin - bw), y: snap(y - small), width: bw, height: small * 9)
            context.fill(Path(roundedRect: badge, cornerRadius: small), with: .color(phosphor))
            draw(count, x: badge.minX + 2 * small, y: badge.minY + small, step: small, color: .black)
        }
        .background(Color(white: 0.035), in: RoundedRectangle(cornerRadius: 9))
        .shadow(color: .black.opacity(0.6), radius: 1, y: -1).shadow(color: .white, radius: 1, y: 1)
        .accessibilityElement(children: .ignore).accessibilityLabel("Recorder display")
        .accessibilityValue("\(status), \(time), recording \(number)" + (mixLabel.map { ", " + $0 } ?? ""))
    }
}
