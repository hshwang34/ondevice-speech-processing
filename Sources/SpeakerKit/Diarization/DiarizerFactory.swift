import CoreML
import FluidAudio
import Foundation

/// Builds a diarizer from a command-line name, so front ends can swap diarizers without importing
/// FluidAudio themselves.
public enum DiarizerFactory {
    public static let names = ["pyannote", "sortformer", "lseend-ami", "lseend-callhome", "lseend-dihard2", "lseend-dihard3"]

    /// - Parameters:
    ///   - minSegmentDuration: pyannote only. Segments shorter than this get no voice
    ///     embedding and are dropped (FluidAudio default 1.0 s), which removes most short replies.
    ///   - numSpeakers: pyannote only. Known speaker count, passed to clustering so quiet speakers
    ///     are not merged into louder ones. Other diarizers ignore it.
    ///   - computeUnits: pyannote only. nil keeps FluidAudio's default (all units).
    public static func make(_ name: String, minSegmentDuration: Double? = nil, numSpeakers: Int? = nil,
                            computeUnits: MLComputeUnits? = nil) -> (any Diarizer)? {
        switch name {
        case "pyannote":
            var config = OfflineDiarizerConfig.default
            if let m = minSegmentDuration { config.embedding.minSegmentDurationSeconds = m }
            if let n = numSpeakers { config.clustering.numSpeakers = n }
            return PyannoteOfflineDiarizer(config: config, computeUnits: computeUnits)
        case "sortformer": return EndToEndDiarizer(.sortformer)
        case "lseend-ami": return EndToEndDiarizer(.lseend(.ami))
        case "lseend-callhome": return EndToEndDiarizer(.lseend(.callhome))
        case "lseend-dihard2": return EndToEndDiarizer(.lseend(.dihard2))
        case "lseend-dihard3": return EndToEndDiarizer(.lseend(.dihard3))
        default: return nil
        }
    }
}
