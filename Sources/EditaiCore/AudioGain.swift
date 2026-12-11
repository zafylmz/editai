import Foundation
import AVFoundation
import MediaToolbox
import Accelerate

/// AVAudioMix ses düzeyi 1.0 ile sınırlı; 0 dB üstü kazanç için izin üzerine sabit bir yükseltme uygulayan işleme musluğu.
enum GainTap {
    final class Box { let gain: Float; init(_ g: Float) { gain = g } }

    static func make(gain: Float) -> MTAudioProcessingTap? {
        var cb = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(Box(gain)).toOpaque()),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<Box>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: nil,
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                var g = Unmanaged<Box>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().gain
                var lo: Float = -1, hi: Float = 1
                for b in UnsafeMutableAudioBufferListPointer(bufferList) {
                    guard let d = b.mData else { continue }
                    let p = d.assumingMemoryBound(to: Float.self)
                    let n = vDSP_Length(Int(b.mDataByteSize) / MemoryLayout<Float>.size)
                    vDSP_vsmul(p, 1, &g, p, 1, n)
                    vDSP_vclip(p, 1, &lo, &hi, p, 1, n)
                }
            })
        var tap: MTAudioProcessingTap?
        let st = MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        return st == noErr ? tap : nil
    }
}
