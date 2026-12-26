//
//  QEMUAudioStream.swift
//  ePhone
//
//  Plays the audio QEMU writes to its WAV output file on the iPhone
//  speakers. The bundled QEMU core has no iPhone audio output driver, so the
//  app starts QEMU with the "wav" audio backend and streams the PCM data of
//  that growing file through AVAudioEngine.
//
//  QEMU's wav backend (audio/wavaudio.c) writes one 44-byte RIFF/WAVE header
//  when the guest opens the sound card, then appends raw PCM frames. The
//  length fields in the header stay 0 until QEMU closes the file, so this
//  reader ignores them and only uses the format and the data offset.
//

import Foundation
import AVFoundation

final class QEMUAudioStream {

    /// Format fields read from the WAV header.
    private struct WAVHeaderInfo {
        let channels: Int
        let sampleRate: Double
        let bitsPerSample: Int
        let dataOffset: UInt64
    }

    /// Serial queue that owns every property below.
    private let queue = DispatchQueue(label: "ephone.qemu.audio")
    private var timer: DispatchSourceTimer?
    /// Bumped by start and stop; timer ticks and buffer callbacks from an
    /// older value do nothing.
    private var generation = 0
    private var wavURL: URL?
    private var handle: FileHandle?

    // Header fields, filled by parseHeader().
    private var headerParsed = false
    private var dataOffset: UInt64 = 0
    private var readOffset: UInt64 = 0
    private var sampleRate: Double = 0
    private var channels = 2
    private var bitsPerSample = 16
    private var bytesPerFrame = 4

    // Playback.
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var scheduledBuffers = 0
    private var sessionActive = false
    private var idleTicks = 0

    /// Bytes per read, kept small so playback starts quickly and stays in
    /// step with the file.
    private static let maxFramesPerRead = 2048
    private static let maxFramesPerBuffer = 1024
    /// Never queue more than this many buffers (about 90 ms of audio) ahead
    /// of the player, so memory and latency stay low.
    private static let maxScheduledBuffers = 4

    deinit {
        // Tear down the player and the session directly: a queued stop()
        // would find the object already gone.
        timer?.cancel()
        timer = nil
        try? handle?.close()
        handle = nil
        player?.stop()
        engine?.stop()
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Public control

    /// Starts polling `wavPath` and playing its PCM data on the speakers.
    /// Safe to call from any thread.
    func start(wavPath: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.stopLocked()
            self.generation += 1
            let current = self.generation
            self.wavURL = URL(fileURLWithPath: wavPath)
            self.beginSession()
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            source.schedule(deadline: .now() + .milliseconds(40),
                            repeating: .milliseconds(40),
                            leeway: .milliseconds(10))
            source.setEventHandler { [weak self] in
                guard let self = self, self.generation == current else { return }
                self.tick()
            }
            self.timer = source
            source.resume()
        }
    }

    /// Stops playback, closes the file and releases the audio session. Safe
    /// to call from any thread.
    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    // MARK: - Session and teardown

    /// Uses the ambient category: sound mixes with other audio and the
    /// ring/silent switch mutes it. When no output is available the stream
    /// stays silent and never fails the boot.
    private func beginSession() {
        guard !sessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default, options: [])
            try session.setActive(true)
            sessionActive = true
        } catch {
            sessionActive = false
        }
    }

    private func stopLocked() {
        generation += 1
        timer?.cancel()
        timer = nil
        try? handle?.close()
        handle = nil
        headerParsed = false
        dataOffset = 0
        readOffset = 0
        idleTicks = 0
        scheduledBuffers = 0
        player?.stop()
        player = nil
        engine?.stop()
        engine = nil
        format = nil
        wavURL = nil
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Polling

    private func tick() {
        guard let url = wavURL else { return }
        if headerParsed {
            streamAudio()
            return
        }
        idleTicks += 1
        // While QEMU has not written the sound file yet, check less often.
        if idleTicks % 4 != 0 { return }
        parseHeader(at: url)
    }

    /// Reads the RIFF header. The first read may come before QEMU has flushed
    /// the header, so an incomplete header is retried on the next poll.
    private func parseHeader(at url: URL) {
        let manager = FileManager.default
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              let sizeNumber = attributes[.size] as? NSNumber,
              sizeNumber.uint64Value >= 44 else { return }
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        let header: Data
        do {
            header = try file.read(upToCount: 4096) ?? Data()
        } catch {
            try? file.close()
            return
        }
        guard let parsed = Self.parseWAVHeader(header) else {
            // Header still incomplete: try again next time.
            try? file.close()
            return
        }
        // QEMU's wav backend only writes 8-bit or 16-bit PCM with one or two
        // channels. Anything else is left silent instead of playing noise.
        guard parsed.bitsPerSample == 16 || parsed.bitsPerSample == 8,
              parsed.channels >= 1, parsed.channels <= 2,
              parsed.sampleRate >= 8000, parsed.sampleRate <= 192000,
              parsed.dataOffset >= 44 else {
            try? file.close()
            stopLocked()
            return
        }
        guard let audioFormat = AVAudioFormat(standardFormatWithSampleRate: parsed.sampleRate,
                                              channels: AVAudioChannelCount(parsed.channels)) else {
            try? file.close()
            stopLocked()
            return
        }

        let newEngine = AVAudioEngine()
        let newPlayer = AVAudioPlayerNode()
        newEngine.attach(newPlayer)
        newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: audioFormat)
        newEngine.prepare()
        do {
            try newEngine.start()
        } catch {
            try? file.close()
            stopLocked()
            return
        }
        newPlayer.play()

        sampleRate = parsed.sampleRate
        channels = parsed.channels
        bitsPerSample = parsed.bitsPerSample
        bytesPerFrame = parsed.channels * (parsed.bitsPerSample / 8)
        dataOffset = parsed.dataOffset
        readOffset = parsed.dataOffset
        engine = newEngine
        player = newPlayer
        format = audioFormat
        handle = file
        headerParsed = true
    }

    /// Reads the PCM data appended since the last tick and schedules it.
    private func streamAudio() {
        guard let url = wavURL,
              let handle = handle,
              let player = player,
              let engine = engine,
              let format = format else { return }
        let freeSlots = Self.maxScheduledBuffers - scheduledBuffers
        guard freeSlots > 0 else { return }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sizeNumber = attributes[.size] as? NSNumber else { return }
        let fileSize = sizeNumber.uint64Value
        if fileSize < readOffset {
            // The file was replaced or cut short: nothing safe left to play.
            stopLocked()
            return
        }
        let frameSize = UInt64(bytesPerFrame)
        guard frameSize > 0 else {
            stopLocked()
            return
        }

        var available = fileSize - readOffset
        // If playback fell behind (for example after the app was paused),
        // drop old audio and jump close to the newest sound.
        let backlogLimit = UInt64(sampleRate) * frameSize / 2
        // Only read as many frames as free buffers can take, so no PCM is
        // consumed without being played.
        let maxFrames = min(Self.maxFramesPerRead, Self.maxFramesPerBuffer * freeSlots)
        let maxReadBytes = frameSize * UInt64(maxFrames)
        if available > backlogLimit + maxReadBytes {
            var skip = available - backlogLimit
            skip -= skip % frameSize
            readOffset += skip
            available -= skip
        }

        let frames = min(available / frameSize, UInt64(maxFrames))
        guard frames > 0 else { return }

        if !engine.isRunning {
            do {
                try engine.start()
                player.play()
            } catch {
                stopLocked()
                return
            }
        }

        let data: Data
        do {
            try handle.seek(toOffset: readOffset)
            guard let chunk = try handle.read(upToCount: Int(frames) * bytesPerFrame),
                  chunk.count >= bytesPerFrame else { return }
            data = chunk
        } catch {
            stopLocked()
            return
        }
        let wholeFrames = data.count / bytesPerFrame
        guard wholeFrames > 0 else { return }
        readOffset += UInt64(wholeFrames * bytesPerFrame)
        schedule(data: data, frames: wholeFrames, format: format, player: player)
    }

    /// Converts PCM frames to float buffers and queues them on the player.
    private func schedule(data: Data, frames: Int, format: AVAudioFormat, player: AVAudioPlayerNode) {
        let channelCount = Int(format.channelCount)
        let currentGeneration = generation
        var offset = 0
        while offset < frames && scheduledBuffers < Self.maxScheduledBuffers {
            let chunkFrames = min(Self.maxFramesPerBuffer, frames - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                                frameCapacity: AVAudioFrameCount(chunkFrames)),
                  let channelData = buffer.floatChannelData else { return }
            buffer.frameLength = AVAudioFrameCount(chunkFrames)
            let base = offset * bytesPerFrame
            data.withUnsafeBytes { raw in
                guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                let left = channelData[0]
                let right = channelCount > 1 ? channelData[1] : nil
                for frame in 0..<chunkFrames {
                    let frameStart = base + frame * bytesPerFrame
                    for channel in 0..<channelCount {
                        let sample: Float
                        if bitsPerSample == 16 {
                            let position = frameStart + channel * 2
                            let value = Int16(bitPattern: UInt16(bytes[position]) |
                                              (UInt16(bytes[position + 1]) << 8))
                            sample = Float(value) / 32768.0
                        } else {
                            // 8-bit WAV PCM is unsigned.
                            sample = (Float(bytes[frameStart + channel]) - 128.0) / 128.0
                        }
                        if channel == 0 {
                            left[frame] = sample
                        } else if let right = right {
                            right[frame] = sample
                        }
                    }
                }
            }
            scheduledBuffers += 1
            player.scheduleBuffer(buffer, at: nil, options: [],
                                  completionCallbackType: .dataPlayedBack) { [weak self] _ in
                guard let self = self else { return }
                self.queue.async {
                    guard self.generation == currentGeneration else { return }
                    self.scheduledBuffers = max(0, self.scheduledBuffers - 1)
                }
            }
            offset += chunkFrames
        }
    }

    // MARK: - Header parser

    /// Reads the format and data offset from a RIFF/WAVE header. Returns nil
    /// when the data is not complete yet or is not a PCM WAV header.
    private static func parseWAVHeader(_ data: Data) -> WAVHeaderInfo? {
        guard data.count >= 12 else { return nil }
        let bytes = [UInt8](data)
        // "RIFF" .... "WAVE"
        guard bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
              bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 else {
            return nil
        }
        func readU16(_ offset: Int) -> Int {
            Int(bytes[offset]) | (Int(bytes[offset + 1]) << 8)
        }
        func readU32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) |
                (UInt32(bytes[offset + 1]) << 8) |
                (UInt32(bytes[offset + 2]) << 16) |
                (UInt32(bytes[offset + 3]) << 24)
        }

        var position = 12
        var formatTag = 0
        var channelCount = 0
        var sampleRate: UInt32 = 0
        var bitsPerSample = 0
        var haveFormat = false
        while position + 8 <= bytes.count {
            let identifier = String(bytes: bytes[position..<(position + 4)], encoding: .ascii) ?? ""
            let size = Int(readU32(position + 4))
            let body = position + 8
            if identifier == "fmt " {
                guard size >= 16, body + 16 <= bytes.count else { return nil }
                formatTag = readU16(body)
                channelCount = readU16(body + 2)
                sampleRate = readU32(body + 4)
                bitsPerSample = readU16(body + 14)
                haveFormat = true
                position = body + size + (size & 1)
            } else if identifier == "data" {
                guard haveFormat, formatTag == 1 || formatTag == 0xFFFE else { return nil }
                return WAVHeaderInfo(channels: channelCount,
                                     sampleRate: Double(sampleRate),
                                     bitsPerSample: bitsPerSample,
                                     dataOffset: UInt64(body))
            } else {
                // Skip unknown chunks (for example LIST) when they are whole.
                guard size >= 0, size < 1_048_576, body + size <= bytes.count else { return nil }
                position = body + size + (size & 1)
            }
        }
        return nil
    }
}
