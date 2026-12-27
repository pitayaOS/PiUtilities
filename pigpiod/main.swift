// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import Foundation
import PiHeader
#if DEBUG
import PiHeader.Simulation

// Only for work on a Mac: a header in memory, without the flash chip. "17-27 6-13" are wires between pins, "no-pwm" is
// a driver without PWM, and a memory is on I2C at 0x50.
if let wires = ProcessInfo.processInfo.environment["PIGPIOD_SIMULATE"] {
    sim_start()
    sim_remove_flash()
    sim_spi_loop(true, 0)
    sim_i2c_add(0x50, 32)
    sim_pwm_away(wires.contains("no-pwm"))
    for wire in wires.split(separator: " ").map({ $0.split(separator: "-").compactMap { Int32($0) } }) where wire.count == 2 { sim_connect(wire[0], wire[1]) }
}
#endif

func run() throws {
    // Some scripts start it with these closed. Without this a pipe or a client's socket would get their numbers, and lines of the log.
    var spare = open("/dev/null", O_RDWR)
    while 0...2 ~= spare { spare = open("/dev/null", O_RDWR) }
    close(spare)

    let options = try Options(Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment)
    if options.showsUsage { return print(Options.usage) }
    if options.showsVersion { return print("79") }
    if !options.staysInFront, !Background.isHere { exit(Background.start()) }

    signal(SIGPIPE, SIG_IGN)
    let log = Log.lines(to: 2, limit: Background.isHere ? Background.room : nil)
    do { _ = try look() } catch { throw Failure(message: (error as? Refusal)?.reason ?? "\(error)") }
    let server = try Server(port: options.port, daemon: Daemon(log: log, permitted: options.pins), log: log, admits: { Peer.usual.isAdmitted($0) })
    server.start()
    options.remarks.forEach { log($0) }
    log("pigpiod for macOS is ready on port \(server.port), for programs on this Mac.")
    Background.tellReady()
    while true { pause() }
}

do {
    try run()
} catch {
    let message = (error as? Failure)?.message ?? (error as? Refusal)?.reason ?? "\(error)"
    fputs("pigpiod: \(message)\n", stderr)
    Background.tellReady(message)
    exit(1)
}
