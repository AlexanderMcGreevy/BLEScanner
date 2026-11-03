import AVFoundation
import CoreLocation
import Foundation
import Observation
import UIKit

/// Short synthesised beeps for the finder, like a metal detector.
/// Plays alongside other audio and with the ringer switch on silent.
@MainActor
final class Beeper {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var isRunning = false

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    func start() {
        guard !isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            player.play()
            isRunning = true
        } catch {
            print("BLEScanner: finder sound unavailable: \(error)")
        }
    }

    func stop() {
        guard isRunning else { return }
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isRunning = false
    }

    /// One 50 ms blip at `pitch` Hz.
    func beep(pitch: Double, volume: Float = 0.5) {
        guard isRunning else { return }
        let sampleRate = format.sampleRate
        let frames = AVAudioFrameCount(sampleRate * 0.05)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = frames
        let count = Int(frames)
        for index in 0..<count {
            // Quick fade in and out so it clicks less.
            let envelope = min(1, Double(index) / 100) * min(1, Double(count - index) / 400)
            samples[index] = Float(sin(2 * .pi * pitch * Double(index) / sampleRate) * envelope) * volume
        }
        player.scheduleBuffer(buffer)
    }
}

/// Which way the phone is pointing, for the finder's direction sweep.
@MainActor @Observable
final class HeadingProvider: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    /// Degrees clockwise from north (true north when known), or nil before the first reading.
    private(set) var heading: Double?
    let isAvailable = CLLocationManager.headingAvailable()

    override init() {
        super.init()
        manager.delegate = self
        manager.headingFilter = 1
    }

    func start() {
        guard isAvailable else { return }
        manager.startUpdatingHeading()
    }

    func stop() {
        manager.stopUpdatingHeading()
        heading = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let value = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in self.heading = value }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool { true }
}
