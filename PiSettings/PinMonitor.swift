// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Observation
import PiPins
#if DEBUG
import PiHeader
import PiHeader.Simulation
#endif

/// Looks at the pins of the header, once a second and only while somebody sees them. It never takes one.
@Observable
final class PinMonitor {
    /// By their GPIO numbers. Empty until the driver has answered.
    private(set) var pins: [PinStatus] = []
    /// Why the last look failed.
    private(set) var error: PinError?
    /// Whether there is a header to look at. Without its driver the pane is hidden.
    var isAvailable: Bool { error == nil && !pins.isEmpty }

    @ObservationIgnored private let lookAtPins: @Sendable () throws(PinError) -> [PinStatus]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isLooking = false

    @ObservationIgnored private let patience: TimeInterval

    /// - Parameter patience: How long until the next look for a driver that is missing.
    init(patience: TimeInterval = 5, look: @escaping @Sendable () throws(PinError) -> [PinStatus] = PinStatus.all) {
        self.patience = patience
        lookAtPins = look
    }

    /// Both have to be so for somebody to see the pins.
    @ObservationIgnored var isPaneShown = false { didSet { update() } }
    /// When the window appears there is one look in any case: the driver may have come or gone, and with it the pane.
    @ObservationIgnored var isWindowVisible = false {
        didSet {
            if isWindowVisible, !oldValue, !isPaneShown { look() }
            update()
        }
    }

    private func update() {
        // Without the pane only a missing driver is looked for: when it comes, the pane does too.
        let interval = !isWindowVisible ? nil : isPaneShown ? 1 : error != nil ? patience : nil
        guard interval != timer?.timeInterval else {
            return
        }
        timer?.invalidate()
        timer = nil
        if let interval {
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }
            timer.tolerance = interval / 5
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            if isPaneShown { look() }
        }
    }

    private func look() {
        guard !isLooking else {
            return
        }
        isLooking = true
        let lookAtPins = lookAtPins
        Task {
            // Off the main thread: the first look opens the driver.
            let result = await Task.detached(priority: .userInitiated) { () -> Result<[PinStatus], PinError> in
                do throws(PinError) { return .success(try lookAtPins()) } catch { return .failure(error) }
            }.value
            isLooking = false
            // Nothing is drawn again as long as nothing changes.
            switch result {
            case .success(let new):
                if pins != new { pins = new }
                if error != nil { error = nil }
            case .failure(let new):
                if error != new { error = new }
            }
            update()
        }
    }

    #if DEBUG
    /// The header that goes with the simulated board: two programs, a pin that was left on, and a bus.
    static func simulate() {
        sim_start()
        let outputs: UInt32 = 1 << 17 | 1 << 22 | 1 << 24, input: UInt32 = 1 << 27
        ph_claim(outputs | input)
        ph_set_up(outputs, Int32(kGPIOOutput), Int32(kGPIOPullNone), 1 << 17 | 1 << 24)
        ph_set_up(input, Int32(kGPIOInput), Int32(kGPIOPullUp), 0)
        ph_keep(outputs | input, true)
        ph_release(outputs | input)
        sim_occupy(17, "python3")
        sim_occupy(27, "python3")
        sim_occupy(22, "Thermostat")
        var bus: Int32 = 0
        ph_i2c_open(1, 100_000, 0, &bus)
    }
    #endif
}
