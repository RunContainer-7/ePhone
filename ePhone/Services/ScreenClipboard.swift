//
//  ScreenClipboard.swift
//  ePhone
//
//  Clipboard helpers for the emulator screens. On-device text recognition
//  (Vision) copies text from a phone screen to the iPhone clipboard, and
//  PasteKeyboard types iPhone clipboard text into a QEMU phone with the
//  monitor's sendkey command.
//

import Foundation
import UIKit
import Vision
import CoreGraphics

/// Errors from the on-device screen text reader.
enum ScreenClipboardError: LocalizedError {
    case noImage

    var errorDescription: String? {
        switch self {
        case .noImage:
            return "The phone screen could not be read."
        }
    }
}

/// Reads visible text from a phone frame with Vision on the device.
enum ScreenTextRecognizer {
    /// Recognises text in a CGImage off the main thread and returns the lines
    /// top to bottom, joined with newlines. The completion runs on the main
    /// queue. An image with no text returns an empty string.
    static func recognize(cgImage: CGImage,
                          completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["en-US"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
                let observations = request.results ?? []
                // Vision uses a bottom-left origin, so the highest maxY is the
                // top line of the screen. Lines on the same height are read
                // left to right.
                let sorted = observations.sorted { first, second in
                    let firstY = first.boundingBox.maxY
                    let secondY = second.boundingBox.maxY
                    if abs(firstY - secondY) > 0.01 {
                        return firstY > secondY
                    }
                    return first.boundingBox.minX < second.boundingBox.minX
                }
                let lines = sorted.compactMap { $0.topCandidates(1).first?.string }
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let text = lines.joined(separator: "\n")
                DispatchQueue.main.async { completion(.success(text)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    /// Recognises text in guest pixels (BGRA when pixelFormat is 0, RGBA when
    /// pixelFormat is 1, 4 bytes per pixel). The completion runs on the main
    /// queue.
    static func recognize(pixels: [UInt8], width: Int, height: Int,
                          bytesPerRow: Int, pixelFormat: Int32,
                          completion: @escaping (Result<String, Error>) -> Void) {
        guard let image = makeImage(pixels: pixels, width: width, height: height,
                                    bytesPerRow: bytesPerRow, pixelFormat: pixelFormat) else {
            DispatchQueue.main.async { completion(.failure(ScreenClipboardError.noImage)) }
            return
        }
        recognize(cgImage: image, completion: completion)
    }

    /// Builds an opaque CGImage from guest pixels. Returns nil when the buffer
    /// is too small or the size is not valid.
    private static func makeImage(pixels: [UInt8], width: Int, height: Int,
                                  bytesPerRow: Int, pixelFormat: Int32) -> CGImage? {
        guard width > 0, height > 0, width <= 8192, height <= 8192,
              bytesPerRow >= width * 4, pixels.count >= bytesPerRow * height else {
            return nil
        }

        let alphaInfo: CGImageAlphaInfo = pixelFormat == 1 ? .premultipliedLast : .premultipliedFirst
        let byteOrder: CGBitmapInfo = pixelFormat == 1 ? CGBitmapInfo.byteOrder32Big : CGBitmapInfo.byteOrder32Little
        let bitmapInfo = CGBitmapInfo(rawValue: alphaInfo.rawValue).union(byteOrder)

        // The alpha byte of a guest frame can be 0 (XRGB/XBGR surfaces), which
        // would make the picture fully transparent. Force every pixel opaque.
        var opaque = pixels
        var alphaIndex = 3
        while alphaIndex < opaque.count {
            opaque[alphaIndex] = 255
            alphaIndex += 4
        }

        var image: CGImage?
        opaque.withUnsafeBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(data: UnsafeMutableRawPointer(mutating: base),
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: bitmapInfo.rawValue) else {
                return
            }
            image = context.makeImage()
        }
        return image
    }
}

/// Types iPhone clipboard text into a running QEMU guest. The app starts QEMU
/// with its monitor (HMP) on a UNIX socket, and the monitor sendkey command
/// presses the keys of a US keyboard layout. The guest needs a focused text
/// box. Text goes out on a serial background queue.
enum PasteKeyboard {
    /// Characters typed per paste, so a huge clipboard never keeps typing for
    /// minutes.
    static let maximumCharacters = 2000
    /// Gap between two keys, in microseconds. Each key is held for 5 ms and
    /// the next key waits a little longer so the guest sees each press.
    private static let keyInterval: useconds_t = 25_000
    /// Serial queue for paste jobs: one job at a time, never the main thread.
    private static let queue = DispatchQueue(label: "ephone.clipboard.paste")

    /// Types text into the running QEMU guest through its monitor socket.
    /// Characters with no US keyboard key are skipped. Typing stops when the
    /// machine stops or the monitor closes. The completion runs on the main
    /// queue with the number of typed characters, the number of skipped
    /// characters, whether the machine stopped mid-paste and whether the
    /// monitor connection was made.
    static func type(text: String,
                     socketPath: String,
                     completion: @escaping (_ typed: Int, _ skipped: Int, _ stopped: Bool, _ connected: Bool) -> Void) {
        let characters = Array(text.prefix(maximumCharacters))
        queue.async {
            guard let monitor = MonitorConnection(path: socketPath) else {
                DispatchQueue.main.async { completion(0, 0, false, false) }
                return
            }
            defer { monitor.close() }
            var typed = 0
            var skipped = 0
            var stopped = false
            for character in characters {
                if ephone_qemu_is_running() != 1 || monitor.isClosed {
                    stopped = true
                    break
                }
                guard let key = keyName(for: character) else {
                    skipped += 1
                    continue
                }
                if !monitor.send("sendkey \(key) 5\n") {
                    stopped = true
                    break
                }
                monitor.drain()
                typed += 1
                usleep(keyInterval)
            }
            monitor.drain()
            DispatchQueue.main.async { completion(typed, skipped, stopped, true) }
        }
    }

    /// QEMU sendkey name for one character, or nil when the US keyboard has
    /// no key for it (for example letters with accents or emoji).
    static func keyName(for character: Character) -> String? {
        switch character {
        case "a"..."z":
            return String(character)
        case "A"..."Z":
            return "shift-\(String(character).lowercased())"
        case "0"..."9":
            return String(character)
        case "!":
            return "shift-1"
        case "@":
            return "shift-2"
        case "#":
            return "shift-3"
        case "$":
            return "shift-4"
        case "%":
            return "shift-5"
        case "^":
            return "shift-6"
        case "&":
            return "shift-7"
        case "*":
            return "shift-8"
        case "(":
            return "shift-9"
        case ")":
            return "shift-0"
        case " ":
            return "spc"
        case ".":
            return "dot"
        case ",":
            return "comma"
        case "/":
            return "slash"
        case "\\":
            return "backslash"
        case "-":
            return "minus"
        case "=":
            return "equal"
        case ";":
            return "semicolon"
        case "'":
            return "apostrophe"
        case "`":
            return "grave_accent"
        case "[":
            return "bracket_left"
        case "]":
            return "bracket_right"
        case "\n", "\r", "\r\n":
            return "ret"
        case "\t":
            return "tab"
        default:
            return nil
        }
    }
}

/// Minimal client for QEMU's monitor socket: connects to the UNIX socket,
/// writes HMP commands and drops the replies so the monitor never stalls.
private final class MonitorConnection {
    private var fd: Int32 = -1

    init?(path: String) {
        let bytes = Array(path.utf8)
        var address = sockaddr_un()
        let maxLength = MemoryLayout.size(ofValue: address.sun_path) - 1
        guard bytes.count <= maxLength else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
        }
        // QEMU binds the socket while the machine starts. Try for about one
        // second before giving up.
        for attempt in 0..<20 {
            let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
            if socketFD < 0 { return nil }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socketFD, $0, size) }
            }
            if result == 0 {
                fd = socketFD
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                return
            }
            Darwin.close(socketFD)
            if attempt < 19 { usleep(50_000) }
        }
        return nil
    }

    var isClosed: Bool { fd < 0 }

    /// Writes one HMP command. Returns false when the socket is closed.
    func send(_ command: String) -> Bool {
        guard fd >= 0 else { return false }
        let bytes = Array(command.utf8)
        var sent = 0
        var tries = 0
        while sent < bytes.count {
            let written = bytes[sent...].withUnsafeBytes { raw in
                write(fd, raw.baseAddress, raw.count)
            }
            if written > 0 {
                sent += written
            } else if written < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) {
                tries += 1
                if tries > 200 { return false }
                usleep(1_000)
            } else {
                return false
            }
        }
        return true
    }

    /// Reads and drops the monitor replies so its output buffer never fills.
    func drain() {
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 2048)
        for _ in 0..<16 {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 { break }
        }
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }
}

