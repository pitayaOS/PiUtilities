// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import AppKit
import Foundation
import Observation
import PiKit
import SwiftUI
import Synchronization
import Testing
import UserNotifications

struct MonitorTests {
    /// Settings of their own for each test, gone afterwards.
    private let defaults = TestDefaults()

    @Test func notifiesOnceForEachAlert() {
        var delivered: [BoardAlert] = []
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { alert, _ in delivered.append(alert) }
        monitor.take(BoardReading(temperature: 50, throttling: .undervoltage), at: 0)
        monitor.take(BoardReading(temperature: 50, throttling: .undervoltage), at: 5)
        monitor.take(BoardReading(temperature: 81, throttling: .undervoltage), at: 10)
        #expect(delivered == [.undervoltage, .heat])
        #expect(monitor.activeAlerts == [.undervoltage, .heat])
    }

    @Test func turnedOffAlertsStayInTheMenuBar() {
        let preferences = AlertPreferences(defaults: defaults.values)
        preferences[.heat] = false
        var delivered: [BoardAlert] = []
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: preferences) { alert, _ in delivered.append(alert) }
        monitor.take(BoardReading(temperature: 85, throttling: []), at: 0)
        #expect(delivered.isEmpty)
        #expect(monitor.activeAlerts == [.heat])
        #expect(BoardStatus(isRaspberryPi: true, alerts: monitor.activeAlerts, isComplete: true).symbol == "thermometer.high")
    }

    /// Nobody is told about the heat, so the slow processor is news.
    @Test func throttlingWhoseReasonIsTurnedOff() {
        let preferences = AlertPreferences(defaults: defaults.values)
        preferences[.heat] = false
        var delivered: [BoardAlert] = []
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: preferences) { alert, _ in delivered.append(alert) }
        monitor.take(BoardReading(temperature: 84, throttling: .throttled), at: 0)
        #expect(delivered == [.throttling])
    }

    @Test func tellsWhenAlertsChange() {
        var changes = 0
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        var isPublished = false
        monitor.didRead = { isPublished = $0.temperature == 85 || isPublished }
        monitor.alertsDidChange = {
            #expect(isPublished)
            changes += 1
        }
        for (time, temperature) in [(0.0, 50.0), (5, 85), (10, 86), (15, 60), (80, 60)] {
            monitor.take(BoardReading(temperature: temperature, throttling: []), at: time)
        }
        #expect(changes == 2)
    }

    /// Before the first answer nobody knows how the board is.
    @Test func notNormalBeforeTheFirstReading() {
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        monitor.start()
        #expect(monitor.status.title == "Reading…")
        #expect(!monitor.status.isNormal)
    }

    /// A hundredth of a degree is no reason to draw everything again, but it still counts for the alerts.
    @Test func drawsOnlyWhatLooksDifferent() {
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        func changes(_ reading: BoardReading) -> (reading: Bool, status: Bool) {
            nonisolated(unsafe) var result = (reading: false, status: false)
            withObservationTracking { _ = [monitor.shown.temperature, monitor.shown.fan?.level]; _ = (monitor.shown.fan, monitor.shown.throttling) } onChange: { result.reading = true }
            withObservationTracking { _ = (monitor.status, monitor.hasReading) } onChange: { result.status = true }
            monitor.take(reading, at: 0)
            return result
        }
        let first = BoardReading(temperature: 44.1, throttling: [], fan: FanReading(rpm: 2790, level: 0.25, temperature: 44.1))
        #expect(changes(first) == (true, true))
        #expect(changes(BoardReading(temperature: 44.2, throttling: [], fan: FanReading(rpm: 2793, level: 0.251, temperature: 44.2))) == (false, false))
        #expect(changes(BoardReading(temperature: 47, throttling: [], fan: first.fan)) == (true, false))
        #expect(changes(BoardReading(temperature: 47, throttling: [], fan: FanReading(rpm: 2900, level: 0.25, temperature: 47))) == (true, false))
        #expect(changes(BoardReading(temperature: 47, throttling: nil, fan: nil)) == (true, true))
        #expect(changes(BoardReading(temperature: 85, throttling: [], fan: nil)) == (true, true))
    }

    /// Each row has its own value, so a new one of another row does not concern it. As text the shown value is the same as the exact one.
    @Test func eachValueAlone() {
        let shown = ShownReading()
        let values: [(name: String, value: () -> String)] = [
            ("temperature", { Wording.temperature(shown.temperature) }), ("throttling", { "\(String(describing: shown.throttling))" }), ("fan", { Wording.fan(shown.fan) + Wording.percent(shown.fan?.level ?? 0) }),
            ("arm", { Wording.frequency(shown.armClock) }), ("v3d", { Wording.graphics(shown.graphicsClock) }), ("core", { Wording.voltage(shown.coreVoltage, digits: 3) }),
            ("input", { Wording.voltage(shown.inputVoltage) }), ("battery", { Wording.voltage(shown.clockBatteryVoltage) }), ("link", { shown.pcieLink.map(Wording.pcieSpeed) ?? "" }),
            ("error", { "\(String(describing: shown.firmwareError))" }), ("full", { "\(shown.asked.rawValue)" }),
        ]
        func changed(_ reading: BoardReading) -> [String] {
            nonisolated(unsafe) var names: [String] = []
            for (name, value) in values { withObservationTracking { _ = value() } onChange: { names.append(name) } }
            shown.show(reading)
            return names.sorted()
        }
        var reading = Board(source: SimulatedBoard()).reading(.full)
        #expect(changed(reading).count >= 8)
        func change(_ body: (inout BoardReading) -> Void) -> [String] { body(&reading); return changed(reading) }
        #expect(change { _ in } == [])
        #expect(change { $0.temperature = 52.4 } == ["temperature"] && change { $0.temperature = 51.6 } == [])
        #expect(Wording.temperature(shown.temperature) == Wording.temperature(51.6))
        #expect(change { $0.fan = FanReading(rpm: 3004, level: 0.5, temperature: 50) } == ["fan"] && change { $0.fan = FanReading(rpm: 2996, level: 0.501, temperature: 51) } == [])
        #expect(change { $0.fan?.level = 0.52 } == ["fan"] && change { $0.fan?.fault = .noRotation } == ["fan"])
        #expect(change { $0.clocks[.arm] = 1_500_000_000 } == ["arm"] && change { $0.clocks[.arm] = 1_520_000_000 } == [] && Wording.frequency(shown.armClock) == Wording.frequency(1_520_000_000))
        #expect(change { $0.clocks[.v3d] = 0 } == ["v3d"] && Wording.graphics(shown.graphicsClock) == "Off" && change { $0.clocks[.v3d] = 500_400_000 } == ["v3d"] && Wording.graphics(shown.graphicsClock) == Wording.frequency(500_400_000))
        #expect(change { $0.coreVoltage = 0.8712 } == ["core"] && change { $0.coreVoltage = 0.8714 } == [] && change { $0.coreVoltage = 0.8726 } == ["core"] && Wording.voltage(shown.coreVoltage, digits: 3) == Wording.voltage(0.8726, digits: 3))
        #expect(change { $0.powerChannels = [PowerChannel(line: "EXT5V_V volt(24)=5.01200000V")!, PowerChannel(line: "BATT_V volt(25)=3.01000000V")!] } == ["battery", "input"])
        #expect(change { $0.powerChannels[0].value = 5.0139 } == [] && change { $0.powerChannels[0].value = 5.0161 } == ["input"] && Wording.voltage(shown.inputVoltage) == Wording.voltage(5.0161))
        #expect(change { $0.pcieLink = PCIeLink(generation: 1) } == ["link"] && change { $0.pcieLink = PCIeLink(generation: 1, hasFallenBack: true) } == ["link"])
        #expect(change { $0.throttling = [.undervoltageOccurred] } == ["throttling"] && change { $0.firmwareError = .timeout } == ["error"] && change { $0.asked = [] } == ["full"])
    }

    /// In a window of the test: the one in the menu bar exists only there.
    @Test(arguments: [("\u{1b}", 53, true), ("a", 0, false)] as [(String, UInt16, Bool)]) func escapeInTheMenu(key: String, code: UInt16, closes: Bool) throws {
        _ = NSApplication.shared            // without it no key reaches a view
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 308, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MenuPanel(monitor: monitor, fan: FanController(board: Board(source: SimulatedBoard()), defaults: defaults.values), speed: SpeedController(), quit: {}) { _ in })
        window.layoutIfNeeded()
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                  characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        var closed = false
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { _ in MainActor.assumeIsolated { closed = true } }
        defer { NotificationCenter.default.removeObserver(observer) }
        #expect(window.performKeyEquivalent(with: event) == closes)
        #expect(closed == closes)
    }

    /// Two seconds while somebody works with the values, five while they are only in sight or not at all.
    @Test func aWindowBehindOthersCanWait() {
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        monitor.start()
        #expect(monitor.interval == 5)
        monitor.look(from: .window, at: .init(parts: .processor, isDistant: true))
        #expect(monitor.interval == 5 && monitor.partsInterval == 10)
        monitor.look(from: .menu, at: .init(parts: .full))
        #expect(monitor.interval == 2 && monitor.partsInterval == 10)
        monitor.look(from: .menu, at: nil)
        #expect(monitor.interval == 5)
        monitor.look(from: .window, at: .init(parts: .processor))
        #expect(monitor.interval == 2 && monitor.partsInterval == 6)
        monitor.look(from: .window, at: nil)
        #expect(monitor.interval == 5)
    }

    /// The firmware keeps a core busy while it thinks. So nobody asks it for what nobody sees.
    @Test(.timeLimit(.minutes(1))) func asksOnlyForWhatIsSeen() async throws {
        let source = CountingBoard()
        let monitor = BoardMonitor(board: Board(source: source), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        func asked() -> Set<FirmwareRequest> { source.requests.withLock { $0 } }
        let summary: Set<FirmwareRequest> = [.temperature, .throttling], facts: Set<FirmwareRequest> = [.version, .usbMaxCurrent]
        let processor: Set<FirmwareRequest> = [.clock(.arm), .clock(.v3d), .voltage(.core)]
        monitor.start()
        while monitor.usbMaxCurrent == nil || !monitor.hasReading { try await Task.sleep(for: .milliseconds(5)) }
        #expect(asked() == summary.union(facts))
        monitor.look(from: .window, at: .init(parts: Pane.cooling.parts))
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked() == summary.union(facts))
        let start = ContinuousClock.now
        monitor.look(from: .window, at: .init(parts: Pane.overview.parts))
        while monitor.shown.armClock == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(.now - start < .seconds(1), "a new page does not wait for the timer, which has two seconds")
        #expect(asked() == summary.union(facts).union(processor) && monitor.shown.inputVoltage == nil)
        #expect(monitor.shown.text(Wording.voltage(nil), of: .power) == "–" && monitor.shown.text(Wording.voltage(nil), of: .processor) == Wording.notAvailable)
        source.requests.withLock { $0 = [] }
        monitor.look(from: .window, at: .init(parts: Pane.power.parts))
        while monitor.shown.inputVoltage == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(asked() == summary.union([.powerChannels]) && monitor.shown.armClock == nil)
        monitor.look(from: .menu, at: .init(parts: .full))
        while !monitor.reading.isFull { try await Task.sleep(for: .milliseconds(5)) }
        #expect(asked() == summary.union(processor).union([.powerChannels]) && monitor.shown.armClock != nil && monitor.shown.inputVoltage != nil)
        monitor.look(from: .menu, at: nil)
        monitor.look(from: .window, at: nil)
    }

    /// A part that was not asked for again keeps its values and its error, one that nobody sees any more goes.
    @Test func keepsWhatIsSeen() {
        let last = Board(source: SimulatedBoard()).reading(.full), new = BoardReading(temperature: 50)
        #expect(new.keeping([], of: last) == new)
        let processor = new.keeping(.processor, of: last)
        #expect(processor.asked == .processor && processor.clocks == last.clocks && processor.coreVoltage == last.coreVoltage && processor.pcieLink == last.pcieLink && processor.powerChannels.isEmpty && processor.temperature == 50)
        let power = new.keeping(.power, of: last)
        #expect(power.asked == .power && power.powerChannels == last.powerChannels && power.clocks.isEmpty && power.coreVoltage == nil)
        #expect(new.keeping(.full, of: BoardReading()) == new)
        var failed = last
        failed.firmwareError = .timeout
        failed.clocks = [:]
        #expect(new.keeping(.full, of: failed).firmwareError == .timeout && new.keeping([], of: failed).firmwareError == nil)
        #expect(last.keeping(.full, of: failed) == last)
    }

    /// Whoever begins to look during a reading in brief gets the full one right after it, not a second later.
    @Test func fullReadingAtOnce() async throws {
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        monitor.start()
        monitor.look(from: .menu, at: .init(parts: .full))
        let begin = ContinuousClock.now
        while monitor.reading.clocks.isEmpty, ContinuousClock.now - begin < .seconds(5) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(ContinuousClock.now - begin < .milliseconds(700))
        monitor.look(from: .menu, at: nil)
    }

    @Test func preferencesAreKept() {
        let first = AlertPreferences(defaults: defaults.values)
        #expect(BoardAlert.allCases.allSatisfy { first[$0] })
        first[.throttling] = false
        first[.heat] = false
        first[.heat] = true
        let second = AlertPreferences(defaults: defaults.values)
        #expect(second[.undervoltage] && second[.heat] && !second[.throttling])
    }

    /// From the timer to the notification, with a board that changes while it is watched.
    @Test(.timeLimit(.minutes(1))) func readsTheBoard() async {
        let source = SimulatedBoard()
        var continuation: AsyncStream<BoardAlert>.Continuation?
        let alerts = AsyncStream<BoardAlert> { continuation = $0 }
        let monitor = BoardMonitor(board: Board(source: source), preferences: AlertPreferences(defaults: defaults.values)) { alert, _ in continuation?.yield(alert) }
        monitor.look(from: .menu, at: .init(parts: .full))
        monitor.start()
        #expect(monitor.identity?.isSimulated == true)
        source.update { $0 = .undervoltage }
        var iterator = alerts.makeAsyncIterator()
        #expect(await iterator.next() == .undervoltage)
        while monitor.reading.inputVoltage != 4.58 { try? await Task.sleep(for: .milliseconds(5)) }
        monitor.look(from: .menu, at: nil)
    }

    /// A board whose power chip answers only when it is let, and whose firmware has at first no word for what stays the same.
    private final class SlowBoard: BoardSource {
        let board = SimulatedBoard()
        let powerChip = DispatchSemaphore(value: 0)
        let powerChipQuestions = Atomic(0)
        let isAwake = Atomic(false)

        func identity() throws(BoardError) -> BoardIdentity { try board.identity() }
        func clockLimits() -> ClockLimits { board.clockLimits() }
        func fan() throws(BoardError) -> FanReading { try board.fan() }
        func pcieLink() throws(BoardError) -> PCIeLink? { try board.pcieLink() }
        func bootloader() throws(BoardError) -> BootloaderReading { try board.bootloader() }
        func fanControl() throws(BoardError) -> FanControlState { try board.fanControl() }
        func statusLight() throws(BoardError) -> DriverSwitch { try board.statusLight() }
        func wifi() throws(BoardError) -> WiFiReading { try board.wifi() }
        func setWiFiRestart(_ isOn: Bool) throws(BoardError) { try board.setWiFiRestart(isOn) }
        func restartWiFi() throws(BoardError) -> WiFiRestartAnswer { try board.restartWiFi() }
        func setStatusLight(followsDisks: Bool) throws(BoardError) { try board.setStatusLight(followsDisks: followsDisks) }
        func setFanCurve(_ curve: FanCurve?) throws(BoardError) { try board.setFanCurve(curve) }
        func startRecord() -> StartRecord { board.startRecord() }

        func complete(_ identity: inout BoardIdentity) throws(BoardError) {
            guard isAwake.load(ordering: .relaxed) else { throw .timeout }
            try board.complete(&identity)
        }

        func response(to request: FirmwareRequest) throws(BoardError) -> String {
            if request == .powerChannels {
                powerChipQuestions.add(1, ordering: .relaxed)
                powerChip.wait()
            }
            return try board.response(to: request)
        }
    }

    /// The other values are shown while the power chip is still being asked, and its last ones stay until there are new ones.
    @Test(.timeLimit(.minutes(1))) func nothingWaitsForThePowerChip() async throws {
        let source = SlowBoard()
        let monitor = BoardMonitor(board: Board(source: source), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        monitor.look(from: .menu, at: .init(parts: .full))
        monitor.start()
        while monitor.reading.clocks.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!monitor.reading.isFull && monitor.reading.inputVoltage == nil && monitor.status.isNormal)
        #expect(monitor.shown.text(Wording.voltage(monitor.shown.inputVoltage), of: .power) == "–")
        source.powerChip.signal()
        while !monitor.reading.isFull { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.reading.inputVoltage == 5.1389)

        source.board.update { $0.temperature = 60 }
        while monitor.reading.temperature != 60 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.reading.isFull && monitor.reading.inputVoltage == 5.1389)
        // Not with every reading, but again after a while.
        #expect(source.powerChipQuestions.load(ordering: .relaxed) == 1)
        source.board.update { $0.setInputVoltage(4.9) }
        source.powerChip.signal()
        while monitor.reading.inputVoltage != 4.9 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(source.powerChipQuestions.load(ordering: .relaxed) == 2)
        monitor.look(from: .menu, at: nil)
    }

    /// What stays the same is asked for again as long as something of it is missing. Nothing known is lost over it.
    @Test(.timeLimit(.minutes(1))) func asksAgainForWhatIsMissing() async throws {
        let source = SlowBoard()
        let monitor = BoardMonitor(board: Board(source: source), preferences: AlertPreferences(defaults: defaults.values), factsInterval: 0.1) { _, _ in }
        for _ in 0..<20 { source.powerChip.signal() }
        monitor.look(from: .menu, at: .init(parts: .full))
        monitor.start()
        while monitor.firmwareVersion == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.identity?.revision == nil && monitor.identity?.name == "Raspberry Pi 5")
        source.isAwake.store(true, ordering: .relaxed)
        while monitor.identity?.revision == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.identity?.supplyCurrent == 5000 && monitor.firmwareVersion != nil && monitor.usbMaxCurrent == true)
        monitor.look(from: .menu, at: nil)
    }

    /// The page appears when there is an answer, and a driver without the question is asked once and never again.
    @Test(.timeLimit(.minutes(1))) func bootloader() async throws {
        let source = SimulatedBoard()
        let monitor = BoardMonitor(board: Board(source: source), preferences: AlertPreferences(defaults: defaults.values), factsInterval: 0) { _, _ in }
        monitor.look(from: .menu, at: .init(parts: .full))
        monitor.start()
        while monitor.bootloader == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(monitor.startDrive == .nvme && monitor.bootloader?.order?.code == 0xf461)
        monitor.look(from: .menu, at: nil)

        let old = CountingBoard()
        let second = BoardMonitor(board: Board(source: old), preferences: AlertPreferences(defaults: defaults.values), factsInterval: 0) { _, _ in }
        second.look(from: .menu, at: .init(parts: .full))
        second.start()
        while second.usbMaxCurrent == nil { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<5 { second.look(from: .menu, at: nil); second.look(from: .menu, at: .init(parts: .full)); try await Task.sleep(for: .milliseconds(40)) }
        #expect(second.bootloader == nil && old.questions.load(ordering: .relaxed) == 1)
        second.look(from: .menu, at: nil)
    }

    /// With a driver that does not know the bootloader's settings.
    private final class CountingBoard: BoardSource {
        let board = SimulatedBoard()
        let questions = Atomic(0)
        let requests = Mutex<Set<FirmwareRequest>>([])
        func identity() throws(BoardError) -> BoardIdentity { try board.identity() }
        func clockLimits() -> ClockLimits { board.clockLimits() }
        func fan() throws(BoardError) -> FanReading { try board.fan() }
        func pcieLink() throws(BoardError) -> PCIeLink? { try board.pcieLink() }
        func complete(_ identity: inout BoardIdentity) throws(BoardError) { try board.complete(&identity) }
        func response(to request: FirmwareRequest) throws(BoardError) -> String {
            requests.withLock { _ = $0.insert(request) }
            return try board.response(to: request)
        }
        func startRecord() -> StartRecord { board.startRecord() }
        func fanControl() throws(BoardError) -> FanControlState { try board.fanControl() }
        func statusLight() throws(BoardError) -> DriverSwitch { try board.statusLight() }
        func wifi() throws(BoardError) -> WiFiReading { try board.wifi() }
        func setWiFiRestart(_ isOn: Bool) throws(BoardError) { try board.setWiFiRestart(isOn) }
        func restartWiFi() throws(BoardError) -> WiFiRestartAnswer { try board.restartWiFi() }
        func setStatusLight(followsDisks: Bool) throws(BoardError) { try board.setStatusLight(followsDisks: followsDisks) }
        func setFanCurve(_ curve: FanCurve?) throws(BoardError) { try board.setFanCurve(curve) }
        func bootloader() throws(BoardError) -> BootloaderReading {
            questions.add(1, ordering: .relaxed)
            throw .unsupported(nil)
        }
    }

    @Test(.disabled(if: isOnRaspberryPi)) func anotherMac() {
        let monitor = BoardMonitor(board: Board(source: SystemBoard()), preferences: AlertPreferences(defaults: defaults.values)) { _, _ in }
        monitor.start()
        #expect(monitor.identity == nil)
        #expect(monitor.status.title == "Not a Raspberry Pi")
    }
}

struct WordingTests {
    /// Whoever has not installed a driver has to learn which one. One that is there and does not answer is not missing.
    @Test func theMissingDriverHasAName() {
        #expect(Wording.problem(.driverMissing("One")).contains("driver One is missing") && Wording.fanProblem(.driverMissing("Two")).contains("driver Two is missing"))
        #expect(!Wording.fanProblem(.failed(5)).contains("missing") && Wording.text(.unknown(isDriverMissing: true))?.contains(SystemBoard.clocksDriver) == true)
    }

    @Test func theReasonComesFirst() {
        #expect(BoardStatus(isRaspberryPi: true, alerts: [.throttling, .undervoltage], isComplete: true).title == "Low Voltage")
        #expect(BoardStatus(isRaspberryPi: true, alerts: [.throttling, .heat], isComplete: true).title == "High Temperature")
        #expect(BoardStatus(isRaspberryPi: true, alerts: [.throttling], isComplete: true).isAlert)
        #expect(BoardStatus(isRaspberryPi: true, alerts: [], isComplete: true).title == "Normal")
    }

    /// Without the firmware's word nobody says that all is well.
    @Test func notNormalWithoutTheFirmware() {
        #expect(BoardStatus(isRaspberryPi: true, alerts: [], isComplete: false).title == "No Known Problems")
    }

    @Test func notNormalWithAFaultOfTheFan() {
        let still = BoardStatus(isRaspberryPi: true, alerts: [], isComplete: true, fanFault: .noRotation)
        #expect(still.title == "Fan Not Spinning" && !still.isNormal && !still.isAlert)
        #expect(BoardStatus(isRaspberryPi: true, alerts: [], isComplete: true, fanFault: .noTemperature).title == "Check the Fan")
        #expect(BoardStatus(isRaspberryPi: true, alerts: [.heat], isComplete: true, fanFault: .noRotation).title == "High Temperature")
        #expect(BoardStatus(isRaspberryPi: true, alerts: [], isComplete: true).isNormal)
        // The menu bar: the logo unless there is an alert or no Raspberry Pi.
        #expect(BoardStatus(isRaspberryPi: true, alerts: [], isComplete: true).showsLogo && BoardStatus(isRaspberryPi: true, alerts: [], isComplete: false).showsLogo)
        #expect(BoardStatus(isRaspberryPi: true, alerts: [], isComplete: false, isReading: true).showsLogo && still.showsLogo)
        #expect(!BoardStatus(isRaspberryPi: false, alerts: [], isComplete: false).showsLogo)
        for alert in BoardAlert.allCases { #expect(!BoardStatus(isRaspberryPi: true, alerts: [alert], isComplete: true).showsLogo) }
    }

    /// "Not Available" is said only of what has been asked for.
    @Test func notAskedYet() {
        let board = Board(source: SimulatedBoard(.withoutFirmware)), shown = ShownReading()
        shown.show(board.reading(.summary))
        #expect(shown.text(Wording.voltage(nil), of: .power) == "–")
        shown.show(board.reading(.full))
        #expect(shown.text(Wording.voltage(nil), of: .power) == Wording.notAvailable)
    }

    /// Never a switch that does nothing. A driver that didn't answer once is no reason to dim one.
    @Test func alertsThatCannotCome() {
        func dimmed(_ state: SimulatedBoard.State) -> [BoardAlert] {
            let shown = ShownReading()
            shown.show(Board(source: SimulatedBoard(state)).reading(.summary))
            return BoardAlert.allCases.filter { shown.obstacle(to: $0) != nil }
        }
        #expect(dimmed(.init()) == [] && dimmed(.withoutFan) == [])
        #expect(dimmed(.withoutFirmware) == [.undervoltage, .throttling])
        #expect(dimmed(.withoutDrivers) == BoardAlert.allCases)
        for (error, isLasting) in [(.timeout, false), (.failed(-1), false), (.unsupported(nil), true), (.notPermitted, true)] as [(BoardError, Bool)] {
            var state = SimulatedBoard.State.withoutDrivers
            state.firmwareError = error
            #expect(dimmed(state) == (isLasting ? BoardAlert.allCases : []))
        }
        #expect(ShownReading().obstacle(to: .heat) == nil)
        #expect(Wording.dimmedAlerts(.driverMissing("")).hasPrefix("Dimmed") && Wording.dimmedAlerts(.notPermitted) == Wording.problem(.notPermitted))
    }

    /// The graphics processor of a Pi 5 that has nothing to draw, as its firmware reports it.
    @Test func aClockThatIsOff() {
        let source = SimulatedBoard()
        source.update { $0.clocks[.v3d] = 0 }
        let reading = Board(source: source).reading(.full)
        #expect(Wording.graphics(reading.clocks[.v3d]) == "Off")
        #expect(Wording.frequency(reading.clocks[.arm]) == "2.4 GHz")
    }

    @Test func startOrder() {
        func words(_ text: String) -> String { Wording.order(BootloaderReading(settings: BootloaderSettings(text: text))) }
        #expect(words("BOOT_ORDER=0xf461") == "SD card, then NVMe drive, then USB drive" && words("BOOT_ORDER=0xf146").hasPrefix("NVMe drive, then USB drive"))
        #expect(words("") == "SD card, then USB drive (default)" && words("BOOT_ORDER=0xf81") == "SD card, then unknown (8)" && words("BOOT_ORDER=0xf") == "Nothing")
        #expect(words("BOOT_ORDER=hidden") == Wording.unclear)
    }

    @Test func pcieSpeed() {
        #expect(Wording.pcieSpeed(PCIeLink(generation: 3)) == "Generation 3 (\(8.formatted()) GT/s)")
        #expect(Wording.pcieSpeed(PCIeLink(generation: 1)).contains(2.5.formatted()) && Wording.pcieSpeed(PCIeLink(generation: 5)) == "Generation 5")
    }

    /// The widget shows a reading as it came, without the app's rounding.
    @Test func fanSpeed() {
        #expect(Wording.fan(FanReading(rpm: 2794, level: 0.25)) == Wording.fan(FanReading(rpm: 2790, level: 0.25)))
        #expect(Wording.fan(FanReading(rpm: 2795, level: 0.25)) == Wording.fan(FanReading(rpm: 2800, level: 0.25)))
    }

    @Test func missingValues() {
        #expect(Wording.temperature(nil) == Wording.notAvailable)
        #expect(Wording.voltage(nil) == Wording.notAvailable)
        #expect(Wording.fan(nil) == Wording.notAvailable)
        #expect(Wording.supply(nil) == Wording.notAvailable)
        #expect(Wording.history(nil).isEmpty)
    }

    /// What lasts is not told a second time as history.
    @Test func history() {
        let both: ThrottlingState = [.undervoltage, .undervoltageOccurred, .throttlingOccurred]
        #expect(Wording.history(both) == ["Low Voltage", "Processor Slowed Down"])
        #expect(Wording.history(both, without: [.undervoltage]) == ["Processor Slowed Down"])
        #expect(Wording.history([.undervoltage]).isEmpty)
    }

    @Test func trademark() {
        #expect(Wording.trademark.contains("Raspberry Pi is a trademark of Raspberry Pi Ltd."))
        #expect(Wording.trademark.contains("Not affiliated with or endorsed by"))
        #expect(Pane.allCases.allSatisfy { !$0.title.contains("Raspberry") })
    }

    /// macOS says "denied" while its question is open.
    @Test func permissionForNotifications() {
        #expect(Notifier.Permission(.denied, isAsking: true) == .asked && Notifier.Permission(.notDetermined, isAsking: true) == .asked)
        #expect(Notifier.Permission(.denied, isAsking: false) == .denied && Notifier.Permission(.notDetermined, isAsking: false) == .notAsked)
        #expect(Notifier.Permission(.authorized, isAsking: true) == .allowed && Notifier.Permission(.provisional, isAsking: false) == .allowed)
    }

    @Test func faultsOfTheFan() {
        #expect(Wording.fan(FanReading(rpm: 0, level: 1, fault: .noRotation)) == "Not Spinning")
        #expect(Wording.fanFault(.other("a new fault")).contains("a new fault"))
    }

    @Test func links() {
        #expect(Set(SystemSettingsLink.forRaspberryPiOwners.map(\.id)).count == SystemSettingsLink.forRaspberryPiOwners.count)
        #expect(SystemSettingsLink.forRaspberryPiOwners.allSatisfy { $0.url.scheme == "x-apple.systempreferences" })
    }
}

struct WindowTests {
    /// The window has the name of its pane, as in System Settings.
    @Test func title() async throws {
        _ = NSApplication.shared
        let store = TestDefaults(), preferences = AlertPreferences(defaults: store.values)
        defer { withExtendedLifetime(store) {} }
        let monitor = BoardMonitor(board: Board(source: SimulatedBoard()), preferences: preferences) { _, _ in }
        let navigation = Navigation()
        let window = SettingsWindow(monitor: monitor, fan: FanController(board: Board(source: SimulatedBoard()), defaults: TestDefaults().values), light: SwitchController(.statusLight, board: Board(source: SimulatedBoard()), defaults: TestDefaults().values), wifi: WiFiController(board: Board(source: SimulatedBoard()), defaults: TestDefaults().values), bootMode: BootModeController(source: SimulatedBootMode()), bootloader: BootloaderController(editor: SimulatedBootloaderEditor(), defaults: TestDefaults().values), speed: SpeedController(), pins: PinMonitor(), icon: MenuBarIcon(defaults: TestDefaults().values), preferences: preferences, notifier: Notifier(choose: { _ in }), navigation: navigation)
        #expect(window.title == "Overview")
        for pane in [Pane.cooling, .general] {      // twice, as the observation has to be set up again each time
            navigation.show(pane)
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.title == pane.title)
        }
    }

    @Test func backAndForward() {
        let navigation = Navigation()
        #expect(!navigation.canGoBack && !navigation.canGoForward)
        navigation.show(.power)
        navigation.show(.power)
        navigation.show(.cooling)
        navigation.goBack()
        #expect(navigation.pane == .power)
        navigation.goBack()
        #expect(navigation.pane == .overview && !navigation.canGoBack)
        navigation.goBack()
        navigation.goForward()
        #expect(navigation.pane == .power && navigation.canGoForward)
        navigation.show(.general)
        #expect(!navigation.canGoForward)
    }
}
