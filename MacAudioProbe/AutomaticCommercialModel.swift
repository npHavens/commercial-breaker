import Foundation
import Combine
import CoreGraphics

/// The capture members automatic mode uses, so tests can drive it with a fake.
@MainActor
protocol AutomaticCapture: AnyObject {
    var running: Bool { get }
    var ready: Bool { get }
    var status: String { get }
    var folder: URL? { get }
    var lastStopErrors: [String] { get }
    var source: AudioRecorderModel.Source { get set }
    var gemini: GeminiObservation { get }
    func start(initiallyMuted: Bool)
    func stop(reason: String)
    func setSystemMuted(_ muted: Bool) throws
}

/// The routing members automatic mode uses, so tests can drive it with a fake.
@MainActor
protocol AutomaticRouting: AnyObject {
    var busy: Bool { get }
    var tvName: String { get }
    var localName: String { get }
    func routeForAutomation(from expected: String?, to target: String, retryFocusBounce: Bool) async throws
}

extension AudioRecorderModel: AutomaticCapture {}
extension RoutingModel: AutomaticRouting {}

/// Coordinates the tested route and capture components. No raw model output can
/// request an action; only the two-result confirmer enters this state machine.
@MainActor
final class AutomaticCommercialModel: ObservableObject {
    enum Playback: String, CaseIterable { case mac = "Mac playback", airPlay = "TV via AirPlay" }
    @Published var sport: GeminiObservation.Sport = .football
    @Published var playback: Playback = .mac
    @Published private(set) var enabled = false
    @Published private(set) var recovering = false
    @Published private(set) var status = "Ready for a supervised automatic test"
    @Published private(set) var history = ""
    @Published private(set) var phase = AutomaticCommercialPolicy.Phase.idle
    var busy: Bool { enabled || recovering }
    private let recorder: any AutomaticCapture
    private let routing: any AutomaticRouting
    private let logDirectory: URL?
    private var policy = AutomaticCommercialPolicy()
    private var task: Task<Void, Never>?
    private var timer: Timer?
    private var awakeActivity: NSObjectProtocol?
    private let viewingActivity: ViewingActivity
    private var viewingActivityFailed = false
    private var generation = UUID()
    private var pickerRetryAfter: Double?
    private var mutedSince: Double?
    private var logURL: URL?
    private var mayHaveChangedRoute = false
    private var tv = ""
    private var local = ""

    /// `logDirectory` defaults to the app's Application Support folder; tests pass their own.
    init(recorder: any AutomaticCapture, routing: any AutomaticRouting, logDirectory: URL? = nil,
         viewingActivity: ViewingActivity = ViewingActivity()) {
        self.recorder = recorder
        self.routing = routing
        self.logDirectory = logDirectory
        self.viewingActivity = viewingActivity
    }

    func start() {
        guard !busy, !recorder.running, !routing.busy else { return }
        tv = routing.tvName.trimmingCharacters(in: .whitespacesAndNewlines)
        local = routing.localName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard playback == .mac || (!tv.isEmpty && !local.isEmpty && tv != local) else {
            status = "Enter different exact Mac and TV labels in the AirPlay tab first."
            return
        }
        generation = UUID()
        let id = generation
        enabled = true
        history = ""
        mayHaveChangedRoute = false
        pickerRetryAfter = nil
        policy.begin(); phase = policy.phase
        do {
            let base: URL
            if let logDirectory {
                base = logDirectory
            } else {
                base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
                    .appendingPathComponent(applicationSupportDirectoryName)
            }
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            logURL = base.appendingPathComponent("automatic-\(id.uuidString).jsonl")
        } catch {
            enabled = false; policy.stop(); phase = policy.phase
            status = "Cannot create automatic-session log: \(error.localizedDescription)"
            return
        }
        awakeActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled],
            reason: "Commercial Breaker automatic commercial detection and AirPlay routing")
        record("Keeping Mac and display awake while automatic mode is active")
        viewingActivity.start()
        viewingActivityFailed = false
        refreshViewingActivity()
        record(playback == .mac ? "Starting local automatic mode · system audio; no session time limit" : "Starting automatic mode · no session time limit; verifying TV playback route")
        recorder.gemini.onConfirmed = { [weak self] state in self?.confirmed(state) }
        recorder.gemini.onSilentAudio = { [weak self] answers in self?.silentAudio(answers: answers) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkHealth() }
        }
        task = Task {
            do {
                if playback == .mac {
                    try await listen(source: .system, muted: false, id: id)
                    try check(id)
                    policy.startedOnMac(); phase = policy.phase
                    record("Watching on Mac · automatic detection active; sound on")
                    task = nil
                    return
                }
                // Requires TV already selected; arming never silently changes the initial route.
                try await routing.routeForAutomation(from: tv, to: tv, retryFocusBounce: true)
                try check(id)
                try await listen(source: .microphone, muted: false, id: id)
                try check(id)
                policy.startedOnTV(); phase = policy.phase
                record("Watching TV · microphone detection active; waiting for a confirmed break")
                task = nil
            } catch { failed(error, id: id) }
        }
    }

    /// Predictions may start a handoff only between handoffs and outside a picker retry wait.
    private var canAct: Bool { enabled && task == nil && pickerRetryAfter == nil }

    private func confirmed(_ state: GeminiConfirmation.State) {
        guard canAct else { return }
        let previousPhase = policy.phase
        let action = policy.confirmed(state)
        phase = policy.phase
        let id = generation
        switch action {
        case .none:
            if previousPhase == .awaitingLocalProgram && phase == .watchingMac {
                record("Program confirmed · automatic muting rearmed for the next break")
            } else if previousPhase == .awaitingTVProgram && phase == .watchingTV {
                record("Program confirmed on TV · Mac handoff rearmed for the next break")
            }
            return
        case .muteLocal, .unmuteLocal:
            let mute = action == .muteLocal
            do {
                try recorder.setSystemMuted(mute)
                mutedSince = mute ? ProcessInfo.processInfo.systemUptime : nil
                if mute { policy.mutedLocally() } else { policy.unmutedLocally() }
                phase = policy.phase
                record(mute ? "Break confirmed · Mac muted; detection continues" : "Program confirmed · Mac sound restored")
            } catch { failed(error, id: id) }
        case .toMac:
            record("Break confirmed · switching to Mac, then starting muted system capture")
            task = Task {
                do {
                    mayHaveChangedRoute = true
                    try await routing.routeForAutomation(from: tv, to: local, retryFocusBounce: false)
                    try check(id)
                    recorder.stop(reason: "Automatic break handoff")
                    try await listen(source: .system, muted: true, id: id)
                    try check(id)
                    mutedSince = ProcessInfo.processInfo.systemUptime
                    policy.reachedMac(); phase = policy.phase
                    record("Mac route confirmed · mute requested; system audio now feeds Gemini")
                    task = nil
                } catch { handoffFailed(error, id: id) }
            }
        case .toTV:
            record("Program confirmed · removing mute and returning playback to TV")
            returnToTV(id: id)
        }
    }

    /// Playback on the Mac stalled or its capture delivers zeros; see `macCaptureSilent`.
    private func silentAudio(answers: Int) {
        let wasMuted = phase == .mutedMac
        guard canAct, policy.macCaptureSilent() else { return }
        phase = policy.phase
        record("Mac capture silent for \(answers) answers in a row · " + (wasMuted ? "removing mute and " : "")
               + "returning playback to TV; this break stays there")
        returnToTV(id: generation)
    }

    /// Releases the muted system capture and starts the microphone before requesting the TV,
    /// then resets classifier context. Requesting the TV first would leave a stretch with
    /// no detection, and a capture left in place would keep the Mac muted.
    private func returnToTV(id: UUID) {
        task = Task {
            do {
                try recorder.setSystemMuted(false)
                mutedSince = nil
                recorder.stop(reason: "Preparing microphone before TV handoff")
                guard recorder.lastStopErrors.isEmpty else {
                    throw RoutingFailure(message: "System capture cleanup failed before TV handoff: " + recorder.lastStopErrors.joined(separator: "; "))
                }
                try await listen(source: .microphone, muted: false, id: id)
                try check(id)
                record("Microphone ready · requesting TV route with audio setup complete")
                try await routing.routeForAutomation(from: local, to: tv, retryFocusBounce: false)
                try check(id)
                // Discard Mac-room audio accumulated while the picker was open.
                // This resets classification only, not the audio device.
                recorder.gemini.resetContext()
                policy.reachedTV(); phase = policy.phase
                record(phase == .awaitingTVProgram
                       ? "TV route confirmed · microphone capture continues; waiting for confirmed program before the next break"
                       : "TV route confirmed · existing microphone capture continues")
                task = nil
            } catch {
                guard generation == id, enabled else { return }
                if let failure = error as? RoutingFailure, failure.retryableBeforeSelection {
                    // No destination was pressed: playback is still on the Mac.
                    // Restore audible system capture for the existing retry policy.
                    recorder.stop(reason: "TV picker unavailable; restoring audible Mac capture")
                    do {
                        guard recorder.lastStopErrors.isEmpty else {
                            throw RoutingFailure(message: "Microphone cleanup failed during TV retry recovery")
                        }
                        try await listen(source: .system, muted: false, id: id)
                        try check(id)
                        handoffFailed(error, id: id)
                    } catch { failed(error, id: id) }
                } else {
                    failed(error, id: id)
                }
            }
        }
    }

    private func handoffFailed(_ error: Error, id: UUID) {
        guard generation == id, enabled else { return }
        guard let failure = error as? RoutingFailure, failure.retryableBeforeSelection,
              recorder.running, recorder.ready, recorder.gemini.enabled,
              policy.pickerUnavailable() else {
            failed(error, id: id)
            return
        }
        phase = policy.phase
        mutedSince = nil
        pickerRetryAfter = ProcessInfo.processInfo.systemUptime + 30
        task = nil
        // A skipped break leaves playback on the TV, where the last confirmed route put it,
        // so a later stop has no route to recover.
        if phase == .watchingTV { mayHaveChangedRoute = false }
        record("Handoff skipped before destination selection: \(failure.message) · playback left on " +
               (phase == .watchingTV ? "TV" : "Mac with sound on") +
               ". Detection continues; retry eligible in 30 seconds after fresh confirmation" +
               (phase == .audibleMacAwaitingTV ? " or a new silent run. Breaks aren't muted until the TV return succeeds" : ""))
    }

    private func listen(source: AudioRecorderModel.Source, muted: Bool, id: UUID) async throws {
        try check(id)
        recorder.source = source
        recorder.start(initiallyMuted: muted)
        let until = ProcessInfo.processInfo.systemUptime + 15
        while !recorder.ready {
            try check(id)
            guard recorder.running, ProcessInfo.processInfo.systemUptime < until else {
                throw RoutingFailure(message: "Audio capture could not start: \(recorder.status)")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try check(id)
        guard let folder = recorder.folder else { throw RoutingFailure(message: "Capture folder unavailable") }
        // System capture in AirPlay mode means playback is on the Mac, away from the TV.
        let offTV = source == .system && playback == .airPlay
        recorder.gemini.start(directory: folder, retainProgramAudio: source == .system, sport: sport, returnDetection: offTV,
                              failuresInARowLimit: offTV ? GeminiRecovery.offTVFailureLimit : nil,
                              silentAnswersLimit: offTV ? SilenceRun.defaultLimit : nil)
        guard recorder.gemini.enabled else { throw RoutingFailure(message: recorder.gemini.status) }
        record("Capture source: \(source.rawValue); session: \(folder.lastPathComponent)")
    }

    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard enabled, generation == id else { throw CancellationError() }
    }

    private func checkHealth() {
        guard enabled else { return }
        refreshViewingActivity()
        let now = ProcessInfo.processInfo.systemUptime
        if let pickerRetryAfter, now >= pickerRetryAfter, task == nil {
            self.pickerRetryAfter = nil
            recorder.gemini.resetContext()
            record("Handoff retry ready · waiting for fresh confirmation or a new silent run")
        }
        if task == nil, let mutedSince, now - mutedSince >= 180 {
            if policy.localMuteLimitReached() {
                phase = policy.phase
                do {
                    try recorder.setSystemMuted(false)
                    self.mutedSince = nil
                    recorder.gemini.resetContext()
                    policy.localLimitReleased(); phase = policy.phase
                    record("Three-minute mute limit · sound restored; detection continues. Waiting for confirmed program before muting another break")
                } catch { failed(error, id: generation) }
            } else if phase == .mutedMac {
                do {
                    try recorder.setSystemMuted(false)
                    self.mutedSince = nil
                    recorder.gemini.resetContext()
                    policy.airPlayLimitReleased(); phase = policy.phase
                    record("Three-minute mute limit · Mac sound restored; detection and keep-awake continue. Waiting for confirmed program before returning to TV")
                } catch { failed(error, id: generation) }
            }
            return
        }
        guard task == nil, [.watchingTV, .awaitingTVProgram, .mutedMac, .watchingMac, .mutedLocalMac, .awaitingLocalProgram, .audibleMacAwaitingTV].contains(phase) else { return }
        if !recorder.running || !recorder.ready || !recorder.gemini.enabled {
            // A stopped capture holds the reason; it only switches Gemini off.
            stopAndRecover(reason: "Detection stopped: \(recorder.running ? recorder.gemini.status : recorder.status)")
        }
    }

    private func failed(_ error: Error, id: UUID) {
        guard generation == id, enabled else { return }
        task = nil
        stopAndRecover(reason: "Automatic test stopped: \(error.localizedDescription)")
    }

    /// Releases the tap immediately, then waits for any canceled AX action before recovery.
    func stopAndRecover(reason: String = "Stopped by you") {
        guard busy else { return }
        generation = UUID()
        let id = generation
        enabled = false
        releaseAwakeActivity()
        recovering = true
        policy.recover(); phase = policy.phase
        recorder.gemini.onConfirmed = nil
        recorder.gemini.onSilentAudio = nil
        timer?.invalidate(); timer = nil
        let previous = task
        previous?.cancel()
        recorder.stop(reason: reason)
        mutedSince = nil
        pickerRetryAfter = nil
        let cleanup = recorder.lastStopErrors
        record(cleanup.isEmpty
               ? "\(reason). Capture stopped; " + (mayHaveChangedRoute ? "requesting TV recovery" : "no route change attempted")
               : "\(reason). Audio cleanup reported: \(cleanup.joined(separator: "; ")). Verify sound manually.")
        task = Task {
            await previous?.value
            guard generation == id else { return }
            guard mayHaveChangedRoute else {
                record("Automatic mode off · no playback route change was attempted")
                recovering = false; policy.stop(); phase = policy.phase; task = nil
                return
            }
            do {
                try await routing.routeForAutomation(from: nil, to: tv, retryFocusBounce: true)
                guard generation == id else { return }
                record("Automatic mode off · TV route confirmed. Verify picture and sound.")
            } catch {
                guard generation == id else { return }
                record("Automatic mode off; capture stopped. TV recovery failed: \(error.localizedDescription). Use Safari's AirPlay picker to recover.")
            }
            recovering = false
            policy.stop(); phase = policy.phase
            task = nil
        }
    }

    /// App termination cannot wait for asynchronous picker control; always remove mute.
    func shutdown() {
        generation = UUID()
        enabled = false; recovering = false
        releaseAwakeActivity()
        pickerRetryAfter = nil
        timer?.invalidate(); timer = nil
        task?.cancel(); task = nil
        recorder.gemini.onConfirmed = nil
        recorder.gemini.onSilentAudio = nil
        recorder.stop(reason: "App closed; automatic mute removed")
        policy.stop(); phase = policy.phase
    }

    private func releaseAwakeActivity() {
        viewingActivity.stop()
        guard let activity = awakeActivity else { return }
        awakeActivity = nil
        ProcessInfo.processInfo.endActivity(activity)
    }

    private func refreshViewingActivity() {
        // Do not turn a display back on after it has already been put to sleep.
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        if let error = viewingActivity.refresh(now: ProcessInfo.processInfo.systemUptime) {
            if !viewingActivityFailed { record("Viewing keep-awake refresh failed (\(error)); screen saver prevention is unavailable") }
            viewingActivityFailed = true
        }
    }

    private func record(_ message: String) {
        status = message
        history = (history.split(separator: "\n").suffix(39).map(String.init)
                   + ["\(Date().formatted(date: .omitted, time: .standard)) · \(message)"]).joined(separator: "\n")
        guard let logURL, var data = try? JSONSerialization.data(withJSONObject: [
            "date": ISO8601DateFormatter().string(from: Date()), "uptime": ProcessInfo.processInfo.systemUptime,
            "message": message, "phase": String(describing: phase)]) else { return }
        data.append(10)
        if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
        do {
            let file = try FileHandle(forWritingTo: logURL)
            defer { try? file.close() }
            try file.seekToEnd(); try file.write(contentsOf: data)
        } catch { status += " · Log write failed" }
    }
}
