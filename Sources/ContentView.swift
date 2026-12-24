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
    var selectedWeekdays: Set<Int> = [2, 3, 4, 5, 6]
    var startHour: Int = 9
    var startMinute: Int = 0
    var endHour: Int = 18
    var endMinute: Int = 0
    var intervalMinutes: Int = 60
    var soundChoice: SoundChoice = .watchBeep
    var alternativeFileName: String = "custom_alert.caf"
    var importedDisplayName: String? = nil
}

struct WeeklySlot {
    let weekday: Int
    let hour: Int
    let minute: Int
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

    var weeklySlotCount: Int {
        computeWeeklySlots().count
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
                statusText = "Файл " + fileName + " не знайдено"
                return
            }

            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            previewPlayer = try AVAudioPlayer(contentsOf: urlToPlay)
            previewPlayer?.play()
        } catch {
            statusText = "Не вдалося відтворити: " + error.localizedDescription
        }
    }

    func importSound(from url: URL) async {
        do {
            _ = try await SoundLibrary.importAlternativeSound(from: url)
            config.alternativeFileName = SoundLibrary.importedFileName
            config.importedDisplayName = url.lastPathComponent
            config.soundChoice = .customFile
            statusText = "Імпортовано: " + url.lastPathComponent
        } catch {
            statusText = "Помилка імпорту: " + error.localizedDescription
        }
    }

    func applySchedule() async {
        _ = try? SoundLibrary.ensureWatchBeepExists()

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

        let fileName = activeSoundFileName
        let sound = UNNotificationSound(named: UNNotificationSoundName(fileName))
        let bodyText: String
        if config.soundChoice == .watchBeep {
            bodyText = "Сигнал наручного годинника"
        } else {
            bodyText = "Альтернативний сигнал: " + (config.importedDisplayName ?? fileName)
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

            statusText = "Нескінченний тижневий режим: " + String(weeklySlots.count) + " сигналів щотижня"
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
        statusText = "Заплановано чергу: " + String(dates.count) + " (на тиждень " + String(weeklySlots.count) + " > 64). Найближчий: " + formatter.string(from: firstDate)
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

                    if manager.config.soundChoice == .customFile {
                        Button("Вибрати аудіо з «Файлів»") {
                            isImportingAudio = true
                        }
                        if let imported = manager.config.importedDisplayName {
                            Text("Завантажено: " + imported + " → custom_alert.caf")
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
