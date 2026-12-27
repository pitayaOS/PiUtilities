// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import FanCalls
import IOKit
@testable import PiKit
import Synchronization
import Testing

/// Stands in for the fan's driver: it checks a curve as `FanCalls.h` says, and a curve ends with its connection.
private final class PretendedFanDriver: FanDriver {
    struct State {
        var errorAtOpen: kern_return_t?
        var errors: [kern_return_t] = []
        var open: Set<io_connect_t> = []
        var opened: io_connect_t = 0
        var dead: Set<io_connect_t> = []
        var owner: io_connect_t?
        var set: [UInt8] = []
        var faults: [String] = []
        var state = kFanNobody
        var answers = MemoryLayout<FanLook>.size
    }

    let state = Mutex(State())

    func open(_ connection: inout io_connect_t) -> kern_return_t {
        let result = state.withLock { state -> Result<io_connect_t, NSErrorCode> in
            if let error = state.errorAtOpen { return .failure(NSErrorCode(code: error)) }
            state.opened += 1
            state.open.insert(state.opened)
            return .success(state.opened)
        }
        switch result {
        case .success(let number): connection = number; return KERN_SUCCESS
        case .failure(let error): return error.code
        }
    }
    struct NSErrorCode: Error { var code: kern_return_t }

    func close(_ connection: io_connect_t) {
        state.withLock { state in
            if state.open.remove(connection) == nil { state.faults.append("closed twice") }
            if state.owner == connection { state.owner = nil }
        }
    }

    func call(_ connection: io_connect_t, _ selector: UInt32, _ input: [UInt8], _ output: inout [UInt8]) -> kern_return_t {
        var answer = output
        let result = state.withLock { state -> kern_return_t in
            if !state.open.contains(connection) { state.faults.append("a call on a closed connection") }
            if state.dead.contains(connection) { return MACH_SEND_INVALID_DEST }
            if !state.errors.isEmpty { return state.errors.removeFirst() }
            switch Int(selector) {
            case kFanLook:
                guard input.isEmpty, output.count == MemoryLayout<FanLook>.size else { return kIOReturnBadArgument }
                var look = FanLook()
                look.state = UInt32(state.owner == nil ? state.state : state.owner == connection ? kFanMine : kFanOther)
                look.hysteresis = 5000
                look.own = SimulatedBoard.State.driversCurve.forDriver
                look.lowest = look.own
                if state.owner != nil { look.set = state.set.withUnsafeBytes { $0.loadUnaligned(as: FanCalls.FanCurve.self) } }
                answer = Array(withUnsafeBytes(of: look) { Array($0) }.prefix(state.answers))
            case kFanSet:
                guard input.count == MemoryLayout<FanCalls.FanCurve>.size, output.isEmpty else { return kIOReturnBadArgument }
                if state.owner == connection { state.owner = nil }
                let curve = input.withUnsafeBytes { $0.loadUnaligned(as: FanCalls.FanCurve.self) }
                guard curve.reserved == 0, let parsed = PiKit.FanCurve(curve), parsed.isValid, parsed.forDriver.bytes == input else { return kIOReturnBadArgument }
                (state.owner, state.set) = (connection, input)
            case kFanReset:
                guard input.isEmpty, output.isEmpty else { return kIOReturnBadArgument }
                if state.owner == connection { state.owner = nil }
            default: return kIOReturnBadArgument
            }
            return KERN_SUCCESS
        }
        output = answer
        return result
    }
}

private extension FanCalls.FanCurve {
    var bytes: [UInt8] { withUnsafeBytes(of: self) { Array($0) } }
}

struct FanLinkTests {
    private let curve = FanCurve([.init(from: 0, speed: 102), .init(from: 45_000, speed: 255)])

    @Test func theContractsSizes() {
        #expect(MemoryLayout<FanCalls.FanCurve>.size == 72 && MemoryLayout<FanLook>.size == 224)
        #expect(curve.forDriver.bytes.prefix(28) == [2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 102, 0, 0, 0, 0xc8, 0xaf, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0])
        #expect(curve.forDriver.bytes.dropFirst(24).allSatisfy { $0 == 0 })
    }

    @Test func aCurveLivesAsLongAsItsConnection() throws {
        let driver = PretendedFanDriver()
        var link: FanLink? = FanLink(driver: driver)
        #expect(try link!.state() == FanControlState(holder: .nobody, own: SimulatedBoard.State.driversCurve, lowest: SimulatedBoard.State.driversCurve))
        try link!.set(curve)
        let state = try link!.state()
        #expect(state.holder == .thisApp && state.set == curve)
        #expect(driver.state.withLock { $0.opened } == 1, "one connection for all")
        let other = FanLink(driver: driver)
        #expect(try other.state().holder == .anotherApp)
        try other.set(nil)
        #expect(try link!.state().holder == .thisApp, "somebody else's reset changes nothing")
        try link!.set(nil)
        #expect(try link!.state().holder == .nobody)
        try link!.set(curve)
        link = nil
        #expect(try other.state().holder == .nobody)
        #expect(driver.state.withLock { $0.faults.isEmpty && $0.open.count == 1 })
    }

    @Test func aRefusedCurve() throws {
        let driver = PretendedFanDriver(), link = FanLink(driver: driver)
        try link.set(curve)
        #expect(throws: BoardError.failed(kIOReturnBadArgument)) { try link.set(FanCurve([.init(from: 0, speed: 20)])) }
        #expect(throws: BoardError.failed(kIOReturnBadArgument)) { try link.set(FanCurve((0..<9).map { .init(from: $0 * 6000, speed: 255) })) }
        #expect(try link.state().holder == .nobody)
    }

    @Test func whoMayNot() {
        let driver = PretendedFanDriver(), link = FanLink(driver: driver)
        for (code, error) in [(kIOReturnNotPrivileged, BoardError.notPermitted), (kIOReturnUnsupported, .unsupported(nil)), (kIOReturnNoDevice, .driverMissing(SystemBoard.fanDriver)),
                              (kIOReturnNotReady, .driverMissing(SystemBoard.fanDriver)), (kIOReturnNoResources, .failed(kIOReturnNoResources))] {
            driver.state.withLock { $0.errorAtOpen = code }
            #expect(throws: error) { try link.state() }
            #expect(throws: error) { try link.set(curve) }
        }
        driver.state.withLock { ($0.errorAtOpen, $0.errors) = (nil, [kIOReturnNotPrivileged]) }
        #expect(throws: BoardError.notPermitted) { try link.set(curve) }
        #expect(throws: Never.self) { try link.set(curve) }
        // The user is not at the screen any more: the curve from before stays, and can still be seen.
        driver.state.withLock { $0.errors = [kIOReturnNotPrivileged] }
        #expect(throws: BoardError.notPermitted) { try link.set(FanCurve([.init(from: 0, speed: 255)])) }
        #expect((try? link.state())?.set == curve)
    }

    @Test func aDriverThatEnds() throws {
        let driver = PretendedFanDriver(), link = FanLink(driver: driver)
        try link.set(curve)
        driver.state.withLock { state in
            state.dead = state.open
            state.owner = nil
        }
        #expect(try link.state().holder == .nobody, "the new one knows no curve, and it is for the app to set it again")
        #expect(driver.state.withLock { $0.opened == 2 && $0.open.count == 1 && $0.faults.isEmpty })
        driver.state.withLock { $0.errors = [kIOReturnNotReady, kIOReturnNotReady] }
        #expect(throws: BoardError.driverMissing(SystemBoard.fanDriver)) { try link.set(curve) }
    }

    @Test func answersThatMakeNoSense() {
        let driver = PretendedFanDriver(), link = FanLink(driver: driver)
        driver.state.withLock { $0.answers = 80 }
        #expect(throws: BoardError.unsupported(nil)) { try link.state() }
        var look = FanLook()
        #expect(FanControlState(look) == nil)
        look.own = curve.forDriver
        look.lowest = look.own
        look.set.count = 9
        look.state = 77
        #expect(FanControlState(look)?.holder == .nobody && FanControlState(look)?.set == nil)
    }

    @Test func rules() {
        func isValid(_ steps: (Int32, UInt32)...) -> Bool { FanCurve(steps.map { .init(from: $0.0, speed: $0.1) }).isValid }
        #expect(isValid((0, 64)) && isValid((0, 255)) && isValid((0, 64), (5001, 64), (85_000, 255)) && SimulatedBoard.State.driversCurve.isValid)
        #expect(!isValid() && !isValid((1, 64)) && !isValid((0, 63)) && !isValid((0, 256)) && !isValid((0, 64), (5000, 64)) && !isValid((0, 64), (85_001, 64)) && !isValid((0, 65), (6000, 64)))
    }

    @Test func levels() {
        var state = FanControlState(holder: .nobody, own: SimulatedBoard.State.driversCurve, lowest: SimulatedBoard.State.driversCurve)
        #expect(state.level(at: 40) == 64.0 / 255 && state.level(at: 50) == 102.0 / 255 && state.level(at: 90) == 1 && state.level(at: -5) == 64.0 / 255)
        state.set = FanCurve([.init(from: 0, speed: 102)])
        #expect(state.level(at: 40) == 102.0 / 255 && state.level(at: 60) == 153.0 / 255, "never below the lowest")
        #expect(!state.allowsQuieter)
        state.lowest = SimulatedBoard.State.driversLowest
        #expect(state.allowsQuieter && SimulatedBoard.State.driversLowest.isValid)
        state.lowest = FanCurve([.init(from: 0, speed: 255)])
        #expect(!state.allowsQuieter)
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").setFanCurve(nil) }
        #expect(throws: BoardError.notRaspberryPi) { try SystemBoard(model: "Mac16,1").fanControl() }
    }
}
