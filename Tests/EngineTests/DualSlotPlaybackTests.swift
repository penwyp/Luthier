import Testing
@testable import OledStudio

struct DualSlotPlaybackTests {
    private let start = ContinuousClock.now
    private func time(_ ms: Int) -> ContinuousClock.Instant { start + .milliseconds(ms) }

    @Test func continuousUsesAcknowledgedPhaseAndRenewsDuringWait() {
        let options = DualSlotOptions(cycleDuration: .milliseconds(400), finishCycleBeforeReturn: true)
        var s = DualSlotSchedule(duration: .milliseconds(160), options: options)
        s.trigger(at: start)
        s.didActivate(at: time(20))
        var late = s
        #expect(late.shouldReturn(at: time(600)) == true)
        #expect(s.shouldReturn(at: time(250)) == false)
        var uninterrupted = s
        #expect(uninterrupted.shouldReturn(at: time(419)) == false)
        #expect(uninterrupted.shouldReturn(at: time(421)) == true)
        s.trigger(at: time(360))
        #expect(!s.pendingActivation && s.scheduledReturnAt == nil)
        #expect(s.shouldReturn(at: time(420)) == false)
        #expect(s.shouldReturn(at: time(530)) == false)
        #expect(s.shouldReturn(at: time(819)) == false)
        #expect(s.shouldReturn(at: time(821)) == true)
    }

    @Test func continuousHonorsBoundaryToleranceAndWaitCap() {
        let options = DualSlotOptions(cycleDuration: .milliseconds(400), finishCycleBeforeReturn: true,
                                      maxCycleWait: .milliseconds(30))
        for ms in [350, 400, 450, 451] {
            var s = DualSlotSchedule(duration: .milliseconds(ms), options: options)
            s.trigger(at: start)
            s.didActivate(at: start)
            #expect(s.shouldReturn(at: time(ms - 1)) == false)
            #expect(s.shouldReturn(at: time(ms)) == (ms <= 450))
            #expect(s.shouldReturn(at: time(ms + 31)) == true)
        }
    }

    @Test(arguments: OneShotRetriggerPolicy.allCases)
    func oneShotCountsFromActivationAndQueuesAtMostOne(_ policy: OneShotRetriggerPolicy) {
        let options = DualSlotOptions(playbackMode: .oneShot, cycleDuration: .milliseconds(400), oneShotRetrigger: policy)
        var s = DualSlotSchedule(duration: .seconds(5), options: options)
        s.trigger(at: start)
        s.trigger(at: time(60))
        #expect(s.pendingActivation && s.oneShotTargetCycles == 1 && s.activeUntil == nil)
        s.didActivate(at: time(120))
        s.trigger(at: time(250))
        s.trigger(at: time(350))
        let end = policy == .ignore ? 520 : 920
        #expect(s.shouldReturn(at: time(end - 1)) == false)
        #expect(s.shouldReturn(at: time(end + 1)) == true)
        s.reset()
        #expect(s.activeStartedAt == nil && s.activeUntil == nil && s.oneShotTargetCycles == 0 && !s.pendingActivation)
    }

    @Test func invalidCycleFallsBackToHoldAndQueueStopsAtTen() {
        let options = DualSlotOptions(playbackMode: .oneShot, cycleDuration: .zero, oneShotRetrigger: .queueOne)
        var s = DualSlotSchedule(duration: .seconds(1), options: options)
        s.trigger(at: start)
        s.didActivate(at: start)
        #expect(s.activeUntil == time(1000))
        for i in 0..<10 { s.trigger(at: time(i * 1000 + 200)) }
        #expect(s.oneShotTargetCycles == 10 && s.activeUntil == time(10_000))
    }
}
