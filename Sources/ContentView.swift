import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum SoundChoice: String, CaseIterable, Identifiable, Codable {
    case watchBeep
    case customFile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .watchBeep:
            return "Наручний годинник (стандартний)"
        case .customFile:
            return "Альтернативний сигнал"
        }
    }
}

struct ScheduleConfig: Codable {
    var isEnabled: Bool = false
    /// 1 = неділя, 2 = понеділок, ..., 7 = субота (стандарт Calendar)
    var selectedWeekdays: Set<Int> = [2, 3, 4, 5, 6]
    var startHour: Int = 9
    var startMinute: Int = 0
    var endHour: Int = 18
    var endMinute: Int = 0
    var intervalMinutes: Int = 60
    var soundChoice: SoundChoice = .watchBeep
    /// Ім'я альтернативного файлу в бандлі або в Library/Sounds
    var alternativeFileName: String = "custom_alert.caf"
    /// Назва останнього імпортованого файлу для показу в інтерфейсі
    var importedDisplayName: String? = nil
}

enum SoundLibrary {
    static let watchBeepFileName = "watch_beep.caf"
    static let importedFileName = "custom_alert.caf"

    static var soundsDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = library.appendingPathComponent("Sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func soundURL(for fileName: String) -> URL {
        soundsDirectory.appendingPathComponent(fileName)
    }

    /// Створює класичний подвійний «пік-пік» електронного наручного годинника (~4096 Гц)
    static func ensureWatchBeepExists() throws -> URL {
        let url = soundURL(for: watchBeepFileName)
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        let sampleRate: Double = 44100
        let totalDuration: Double = 0.42
        let frameCount = AVAudioFrameCount(sampleRate * totalDuration)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
        let samples = buffer.int16ChannelData?[0] else {
            throw NSError(domain: "SoundLibrary", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Не вдалося підготувати аудіобуфер"
            ])
        }

        buffer.frameLength = frameCount
        let frequency: Double = 4096.0
        // Два короткі імпульси по 75 мс із паузою 75 мс між ними
        let pulses: [(start: Double, end: Double)] = [
            (0.02, 0.095),
            (0.17, 0.245)
        ]
        let fadeDuration: Double = 0.004

        for i in 0..<Int(frameCount) {
            let t = Double(i) / sampleRate
            var envelope: Double = 0

            for pulse in pulses where t >= pulse.start && t <= pulse.end {
                let fromStart = t - pulse.start
                let toEnd = pulse.end - t
                let fadeIn = min(1.0, fromStart / fadeDuration)
                let fadeOut = min(1.0, toEnd / fadeDuration)
                envelope = min(fadeIn, fadeOut)
                break
            }

            // Легка третя гармоніка додає характерного «кварцового» тембру п'єзодинаміка
            let wave = sin(2.0 * .pi * frequency * t) + 0.18 * sin(2.0 * .pi * (frequency * 3.0) * t)
            let value = max(-1.0, min(1.0, wave * 0.65 * envelope))
            samples[i] = Int16(value * Double(Int16.max))
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatInt16,
            interleaved: false
        )
        try file.write(from: buffer)
        return url
    }

    /// Конвертує вибраний файл у Linear PCM .caf і обрізає до 29 секунд (ліміт сповіщень iOS — 30 с)
    static func importAlternativeSound(from sourceURL: URL) async throws -> URL {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let destinationURL = soundURL(for: importedFileName)
        try? FileManager.default.removeItem(at: destinationURL)

        let asset = AVURLAsset(url: sourceURL)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = tracks.first else {
            throw NSError(domain: "SoundLibrary", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "У вибраному файлі немає аудіодоріжки"
            ])
        }

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: 29.0, preferredTimescale: 600)
        )

        let readerSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerSettings)
        reader.add(readerOutput)

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .caf)
        let writerInput = AVAssetWriterInput(mediaType: .audio, outputSettings: readerSettings)
        writerInput.expectsMediaDataInRealTime = false
        writer.add(writerInput)

        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? NSError(domain: "SoundLibrary", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Не вдалося конвертувати аудіофайл"
            ])
        }

        writer.startSession(atSourceTime: .zero)
        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            while !writerInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            writerInput.append(sampleBuffer)
        }

        writerInput.markAsFinished()
        await writer.finishWriting()

        if writer.status == .failed {
            throw writer.error ?? NSError(domain: "SoundLibrary", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Помилка збереження .caf файлу"
            ])
        }
        return destinationURL
    }
}

@MainActor
final class ScheduleManager: ObservableObject {
    @Published var config: ScheduleConfig {
        didSet { save() }
    }
    @Published var statusText: String = "Ще не заплановано"

    private let storageKey = "sound_schedule_config_v2"
    private let maxNotifications = 60
    private var previewPlayer: AVAudioPlayer?

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(ScheduleConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = ScheduleConfig()
        }
        _ = try? SoundLibrary.ensureWatchBeepExists()
    }

    var activeSoundFileName: String {
        switch config.soundChoice {
        case .watchBeep:
            return SoundLibrary.watchBeepFileName
        case .customFile:
            let trimmed = config.alternativeFileName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? SoundLibrary.watchBeepFileName : trimmed
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func previewActiveSound() {
        do {
            _ = try SoundLibrary.ensureWatchBeepExists()
            let fileName = activeSoundFileName
            let localURL = SoundLibrary.soundURL(for: fileName)
            let urlToPlay: URL

            if FileManager.default.fileExists(atPath: localURL.path) {
                urlToPlay = localURL
            } else if let bundleURL = Bundle.main.url(forResource: fileName, withExtension: nil) {
                urlToPlay = bundleURL
            } else {
                statusText = "Файл \(fileName) не знайдено — імпортуйте його або додайте в проєкт"
                return
            }

            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            previewPlayer = try AVAudioPlayer(contentsOf: urlToPlay)
            previewPlayer?.play()
        } catch {
            statusText = "Не вдалося відтворити: \(error.localizedDescription)"
        }
    }

    func importSound(from url: URL) async {
        do {
            _ = try await SoundLibrary.importAlternativeSound(from: url)
            config.alternativeFileName = SoundLibrary.importedFileName
            config.importedDisplayName = url.lastPathComponent
            config.soundChoice = .customFile
            statusText = "Імпортовано альтернативний сигнал: \(url.lastPathComponent)"
        } catch {
            statusText = "Помилка імпорту: \(error.localizedDescription)"
        }
    }

    func applySchedule() async {
        _ = try? SoundLibrary.ensureWatchBeepExists()

        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        guard config.isEnabled else {

