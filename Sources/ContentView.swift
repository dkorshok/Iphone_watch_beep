import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

enum SoundChoice: String, CaseIterable, Identifiable, Codable {
    case watchBeep
    case singleCrispBeep
    case tripleAlarm
    case retroMelody
    case softChime
    case buzzerAlarm
    case quartzHourlyShifted
    case radioTimePips
    case churchBell
    case customFile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .watchBeep:
            return "Наручний годинник (подвійний, стандартний)"
        case .singleCrispBeep:
            return "Одиночний кварцовий сигнал"
        case .tripleAlarm:
            return "Потрійний будильник (пік-пік-пік)"
        case .retroMelody:
            return "Ретро-мелодія годинника (4 ноти)"
        case .softChime:
            return "М'який дзвіночок (2 тони)"
        case .buzzerAlarm:
            return "Будильник Buzzer (зумер)"
        case .quartzHourlyShifted:
            return "Щогодинний ретро-кварц (зміщена тональність)"
        case .radioTimePips:
            return "Радіосигнал часу (два коротких, один довгий)"
        case .churchBell:
            return "Церковний дзвін"
        case .customFile:
            return "Альтернативний сигнал (свій файл)"
        }
    }

    var baseFilePrefix: String? {
        switch self {
        case .watchBeep:
            return "watch_beep"
        case .singleCrispBeep:
            return "single_beep"
        case .tripleAlarm:
            return "triple_alarm"
        case .retroMelody:
            return "retro_melody"
        case .softChime:
            return "soft_chime"
        case .buzzerAlarm:
            return "buzzer_alarm"
        case .quartzHourlyShifted:
            return "quartz_hourly_shifted"
        case .radioTimePips:
            return "radio_time_pips"
        case .churchBell:
            return "church_bell"
        case .customFile:
            return nil
        }
    }
}

struct ToneNote {
    let start: Double
    let end: Double
    let frequency: Double
    let harmonicMix: Double
    let gain: Double
    let fade: Double
}

struct ScheduleConfig: Codable {
    var isEnabled: Bool = false
    var selectedWeekdays: Set<Int> = [2, 3, 4, 5, 6]
    var startHour: Int = 9
    var startMinute: Int = 0
    var endHour: Int = 18
    var endMinute: Int = 0
    var intervalMinutes: Int = 60
    var soundChoice: SoundChoice = .watchBeep
    /// Відносний рівень гучності сигналу всередині файлу: від 0.1 (10%) до 1.5 (150% із м'яким лімітером)
    var signalVolume: Double = 1.0
    var alternativeFileName: String = "custom_alert.caf"
    var importedDisplayName: String? = nil

    enum CodingKeys: String, CodingKey {
        case isEnabled
        case selectedWeekdays
        case startHour
        case startMinute
        case endHour
        case endMinute
        case intervalMinutes
        case soundChoice
        case signalVolume
        case alternativeFileName
        case importedDisplayName
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        selectedWeekdays = try c.decodeIfPresent(Set<Int>.self, forKey: .selectedWeekdays) ?? [2, 3, 4, 5, 6]
        startHour = try c.decodeIfPresent(Int.self, forKey: .startHour) ?? 9
        startMinute = try c.decodeIfPresent(Int.self, forKey: .startMinute) ?? 0
        endHour = try c.decodeIfPresent(Int.self, forKey: .endHour) ?? 18
        endMinute = try c.decodeIfPresent(Int.self, forKey: .endMinute) ?? 0
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 60
        soundChoice = try c.decodeIfPresent(SoundChoice.self, forKey: .soundChoice) ?? .watchBeep
        signalVolume = try c.decodeIfPresent(Double.self, forKey: .signalVolume) ?? 1.0
        alternativeFileName = try c.decodeIfPresent(String.self, forKey: .alternativeFileName) ?? "custom_alert.caf"
        importedDisplayName = try c.decodeIfPresent(String.self, forKey: .importedDisplayName)
    }
}

struct WeeklySlot {
    let weekday: Int
    let hour: Int
    let minute: Int
}

enum SoundLibrary {
    static let rawImportedFileName = "custom_alert_raw.caf"
    static let sampleRate: Double = 44100

    static var soundsDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = library.appendingPathComponent("Sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func soundURL(for fileName: String) -> URL {
        soundsDirectory.appendingPathComponent(fileName)
    }

    static func volumePercent(for volume: Double) -> Int {
        max(10, min(150, Int((volume * 100.0).rounded())))
    }

    /// Повертає ім'я файлу з урахуванням рівня гучності (iOS кешує звук сповіщення за іменем файлу)
    static func notificationFileName(for choice: SoundChoice, volume: Double, fallbackName: String) -> String {
        let pct = volumePercent(for: volume)
        if let prefix = choice.baseFilePrefix {
            return prefix + "_v" + String(pct) + ".caf"
        }
        let rawURL = soundURL(for: rawImportedFileName)
        if FileManager.default.fileExists(atPath: rawURL.path) {
            return "custom_alert_v" + String(pct) + ".caf"
        }
        let trimmed = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? ("watch_beep_v" + String(pct) + ".caf") : trimmed
    }

    /// Генерує або оновлює .caf файл із запеченим рівнем гучності (0.10–1.50)
    static func prepareNotificationSound(
        choice: SoundChoice,
        volume: Double,
        fallbackName: String
    ) throws -> String {
        let targetName = notificationFileName(for: choice, volume: volume, fallbackName: fallbackName)
        let targetURL = soundURL(for: targetName)
        let gain = max(0.1, min(1.5, volume))

        if choice != .customFile {
            switch choice {
            case .buzzerAlarm:
                try renderBuzzerCaf(to: targetURL, gain: gain)
            case .churchBell:
                try renderChurchBellCaf(to: targetURL, gain: gain)
            default:
                let recipe = toneRecipe(for: choice)
                try renderCaf(to: targetURL, duration: recipe.duration, notes: recipe.notes, masterGain: gain)
            }
            return targetName
        }

        let rawURL = soundURL(for: rawImportedFileName)
        if FileManager.default.fileExists(atPath: rawURL.path) {
            try renderScaledCaf(from: rawURL, to: targetURL, gain: gain)
            return targetName
        }

        if let bundleURL = Bundle.main.url(forResource: targetName, withExtension: nil) {
            try renderScaledCaf(from: bundleURL, to: targetURL, gain: gain)
            return targetName
        }

        try renderCaf(
            to: targetURL,
            duration: toneRecipe(for: .watchBeep).duration,
            notes: toneRecipe(for: .watchBeep).notes,
            masterGain: gain
        )
        return targetName
    }

    private static func applyGainAndSoftLimit(_ sample: Double, gain: Double) -> Int16 {
        let scaled = sample * gain
        // М'який обмежувач tanh не дає сигналу хрипіти при підсиленні понад 100%
        let limited = abs(scaled) > 0.92 ? tanh(scaled) : scaled
        let clamped = max(-1.0, min(1.0, limited))
        return Int16(clamped * Double(Int16.max))
    }

    private static func renderScaledCaf(from sourceURL: URL, to destinationURL: URL, gain: Double) throws {
        let inputFile = try AVAudioFile(forReading: sourceURL)
        let format = inputFile.processingFormat
        let frameCount = AVAudioFrameCount(inputFile.length)
        guard frameCount > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            throw NSError(domain: "SoundLibrary", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Не вдалося прочитати аудіофайл для зміни гучності"
            ])
        }
        try inputFile.read(into: inputBuffer)

        guard let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: format.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: inputBuffer.frameLength),
        let outSamples = outBuffer.int16ChannelData?[0] else {
            throw NSError(domain: "SoundLibrary", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Не вдалося створити вихідний буфер"
            ])
        }

        outBuffer.frameLength = inputBuffer.frameLength
        let channelCount = Int(format.channelCount)

        if let floatChannels = inputBuffer.floatChannelData {
            for i in 0..<Int(inputBuffer.frameLength) {
                var sum: Double = 0
                for ch in 0..<channelCount {
                    sum += Double(floatChannels[ch][i])
                }
                let mono = sum / Double(max(1, channelCount))
                outSamples[i] = applyGainAndSoftLimit(mono, gain: gain)
            }
        } else if let int16Channels = inputBuffer.int16ChannelData {
            for i in 0..<Int(inputBuffer.frameLength) {
                var sum: Double = 0
                for ch in 0..<channelCount {
                    sum += Double(int16Channels[ch][i]) / Double(Int16.max)
                }
                let mono = sum / Double(max(1, channelCount))
                outSamples[i] = applyGainAndSoftLimit(mono, gain: gain)
            }
        }

        try writePCMBuffer(outBuffer, to: destinationURL, sampleRate: format.sampleRate)
    }

    private static func toneRecipe(for choice: SoundChoice) -> (duration: Double, notes: [ToneNote]) {
        switch choice {
        case .watchBeep:
            return (
                duration: 0.42,
                notes: [
                    ToneNote(start: 0.02, end: 0.095, frequency: 4096.0, harmonicMix: 0.18, gain: 0.65, fade: 0.004),
                    ToneNote(start: 0.17, end: 0.245, frequency: 4096.0, harmonicMix: 0.18, gain: 0.65, fade: 0.004)
                ]
            )
        case .singleCrispBeep:
            return (
                duration: 0.26,
                notes: [
                    ToneNote(start: 0.02, end: 0.14, frequency: 3951.0, harmonicMix: 0.16, gain: 0.68, fade: 0.004)
                ]
            )
        case .tripleAlarm:
            return (
                duration: 0.56,
                notes: [
                    ToneNote(start: 0.02, end: 0.085, frequency: 4186.0, harmonicMix: 0.22, gain: 0.66, fade: 0.003),
                    ToneNote(start: 0.145, end: 0.21, frequency: 4186.0, harmonicMix: 0.22, gain: 0.66, fade: 0.003),
                    ToneNote(start: 0.27, end: 0.335, frequency: 4186.0, harmonicMix: 0.22, gain: 0.66, fade: 0.003)
                ]
            )
        case .retroMelody:
            return (
                duration: 0.78,
                notes: [
                    ToneNote(start: 0.02, end: 0.15, frequency: 2093.0, harmonicMix: 0.15, gain: 0.62, fade: 0.006),
                    ToneNote(start: 0.18, end: 0.31, frequency: 2637.0, harmonicMix: 0.15, gain: 0.62, fade: 0.006),
                    ToneNote(start: 0.34, end: 0.47, frequency: 3136.0, harmonicMix: 0.15, gain: 0.62, fade: 0.006),
                    ToneNote(start: 0.50, end: 0.68, frequency: 4186.0, harmonicMix: 0.15, gain: 0.64, fade: 0.008)
                ]
            )
        case .softChime:
            return (
                duration: 0.72,
                notes: [
                    ToneNote(start: 0.02, end: 0.30, frequency: 1568.0, harmonicMix: 0.06, gain: 0.60, fade: 0.015),
                    ToneNote(start: 0.26, end: 0.66, frequency: 2093.0, harmonicMix: 0.05, gain: 0.58, fade: 0.02)
                ]
            )
        case .quartzHourlyShifted:
            return (
                duration: 0.34,
                notes: [
                    ToneNote(start: 0.02, end: 0.085, frequency: 3520.0, harmonicMix: 0.20, gain: 0.66, fade: 0.003),
                    ToneNote(start: 0.145, end: 0.21, frequency: 3520.0, harmonicMix: 0.20, gain: 0.66, fade: 0.003)
                ]
            )
        case .radioTimePips:
            return (
                duration: 1.55,
                notes: [
                    ToneNote(start: 0.05, end: 0.15, frequency: 1000.0, harmonicMix: 0.02, gain: 0.68, fade: 0.005),
                    ToneNote(start: 0.45, end: 0.55, frequency: 1000.0, harmonicMix: 0.02, gain: 0.68, fade: 0.005),
                    ToneNote(start: 0.85, end: 1.35, frequency: 1000.0, harmonicMix: 0.02, gain: 0.72, fade: 0.008)
                ]
            )
        case .buzzerAlarm, .churchBell, .customFile:
            return (duration: 0.1, notes: [])
        }
    }

    private static func renderBuzzerCaf(to url: URL, gain: Double) throws {
        let duration: Double = 1.15
        let frameCount = AVAudioFrameCount(sampleRate * duration)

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
        let bursts: [(start: Double, end: Double)] = [
            (0.02, 0.48),
            (0.60, 1.06)
        ]
        let fade: Double = 0.005
        let baseFreq: Double = 240.0

        for i in 0..<Int(frameCount) {
            let t = Double(i) / sampleRate
            var sampleValue: Double = 0

            for burst in bursts where t >= burst.start && t <= burst.end {
                let fadeIn = min(1.0, (t - burst.start) / fade)
                let fadeOut = min(1.0, (burst.end - t) / fade)
                let envelope = min(fadeIn, fadeOut)
                let buzz = sin(2.0 * .pi * baseFreq * t)
                    + 0.55 * sin(2.0 * .pi * (baseFreq * 3.0) * t)
                    + 0.35 * sin(2.0 * .pi * (baseFreq * 5.0) * t)
                    + 0.22 * sin(2.0 * .pi * (baseFreq * 7.0) * t)
                let am = 0.78 + 0.22 * sin(2.0 * .pi * 32.0 * t)
                sampleValue = buzz * 0.42 * am * envelope
                break
            }

            samples[i] = applyGainAndSoftLimit(sampleValue, gain: gain)
        }

        try writePCMBuffer(buffer, to: url, sampleRate: sampleRate)
    }

    private static func renderChurchBellCaf(to url: URL, gain: Double) throws {
        let duration: Double = 2.8
        let frameCount = AVAudioFrameCount(sampleRate * duration)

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
        let fundamental: Double = 293.66
        let partials: [(ratio: Double, amp: Double, decay: Double)] = [
            (0.5, 0.38, 0.95),
            (1.0, 0.46, 1.35),
            (1.189, 0.30, 1.65),
            (1.498, 0.20, 2.15),
            (2.0, 0.24, 2.65),
            (2.756, 0.11, 4.10)
        ]

        for i in 0..<Int(frameCount) {
            let t = Double(i) / sampleRate
            let onset = t - 0.015
            var value: Double = 0

            if onset >= 0 {
                let attack = min(1.0, onset / 0.008)
                let shimmer = 1.0 + 0.04 * sin(2.0 * .pi * 2.2 * onset)
                for p in partials {
                    value += sin(2.0 * .pi * (fundamental * p.ratio) * onset) * p.amp * exp(-p.decay * onset)
                }
                let endFade = min(1.0, max(0.0, (duration - t) / 0.12))
                value *= 0.56 * attack * shimmer * endFade
            }

            samples[i] = applyGainAndSoftLimit(value, gain: gain)
        }

        try writePCMBuffer(buffer, to: url, sampleRate: sampleRate)
    }

    private static func renderCaf(to url: URL, duration: Double, notes: [ToneNote], masterGain: Double) throws {
        let frameCount = AVAudioFrameCount(sampleRate * duration)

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

        for i in 0..<Int(frameCount) {
            let t = Double(i) / sampleRate
            var mix: Double = 0

            for note in notes where t >= note.start && t <= note.end {
                let fromStart = t - note.start
                let toEnd = note.end - t
                let fadeIn = min(1.0, fromStart / note.fade)
                let fadeOut = min(1.0, toEnd / note.fade)
                let envelope = min(fadeIn, fadeOut)
                let wave = sin(2.0 * .pi * note.frequency * t)
                    + note.harmonicMix * sin(2.0 * .pi * (note.frequency * 3.0) * t)
                mix += wave * note.gain * envelope
            }

            samples[i] = applyGainAndSoftLimit(mix, gain: masterGain)
        }

        try writePCMBuffer(buffer, to: url, sampleRate: sampleRate)
    }

    private static func writePCMBuffer(_ buffer: AVAudioPCMBuffer, to url: URL, sampleRate: Double) throws {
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
    }

    static func importAlternativeSound(from sourceURL: URL) async throws -> URL {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let destinationURL = soundURL(for: rawImportedFileName)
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
            AVSampleRateKey: sampleRate,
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
    private let maxWeeklyTriggers = 64
    private let maxFallbackNotifications = 60
    private var previewPlayer: AVAudioPlayer?

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(ScheduleConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = ScheduleConfig()
        }
        _ = try? SoundLibrary.prepareNotificationSound(
            choice: config.soundChoice,
            volume: config.signalVolume,
            fallbackName: config.alternativeFileName
        )
    }

    var weeklySlotCount: Int {
        computeWeeklySlots().count
    }

    var volumePercent: Int {
        SoundLibrary.volumePercent(for: config.signalVolume)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func previewActiveSound() {
        do {
            let fileName = try SoundLibrary.prepareNotificationSound(
                choice: config.soundChoice,
                volume: config.signalVolume,
                fallbackName: config.alternativeFileName
            )
            let urlToPlay = SoundLibrary.soundURL(for: fileName)
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            previewPlayer = try AVAudioPlayer(contentsOf: urlToPlay)
            previewPlayer?.volume = 1.0
            previewPlayer?.play()
        } catch {
            statusText = "Не вдалося відтворити: " + error.localizedDescription
        }
    }

    func importSound(from url: URL) async {
        do {
            _ = try await SoundLibrary.importAlternativeSound(from: url)
            config.importedDisplayName = url.lastPathComponent
            config.soundChoice = .customFile
            _ = try SoundLibrary.prepareNotificationSound(
                choice: .customFile,
                volume: config.signalVolume,
                fallbackName: config.alternativeFileName
            )
            statusText = "Імпортовано: " + url.lastPathComponent
        } catch {
            statusText = "Помилка імпорту: " + error.localizedDescription
        }
    }

    func applySchedule() async {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        guard config.isEnabled else {
            statusText = "Розклад вимкнено"
            return
        }

        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            guard granted else {
                statusText = "Немає дозволу на сповіщення в Параметрах iPhone"
                return
            }
        } catch {
            statusText = "Помилка дозволу: " + error.localizedDescription
            return
        }

        let weeklySlots = computeWeeklySlots()
        guard !weeklySlots.isEmpty else {
            statusText = "Перевірте вибрані дні та межі годин"
            return
        }

        let fileName: String
        do {
            fileName = try SoundLibrary.prepareNotificationSound(
                choice: config.soundChoice,
                volume: config.signalVolume,
                fallbackName: config.alternativeFileName
            )
        } catch {
            statusText = "Помилка підготовки звуку: " + error.localizedDescription
            return
        }

        let sound = UNNotificationSound(named: UNNotificationSoundName(fileName))
        let bodyText: String
        if config.soundChoice == .customFile {
            bodyText = "Альтернативний сигнал: " + (config.importedDisplayName ?? fileName)
        } else {
            bodyText = config.soundChoice.title
        }

        if weeklySlots.count <= maxWeeklyTriggers {
            for (index, slot) in weeklySlots.enumerated() {
                let content = UNMutableNotificationContent()
                content.title = "Beep-beep repeater"
                content.body = bodyText
                content.sound = sound

                var comps = DateComponents()
                comps.weekday = slot.weekday
                comps.hour = slot.hour
                comps.minute = slot.minute

                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
                let request = UNNotificationRequest(
                    identifier: "weekly-sound-" + String(index),
                    content: content,
                    trigger: trigger
                )
                try? await center.add(request)
            }

            statusText = "Нескінченний режим: " + String(weeklySlots.count) + " сигналів/тиждень, гучність " + String(volumePercent) + "%"
            return
        }

        let dates = computeUpcomingDates(limit: maxFallbackNotifications)
        guard let firstDate = dates.first else {
            statusText = "Перевірте вибрані дні та межі годин"
            return
        }

        let calendar = Calendar.current
        for (index, date) in dates.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = "Beep-beep repeater"
            content.body = bodyText
            content.sound = sound

            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(
                identifier: "custom-sound-" + String(index),
                content: content,
                trigger: trigger
            )
            try? await center.add(request)
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "uk_UA")
        formatter.dateFormat = "d MMM, HH:mm"
        statusText = "Заплановано чергу: " + String(dates.count) + " (гучність " + String(volumePercent) + "%). Найближчий: " + formatter.string(from: firstDate)
    }

    private func computeWeeklySlots() -> [WeeklySlot] {
        let step = max(1, config.intervalMinutes)
        let startTotal = config.startHour * 60 + config.startMinute
        let endTotal = config.endHour * 60 + config.endMinute
        guard startTotal <= endTotal, !config.selectedWeekdays.isEmpty else {
            return []
        }

        let sortedDays = config.selectedWeekdays.sorted()
        var slots: [WeeklySlot] = []

        for weekday in sortedDays {
            var minuteOfDay = startTotal
            while minuteOfDay <= endTotal {
                let hour = minuteOfDay / 60
                let minute = minuteOfDay % 60
                slots.append(WeeklySlot(weekday: weekday, hour: hour, minute: minute))
                minuteOfDay += step
            }
        }
        return slots
    }

    private func computeUpcomingDates(limit: Int) -> [Date] {
        let step = max(1, config.intervalMinutes)
        let startTotal = config.startHour * 60 + config.startMinute
        let endTotal = config.endHour * 60 + config.endMinute
        guard startTotal <= endTotal, !config.selectedWeekdays.isEmpty else {
            return []
        }

        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        var result: [Date] = []

        for dayOffset in 0..<35 {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: todayStart) else { continue }
            let weekday = calendar.component(.weekday, from: day)
            guard config.selectedWeekdays.contains(weekday) else { continue }

            var minuteOfDay = startTotal
            while minuteOfDay <= endTotal {
                let hour = minuteOfDay / 60
                let minute = minuteOfDay % 60
                if let fireDate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                   fireDate > now {
                    result.append(fireDate)
                    if result.count >= limit {
                        return result
                    }
                }
                minuteOfDay += step
            }
        }
        return result
    }
}

struct ContentView: View {
    @StateObject private var manager = ScheduleManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var isImportingAudio = false

    private let weekdays: [(id: Int, short: String)] = [
        (2, "Пн"), (3, "Вт"), (4, "Ср"), (5, "Чт"), (6, "Пт"), (7, "Сб"), (1, "Нд")
    ]

    private var startTimeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: manager.config.startHour, minute: manager.config.startMinute, second: 0, of: Date()) ?? Date()
            },
            set: { newDate in
                let c = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                manager.config.startHour = c.hour ?? 9
                manager.config.startMinute = c.minute ?? 0
            }
        )
    }

    private var endTimeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: manager.config.endHour, minute: manager.config.endMinute, second: 0, of: Date()) ?? Date()
            },
            set: { newDate in
                let c = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                manager.config.endHour = c.hour ?? 18
                manager.config.endMinute = c.minute ?? 0
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Увімкнути розклад", isOn: $manager.config.isEnabled)
                }

                Section("Дні тижня") {
                    HStack(spacing: 6) {
                        ForEach(weekdays, id: \.id) { day in
                            let isSelected = manager.config.selectedWeekdays.contains(day.id)
                            Button {
                                if isSelected {
                                    manager.config.selectedWeekdays.remove(day.id)
                                } else {
                                    manager.config.selectedWeekdays.insert(day.id)
                                }
                            } label: {
                                Text(day.short)
                                    .font(.caption.bold())
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15))
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section("Години та повтор") {
                    DatePicker("Початок", selection: startTimeBinding, displayedComponents: .hourAndMinute)
                    DatePicker("Кінець", selection: endTimeBinding, displayedComponents: .hourAndMinute)
                    Stepper(
                        "Кожні " + String(manager.config.intervalMinutes) + " хв",
                        value: $manager.config.intervalMinutes,
                        in: 5...360,
                        step: 5
                    )
                    Text(
                        manager.weeklySlotCount <= 64
                            ? "Сигналів на тиждень: " + String(manager.weeklySlotCount) + " (нескінченний повтор)"
                            : "Сигналів на тиждень: " + String(manager.weeklySlotCount) + " (> 64, черга по 60)"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Section("Звуковий сигнал") {
                    Picker("Тип сигналу", selection: $manager.config.soundChoice) {
                        ForEach(SoundChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Гучність сигналу")
                            Spacer()
                            Text(String(manager.volumePercent) + "%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $manager.config.signalVolume, in: 0.1...1.5, step: 0.05)
                        Text("Рівень запікається прямо в аудіофайл (10–150%) окремо від повзунка гучності iPhone. Після зміни натисніть «Зберегти й оновити розклад».")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if manager.config.soundChoice == .customFile {
                        Button("Вибрати аудіо з «Файлів»") {
                            isImportingAudio = true
                        }
                        if let imported = manager.config.importedDisplayName {
                            Text("Завантажено: " + imported)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        TextField("Або ім'я файлу в бандлі (custom_alert.caf)", text: $manager.config.alternativeFileName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Button("Прослухати поточний сигнал") {
                        manager.previewActiveSound()
                    }
                }

                Section {
                    Button("Зберегти й оновити розклад") {
                        Task { await manager.applySchedule() }
                    }
                    Text(manager.statusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Beep-beep repeater")
            .fileImporter(
                isPresented: $isImportingAudio,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: false
            ) { result in
                if case let .success(urls) = result, let url = urls.first {
                    Task { await manager.importSound(from: url) }
                }
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active && manager.config.isEnabled && manager.weeklySlotCount > 64 {
                    Task { await manager.applySchedule() }
                }
            }
        }
    }
}
