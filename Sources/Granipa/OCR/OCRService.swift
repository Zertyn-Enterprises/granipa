import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Vision
import os

enum OCRService {
    private static let log = Logger(subsystem: "com.zertyn.granipa", category: "ocr")
    private static let inFlight = Mutex(false)

    private enum CaptureOutcome: Sendable {
        case captured
        case cancelled
        case failed(String)
    }

    struct TextBlock: Sendable {
        let text: String
        let box: CGRect
    }

    static func captureAndCopy() async {
        let acquired = inFlight.withLock { active -> Bool in
            if active { return false }
            active = true
            return true
        }
        guard acquired else { return }
        defer { inFlight.withLock { $0 = false } }

        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("granipa-ocr-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: path) }

        switch await runScreencapture(to: path) {
        case .cancelled:
            return
        case .failed(let message):
            log.error("screencapture failed: \(message, privacy: .public)")
            await MainActor.run {
                ToastController.shared.show(message, style: .warning)
            }
            return
        case .captured:
            break
        }

        let result = await recognizeText(in: path)
        await MainActor.run {
            switch result {
            case .success(let text) where !text.isEmpty:
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                ToastController.shared.show("Copied text to clipboard")
            case .success:
                if !CGPreflightScreenCaptureAccess() {
                    ToastController.shared.show(
                        "No text found — check Screen Recording permission", style: .warning)
                } else {
                    ToastController.shared.show("No text found", style: .warning)
                }
            case .failure(let error):
                log.error("Vision OCR failed: \(error.localizedDescription, privacy: .public)")
                ToastController.shared.show("OCR failed: \(error.localizedDescription)", style: .warning)
            }
        }
    }

    /// Maps user locale hints (e.g. `es-MX`, `zh-CN`, `fil-PH`) to the exact
    /// identifiers reported by `VNRecognizeTextRequest.supportedRecognitionLanguages()`.
    /// Passing unsupported region variants directly can make Vision fail.
    static func resolveRecognitionLanguages(
        preferred: [String], supported: [String]
    ) -> [String] {
        guard !supported.isEmpty else { return ["en-US"] }
        var resolved: [String] = []
        var seen = Set<String>()
        for raw in preferred {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            let exact = supported.first { $0.lowercased() == lower }
            let code = LanguageDetection.languageCode(of: trimmed)
            let byLanguage = supported.first { LanguageDetection.languageCode(of: $0) == code }
            if let match = exact ?? byLanguage, seen.insert(match).inserted {
                resolved.append(match)
            }
        }
        return resolved.isEmpty ? [supported.first { $0.hasPrefix("en") } ?? supported[0]] : resolved
    }

    /// Groups Vision text observations (normalized bottom-left origin) into visual
    /// reading lines from top to bottom, joining same-line boxes with spaces.
    static func layoutObservations(_ items: [TextBlock]) -> String {
        let nonEmpty = items.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !nonEmpty.isEmpty else { return "" }
        let sorted = nonEmpty.sorted { lhs, rhs in
            if abs(lhs.box.midY - rhs.box.midY) > 0.001 {
                return lhs.box.midY > rhs.box.midY
            }
            return lhs.box.minX < rhs.box.minX
        }
        var lines: [[TextBlock]] = []
        for item in sorted {
            if let lastIndex = lines.indices.last {
                let anchor = lines[lastIndex]
                let avgMidY = anchor.reduce(0.0) { $0 + $1.box.midY } / Double(anchor.count)
                let avgHeight = anchor.reduce(0.0) { $0 + $1.box.height } / Double(anchor.count)
                let tolerance = max(0.008, min(avgHeight, item.box.height) * 0.55)
                if abs(item.box.midY - avgMidY) <= tolerance {
                    lines[lastIndex].append(item)
                    continue
                }
            }
            lines.append([item])
        }
        return lines
            .map { line in
                line.sorted { $0.box.minX < $1.box.minX }
                    .map(\.text)
                    .joined(separator: " ")
            }
            .joined(separator: "\n")
    }

    private final class ScreencaptureHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func attach(_ process: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            self.process = process
            return true
        }

        func clear() {
            lock.lock()
            process = nil
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let proc = process
            lock.unlock()
            if let proc, proc.isRunning {
                proc.terminate()
            }
        }
    }

    private static func runScreencapture(to path: URL) async -> CaptureOutcome {
        let handle = ScreencaptureHandle()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    process.arguments = ["-i", "-x", "-t", "png", path.path]
                    let stderrPipe = Pipe()
                    process.standardError = stderrPipe
                    process.standardOutput = FileHandle.nullDevice

                    guard handle.attach(process) else {
                        continuation.resume(returning: .cancelled)
                        return
                    }
                    do {
                        try process.run()
                    } catch {
                        handle.clear()
                        continuation.resume(
                            returning: .failed("Couldn't start screen capture: \(error.localizedDescription)"))
                        return
                    }
                    try? stderrPipe.fileHandleForWriting.close()
                    let stderrData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
                    process.waitUntilExit()
                    handle.clear()

                    let exists = FileManager.default.fileExists(atPath: path.path)
                    if exists {
                        let size = (try? FileManager.default.attributesOfItem(atPath: path.path)[.size] as? NSNumber)?.intValue ?? 0
                        continuation.resume(returning: size > 0 ? .captured : .cancelled)
                        return
                    }
                    let stderr = String(decoding: stderrData, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if process.terminationStatus != 0, !stderr.isEmpty {
                        continuation.resume(returning: .failed("Screen capture failed: \(stderr)"))
                    } else {
                        continuation.resume(returning: .cancelled)
                    }
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    static func recognizeText(in url: URL) async -> Result<String, Error> {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let cgImage = loadCGImage(from: url) else {
                    continuation.resume(
                        returning: .failure(
                            NSError(
                                domain: "Granipa.OCR", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Could not decode screenshot."])))
                    return
                }
                let prepared = prepareImageForOCR(cgImage)
                var preferred = LanguageDetection.parseProbeLocales(
                    UserDefaults.standard.string(forKey: "probeLocales"))
                if !preferred.contains(where: { LanguageDetection.languageCode(of: $0) == "en" }) {
                    preferred.append("en-US")
                }

                // Pass 1: accurate with automatic language detection + matched hints.
                do {
                    let text = try performOCR(
                        on: prepared, preferred: preferred,
                        usesLanguageCorrection: true, autoDetect: true)
                    if !text.isEmpty {
                        continuation.resume(returning: .success(text))
                        return
                    }
                } catch {
                    log.warning("OCR pass 1 failed, retrying defaults: \(error.localizedDescription, privacy: .public)")
                    if let fallback = try? performOCR(
                        on: prepared, preferred: nil,
                        usesLanguageCorrection: true, autoDetect: true),
                        !fallback.isEmpty
                    {
                        continuation.resume(returning: .success(fallback))
                        return
                    }
                }

                // Pass 2: disable language correction for short codes, URLs, IDs, or tiny labels.
                do {
                    let raw = try performOCR(
                        on: prepared, preferred: preferred,
                        usesLanguageCorrection: false, autoDetect: true)
                    if !raw.isEmpty {
                        continuation.resume(returning: .success(raw))
                        return
                    }
                    // Pass 3: if original wasn't already upscaled, retry at 2x for small 1x text.
                    if prepared === cgImage,
                        max(cgImage.width, cgImage.height) <= 1_600,
                        let upscaled = upscaleWithPadding(cgImage, scale: 2, padding: 24)
                    {
                        let text = try performOCR(
                            on: upscaled, preferred: nil,
                            usesLanguageCorrection: false, autoDetect: true)
                        continuation.resume(returning: .success(text))
                        return
                    }
                    continuation.resume(returning: .success(""))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
    }

    private static func performOCR(
        on image: CGImage,
        preferred: [String]?,
        usesLanguageCorrection: Bool,
        autoDetect: Bool
    ) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = usesLanguageCorrection
        request.automaticallyDetectsLanguage = autoDetect
        request.minimumTextHeight = 0
        if let preferred {
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            request.recognitionLanguages = resolveRecognitionLanguages(
                preferred: preferred, supported: supported)
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        let blocks = observations.compactMap { observation -> TextBlock? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return TextBlock(text: text, box: observation.boundingBox)
        }
        return layoutObservations(blocks)
    }

    private static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Tiny crops (single word, menu item, URL, 1x monitor label) often miss
    /// Vision's detector without padding and upscaling.
    private static func prepareImageForOCR(_ image: CGImage) -> CGImage {
        let minDim = min(image.width, image.height)
        guard minDim > 0 else { return image }
        if minDim < 48 {
            return upscaleWithPadding(image, scale: 3, padding: 32) ?? image
        }
        if minDim < 96 {
            return upscaleWithPadding(image, scale: 2, padding: 24) ?? image
        }
        return image
    }

    private static func upscaleWithPadding(
        _ image: CGImage, scale: Int, padding: Int
    ) -> CGImage? {
        let width = image.width * scale + padding * 2
        let height = image.height * scale + padding * 2
        guard width > 0, height > 0, width <= 8_192, height <= 8_192 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        // Neutral opaque fill avoids edge clipping artifacts on dark/light crops.
        ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(
            image,
            in: CGRect(
                x: padding, y: padding,
                width: image.width * scale, height: image.height * scale))
        return ctx.makeImage()
    }
}
