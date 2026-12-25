#!/usr/bin/env python3
"""Tests for the raw-DEFLATE ZIP decoder in ePhone/Services/ZipInflate.m.

Compiles the real ZipInflate.m with a small Objective-C driver and checks
valid and damaged streams against Python's zlib. Runs on macOS, where
Foundation and zlib are available.
"""

import os
import shutil
import subprocess
import sys
import tempfile
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

DRIVER = r'''
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ZipInflate.h"

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 4 && strcmp(argv[1], "crc") == 0) {
            FILE *file = fopen(argv[2], "rb");
            if (file == NULL) return 2;
            unsigned long chunk = strtoul(argv[3], NULL, 10);
            if (chunk == 0) return 2;
            unsigned char *buffer = malloc(chunk);
            if (buffer == NULL) return 2;
            uint32_t crc = 0;
            size_t count;
            while ((count = fread(buffer, 1, chunk, file)) > 0) {
                crc = ephone_crc32_update(crc, buffer, count);
            }
            fclose(file);
            free(buffer);
            printf("%08x\n", crc);
            return 0;
        }
        if (argc != 8) {
            fprintf(stderr, "bad arguments\n");
            return 2;
        }
        const char *mode = argv[1];
        uint64_t offset = strtoull(argv[3], NULL, 10);
        uint64_t compressedSize = strtoull(argv[4], NULL, 10);
        const char *out = argv[5];
        uint64_t expectedSize = strtoull(argv[6], NULL, 10);
        uint32_t expectedCRC = (uint32_t)strtoul(argv[7], NULL, 16);
        volatile int cancelFlag = (strcmp(mode, "cancel") == 0) ? 1 : 0;
        const volatile int *cancelPointer = cancelFlag ? &cancelFlag : NULL;
        char error[512];
        error[0] = '\0';
        int64_t written = ephone_inflate_raw(argv[2], offset, compressedSize, out,
                                             expectedSize, expectedCRC,
                                             cancelPointer,
                                             error, sizeof(error));
        if (written < 0) {
            printf("FAIL %s\n", error);
            return 0;
        }
        printf("OK %lld\n", (long long)written);
        return 0;
    }
}
'''


def raw_deflate(data):
    compressor = zlib.compressobj(9, zlib.DEFLATED, -15)
    return compressor.compress(data) + compressor.flush()


def write_bytes(path, data):
    with open(path, "wb") as handle:
        handle.write(data)


def main():
    cc = os.environ.get("CC", "cc")
    workdir = tempfile.mkdtemp(prefix="ephone-zip-crc-")
    try:
        driver = os.path.join(workdir, "driver.m")
        binary = os.path.join(workdir, "zip-crc-driver")
        with open(driver, "w", encoding="utf-8") as handle:
            handle.write(DRIVER)
        subprocess.run([
            cc, "-fobjc-arc", "-O2", "-Wall", "-Wextra",
            "-I", os.path.join(ROOT, "ePhone", "Services"),
            os.path.join(ROOT, "ePhone", "Services", "ZipInflate.m"),
            driver, "-framework", "Foundation", "-lz", "-o", binary,
        ], check=True)

        def run(*args):
            completed = subprocess.run([binary, *args], check=True,
                                       capture_output=True, text=True)
            return completed.stdout.strip()

        payload = b"ePhone ZIP checksum test line\n" * 4096
        compressed = raw_deflate(payload)
        crc = zlib.crc32(payload) & 0xffffffff
        payload_path = os.path.join(workdir, "payload.bin")
        write_bytes(payload_path, payload)
        prefix = b"PRE"
        archive = os.path.join(workdir, "archive.bin")
        write_bytes(archive, prefix + compressed + b"TAIL")
        out = os.path.join(workdir, "out.bin")

        # A valid deflate entry at a non-zero offset inflates and matches.
        result = run("inflate", archive, str(len(prefix)), str(len(compressed)),
                     out, str(len(payload)), "%08x" % crc)
        assert result == "OK %d" % len(payload), result
        with open(out, "rb") as handle:
            assert handle.read() == payload, "unpacked bytes differ"

        # A wrong checksum stops with the checksum error after the stream ends.
        result = run("inflate", archive, str(len(prefix)), str(len(compressed)),
                     out, str(len(payload)), "%08x" % (crc ^ 1))
        assert result.startswith("FAIL The ZIP entry checksum is wrong"), result

        # Cancel stops before the checksum check.
        result = run("cancel", archive, str(len(prefix)), str(len(compressed)),
                     out, str(len(payload)), "%08x" % crc)
        assert result == "FAIL Cancelled.", result

        # A stream that ends before the entry does fails.
        truncated = os.path.join(workdir, "truncated.bin")
        half = compressed[: max(1, len(compressed) // 2)]
        write_bytes(truncated, half)
        result = run("inflate", truncated, "0", str(len(half)), out,
                     str(len(payload)), "%08x" % crc)
        assert result.startswith("FAIL "), result

        # An entry larger than the size in the header fails.
        result = run("inflate", archive, str(len(prefix)), str(len(compressed)),
                     out, str(len(payload) - 100), "%08x" % crc)
        assert result.startswith("FAIL Size mismatch"), result

        # An empty deflate entry passes with a zero checksum.
        empty_compressed = raw_deflate(b"")
        empty_archive = os.path.join(workdir, "empty.bin")
        write_bytes(empty_archive, empty_compressed)
        result = run("inflate", empty_archive, "0", str(len(empty_compressed)),
                     out, "0", "00000000")
        assert result == "OK 0", result
        assert os.path.getsize(out) == 0, "empty entry is not empty"

        # The incremental CRC helper matches zlib for several chunk sizes.
        for chunk in (1, 7, 4096, 1 << 20):
            got = run("crc", payload_path, str(chunk))
            assert got == "%08x" % crc, (chunk, got)

        print("zip crc tests passed: valid, wrong checksum, cancel, truncated,"
              " size mismatch, empty entry, incremental crc")
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except (AssertionError, subprocess.CalledProcessError) as error:
        print("zip crc test failed:", error, file=sys.stderr)
        sys.exit(1)
