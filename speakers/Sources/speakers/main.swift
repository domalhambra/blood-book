// Says who is speaking while sound arrives.
//   speakers MODEL mono   stdin: 16 kHz 16-bit mono
//   speakers MODEL call   stdin: the same in stereo, with the Mac's sound left and the microphone right
// Each line is `D <from ms> <to ms> <who>`: 0 to 3 for a voice, 9 for the microphone, `-` for nobody.
import CoreML
import FluidAudio
import Foundation

let frame = 1280  // samples in one of the model's frames, 80 ms
let args = CommandLine.arguments
guard args.count > 2 else { fatalError("usage: speakers MODEL mono|call") }
let call = args[2] == "call"

var levels: [(mac: Float, mic: Float)] = []  // loudness of each frame, for calls
var done = 0  // frames reported

func loud(_ s: ArraySlice<Float>) -> Float {
    s.isEmpty ? 0 : (s.reduce(0) { $0 + $1 * $1 } / Float(s.count)).squareRoot()
}

func tell(_ chances: [Float], _ count: Int) {
    var line = ""
    var from = done
    var last = ""
    for i in 0..<count {
        let four = chances[(i * 4)..<(i * 4 + 4)]
        let best = four.max() ?? 0
        var who = best > 0.5 ? String(four.firstIndex(of: best)! - i * 4) : "-"
        if call, done + i < levels.count {
            // On loudspeakers the microphone hears the Mac too, only quieter.
            let l = levels[done + i]
            if l.mic > 0.006, l.mic > l.mac * 0.6 { who = "9" }
        }
        if who != last {
            if i > 0 { line += "D \(from * 80) \((done + i) * 80) \(last)\n" }
            from = done + i
            last = who
        }
    }
    done += count
    if count > 0 { line += "D \(from * 80) \(done * 80) \(last)\n" }
    FileHandle.standardOutput.write(line.data(using: .utf8)!)
}

let setup = MLModelConfiguration()
setup.computeUnits = .all
let config = SortformerConfig.fastV2_1
let model = try MLModel(contentsOf: URL(fileURLWithPath: args[1]), configuration: setup)
let diarizer = SortformerDiarizer(config: config)
diarizer.initialize(models: try SortformerModels(config: config, main: model, compilationDuration: 0))

let step = (call ? 4 : 2) * frame
var held = Data()
while true {
    let more = FileHandle.standardInput.availableData
    held.append(more)
    let use = more.isEmpty ? held.count / (call ? 4 : 2) * (call ? 4 : 2) : held.count / step * step
    if use > 0 {
        let pcm = held.prefix(use).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)).map { Float($0) / 32768 } }
        held = Data(held.dropFirst(use))
        var mac = pcm
        if call {
            mac = stride(from: 0, to: pcm.count, by: 2).map { pcm[$0] }
            let mic = stride(from: 1, to: pcm.count, by: 2).map { pcm[$0] }
            for a in stride(from: 0, to: mac.count, by: frame) {
                let b = min(a + frame, mac.count)
                levels.append((loud(mac[a..<b]), loud(mic[a..<b])))
            }
        }
        diarizer.addAudio(mac)
        while let u = try diarizer.process() { tell(u.chunkResult.finalizedPredictions, u.chunkResult.finalizedFrameCount) }
    }
    if more.isEmpty { break }
}
if let u = try diarizer.finalizeSession() { tell(u.chunkResult.finalizedPredictions, u.chunkResult.finalizedFrameCount) }
