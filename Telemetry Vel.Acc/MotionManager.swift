//
//  MotionManager.swift
//  Telemetry Vel.Acc
//
//  Created by Adi Timblo on 26/03/2026.
//

#if os(iOS)
import CoreMotion
#endif
import SwiftUI

// MARK: - Low-Pass Filter

/// 2nd-order Butterworth low-pass filter (Direct Form II Transposed).
/// Pre-computed for 5 Hz cutoff at 50 Hz sample rate.
private struct LowPassFilter {
    private let b0: Double =  0.06746
    private let b1: Double =  0.13492
    private let b2: Double =  0.06746
    private let a1: Double = -1.14298
    private let a2: Double =  0.41280

    private var z1: Double = 0
    private var z2: Double = 0

    mutating func apply(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }

    /// Zero-phase (forward-backward) filter for an entire array.
    /// Eliminates phase lag — only valid for offline/finalized data.
    static func zeroPhase(_ input: [Double]) -> [Double] {
        guard input.count > 2 else { return input }

        // Forward pass
        var fwd = LowPassFilter()
        var forward = [Double]()
        forward.reserveCapacity(input.count)
        for x in input {
            forward.append(fwd.apply(x))
        }

        // Backward pass on the forward-filtered result
        var bwd = LowPassFilter()
        var backward = [Double](repeating: 0, count: input.count)
        for i in stride(from: input.count - 1, through: 0, by: -1) {
            backward[i] = bwd.apply(forward[i])
        }

        return backward
    }
}

// MARK: - Motion Manager

@Observable
class MotionManager {
    // MARK: Published State

    private(set) var isRunning: Bool = false
    private(set) var strokeCount: Int = 0
    private(set) var currentStrokePoints: [StrokeDataPoint] = []
    private(set) var lastCompletedStroke: StrokeRecord?
    private(set) var currentSession: SessionRecord?
    private(set) var savedSessions: [SessionRecord] = []

    /// Set by ContentView to enable peer streaming while recording.
    weak var peerManager: PeerManager?

    #if os(iOS)

    // MARK: - Sensor

    private let motionManager = CMMotionManager()
    private let processingQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.telemetry.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()

    // MARK: - Tuning Parameters

    // Sensor
    private let sampleRate: Double = 50

    // Stroke detection
    private let driveThreshold: Double = 1.5       // m/s² — acc must exceed this to confirm drive/catch
    private let driveEndThreshold: Double = 0.3    // m/s² — drive is over once acc falls below this
    private let minStrokeDuration: Double = 1.0    // seconds (~60 spm max)
    private let maxStrokeDuration: Double = 4.0    // seconds (~15 spm min)
    private let catchConfirmRequired: Int = 3      // consecutive samples above driveThreshold to confirm catch
    private let quietThreshold: Double = 0.3       // m/s²
    private let quietDurationSamples: Int = 100    // 2 seconds at 50 Hz

    // Velocity — frame-rate-independent decay: v *= exp(-decayRate * dt)
    // 0.2506/s matches the old 0.995 per-sample at exactly 50 Hz
    private let velocityDecayRate: Double = 0.2506 // per second
    private let zuptFactor: Double = 0.85          // velocity retention at stroke boundary

    // Heading
    private let headingLockAccumMag: Double = 3.0
    private let headingAccCorrectionGain: Double = 0.02
    private let headingAccCorrectionMinG: Double = 0.3  // raised: ignore waves/sway

    // UI throttle
    private let uiUpdateInterval: Int = 5          // update live points every N samples

    // MARK: - Private State

    private var rawBuffer: [(timestamp: TimeInterval, acc: Double)] = []
    private var strokeStartTimestamp: TimeInterval?
    private var lastTimestamp: TimeInterval?

    // Stroke detection state
    private var wasInDrive: Bool = false   // acc has exceeded driveThreshold this stroke
    private var driveEnded: Bool = false   // acc subsequently fell below driveEndThreshold
    private var catchConfirmCount: Int = 0
    private var quietSampleCount: Int = 0

    // Heading
    private var headingAngle: Double = 0
    private var headingLocked: Bool = false
    private var headingAccumX: Double = 0
    private var headingAccumY: Double = 0
    private var headingCos: Double = 1  // cached cos(headingAngle)
    private var headingSin: Double = 0  // cached sin(headingAngle)

    // Filter
    private var lowPass = LowPassFilter()

    // Velocity — trapezoidal integration state
    private var integratedVelocity: Double = 0
    private var previousFilteredAcc: Double = 0

    // Live display
    private var samplesSinceUIUpdate: Int = 0
    private var livePoints: [StrokeDataPoint] = []

    // Stroke timing for rate calculation
    private var previousStrokeTimestamp: Date?

    // MARK: - Availability

    var isAvailable: Bool {
        motionManager.isDeviceMotionAvailable
    }

    // MARK: - Heading Cache

    private func updateHeadingCache() {
        headingCos = cos(headingAngle)
        headingSin = sin(headingAngle)
    }

    private func normalizeHeading() {
        headingAngle = atan2(sin(headingAngle), cos(headingAngle))
    }

    // MARK: - Start / Stop

    func start() {
        guard isAvailable else { return }

        // Reset all state
        rawBuffer.removeAll(keepingCapacity: true)
        livePoints.removeAll(keepingCapacity: true)
        currentStrokePoints = []
        lastCompletedStroke = nil
        strokeCount = 0
        strokeStartTimestamp = nil
        lastTimestamp = nil
        wasInDrive = false
        driveEnded = false
        catchConfirmCount = 0
        quietSampleCount = 0
        headingLocked = false
        headingAccumX = 0
        headingAccumY = 0
        headingAngle = 0
        headingCos = 1
        headingSin = 0
        lowPass.reset()
        integratedVelocity = 0
        previousFilteredAcc = 0
        samplesSinceUIUpdate = 0
        previousStrokeTimestamp = nil

        currentSession = SessionRecord(
            id: UUID(),
            startDate: Date(),
            endDate: nil,
            strokes: []
        )
        isRunning = true

        motionManager.deviceMotionUpdateInterval = 1.0 / sampleRate
        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: processingQueue
        ) { [weak self] motion, error in
            guard let self, let motion else { return }
            self.processMotion(motion)
        }
    }

    func stop() {
        motionManager.stopDeviceMotionUpdates()

        // Drain the processing queue on a background thread so the main thread
        // stays free to execute any pending DispatchQueue.main.async calls from
        // finalizeStroke (stroke appends). Then dispatch back to main — the main
        // queue is FIFO, so all stroke appends run before we read currentSession.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.processingQueue.waitUntilAllOperationsAreFinished()

            DispatchQueue.main.async {
                guard var session = self.currentSession else {
                    self.isRunning = false
                    return
                }
                session.endDate = Date()
                self.currentSession = session
                self.isRunning = false
                self.saveSession(session)
                self.savedSessions.insert(session, at: 0)
            }
        }
    }

    // MARK: - Earth-Frame Transforms

    private func earthHorizontalAcceleration(
        from motion: CMDeviceMotion
    ) -> (x: Double, y: Double) {
        let r = motion.attitude.rotationMatrix
        let a = motion.userAcceleration
        let x = r.m11 * a.x + r.m12 * a.y + r.m13 * a.z
        let y = r.m21 * a.x + r.m22 * a.y + r.m23 * a.z
        return (x, y)
    }

    private func earthYawRate(from motion: CMDeviceMotion) -> Double {
        let r = motion.attitude.rotationMatrix
        let w = motion.rotationRate
        return r.m31 * w.x + r.m32 * w.y + r.m33 * w.z
    }

    // MARK: - Core Processing (runs on processingQueue)

    private func processMotion(_ motion: CMDeviceMotion) {
        let timestamp = motion.timestamp
        let earth = earthHorizontalAcceleration(from: motion)
        let horizMag = sqrt(earth.x * earth.x + earth.y * earth.y)

        // --- Heading ---

        let dt: Double
        if let last = lastTimestamp {
            dt = timestamp - last
        } else {
            strokeStartTimestamp = timestamp
            lastTimestamp = timestamp
            return
        }
        lastTimestamp = timestamp

        if !headingLocked {
            // Phase 1: accumulate to detect initial heading
            if horizMag > 0.15 {
                headingAccumX += earth.x
                headingAccumY += earth.y
            }
            let accumMag = sqrt(
                headingAccumX * headingAccumX + headingAccumY * headingAccumY
            )
            if accumMag > headingLockAccumMag {
                headingAngle = atan2(headingAccumY, headingAccumX)
                headingLocked = true
                updateHeadingCache()
            }
        } else {
            // Phase 2: continuous gyro tracking + acceleration correction
            let yawRate = earthYawRate(from: motion)
            headingAngle += yawRate * dt

            // Acceleration-based drift correction during strong drives
            if horizMag > headingAccCorrectionMinG {
                let accAngle = atan2(earth.y, earth.x)
                var angleDiff = accAngle - headingAngle
                angleDiff = atan2(sin(angleDiff), cos(angleDiff))
                let weight = min(horizMag / 0.5, 1.0) * headingAccCorrectionGain
                headingAngle += angleDiff * weight
            }

            // Prevent unbounded growth of headingAngle
            normalizeHeading()
            updateHeadingCache()
        }

        // --- Forward acceleration ---

        let forwardG: Double
        if headingLocked {
            forwardG = earth.x * headingCos + earth.y * headingSin
        } else {
            forwardG = horizMag  // unsigned until heading known
        }

        let rawAcc = forwardG * 9.81  // g → m/s²
        let filteredAcc = lowPass.apply(rawAcc)

        // --- Velocity integration (trapezoidal + time-based decay) ---

        let trapezoidalAcc = (filteredAcc + previousFilteredAcc) * 0.5
        integratedVelocity += trapezoidalAcc * dt
        integratedVelocity *= exp(-velocityDecayRate * dt)
        previousFilteredAcc = filteredAcc

        // --- Buffer ---

        rawBuffer.append((timestamp: timestamp, acc: filteredAcc))

        // --- Incremental live point ---

        let strokeTime: Double
        if let start = rawBuffer.first?.timestamp {
            strokeTime = timestamp - start
        } else {
            strokeTime = 0
        }
        livePoints.append(StrokeDataPoint(
            id: livePoints.count,
            time: strokeTime,
            acceleration: filteredAcc,
            velocity: integratedVelocity
        ))

        // --- Quiet detection ---

        if abs(filteredAcc) < quietThreshold {
            quietSampleCount += 1
        } else {
            quietSampleCount = 0
        }

        if quietSampleCount > quietDurationSamples {
            rawBuffer.removeAll(keepingCapacity: true)
            livePoints.removeAll(keepingCapacity: true)
            strokeStartTimestamp = timestamp
            wasInDrive = false
            driveEnded = false
            catchConfirmCount = 0
            quietSampleCount = 0
            integratedVelocity = 0
            previousFilteredAcc = 0
            return
        }

        // --- Stroke duration ---

        let strokeDuration: Double
        if let first = rawBuffer.first {
            strokeDuration = timestamp - first.timestamp
        } else {
            strokeDuration = 0
        }

        // Over-duration discard
        if strokeDuration > maxStrokeDuration {
            rawBuffer.removeAll(keepingCapacity: true)
            livePoints.removeAll(keepingCapacity: true)
            strokeStartTimestamp = timestamp
            wasInDrive = false
            driveEnded = false
            catchConfirmCount = 0
            return
        }

        // --- Stroke detection ---
        //
        // Two-phase drive tracker — no negative acceleration required.
        //
        // Phase 1: mark that a drive has been seen (acc rose above driveThreshold).
        // Phase 2: mark that the drive ended (acc fell back below driveEndThreshold).
        // Only then do we look for the next catch, so a single drive pulse cannot
        // trigger itself twice, and a well-run hull that never goes negative is handled.

        if !wasInDrive {
            if filteredAcc > driveThreshold {
                wasInDrive = true
            }
        } else if !driveEnded {
            if filteredAcc < driveEndThreshold {
                driveEnded = true
                catchConfirmCount = 0
            }
        }

        if driveEnded {
            if filteredAcc > driveThreshold {
                catchConfirmCount += 1
                if catchConfirmCount >= catchConfirmRequired
                    && strokeDuration >= minStrokeDuration
                {
                    finalizeStroke()
                    // We are now entering the next drive
                    wasInDrive = true
                    driveEnded = false
                    catchConfirmCount = 0
                }
            } else {
                catchConfirmCount = 0
            }
        }

        // --- Live UI update (throttled, dispatched to main) ---

        samplesSinceUIUpdate += 1
        if samplesSinceUIUpdate >= uiUpdateInterval {
            let snapshot = livePoints
            let count = strokeCount
            DispatchQueue.main.async { [weak self] in
                self?.currentStrokePoints = snapshot
            }
            peerManager?.sendLivePoints(snapshot, strokeCount: count)
            samplesSinceUIUpdate = 0
        }
    }

    // MARK: - Stroke Finalization

    private func finalizeStroke() {
        guard rawBuffer.count > 1,
              let startTime = rawBuffer.first?.timestamp
        else { return }

        // Zero-phase filter the acceleration for display (eliminates phase lag)
        let rawAccValues = rawBuffer.map(\.acc)
        let zeroPhaseAcc = LowPassFilter.zeroPhase(rawAccValues)

        // Trapezoidal velocity integration with time-based decay on zero-phase data
        var velocity: Double = 0
        var prevAcc: Double = zeroPhaseAcc[0]
        var prevTs = startTime
        var points = [StrokeDataPoint]()
        points.reserveCapacity(rawBuffer.count)

        // Also accumulate real-time drive/recovery durations
        var driveDuration: Double = 0
        var recoveryDuration: Double = 0

        for (index, sample) in rawBuffer.enumerated() {
            let acc = zeroPhaseAcc[index]
            let sampleDt = sample.timestamp - prevTs

            if index > 0 {
                let trapAcc = (acc + prevAcc) * 0.5
                velocity += trapAcc * sampleDt
                velocity *= exp(-velocityDecayRate * sampleDt)

                // Accumulate drive/recovery using actual timestamps
                if acc > 0 {
                    driveDuration += sampleDt
                } else {
                    recoveryDuration += sampleDt
                }
            }

            points.append(StrokeDataPoint(
                id: index,
                time: sample.timestamp - startTime,
                acceleration: acc,
                velocity: velocity
            ))
            prevAcc = acc
            prevTs = sample.timestamp
        }

        let stats = computeStats(
            points: points,
            driveDuration: driveDuration,
            recoveryDuration: recoveryDuration
        )
        let newCount = strokeCount + 1

        let record = StrokeRecord(
            id: UUID(),
            index: newCount,
            points: points,
            stats: stats,
            timestamp: Date()
        )

        previousStrokeTimestamp = Date()

        // Dispatch UI-visible state updates to the main thread
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.strokeCount = newCount
            self.lastCompletedStroke = record
            self.currentSession?.strokes.append(record)
        }

        // Stream completed stroke to coach
        peerManager?.sendCompletedStroke(record, strokeCount: newCount)

        // ZUPT — reduce velocity at catch to combat drift
        integratedVelocity *= zuptFactor

        // Reset buffer for next stroke
        rawBuffer.removeAll(keepingCapacity: true)
        livePoints.removeAll(keepingCapacity: true)
        strokeStartTimestamp = lastTimestamp
        previousFilteredAcc = 0
    }

    // MARK: - Stats

    private func computeStats(
        points: [StrokeDataPoint],
        driveDuration: Double,
        recoveryDuration: Double
    ) -> StrokeStats {
        let accValues = points.map(\.acceleration)
        let velValues = points.map(\.velocity)
        let duration = points.last?.time ?? 0

        var strokeRate: Double? = nil
        if let prev = previousStrokeTimestamp {
            let interval = Date().timeIntervalSince(prev)
            if interval > 0 { strokeRate = 60.0 / interval }
        }

        return StrokeStats(
            peakAcceleration: accValues.max() ?? 0,
            minAcceleration: accValues.min() ?? 0,
            strokeDuration: duration,
            driveDuration: driveDuration,
            recoveryDuration: recoveryDuration,
            driveRecoveryRatio: recoveryDuration > 0
                ? driveDuration / recoveryDuration : 0,
            strokeRate: strokeRate,
            averageVelocity: velValues.isEmpty
                ? 0 : velValues.reduce(0, +) / Double(velValues.count),
            peakVelocity: velValues.max() ?? 0
        )
    }

    // MARK: - Persistence

    private static var sessionsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sessions", isDirectory: true)
    }

    func loadSessions() {
        let dir = Self.sessionsDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey]
        ) else { return }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        savedSessions = files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? Data(contentsOf: $0) }
            .compactMap { try? decoder.decode(SessionRecord.self, from: $0) }
            .sorted { $0.startDate > $1.startDate }
    }

    private func saveSession(_ session: SessionRecord) {
        let dir = Self.sessionsDirectory
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(session) {
            let file = dir.appendingPathComponent("\(session.id.uuidString).json")
            try? data.write(to: file)
        }
    }

    func deleteSession(_ id: UUID) {
        let file = Self.sessionsDirectory
            .appendingPathComponent("\(id.uuidString).json")
        try? FileManager.default.removeItem(at: file)
        savedSessions.removeAll { $0.id == id }
    }

    func renameSession(_ id: UUID, name: String) {
        guard let index = savedSessions.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        savedSessions[index].name = trimmed.isEmpty ? nil : trimmed
        saveSession(savedSessions[index])
    }

    #else
    // Non-iOS fallback
    var isAvailable: Bool { false }
    func start() {}
    func stop() {}
    func loadSessions() {}
    func deleteSession(_ id: UUID) {}
    #endif
}
