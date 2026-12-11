import AVFoundation
import Accelerate

// Flex Cargo Voice preprocessing, in 30 ms windows. Bounds are half-open.
// Only levels are retained during the first pass, never the entire decoded clip.
enum VoiceActivity {
    static func regions(_ levels: [Double]) -> [Range<Int>] {
        guard !levels.isEmpty else { return [] }
        let sorted = levels.sorted()
        let threshold = max(220, sorted[(sorted.count - 1) / 5] * 2.5)
        var first = -1, last = -1, count = 0, accepted = 0
        var output: [Range<Int>] = []
        func finish() {
            guard first >= 0, last - first + 1 >= 3 else { return }
            accepted += count
            let start = max(0, first - 10), end = min(levels.count, last + 11)
            if let previous = output.last, start - previous.upperBound <= 20 {
                output[output.count - 1] = previous.lowerBound..<end
            } else { output.append(start..<end) }
        }
        for (i, level) in levels.enumerated() where level >= threshold {
            if first < 0 || i - last - 1 > 5 {
                finish()
                first = i
                count = 0
            }
            last = i
            count += 1
        }
        finish()
        return accepted >= 5 ? output : []
    }

    static func prepare(_ original: URL, temporary: URL) throws -> URL? {
        let file = try AVAudioFile(forReading: original, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let window = AVAudioFrameCount(max(1, Int(format.sampleRate * 0.03)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(window, 16384)),
              let channels = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        var levels: [Double] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: window)
            guard buffer.frameLength > 0 else { break }
            var peak: Float = 0
            for channel in 0..<Int(format.channelCount) {
                var rms: Float = 0
                vDSP_rmsqv(channels[channel], 1, &rms, vDSP_Length(buffer.frameLength))
                peak = max(peak, rms)
            }
            levels.append(Double(peak) * 32768)
        }
        let spans = regions(levels)
        guard !spans.isEmpty else { return nil }
        if spans == [0..<levels.count] { return original }
        let output = try AVAudioFile(forWriting: temporary, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount), AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        for span in spans {
            file.framePosition = Int64(span.lowerBound) * Int64(window)
            var remaining = min(file.length, Int64(span.upperBound) * Int64(window)) - file.framePosition
            while remaining > 0 {
                try Task.checkCancellation()
                try file.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, Int64(buffer.frameCapacity))))
                guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
                try output.write(from: buffer)
                remaining -= Int64(buffer.frameLength)
            }
        }
        return temporary
    }
}
