import Foundation

/// Bộ nén / giải nén thoại Intel/DVI IMA-ADPCM 8kHz Mono khớp 100% với APK (ImaAdpcmCodec.kt) và SV (JS).
enum ImaAdpcmCodec {
    static let sampleRate: Int = 8000

    private static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]

    private static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    static func encode(_ pcm: [Int16]) -> Data {
        guard !pcm.isEmpty else { return Data() }
        var predictor = Int(pcm[0])
        var index = 0
        let nibbleCount = max(0, pcm.count - 1)
        var out = Data(count: 4 + (nibbleCount + 1) / 2)
        out[0] = UInt8(truncatingIfNeeded: predictor & 0xFF)
        out[1] = UInt8(truncatingIfNeeded: (predictor >> 8) & 0xFF)
        out[2] = UInt8(index)
        out[3] = 0x01

        var outPos = 4
        var lowNibble = true
        var curByte = 0

        for i in 1..<pcm.count {
            var diff = Int(pcm[i]) - predictor
            var code = 0
            if diff < 0 {
                code = 8
                diff = -diff
            }
            let step = stepTable[index]
            var vpDiff = step >> 3
            if diff >= step {
                code |= 4
                diff -= step
                vpDiff += step
            }
            if diff >= (step >> 1) {
                code |= 2
                diff -= (step >> 1)
                vpDiff += (step >> 1)
            }
            if diff >= (step >> 2) {
                code |= 1
                vpDiff += (step >> 2)
            }
            predictor = (code & 8) != 0 ? predictor - vpDiff : predictor + vpDiff
            predictor = max(-32768, min(32767, predictor))
            index = max(0, min(88, index + indexTable[code]))

            if lowNibble {
                curByte = code & 0x0F
                lowNibble = false
            } else {
                out[outPos] = UInt8(curByte | ((code & 0x0F) << 4))
                outPos += 1
                lowNibble = true
            }
        }
        if !lowNibble && outPos < out.count {
            out[outPos] = UInt8(curByte)
        }
        return out
    }

    static func decode(_ adpcm: Data) -> [Int16] {
        guard adpcm.count >= 5 else { return [] }
        let bytes = [UInt8](adpcm)
        let lo = Int(bytes[0])
        let hi = Int(Int8(bitPattern: bytes[1]))
        var predictor = lo | (hi << 8)
        var index = max(0, min(88, Int(bytes[2])))

        var out: [Int16] = []
        out.reserveCapacity(1 + (bytes.count - 4) * 2)
        out.append(Int16(max(-32768, min(32767, predictor))))

        for i in 4..<bytes.count {
            let b = Int(bytes[i])
            for shift in [0, 4] {
                let code = (b >> shift) & 0x0F
                let step = stepTable[index]
                var vpDiff = step >> 3
                if (code & 4) != 0 { vpDiff += step }
                if (code & 2) != 0 { vpDiff += (step >> 1) }
                if (code & 1) != 0 { vpDiff += (step >> 2) }
                predictor = (code & 8) != 0 ? predictor - vpDiff : predictor + vpDiff
                predictor = max(-32768, min(32767, predictor))
                index = max(0, min(88, index + indexTable[code]))
                out.append(Int16(predictor))
            }
        }
        return out
    }

    static func generateChirp(freqHz: Double, durationMs: Int, gain: Double = 0.25) -> [Int16] {
        let n = max(1, sampleRate * durationMs / 1000)
        var out = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let env: Double
            if i < 80 {
                env = Double(i) / 80.0
            } else if i > n - 80 {
                env = Double(n - i) / 80.0
            } else {
                env = 1.0
            }
            let v = sin(2.0 * Double.pi * freqHz * Double(i) / Double(sampleRate)) * gain * env * 32767.0
            out[i] = Int16(max(-32768, min(32767, Int(v))))
        }
        return out
    }
}
