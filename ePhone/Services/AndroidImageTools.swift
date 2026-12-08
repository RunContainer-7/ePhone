//
//  AndroidImageTools.swift
//  ePhone
//
//  Parsers for Android boot images and Android sparse images. Both are needed
//  to turn a downloaded GSI archive into files QEMU can attach.
//

import Foundation

enum AndroidImageError: LocalizedError {
    case bootImageTooSmall
    case bootImageBadMagic
    case bootImageBadGeometry(String)
    case sparseBadHeader
    case sparseBadChunk(String)
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .bootImageTooSmall:
            return "The boot image is too small to contain an Android header."
        case .bootImageBadMagic:
            return "The file is not an Android boot image."
        case .bootImageBadGeometry(let detail):
            return "The boot image geometry is not valid: \(detail)"
        case .sparseBadHeader:
            return "The Android sparse image header is not valid."
        case .sparseBadChunk(let detail):
            return "The Android sparse chunk is not valid: \(detail)"
        case .cannotWrite(let detail):
            return "Cannot write the converted image: \(detail)"
        }
    }
}

/// Parsed Android boot image (header version 0, 1 or 2).
struct AndroidBootImage {
    let kernel: Data
    let ramdisk: Data
    let secondStage: Data
    let commandLine: String
    let pageSize: Int
    let headerVersion: Int

    /// Parses a boot.img. Returns nil when the file is not an Android image.
    static func parse(contentsOf url: URL) throws -> AndroidBootImage? {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 64 else { return nil }
        let magic = data.prefix(8)
        guard magic == Data("ANDROID!".utf8) else { return nil }
        guard data.count >= 1660 else { throw AndroidImageError.bootImageTooSmall }

        let kernelSize = Int(readUInt32(data, 8))
        let ramdiskSize = Int(readUInt32(data, 16))
        let secondSize = Int(readUInt32(data, 24))
        let pageSize = Int(readUInt32(data, 36))
        let headerVersion = Int(readUInt32(data, 40))

        guard pageSize >= 512, pageSize <= 65_536, pageSize.isPowerOfTwo else {
            throw AndroidImageError.bootImageBadGeometry("page size \(pageSize)")
        }
        let maxImage = 512 * 1024 * 1024
        guard kernelSize >= 0, kernelSize < maxImage,
              ramdiskSize >= 0, ramdiskSize < maxImage,
              secondSize >= 0, secondSize < maxImage else {
            throw AndroidImageError.bootImageBadGeometry("component sizes are out of range")
        }
        guard headerVersion <= 4 else {
            throw AndroidImageError.bootImageBadGeometry("header version \(headerVersion) is not supported")
        }

        let kernelOffset = pageSize
        let ramdiskOffset = align(kernelOffset + kernelSize, pageSize)
        let secondOffset = align(ramdiskOffset + ramdiskSize, pageSize)

        guard kernelOffset >= 0, kernelOffset + kernelSize <= data.count,
              ramdiskOffset >= 0, ramdiskOffset + ramdiskSize <= data.count,
              secondOffset >= 0, secondOffset + secondSize <= data.count else {
            throw AndroidImageError.bootImageBadGeometry("the file is shorter than the header says")
        }

        let kernel = data.subdata(in: kernelOffset..<(kernelOffset + kernelSize))
        let ramdisk = data.subdata(in: ramdiskOffset..<(ramdiskOffset + ramdiskSize))
        let second = data.subdata(in: secondOffset..<(secondOffset + secondSize))

        let commandLineData = data.subdata(in: 64..<576)
        let commandLine = String(data: commandLineData, encoding: .utf8)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""

        var extra = ""
        if headerVersion >= 1 {
            let extraData = data.subdata(in: 608..<1632)
            extra = String(data: extraData, encoding: .utf8)?
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0")) ?? ""
        }

        let combined = [commandLine, extra]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return AndroidBootImage(kernel: kernel,
                                ramdisk: ramdisk,
                                secondStage: second,
                                commandLine: combined,
                                pageSize: pageSize,
                                headerVersion: headerVersion)
    }

    private static func align(_ value: Int, _ alignment: Int) -> Int {
        guard alignment > 0 else { return value }
        let remainder = value % alignment
        return remainder == 0 ? value : value + (alignment - remainder)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return data.withUnsafeBytes { buffer in
            UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }
}

private extension Int {
    var isPowerOfTwo: Bool {
        self > 0 && (self & (self - 1)) == 0
    }
}

/// Converter for Android sparse images (`img` files flashed by fastboot).
enum AndroidSparseImage {
    private static let magic: UInt32 = 0xED26FF3A
    private static let chunkRaw: UInt16 = 0xCAC1
    private static let chunkFill: UInt16 = 0xCAC2
    private static let chunkDontCare: UInt16 = 0xCAC3
    private static let chunkCRC: UInt16 = 0xCAC4

    /// True when the file starts with the sparse magic.
    static func isSparse(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let header = try? handle.read(upToCount: 4),
              header.count == 4 else {
            return false
        }
        try? handle.close()
        return header.withUnsafeBytes { buffer in
            UInt32(littleEndian: buffer.loadUnaligned(as: UInt32.self)) == magic
        }
    }

    /// Converts a sparse image into a raw image at `destination`.
    static func convert(_ url: URL, to destination: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        guard let header = try handle.read(upToCount: 28), header.count == 28 else {
            throw AndroidImageError.sparseBadHeader
        }
        guard readU32(header, 0) == magic else {
            throw AndroidImageError.sparseBadHeader
        }
        let fileHeaderSize = Int(readU16(header, 8))
        let chunkHeaderSize = Int(readU16(header, 10))
        let blockSize = Int(readU32(header, 12))
        let totalBlocks = Int(readU32(header, 16))
        let totalChunks = Int(readU32(header, 20))

        guard fileHeaderSize >= 28, chunkHeaderSize >= 12,
              blockSize > 0, totalBlocks > 0,
              totalChunks > 0, totalChunks < 1_000_000 else {
            throw AndroidImageError.sparseBadHeader
        }

        let expectedSize = Int64(totalBlocks) * Int64(blockSize)
        guard expectedSize > 0, expectedSize < 2_000_000_000_000 else {
            throw AndroidImageError.sparseBadHeader
        }

        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: nil) else {
            throw AndroidImageError.cannotWrite("the file was not created")
        }

        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        try handle.seek(toOffset: UInt64(fileHeaderSize))
        var written: Int64 = 0
        let zeroChunk = Data(repeating: 0, count: 1_048_576)

        for chunkIndex in 0..<totalChunks {
            guard let chunkHeader = try handle.read(upToCount: chunkHeaderSize),
                  chunkHeader.count == chunkHeaderSize else {
                throw AndroidImageError.sparseBadChunk("chunk \(chunkIndex) is truncated")
            }
            let type = readU16(chunkHeader, 0)
            let chunkBlocks = Int(readU32(chunkHeader, 4))
            let totalSize = Int(readU32(chunkHeader, 8))
            guard totalSize >= chunkHeaderSize else {
                throw AndroidImageError.sparseBadChunk("chunk \(chunkIndex) has an invalid size")
            }
            let payloadSize = totalSize - chunkHeaderSize
            let chunkBytes = Int64(chunkBlocks) * Int64(blockSize)

            switch type {
            case chunkRaw:
                var remaining = payloadSize
                while remaining > 0 {
                    let wanted = min(remaining, 1_048_576)
                    guard let data = try handle.read(upToCount: wanted), !data.isEmpty else {
                        throw AndroidImageError.sparseBadChunk("raw chunk \(chunkIndex) is truncated")
                    }
                    try output.write(contentsOf: data)
                    remaining -= data.count
                }
                written += chunkBytes
            case chunkFill:
                guard payloadSize >= 4, let pattern = try handle.read(upToCount: 4) else {
                    throw AndroidImageError.sparseBadChunk("fill chunk \(chunkIndex) has no pattern")
                }
                var remaining = payloadSize - 4
                while remaining > 0 {
                    let skipped = min(remaining, 1_048_576)
                    try handle.seek(toOffset: handle.offsetInFile + UInt64(skipped))
                    remaining -= skipped
                }
                var remainingBytes = chunkBytes
                var fillBlock = Data()
                while fillBlock.count < min(blockSize, 1_048_576) {
                    fillBlock.append(pattern)
                }
                fillBlock = fillBlock.prefix(blockSize)
                while remainingBytes > 0 {
                    let part = min(Int64(fillBlock.count), remainingBytes)
                    try output.write(contentsOf: fillBlock.prefix(Int(part)))
                    remainingBytes -= part
                }
                written += chunkBytes
            case chunkDontCare:
                if payloadSize > 0 {
                    try handle.seek(toOffset: handle.offsetInFile + UInt64(payloadSize))
                }
                try output.seek(toOffset: UInt64(max(0, written)))
                try output.write(contentsOf: zeroChunk.prefix(1))
                try output.seek(toOffset: UInt64(max(0, written + chunkBytes - 1)))
                try output.write(contentsOf: Data([0]))
                written += chunkBytes
            case chunkCRC:
                if payloadSize > 0 {
                    try handle.seek(toOffset: handle.offsetInFile + UInt64(payloadSize))
                }
            default:
                throw AndroidImageError.sparseBadChunk("unknown chunk type \(type)")
            }

            if written > expectedSize {
                throw AndroidImageError.sparseBadChunk("the chunks are larger than the declared image")
            }
        }

        try output.truncate(atOffset: UInt64(max(written, 1)))
    }

    private static func readU16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        return data.withUnsafeBytes { buffer in
            UInt16(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }
    }

    private static func readU32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return data.withUnsafeBytes { buffer in
            UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }
}
