import AVFoundation

final class HK365SimulationAudio {
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8000, channels: 1, interleaved: true)

    func buffer(_ pcm: Data, time: Int64) -> CMSampleBuffer? {
        guard let format, pcm.count == 508, let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 254),
              let bytes = samples.int16ChannelData?[0] else { return nil }
        samples.frameLength = 254
        pcm.copyBytes(to: UnsafeMutableRawBufferPointer(start: bytes, count: pcm.count))
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 8000), presentationTimeStamp: CMTime(value: time, timescale: 8000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription, sampleCount: 254, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr, let sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: samples.audioBufferList) == noErr,
              CMSampleBufferSetDataReady(sample) == noErr else { return nil }
        return sample
    }
}
