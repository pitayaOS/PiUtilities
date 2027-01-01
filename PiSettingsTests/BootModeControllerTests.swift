// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

import PiKit
import Testing

struct BootModeControllerTests {
    private func open(_ source: SimulatedBootMode) async -> BootModeController {
        let controller = BootModeController(source: source, user: "pi")
        await controller.update()
        controller.appear()
        return controller
    }

    @Test func hiddenWithoutTheCommand() async {
        let source = SimulatedBootMode(nil)
        let controller = await open(source)
        #expect(!controller.isAvailable && controller.mode == nil && controller.old == nil)
        source.state = BootModeStatus(next: .mixed, now: .desktop)
        await controller.update()
        #expect(controller.isAvailable && controller.mode == nil && controller.old == nil)
    }

    /// Nobody is brought where no keyboard types: neither from a page that hides it, nor from one that has to show what is half set.
    @Test func hiddenWithoutAKeyboard() async {
        for state in [BootModeStatus(next: .set(.desktop), now: .desktop), .init(next: .set(.desktop), now: .desktop, hasKeyboard: true, hasScreen: false), .init(next: .mixed, now: .desktop)] {
            let source = SimulatedBootMode(state)
            let controller = await open(source)
            #expect(controller.isAvailable == (state.next == .mixed) && controller.choices == [.desktop])
            await controller.choose(.console)
            #expect(controller.question?.canGoOn == false && controller.question.map(Wording.text)?.contains("SSH") == false)
            await controller.confirm()
            #expect(source.calls.isEmpty)
        }
    }

    /// Set already, by hand or with another loader: it is said, whatever Remote Login does, and both can be chosen.
    @Test func setWithoutAKeyboard() async {
        let source = SimulatedBootMode(.init(next: .set(.console), now: .desktop))
        let controller = await open(source)
        #expect(controller.isAvailable && controller.choices == [.desktop, .console] && controller.obstacles.isEmpty && controller.status.map(Wording.login)?.contains("no keyboard will work") == true)
        await controller.choose(.desktop)
        #expect(source.calls == [.desktop] && !controller.isAvailable)
        source.state?.now = .console
        await controller.update()
        #expect(controller.isAvailable && controller.old == .console, "only the restart is missing")
        source.state = .init(next: .unknown, now: .console)
        await controller.choose(.console)
        #expect(controller.question.map(Wording.text)?.contains("keyboard") == false && controller.question?.canGoOn == false, "nothing was said about it")
    }

    /// Nothing is set before the person has read what it means.
    @Test func theTextConsoleIsAskedFor() async {
        let source = SimulatedBootMode(concerns: [.noRemoteLogin])
        let controller = await open(source)
        await controller.choose(.console)
        #expect(controller.question == .init(status: source.state!, concerns: [.noRemoteLogin]) && controller.question?.canGoOn == true)
        #expect(source.calls.isEmpty && controller.mode == .desktop && !controller.isWorking)
        await controller.confirm()
        #expect(source.calls == [.console] && controller.mode == .console && controller.old == .desktop && controller.question == nil && !controller.isWorking)
        await controller.choose(.desktop)
        #expect(source.calls == [.console, .desktop] && controller.mode == .desktop && controller.old == nil && controller.question == nil)
        await controller.choose(.desktop)
        #expect(source.calls.count == 2, "it is set already")
    }

    @Test(arguments: BootModeConcern.allCases.filter { $0.isObstacle(worksByHand: true) })
    func nobodyIsLockedOut(concern: BootModeConcern) async throws {
        let source = SimulatedBootMode(concerns: [concern, .noRemoteLogin])
        let controller = await open(source)
        await controller.choose(.console)
        let question = try #require(controller.question)
        #expect(!question.canGoOn && !Wording.text(question).contains("sudo raspi-config"))
        #expect(source.calls.isEmpty)
    }

    /// It shows what is set, and not what was clicked.
    @Test func refused() async {
        let source = SimulatedBootMode(.init(next: .set(.console), now: .console))
        let controller = await open(source)
        source.error = .failed("no")
        await controller.choose(.desktop)
        #expect(controller.mode == .console && controller.failure == .init(mode: .desktop, error: .failed("no"), hasChanged: false) && controller.needsWayByHand, "the command for the way back has just failed")
        source.error = .cancelled
        await controller.choose(.desktop)
        #expect(controller.mode == .console && controller.failure == nil, "whoever cancels knows it")
        source.error = nil
        await controller.choose(.desktop)
        #expect(controller.mode == .desktop && controller.old == .console && !controller.needsWayByHand)
    }

    /// Over SSH, while the app is in front.
    @Test func changedElsewhere() async {
        let source = SimulatedBootMode()
        let controller = await open(source)
        source.state = .init(next: .set(.console), now: .desktop)
        await controller.choose(.desktop)
        #expect(source.calls == [.desktop] && controller.mode == .desktop, "the page had an old answer")
        source.state = .init(next: .set(.console), now: .desktop)
        await controller.choose(.console)
        #expect(source.calls.count == 1 && controller.mode == .console && controller.question == nil && !controller.isWorking)
    }

    @Test func aFailureThatIsOver() async {
        let source = SimulatedBootMode()
        let controller = await open(source)
        source.error = .failed("no")
        await controller.choose(.console)
        await controller.confirm()
        await controller.update()
        #expect(controller.failure != nil && !controller.needsWayByHand, "coming back from the question for the password does not take it away")
        source.state = .init(next: .set(.console), now: .desktop)
        await controller.update()
        #expect(controller.failure == nil)
    }

    @Test func halfWay() async {
        let source = SimulatedBootMode(.init(next: .set(.console), now: .console))
        let controller = await open(source)
        source.error = .failed("no")
        source.failsWith = .init(next: .mixed, now: .console)
        await controller.choose(.desktop)
        #expect(controller.failure == .init(mode: .desktop, error: .failed("no"), hasChanged: true) && controller.mode == nil)
        #expect(!Wording.text(controller.failure!).contains("wasn't changed"))
        source.failsWith = nil
        source.state = nil
        await controller.choose(.desktop)
        #expect(controller.status == nil && controller.isAvailable == (controller.failure != nil))
    }

    /// Whoever leaves the page takes the question along, and it is not older than its answer.
    @Test func anOldQuestion() async {
        let source = SimulatedBootMode()
        let controller = await open(source)
        await controller.choose(.console)
        controller.disappear()
        #expect(controller.question == nil)
        await controller.choose(.console)
        #expect(controller.question == nil, "the page has gone meanwhile")
        controller.appear()
        await controller.choose(.console)
        #expect(controller.question?.canGoOn == true)
        source.concerns = [.fileVault]
        await controller.confirm()
        #expect(source.calls.isEmpty && controller.question?.canGoOn == false)
    }

    @Test func withFileVault() async {
        let source = SimulatedBootMode(.init(next: .set(.desktop), now: .desktop, hasKeyboard: true, worksWithFileVault: true), concerns: [.fileVault])
        let controller = await open(source)
        await controller.choose(.console)
        #expect(controller.question?.canGoOn == true && controller.question.map(Wording.text)?.contains("you log in once more") == true && controller.question.map(Wording.text)?.contains("experimental") == true)
        await controller.confirm()
        #expect(source.calls == [.console] && controller.obstacles.isEmpty)
    }

    /// The rule hangs on what boot-mode says of the next start.
    @Test func withAKeyboard() async {
        let source = SimulatedBootMode(.init(next: .set(.desktop), now: .desktop, hasKeyboard: true), concerns: [.noRemoteLogin])
        let controller = await open(source)
        await controller.choose(.console)
        #expect(controller.question?.canGoOn == true && controller.question.map(Wording.text)?.contains("Remote Login") == true && controller.question.map(Wording.text)?.contains("experimental") == false)
        #expect(source.calls.isEmpty && controller.question.map(Wording.text)?.contains(Wording.protection) == true && Wording.protection.contains("network addresses"), "what it costs, before anything is changed")
        source.state?.hasKeyboard = false
        await controller.confirm()
        #expect(source.calls.isEmpty && controller.question?.canGoOn == false, "it has gone while the question was there")
        source.state?.hasKeyboard = true
        source.state?.hasScreen = false
        await controller.choose(.console)
        #expect(source.calls.isEmpty && controller.question?.canGoOn == false && controller.question.map(Wording.text)?.contains("serial port") == true)
        source.state?.hasScreen = true
        await controller.choose(.console)
        await controller.confirm()
        #expect(source.calls == [.console] && controller.obstacles.isEmpty)
    }

    /// Remote Login may be switched off after the choice.
    @Test func lockedOutLater() async {
        let source = SimulatedBootMode(.init(next: .set(.console), now: .desktop))
        let controller = await open(source)
        #expect(controller.obstacles.isEmpty)
        source.concerns = [.noRemoteLogin, .noPassword, .fileVault]
        await controller.update()
        #expect(controller.obstacles == [.noRemoteLogin, .fileVault], "the password is not tried each time: that counts as a failed login")
        source.state = .init(next: .set(.desktop), now: .desktop)
        await controller.update()
        #expect(controller.obstacles.isEmpty)
    }

    @Test func aCommandThatIsNotUsed() async {
        for obstacle in [BootModeStatus.Obstacle.missing, .notSafe] {
            let source = SimulatedBootMode(.init(next: .set(.console), now: nil, obstacle: obstacle))
            let controller = await open(source)
            #expect(controller.isAvailable)
            await controller.choose(.desktop)
            #expect(source.calls.isEmpty && controller.mode == .console)
        }
    }

    @Test func aHalfSetOneIsMended() async {
        let source = SimulatedBootMode(.init(next: .mixed, now: .desktop))
        let controller = await open(source)
        await controller.choose(.desktop)
        #expect(source.calls == [.desktop] && controller.mode == .desktop)
    }
}
