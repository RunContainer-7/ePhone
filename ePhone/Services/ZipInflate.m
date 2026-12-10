//
//  ZipInflate.m
//  ePhone
//

#import "ZipInflate.h"

#import <stdio.h>
#import <string.h>
#import <zlib.h>

static void ephoneSetInflateError(char *buffer, size_t size, NSString *message) {
    if (buffer == NULL || size == 0) {
        return;
    }
    snprintf(buffer, size, "%s", message.UTF8String ?: "Inflate failed.");
}

int64_t ephone_inflate_raw(const char *sourcePath,
                           uint64_t sourceOffset,
                           uint64_t compressedSize,
                           const char *destinationPath,
                           uint64_t expectedSize,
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

    FILE *destination = fopen(destinationPath, "wb");
    if (destination == NULL) {
        fclose(source);
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cannot create the output file.");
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
    int result = Z_OK;
    int failure = 0;

    while (1) {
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
        if (produced > 0) {
            if (fwrite(output, 1, produced, destination) != produced) {
                failure = 1;
                ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cannot write the extracted file.");
                break;
            }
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

    if (fflush(destination) != 0 || fclose(destination) != 0) {
        ephoneSetInflateError(errorBuffer, errorBufferSize, @"Cannot close the extracted file.");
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

    return (int64_t)written;
}
