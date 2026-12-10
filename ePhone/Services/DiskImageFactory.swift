//
//  DiskImageFactory.swift
//  ePhone
//
//  Creates empty virtual disks: sparse raw NAND/NOR images and empty QCOW2
//  v3 overlay containers for snapshots and user data.
//

import Foundation

enum DiskImageError: LocalizedError {
    case cannotCreate(String)
    case invalidSize(Int64)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotCreate(let detail):
            return "Cannot create the disk image: \(detail)"
        case .invalidSize(let size):
            return "The disk size \(size) bytes is not valid."
        case .writeFailed(let detail):
            return "Cannot write the disk image: \(detail)"
        }
    }
}

enum DiskImageFactory {
    /// QCOW2 v3 header length in bytes.
    private static let qcow2HeaderLength = 104
    private static let qcow2Magic: UInt32 = 0x514649FB
    private static let qcow2RefcountOrder: UInt32 = 4

    /// Creates a sparse raw disk of `sizeBytes` (NAND / NOR / user data).
    static func createSparseRawDisk(at url: URL, sizeBytes: Int64) throws {
        guard sizeBytes > 0, sizeBytes < 2_199_023_255_552 else {
            throw DiskImageError.invalidSize(sizeBytes)
        }

        try AppPaths.ensureDirectory(url.deletingLastPathComponent())
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
        guard manager.createFile(atPath: url.path, contents: nil, attributes: nil) else {
            throw DiskImageError.cannotCreate("the file was not created")
        }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        do {
            try handle.truncate(atOffset: UInt64(sizeBytes))
        } catch {
            throw DiskImageError.writeFailed(error.localizedDescription)
        }
    }

    /// Writes a valid, empty QCOW2 v3 image with the requested virtual size.
    ///
    /// Layout:
    ///   cluster 0              header
    ///   next clusters          refcount table
    ///   next clusters          refcount blocks
    ///   next clusters          L1 table
    ///
    /// No guest data cluster is allocated, so the file stays small even for a
    /// large virtual disk.
    static func createQCOW2Disk(at url: URL, virtualSizeBytes: Int64, clusterBits: Int = 16) throws {
        guard virtualSizeBytes > 0, virtualSizeBytes < 2_000_000_000_000 else {
            throw DiskImageError.invalidSize(virtualSizeBytes)
        }
        guard clusterBits >= 9, clusterBits <= 21 else {
            throw DiskImageError.invalidSize(Int64(clusterBits))
        }

        let clusterSize = 1 << clusterBits
        let totalClusters = (virtualSizeBytes + Int64(clusterSize) - 1) / Int64(clusterSize)
        let l1EntriesPerCluster = clusterSize / 8
        let l1Size = (totalClusters + Int64(l1EntriesPerCluster) - 1) / Int64(l1EntriesPerCluster)
        let l1Clusters = max(Int64(1), (l1Size * 8 + Int64(clusterSize) - 1) / Int64(clusterSize))

        let refBlockCapacity = Int64(clusterSize / 2)
        var refBlockCount = max(Int64(1), totalClusters / refBlockCapacity + (totalClusters % refBlockCapacity == 0 ? 0 : 1))
        var refTableClusters = max(Int64(1), (refBlockCount * 8 + Int64(clusterSize) - 1) / Int64(clusterSize))
        var allocatedClusters = Int64(1) + refTableClusters + refBlockCount + l1Clusters

        for _ in 0..<8 {
            let coveredClusters = totalClusters + allocatedClusters
            var blocks = coveredClusters / refBlockCapacity
            if coveredClusters % refBlockCapacity != 0 {
                blocks += 1
            }
            blocks = max(blocks, 1)

            var tableClusters = (blocks * 8 + Int64(clusterSize) - 1) / Int64(clusterSize)
            tableClusters = max(tableClusters, 1)

            let newAllocated = Int64(1) + tableClusters + blocks + l1Clusters
            if blocks == refBlockCount && tableClusters == refTableClusters && newAllocated == allocatedClusters {
                break
            }
            refBlockCount = blocks
            refTableClusters = tableClusters
            allocatedClusters = newAllocated
        }

        let refcountTableOffset = Int64(clusterSize)
        let refcountBlocksOffset = refcountTableOffset + refTableClusters * Int64(clusterSize)
        let l1TableOffset = refcountBlocksOffset + refBlockCount * Int64(clusterSize)
        let fileSize = l1TableOffset + l1Clusters * Int64(clusterSize)

        var header = Data()
        header.appendUInt32(qcow2Magic)
        header.appendUInt32(3)                                  // version
        header.appendUInt64(0)                                  // backing_file_offset
        header.appendUInt32(0)                                  // backing_file_size
        header.appendUInt32(UInt32(clusterBits))                // cluster_bits
        header.appendUInt64(UInt64(virtualSizeBytes))           // size
        header.appendUInt32(0)                                  // crypt_method
        header.appendUInt32(UInt32(l1Size))                     // l1_size
        header.appendUInt64(UInt64(l1TableOffset))              // l1_table_offset
        header.appendUInt64(UInt64(refcountTableOffset))        // refcount_table_offset
        header.appendUInt32(UInt32(refTableClusters))           // refcount_table_clusters
        header.appendUInt32(0)                                  // nb_snapshots
        header.appendUInt64(0)                                  // snapshots_offset
        header.appendUInt64(0)                                  // incompatible_features
        header.appendUInt64(0)                                  // compatible_features
        header.appendUInt64(0)                                  // autoclear_features
        header.appendUInt32(qcow2RefcountOrder)                 // refcount_order
        header.appendUInt32(UInt32(qcow2HeaderLength))          // header_length

        guard header.count == qcow2HeaderLength else {
            throw DiskImageError.writeFailed("The QCOW2 header has the wrong size.")
        }

        var headerCluster = Data(count: clusterSize)
        headerCluster.replaceSubrange(0..<header.count, with: header)

        var refcountTable = Data(count: Int(refTableClusters) * clusterSize)
        for blockIndex in 0..<Int(refBlockCount) {
            let entryOffset = blockIndex * 8
            guard entryOffset + 8 <= refcountTable.count else {
                throw DiskImageError.writeFailed("The refcount table is too small.")
            }
            let blockOffset = refcountBlocksOffset + Int64(blockIndex) * Int64(clusterSize)
            refcountTable.replaceSubrange(entryOffset..<(entryOffset + 8),
                                          with: encodeUInt64(UInt64(blockOffset)))
        }

        var refcountBlocks = Data(count: Int(refBlockCount) * clusterSize)
        for clusterIndex in 0..<Int(allocatedClusters) {
            let blockIndex = clusterIndex / Int(refBlockCapacity)
            let entryIndex = clusterIndex % Int(refBlockCapacity)
            let byteOffset = blockIndex * clusterSize + entryIndex * 2
            guard byteOffset + 2 <= refcountBlocks.count else {
                throw DiskImageError.writeFailed("The refcount block is too small.")
            }
            refcountBlocks.replaceSubrange(byteOffset..<(byteOffset + 2), with: encodeUInt16(1))
        }

        let l1Table = Data(count: Int(l1Clusters) * clusterSize)

        try AppPaths.ensureDirectory(url.deletingLastPathComponent())
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
        guard manager.createFile(atPath: url.path, contents: nil, attributes: nil) else {
            throw DiskImageError.cannotCreate("the file was not created")
        }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        do {
            try handle.write(contentsOf: headerCluster)
            try handle.write(contentsOf: refcountTable)
            try handle.write(contentsOf: refcountBlocks)
            try handle.write(contentsOf: l1Table)
            try handle.truncate(atOffset: UInt64(fileSize))
        } catch {
            throw DiskImageError.writeFailed(error.localizedDescription)
        }
    }

    /// Ensures a disk exists at the path, creating a sparse raw file when missing.
    static func ensureDisk(at url: URL, minimumSizeBytes: Int64) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            return
        }
        try createSparseRawDisk(at: url, sizeBytes: minimumSizeBytes)
    }

    // MARK: - Encoding helpers

    private static func encodeUInt16(_ value: UInt16) -> Data {
        var littleEndian = value.littleEndian
        return Data(bytes: &littleEndian, count: 2)
    }

    private static func encodeUInt64(_ value: UInt64) -> Data {
        var bigEndian = value.bigEndian
        return Data(bytes: &bigEndian, count: 8)
    }
}

private extension Data {
    mutating func appendUInt32(_ value: UInt32) {
        var bigEndian = value.bigEndian
        append(Data(bytes: &bigEndian, count: 4))
    }

    mutating func appendUInt64(_ value: UInt64) {
        var bigEndian = value.bigEndian
        append(Data(bytes: &bigEndian, count: 8))
    }
}
