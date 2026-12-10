import Testing

@testable import SpeakerKit

@Test func chunksAreNearEqualAndCoverAll() {
    let c = Chunking.chunks(400_000)  // 25 s -> 3 chunks of ~133k
    #expect(c.count == 3)
    #expect(c.first!.lowerBound == 0)
    #expect(c.last!.upperBound == 400_000)
    #expect(c.allSatisfy { $0.count <= 160_000 })
    #expect(zip(c, c.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
    #expect(c.map(\.count).max()! - c.map(\.count).min()! <= 1)
}

@Test func shortAudioIsOneChunk() {
    #expect(Chunking.chunks(48_000).count == 1)
}

@Test func exactWindowIsOneChunkAndOneOverIsTwo() {
    #expect(Chunking.chunks(160_000) == [0..<160_000])
    #expect(Chunking.chunks(160_001).count == 2)
}

@Test func zeroSamplesGivesNoChunks() {
    #expect(Chunking.chunks(0).isEmpty)
}

@Test func averageIsUnitLength() {
    let v = Chunking.average([[1, 0], [0, 1]])
    #expect(abs(v.map { $0 * $0 }.reduce(0, +).squareRoot() - 1) < 1e-6)
}

@Test func averageOfOneVectorIsThatVector() {
    let v = Chunking.average([[0.6, 0.8]])
    #expect(abs(v[0] - 0.6) < 1e-6 && abs(v[1] - 0.8) < 1e-6)
}
