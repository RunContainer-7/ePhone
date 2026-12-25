//
//  ZipInflate.h
//  ePhone
//
//  Streaming raw-DEFLATE decoder backed by the system zlib. Used by the ZIP
//  extractor so multi-gigabyte firmware archives never sit in memory.
//

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Inflates `compressedSize` bytes of raw DEFLATE data starting at
/// `sourceOffset` of `sourcePath` into a new file at `destinationPath`.
/// The CRC-32 of the written bytes must equal `expectedCRC32`.
/// Returns the number of bytes written, or -1 on failure.
int64_t ephone_inflate_raw(const char *sourcePath,
                           uint64_t sourceOffset,
                           uint64_t compressedSize,
                           const char *destinationPath,
                           uint64_t expectedSize,
                           uint32_t expectedCRC32,
                           const volatile int * _Nullable cancelFlag,
                           char * _Nullable errorBuffer,
                           size_t errorBufferSize);

/// Updates a running IEEE CRC-32 (the checksum stored in ZIP headers) with
/// `length` bytes of `data`. Start with `crc` = 0.
uint32_t ephone_crc32_update(uint32_t crc,
                             const void * _Nullable data,
                             size_t length);

/// Decompresses a single gzip file such as a LuneOS .wic.gz image into a new
/// file at `destinationPath`, streaming through a fixed 256 KiB buffer so the
/// image never sits in memory. Returns the number of bytes written, or -1 on
/// failure.
int64_t ephone_gunzip_file(const char *sourcePath,
                           const char *destinationPath,
                           const volatile int * _Nullable cancelFlag,
                           char * _Nullable errorBuffer,
                           size_t errorBufferSize);

NS_ASSUME_NONNULL_END
