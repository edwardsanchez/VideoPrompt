import Foundation

/// Encodes mono or interleaved 16-bit linear PCM samples as a RIFF WAVE file in memory.
nonisolated enum WAVEncoder {
    static let headerLength = 44

    static func encode(samples: [Int16], sampleRate: Int, channelCount: Int = 1) -> Data {
        let bytesPerSample = 2
        let dataLength = samples.count * bytesPerSample
        let blockAlign = channelCount * bytesPerSample
        let byteRate = sampleRate * blockAlign

        var data = Data(capacity: headerLength + dataLength)
        data.append(contentsOf: Array("RIFF".utf8))
        data.appendLittleEndian(UInt32(36 + dataLength))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.appendLittleEndian(UInt32(16))
        data.appendLittleEndian(UInt16(1)) // Linear PCM
        data.appendLittleEndian(UInt16(channelCount))
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(UInt32(byteRate))
        data.appendLittleEndian(UInt16(blockAlign))
        data.appendLittleEndian(UInt16(bytesPerSample * 8))
        data.append(contentsOf: Array("data".utf8))
        data.appendLittleEndian(UInt32(dataLength))
        for sample in samples {
            data.appendLittleEndian(UInt16(bitPattern: sample))
        }
        return data
    }
}

private extension Data {
    nonisolated mutating func appendLittleEndian<Value: FixedWidthInteger>(_ value: Value) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
