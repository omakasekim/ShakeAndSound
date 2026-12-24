import Foundation
import Combine
import AppKit

public struct SeismicSample: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let x: Double
    public let y: Double
    public let z: Double
    public let magnitude: Double
    public let staLtaRatio: Double
    public let isTriggered: Bool
}

public struct SeismicEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let peakPGA: Double
    public let staLtaRatio: Double
    public let label: String
}

/// Draws input activity as a seismogram.
///
/// Macs offer no public accelerometer interface, so nothing here is a measured acceleration. Key
/// presses, pointer movement, window moves and, while recording, the microphone level are turned
/// into impulses with fixed weights. They run through the same STA/LTA trigger and
/// `MotionKinematicsEngine` that would process real accelerometer data. All values are relative.
@MainActor
public final class SeismographService: ObservableObject {
    public static let shared = SeismographService()

    // MARK: - Published State
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var currentPGA: Double = 0.0          // Activity level, relative units
    @Published public private(set) var staLtaRatio: Double = 1.0        // Real-time STA/LTA ratio
    @Published public private(set) var isEventTriggered: Bool = false
    @Published public private(set) var recentSamples: [SeismicSample] = []
    @Published public private(set) var detectedEvents: [SeismicEvent] = []
    @Published public private(set) var currentJerkMgPerSec: Double = 0.0
    @Published public private(set) var linearDynamicPGA: Double = 0.0
    @Published public private(set) var dominantFrequencyHz: Double = 0.0
    @Published public private(set) var ariasIntensity: Double = 0.0
    @Published public private(set) var detectedPattern: ShakePatternKind = .idle

    // Settings
    @Published public var triggerThreshold: Double = 3.0
    @Published public var sensorSensitivity: Double = 2.5                // Gain of all inputs
    @Published public var isManuallyPaused: Bool = false                 // Explicit user pause tracking

    // Impulses of the current sample step
    private var motionX: Double = 0.0
    private var motionY: Double = 0.0
    private var motionZ: Double = 0.0
    private var impulseStrength: Double = 0.0
    private var impulseLabel: String = "입력"
    private var kinematicsEngine = MotionKinematicsEngine()

    // Trackpad / Mouse Shake Tracking
    private var lastPointerSignX: Double = 0.0
    private var pointerShakeCount: Int = 0

    // Event Monitor & Notifications
    private var eventMonitor: Any?
    private var windowMoveObserver: NSObjectProtocol?
    private var timer: Timer?
    private var staEnergy: Double = 0.0
    private var ltaEnergy: Double = 0.0
    private let staAlpha: Double = 0.22     // Fast short term window
    private let ltaAlpha: Double = 0.015    // Long term background window
    private let maxHistorySamples = 180

    public init() {}

    public func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        staEnergy = 0.01
        ltaEnergy = 0.01

        // 1. Ensure windows accept mouse movement events
        NSApplication.shared.windows.forEach { $0.acceptsMouseMovedEvents = true }

        // 2. Keyboard, mouse and trackpad events of this app's own windows
        setupInputEventMonitor()

        // 3. Window moves
        setupWindowMoveObserver()

        // 4. One sample every 40 ms
        timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleStep() }
        }
    }

    public func pauseByUser() {
        isManuallyPaused = true
        stopMonitoring()
    }

    public func resumeByUser() {
        isManuallyPaused = false
        startMonitoring()
    }

    public func stopMonitoring() {
        guard isMonitoring else { return }
        isMonitoring = false

        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }

        if let observer = windowMoveObserver {
            NotificationCenter.default.removeObserver(observer)
            windowMoveObserver = nil
        }

        timer?.invalidate()
        timer = nil
        currentPGA = 0.0
        staLtaRatio = 1.0
        isEventTriggered = false
        currentJerkMgPerSec = 0.0
        linearDynamicPGA = 0.0
        dominantFrequencyHz = 0.0
        ariasIntensity = 0.0
        detectedPattern = .idle
        kinematicsEngine.reset()
        motionX = 0
        motionY = 0
        motionZ = 0
        impulseStrength = 0
        pointerShakeCount = 0
    }

    // MARK: - Event Monitors
    private func setupInputEventMonitor() {
        guard eventMonitor == nil else { return }

        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel, .leftMouseDown]
        ) { [weak self] event in
            guard let self = self, self.isMonitoring else { return event }

            if event.type == .keyDown {
                // Only the fact that a key was pressed is used, never which one.
                self.registerTypingImpulse()
                return event
            }

            let dx = Double(event.deltaX)
            let dy = Double(event.deltaY)
            let speed = sqrt(dx * dx + dy * dy)

            if speed > 1.2 {
                let signX = dx > 0 ? 1.0 : -1.0
                if self.lastPointerSignX != 0 && signX != self.lastPointerSignX {
                    self.pointerShakeCount = min(10, self.pointerShakeCount + 1)
                }
                self.lastPointerSignX = signX

                let shakeMultiplier = 1.0 + Double(self.pointerShakeCount) * 1.8
                let boost = (speed * 0.9 * shakeMultiplier) * (self.sensorSensitivity / 2.0)
                self.motionX += dx * 0.7 * shakeMultiplier
                self.motionY += dy * 0.7 * shakeMultiplier
                self.motionZ += boost * 0.8
                self.impulseLabel = self.pointerShakeCount >= 2 ? "트랙패드/마우스 흔들기" : "포인터 모션"
            }

            return event
        }
    }

    private func setupWindowMoveObserver() {
        guard windowMoveObserver == nil else { return }
        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.registerWindowShake()
            }
        }
    }

    // MARK: - Impulses
    public func registerTypingImpulse() {
        motionZ += 25.0 * sensorSensitivity
        impulseLabel = "키보드 입력"
    }

    public func registerWindowShake() {
        let windowJolt = 45.0 * sensorSensitivity
        motionZ += windowJolt
        impulseLabel = "창 이동"
    }

    public func injectDirectShake(intensity: Double) {
        let boosted = intensity * 50.0 * sensorSensitivity
        motionZ += boosted
        impulseLabel = "그래프 드래그"
    }

    public func injectImpulse(type: String, strength: Double = 1.0) {
        impulseStrength = strength * 95.0
        impulseLabel = type
    }

    // MARK: - Sample Step
    private func sampleStep() {
        // 1. Microphone level, only while Sound Studio is recording
        let audioLevel = Double(AudioWaveformEngine.shared.rawLevel)
        if audioLevel > 0.025 {
            let soundImpulse = pow(audioLevel, 1.2) * 75.0 * sensorSensitivity
            motionZ += soundImpulse
            if soundImpulse > 12.0 { impulseLabel = "마이크 소리" }
        }

        // 2. Test impulse with a fast decay
        if impulseStrength > 0.01 {
            let impulse = impulseStrength * sensorSensitivity
            motionX += impulse * 0.7
            motionY += impulse * 0.5
            motionZ += impulse * 1.1
            impulseStrength *= 0.75
        }

        let x = motionX
        let y = motionY
        let z = motionZ

        motionX *= 0.65
        motionY *= 0.65
        motionZ *= 0.65

        if abs(motionX) < 0.3 {
            pointerShakeCount = max(0, pointerShakeCount - 1)
        }

        let rawMag = sqrt(x * x + y * y + z * z)
        let mag = rawMag * sensorSensitivity
        let pga = mag * 1.2

        // 3. STA/LTA trigger (short-term over long-term average energy)
        let instantEnergy = mag * mag
        staEnergy = staAlpha * instantEnergy + (1.0 - staAlpha) * staEnergy
        ltaEnergy = ltaAlpha * instantEnergy + (1.0 - ltaAlpha) * ltaEnergy

        let ratio = max(0.5, staEnergy / max(0.001, ltaEnergy))
        // Without a floor, any tiny input after a quiet minute would have a huge ratio.
        let triggered = (ratio >= triggerThreshold && pga > 2.0) || pga > 14.0

        let kinematicFrame = kinematicsEngine.ingest(
            rawX: x * sensorSensitivity,
            rawY: y * sensorSensitivity,
            rawZ: z * sensorSensitivity,
            dt: 0.04
        )

        self.currentPGA = pga
        self.staLtaRatio = ratio
        self.isEventTriggered = triggered
        self.currentJerkMgPerSec = kinematicFrame.jerkMagnitudeMgPerSec
        self.linearDynamicPGA = kinematicFrame.dynamicMagnitudeMg
        self.dominantFrequencyHz = kinematicFrame.dominantFrequencyHz
        self.ariasIntensity = kinematicFrame.ariasIntensityMmPerSec
        self.detectedPattern = kinematicFrame.pattern

        if triggered && (detectedEvents.isEmpty || Date().timeIntervalSince(detectedEvents.first?.timestamp ?? .distantPast) > 1.2) {
            let event = SeismicEvent(
                timestamp: Date(),
                peakPGA: pga,
                staLtaRatio: ratio,
                label: impulseLabel
            )
            detectedEvents.insert(event, at: 0)
            if detectedEvents.count > 30 {
                detectedEvents.removeLast()
            }
        }

        let sample = SeismicSample(
            timestamp: Date(),
            x: x,
            y: y,
            z: z,
            magnitude: mag,
            staLtaRatio: ratio,
            isTriggered: triggered
        )

        recentSamples.append(sample)
        if recentSamples.count > maxHistorySamples {
            recentSamples.removeFirst()
        }
    }

    /// The visible trace as a WAV file. Throws `WAVCodecError.emptyAudioBuffer` if there is none.
    public func exportRecentSeismicSonificationWAV(sampleRate: Int = 48_000) throws -> Data {
        let pcm = ProceduralAudioSynthesizer.sonifySeismicTrace(
            magnitudesMg: recentSamples.map(\.magnitude),
            staLtaRatios: recentSamples.map(\.staLtaRatio),
            sampleIntervalSeconds: 0.04,
            audioSampleRate: Double(sampleRate)
        )
        return try WAVCodec.encodePCM16WAV(samples: pcm, sampleRate: sampleRate, channels: 1)
    }
}
