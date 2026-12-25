//
//  ZipInflate.m
//  ePhone
//

#import "ZipInflate.h"

#import <errno.h>
#import <stdio.h>
#import <string.h>
#import <zlib.h>

static void ephoneSetInflateError(char *buffer, size_t size, NSString *message) {
    if (buffer == NULL || size == 0) {
        return;
    }
    snprintf(buffer, size, "%s", message.UTF8String ?: "Inflate failed.");
}

/* A full disk gets its own message, because the same write code also fails
   for other reasons. The Swift layer turns messages that start with "Not
   enough free space" into a free-space error, not a decompression error. */
static void ephoneSetWriteError(char *buffer, size_t size, int errorNumber, NSString *fallback) {
    if (errorNumber == ENOSPC || errorNumber == EDQUOT) {
        ephoneSetInflateError(buffer, size, @"Not enough free space to unpack the image. Free some space and try again.");
    } else {
        ephoneSetInflateError(buffer, size, fallback);
    }
}

uint32_t ephone_crc32_update(uint32_t crc, const void *data, size_t length) {
    if (data == NULL || length == 0) {
        return crc;
    }
    return (uint32_t)crc32((uLong)crc, (const Bytef *)data, (uInt)length);
}

int64_t ephone_inflate_raw(const char *sourcePath,
                           uint64_t sourceOffset,
                           uint64_t compressedSize,
                           const char *destinationPath,
                           uint64_t expectedSize,
                           uint32_t expectedCRC32,
                           const volatile int *cancelFlag,
                           char *errorBuffer,
                           size_t errorBufferSize) {
    if (sourcePath == NULL || destinationPath == NULL) {
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Missing source or destination path.");
        return -1;
    }

    FILE *source = fopen(sourcePath, "rb");
    if (source == NULL) {
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cannot open the archive.");
        return -1;
    }

    if (fseeko(source, (off_t)sourceOffset, SEEK_SET) != 0) {
        fclose(source);
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cannot seek inside the archive.");
        return -1;
    }

    errno = 0;
    FILE *destination = fopen(destinationPath, "wb");
    if (destination == NULL) {
        int openError = errno;
        fclose(source);
        ephoneSetWriteError(errorBuffer, errorBufferSize, openError, @"Cannot create the output file.");
        return -1;
    }

    const size_t bufferSize = 256 * 1024;
    uint8_t *input = malloc(bufferSize);
    uint8_t *output = malloc(bufferSize);
    if (input == NULL || output == NULL) {
        free(input);
        free(output);
        fclose(source);
        fclose(destination);
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Out of memory for the inflate buffers.");
        return -1;
    }

    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    stream.zalloc = Z_NULL;
    stream.zfree = Z_NULL;
    stream.opaque = Z_NULL;

    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) {
        free(input);
        free(output);
        fclose(source);
        fclose(destination);
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"zlib could not start.");
        return -1;
    }

    uint64_t remaining = compressedSize;
    uint64_t written = 0;
    uint32_t crc = 0;
    int result = Z_OK;
    int failure = 0;

    while (1) {
        if (cancelFlag != NULL && *cancelFlag != 0) {
            failure = 1;
            ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cancelled.");
            break;
        }
        if (stream.avail_in == 0 && remaining > 0) {
            size_t wanted = (size_t)MIN(remaining, (uint64_t)bufferSize);
            size_t received = fread(input, 1, wanted, source);
            if (received == 0) {
                failure = 1;
                ephoneSetInflateError(errorBuffer, errorBufferSize, @"The archive ended before the entry did.");
                break;
            }
            remaining -= received;
            stream.next_in = input;
            stream.avail_in = (uInt)received;
        }

        stream.next_out = output;
        stream.avail_out = (uInt)bufferSize;

        result = inflate(&stream, Z_NO_FLUSH);
        if (result != Z_OK && result != Z_STREAM_END) {
            failure = 1;
            NSString *message = [NSString stringWithFormat:@"Inflate failed with zlib status %d.", result];
            ephoneSetInflateError(errorBuffer, errorBufferSize, message);
            break;
        }

        size_t produced = bufferSize - stream.avail_out;
        if (expectedSize > 0 && (written > expectedSize || (uint64_t)produced > expectedSize - written)) {
            /* Stop a lying header before the file fills the disk. */
            failure = 1;
            NSString *message = [NSString stringWithFormat:
                @"Size mismatch: expected %llu bytes, the data is larger.", expectedSize];
            ephoneSetInflateError(errorBuffer, errorBufferSize, message);
            break;
        }
        if (produced > 0) {
            errno = 0;
            if (fwrite(output, 1, produced, destination) != produced) {
                failure = 1;
                ephoneSetWriteError(errorBuffer, errorBufferSize, errno, @"Cannot write the extracted file.");
                break;
            }
            crc = ephone_crc32_update(crc, output, produced);
            written += produced;
        }

        if (result == Z_STREAM_END) {
            break;
        }

        if (stream.avail_in == 0 && remaining == 0) {
            failure = 1;
            ephoneSetInflateError(errorBuffer, errorBufferSize, @"The DEFLATE stream is incomplete.");
            break;
        }
    }

    inflateEnd(&stream);
    free(input);
    free(output);
    fclose(source);

    errno = 0;
    int flushFailed = fflush(destination) != 0;
    int flushError = errno;
    errno = 0;
    int closeFailed = fclose(destination) != 0;
    int closeError = errno;
    if (flushFailed || closeFailed) {
        ephoneSetWriteError(errorBuffer, errorBufferSize, flushFailed ? flushError : closeError,
                            @"Cannot close the extracted file.");
        return -1;
    }

    if (failure) {
        return -1;
    }

    if (expectedSize > 0 && written != expectedSize) {
        NSString *message = [NSString stringWithFormat:
            @"Size mismatch: expected %llu bytes, wrote %llu bytes.", expectedSize, written];
        ephoneSetInflateError(errorBuffer, errorBufferSize, message);
        return -1;
    }

    if (crc != expectedCRC32) {
        NSString *message = [NSString stringWithFormat:
            @"The ZIP entry checksum is wrong (expected %08x, got %08x).", expectedCRC32, crc];
        ephoneSetInflateError(errorBuffer, errorBufferSize, message);
        return -1;
    }

    return (int64_t)written;
}

int64_t ephone_gunzip_file(const char *sourcePath,
                           const char *destinationPath,
                           const volatile int *cancelFlag,
                           char *errorBuffer,
                           size_t errorBufferSize) {
    if (sourcePath == NULL || destinationPath == NULL) {
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Missing source or destination path.");
        return -1;
    }

    gzFile source = gzopen(sourcePath, "rb");
    if (source == NULL) {
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cannot open the archive.");
        return -1;
    }

    errno = 0;
    FILE *destination = fopen(destinationPath, "wb");
    if (destination == NULL) {
        int openError = errno;
        gzclose(source);
        ephoneSetWriteError(errorBuffer, errorBufferSize, openError, @"Cannot create the output file.");
        return -1;
    }

    const size_t bufferSize = 256 * 1024;
    uint8_t *buffer = malloc(bufferSize);
    if (buffer == NULL) {
        fclose(destination);
        gzclose(source);
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Out of memory for the inflate buffers.");
        return -1;
    }

    uint64_t written = 0;
    int failure = 0;
    for (;;) {
        if (cancelFlag != NULL && *cancelFlag != 0) {
            ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cancelled.");
            failure = 1;
            break;
        }
        int received = gzread(source, buffer, (unsigned int)bufferSize);
        if (received < 0) {
            int zlibError = 0;
            const char *message = gzerror(source, &zlibError);
            NSString *detail = [NSString stringWithFormat:@"The gzip file is damaged: %s",
                                message != NULL ? message : "zlib error"];
            ephoneSetInflateError(errorBuffer, errorBufferSize, detail);
            failure = 1;
            break;
        }
        if (received == 0) {
            break;
        }
        errno = 0;
        if (fwrite(buffer, 1, (size_t)received, destination) != (size_t)received) {
            ephoneSetWriteError(errorBuffer, errorBufferSize, errno, @"Cannot write the extracted file.");
            failure = 1;
            break;
        }
        written += (uint64_t)received;
    }

    free(buffer);

    errno = 0;
    int flushFailed = fflush(destination) != 0;
    int flushError = errno;
    errno = 0;
    int closeFailed = fclose(destination) != 0;
    int closeError = errno;
    if (!failure && (flushFailed || closeFailed)) {
        ephoneSetWriteError(errorBuffer, errorBufferSize, flushFailed ? flushError : closeError,
                            @"Cannot close the extracted file.");
        failure = 1;
    }

    int closeStatus = gzclose(source);
    if (!failure && closeStatus != Z_OK) {
        ephoneSetInflateError(errorBuffer, errorBufferSize,
                              @"The gzip checksum or trailer is wrong. The file is damaged.");
        failure = 1;
    }

    if (failure) {
        return -1;
    }
    return (int64_t)written;
}
