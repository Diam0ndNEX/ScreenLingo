import Foundation

/// Deterministic synthetic time is intentionally independent of wall time.
/// These tests verify critical-path decisions and regressions, not Apple model speed.
private struct CandidateIdentity: Equatable {
    let session: UUID
    let caption: String
    let text: String
    let source: String
    let target: String
    let rules: String
    let layout: Int
    let rotation: Int
    let context: Int
}

private struct CandidatePlan: Equatable {
    let units: [String]
    let exactKeys: [String]
}

private struct FakePlanBuilder {
    var work = ExactPlanReuseCache<CandidateIdentity, CandidatePlan>(capacity: 4)
    var builds = 0
    var reuses = 0

    mutating func prepare(_ identity: CandidateIdentity, reuse: Bool) -> (CandidatePlan, Double) {
        if reuse, let plan = work.lookup(identity) {
            reuses += 1
            return (plan, 0.3)
        }
        builds += 1
        let units = identity.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let keys = units.map {
            SharedTranslationWork.unitKey(source: identity.source, target: identity.target,
                                          text: $0, protectedWords: [], rules: identity.rules)
        }
        let result = CandidatePlan(units: units, exactKeys: keys)
        work.insert(result, for: identity)
        return (result, 20.3)
    }
}

private struct PathTrace {
    let firstOCR: Double
    let confirmedAt: Double
    let resultReadyAt: Double
    let enqueueAt: Double
    let modelCalls: Int
    let selectedUnits: [String]
    var latency: Double { enqueueAt - firstOCR }
}

private func syntheticCaption(mode: TranslationSystem, candidate: CandidateIdentity,
                              alreadyConfirmed: Bool, specModelMs: Double,
                              confirmDelayMs: Double, reusePlan: Bool,
                              memoryHit: Bool = false, match: Bool = true,
                              extraOverheadMs: Double = 0) -> PathTrace {
    var builder = FakePlanBuilder()
    let (tentative, _) = builder.prepare(candidate, reuse: reusePlan)
    var confirmed = candidate
    if !match { confirmed = CandidateIdentity(session: candidate.session, caption: candidate.caption,
        text: candidate.text + " corrigido", source: candidate.source, target: candidate.target,
        rules: candidate.rules, layout: candidate.layout, rotation: candidate.rotation,
        context: candidate.context) }
    let (finalPlan, confirmedPlanMs) = builder.prepare(confirmed, reuse: reusePlan)
    precondition(!finalPlan.units.isEmpty)
    precondition(finalPlan.exactKeys.count == finalPlan.units.count)
    precondition(tentative == finalPlan || !match)
    let firstOCR = 0.0
    let firstRead = 100.0
    let independentConfirmation = firstRead + confirmDelayMs
    let modelReady = firstRead + specModelMs
    let confirmedPrepared = independentConfirmation + confirmedPlanMs + extraOverheadMs
    let selectedAt: Double
    let calls: Int
    if memoryHit {
        selectedAt = confirmedPrepared
        calls = 0
    } else if match {
        selectedAt = max(confirmedPrepared, modelReady)
        calls = 1
    } else {
        selectedAt = confirmedPrepared + specModelMs
        calls = 2
    }
    let display = selectedAt + (alreadyConfirmed ? 4.0 : 6.0)
    precondition(finalPlan.units == confirmed.text.components(separatedBy: "\n"))
    precondition(display >= independentConfirmation)
    precondition(mode != .legacy || display >= confirmedPrepared)
    return PathTrace(firstOCR: firstOCR, confirmedAt: independentConfirmation,
                     resultReadyAt: selectedAt, enqueueAt: display,
                     modelCalls: calls, selectedUnits: finalPlan.units)
}

@main struct HotPathTimedExperiments {
    static func main() {
        let candidate = CandidateIdentity(session: UUID(), caption: "speech-1",
            text: "Primeira linha\nSegunda linha", source: "pt", target: "en",
            rules: "v4-rules", layout: 21, rotation: 0, context: 1)

        for modelMs in [40.0, 45, 50] {
            for confirmation in [100.0, 160, 250] {
                let reference = syntheticCaption(mode: .lowLatency, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: false)
                let optimized = syntheticCaption(mode: .lowLatency, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: true)
                precondition(reference.modelCalls == optimized.modelCalls &&
                    reference.selectedUnits == optimized.selectedUnits)
                precondition(abs((reference.latency - optimized.latency) - 20) < 0.001,
                    "F1 must remove the confirmed duplicate preparation on a matching caption")
                let injected = syntheticCaption(mode: .lowLatency, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: true, extraOverheadMs: 20)
                precondition(abs((injected.latency - optimized.latency) - 20) < 0.001,
                    "A 20ms LL handoff regression must be visible at the total latency endpoint")
            }
        }

        for modelMs in [200.0, 270, 350] {
            for confirmation in [100.0, 160, 250] {
                let reference = syntheticCaption(mode: .legacy, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: false, match: false)
                let optimized = syntheticCaption(mode: .legacy, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: true, match: false)
                precondition(reference.selectedUnits == optimized.selectedUnits &&
                    reference.modelCalls == optimized.modelCalls)
                // A corrected candidate does not share the same key. There is
                // deliberately no false reuse credit when identity changes.
                precondition(abs(reference.latency - optimized.latency) < 0.001)
                let matchedBase = syntheticCaption(mode: .legacy, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: true)
                let injected = syntheticCaption(mode: .legacy, candidate: candidate,
                    alreadyConfirmed: true, specModelMs: modelMs,
                    confirmDelayMs: confirmation, reusePlan: true, extraOverheadMs: 25)
                precondition(injected.latency >= matchedBase.latency,
                    "A Legacy confirmed-queue injection cannot masquerade as improvement")
            }
        }

        let memory = syntheticCaption(mode: .lowLatency, candidate: candidate,
            alreadyConfirmed: true, specModelMs: 45, confirmDelayMs: 140,
            reusePlan: true, memoryHit: true)
        precondition(memory.modelCalls == 0 && memory.selectedUnits.count == 2)

        var lease = AppleDefaultLeaseState()
        let oldTicket = lease.begin()!
        lease.requestCancellation()
        precondition(lease.begin() == nil,
            "A timed-out but still physically executing Default request retains exclusive lane ownership")
        precondition(!lease.finish(oldTicket, successful: true),
            "A late cancelled response cannot become a warm or displayed result")
        let newTicket = lease.begin()!
        precondition(lease.finish(newTicket, successful: true))

        // 2.2.1 D13: the A/B variants are run-time settings, pinned when a session starts. The compile flags used by the
        // reference CI builds override them, so this block only runs in the default build.
        #if !SCREENLINGO_REFERENCE_LL_PLAN && !SCREENLINGO_REFERENCE_LEGACY_UNITS
        do {
            // 2.5.0: the Hybrid scheduler variant that was pinned here is removed with the mode.
            let standard = UserDefaults.standard
            // Hot path flags: defaults are today's optimized paths, the label records what runs.
            precondition(TranslationHotPathAB.reuseStandaloneLowLatencyPlan && TranslationHotPathAB.reuseLegacyPreparedUnits &&
                         TranslationHotPathAB.label == "L1_F1", "D13: hot path defaults unchanged")
            standard.set(false, forKey: TranslationHotPathAB.planSettingKey)
            standard.set(false, forKey: TranslationHotPathAB.unitsSettingKey)
            precondition(TranslationHotPathAB.label == "L1_F1", "D13: hot path settings do not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.reuseStandaloneLowLatencyPlan && !TranslationHotPathAB.reuseLegacyPreparedUnits &&
                         TranslationHotPathAB.label == "L0_F0", "D13: both switches selectable and recorded in the label")
            for key in [TranslationHotPathAB.planSettingKey, TranslationHotPathAB.unitsSettingKey,
                        TranslationHotPathAB.planPinnedKey, TranslationHotPathAB.unitsPinnedKey] { standard.removeObject(forKey: key) }
            precondition(TranslationHotPathAB.label == "L1_F1")
            // 2.5.0: the new switches default to on, never change mid-run, and can be turned off for the next session.
            // 2.5.3: the head start defaults to off once a session has been pinned.
            precondition(!TranslationHotPathAB.legacyHeadStart, "2.5.3: head start off by default")
            precondition(TranslationHotPathAB.trustedCaptionBand &&
                         TranslationHotPathAB.warmAtCaptureStart && TranslationHotPathAB.quietRewarm &&
                         TranslationHotPathAB.reportStoredSessionTotals, "2.5.0 switches default to on")
            standard.set(false, forKey: "trustedCaptionBand")
            precondition(TranslationHotPathAB.trustedCaptionBand, "a switch does not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.trustedCaptionBand && !TranslationHotPathAB.legacyHeadStart,
                         "one switch can be turned off without touching the others")
            standard.removeObject(forKey: "trustedCaptionBand")
            for item in TranslationHotPathAB.v250Switches { standard.removeObject(forKey: item.pinned) }
            for key in [TranslationHotPathAB.planPinnedKey, TranslationHotPathAB.unitsPinnedKey] { standard.removeObject(forKey: key) }
            precondition(TranslationHotPathAB.trustedCaptionBand && TranslationHotPathAB.label == "L1_F1")

            // 2.5.4: both new switches default to on, apply from the next session, and turn off one at a time.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.pixelManyLines && TranslationHotPathAB.captionLineSpeculation,
                         "2.5.4 switches default to on")
            standard.set(false, forKey: "pixelManyLines")
            precondition(TranslationHotPathAB.pixelManyLines, "a 2.5.4 switch does not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.pixelManyLines && TranslationHotPathAB.captionLineSpeculation,
                         "one 2.5.4 switch can be turned off alone")
            standard.removeObject(forKey: "pixelManyLines")
            for item in TranslationHotPathAB.v254Switches { standard.removeObject(forKey: item.pinned) }
            for key in [TranslationHotPathAB.planPinnedKey, TranslationHotPathAB.unitsPinnedKey] { standard.removeObject(forKey: key) }
            precondition(TranslationHotPathAB.pixelManyLines && TranslationHotPathAB.label == "L1_F1")
            let normalize: (String) -> String = { String($0.lowercased().filter { $0.isLetter || $0.isNumber }) }
            let wanted = normalize("Eu não sei de nada")
            precondition(CaptionLineSelection.indices(lineTexts: ["Eu não sei", "de nada", "MENU 12"], candidate: wanted,
                                                      normalize: normalize) == [0, 1],
                         "2.5.4: a line that is not part of the caption is not judged")
            precondition(CaptionLineSelection.indices(lineTexts: ["abc", "def"], candidate: "xyz", normalize: normalize) == [0, 1],
                         "2.5.4: when no line matches every line is kept")

            // 2.5.5: the switch defaults to on and turns off alone; the text blocks of one subtitle are joined.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.captionJoin, "2.5.5 switch defaults to on")
            standard.set(false, forKey: "captionJoin")
            precondition(TranslationHotPathAB.captionJoin, "the 2.5.5 switch does not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.captionJoin && TranslationHotPathAB.pixelManyLines, "the 2.5.5 switch turns off alone")
            standard.removeObject(forKey: "captionJoin")
            for item in TranslationHotPathAB.v255Switches { standard.removeObject(forKey: item.pinned) }
            for key in [TranslationHotPathAB.planPinnedKey, TranslationHotPathAB.unitsPinnedKey] { standard.removeObject(forKey: key) }
            precondition(CaptionJoin.joined(["[E como ele", "vai fazer isso?]"]) == ["[E como ele vai fazer isso?]"],
                         "2.5.5: a subtitle drawn in two places is one text")
            precondition(CaptionJoin.joined(["Percy:", "Satanás??!!O próprio Diabo tá falando sério??!!!"]) == ["Percy: Satanás??!!O próprio Diabo tá falando sério??!!!"],
                         "2.5.5: a speaker name joins its sentence")
            precondition(CaptionJoin.joined(["one block"]) == ["one block"], "2.5.5: one block stays")
            precondition(CaptionJoin.joined(["多个", "字幕"]) == ["多个字幕"], "2.5.5: CJK blocks join without a space")
            precondition(CaptionJoin.joined(["pre-", "fix"]) == ["pre-fix"], "2.5.5: a trailing hyphen joins without a space")
            precondition(CaptionJoin.joined(["  ", "alone"]) == ["  ", "alone"], "2.5.5: an empty block does not create a join")
            let longA = String(repeating: "a", count: 150), longB = String(repeating: "b", count: 100)
            precondition(CaptionJoin.joined([longA, longB]) == [longA, longB], "2.5.5: a long result is not joined")

            // 2.5.6: the growth switch defaults to on and turns off alone; growth is recognised from the text only.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.growthSettle, "2.5.6 switch defaults to on")
            standard.set(false, forKey: "growthSettle")
            precondition(TranslationHotPathAB.growthSettle, "the 2.5.6 switch does not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.growthSettle && TranslationHotPathAB.captionJoin, "the 2.5.6 switch turns off alone")
            standard.removeObject(forKey: "growthSettle")
            for item in TranslationHotPathAB.v256Switches + TranslationHotPathAB.v260Switches + TranslationHotPathAB.v261Switches + TranslationHotPathAB.v263Switches + TranslationHotPathAB.v264Switches + TranslationHotPathAB.v265Switches { standard.removeObject(forKey: item.pinned) }
            for key in [TranslationHotPathAB.planPinnedKey, TranslationHotPathAB.unitsPinnedKey] { standard.removeObject(forKey: key) }
            var growth = CaptionGrowthTracker()
            precondition(growth.observe("ola tudo", at: 0) == .different, "2.5.6: the first reading is not growth")
            precondition(growth.observe("ola tudo bem", at: 0.3) == .extended, "2.5.6: more text at the end is growth")
            precondition(growth.observe("ola tudo bem", at: 0.4) == .same, "2.5.6: a repeat is not growth")
            precondition(growth.observe("ola tudo bem com voce", at: 0.7) == .extended, "2.5.6: growth continues")
            precondition(abs(growth.quietPeriod - 0.481) < 0.001, "2.5.6: the quiet period follows the observed pace")
            precondition(abs(growth.wait(elapsed: 0) - 0.481) < 0.001 && abs(growth.wait(elapsed: 0.85) - 0.05) < 0.001,
                         "2.5.6: the wait is capped by the total hold")
            precondition(growth.observe("adeus amigo", at: 1.0) == .different, "2.5.6: another caption is not growth")
            precondition(growth.wouldExtend("adeus amigo meu", at: 1.2) && !growth.wouldExtend("adeus amigo meu", at: 4.0),
                         "2.5.6: an old reading is not the previous caption")
            precondition(!CaptionGrowthTracker.extends("abc de", "xyz"), "2.5.6: very short text is not tracked")
            var slow = CaptionGrowthTracker(), fast = CaptionGrowthTracker()
            _ = slow.observe("abcd efgh", at: 0); _ = fast.observe("abcd efgh", at: 0)
            for step in 1...7 {
                _ = slow.observe("abcd efgh" + String(repeating: "x", count: step), at: Double(step) * 1.4)
                _ = fast.observe("abcd efgh" + String(repeating: "x", count: step), at: Double(step) * 0.12)
            }
            precondition(slow.quietPeriod == CaptionGrowthTracker.maximumQuiet && fast.quietPeriod == CaptionGrowthTracker.minimumQuiet,
                         "2.5.6: the wait adapts to the pace of the video within its limits")

            // 2.6.0: stall recovery. The switch defaults to on and turns off alone.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.stallWatchdog, "2.6.0 switch defaults to on")
            standard.set(false, forKey: "stallWatchdog")
            precondition(TranslationHotPathAB.stallWatchdog, "the 2.6.0 switch does not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.stallWatchdog && TranslationHotPathAB.captionJoin, "the 2.6.0 switch turns off alone")
            standard.removeObject(forKey: "stallWatchdog")
            for item in TranslationHotPathAB.v260Switches { standard.removeObject(forKey: item.pinned) }
            // The call limit is learned: cold, fast device, slow device, and the fixed ceiling.
            standard.set(false, forKey: "quickHangLimitPinned") // 2.6.5: these checks are the 2.6.0 limit
            var limit = ModelStallLimit()
            precondition(limit.limitSeconds == ModelStallLimit.coldSeconds, "2.6.0: before any call the limit is the cold one")
            for _ in 0..<10 { limit.record(seconds: 0.5) }
            precondition(limit.limitSeconds == ModelStallLimit.floorSeconds, "2.6.0: a fast device keeps the floor")
            var slowDevice = ModelStallLimit()
            for _ in 0..<10 { slowDevice.record(seconds: 2) }
            precondition(abs(slowDevice.limitSeconds - 12) < 0.001, "2.6.0: the limit is a multiple of the slow end")
            var verySlow = ModelStallLimit()
            for _ in 0..<10 { verySlow.record(seconds: 10) }
            precondition(verySlow.limitSeconds == ModelStallLimit.ceilingSeconds, "2.6.0: the limit never exceeds the ceiling")
            limit.widen(afterLateReturn: 9)
            precondition(limit.p95 == 9, "2.6.0: a late return widens the limit")
            standard.removeObject(forKey: "quickHangLimitPinned")
            // The recovery ladder: one step at a time, in order, only after the threshold, restarting after progress.
            var ladder = StallLadder()
            precondition(ladder.evaluate(now: 100, waiting: 3, limit: 6) == nil, "2.6.0: a short wait is not a stall")
            precondition(ladder.evaluate(now: 100, waiting: 9.5, limit: 6) == .laneReset, "2.6.0: first step")
            precondition(ladder.evaluate(now: 105, waiting: 14.5, limit: 6) == nil, "2.6.0: one step per interval")
            precondition(ladder.evaluate(now: 110.1, waiting: 19.6, limit: 6) == .sessionReset, "2.6.0: second step")
            precondition(ladder.evaluate(now: 121, waiting: 30.5, limit: 6) == .linkReset, "2.6.0: third step")
            precondition(ladder.evaluate(now: 132, waiting: 41.5, limit: 6) == .unhealthy, "2.6.0: last step")
            precondition(ladder.evaluate(now: 150, waiting: 59.5, limit: 6) == nil, "2.6.0: unhealthy retries slowly")
            precondition(ladder.evaluate(now: 193, waiting: 102, limit: 6) == .laneReset, "2.6.0: the ladder starts over after the slow retry")
            let length = ladder.progress(now: 200)
            precondition(length != nil && length! > 100, "2.6.0: progress reports how long the stall lasted")
            precondition(ladder.evaluate(now: 201, waiting: 9.5, limit: 6) == .laneReset, "2.6.0: after progress the ladder starts at the first step")
            var slowLimit = StallLadder()
            precondition(slowLimit.evaluate(now: 50, waiting: 12, limit: 15) == nil && slowLimit.evaluate(now: 51, waiting: 18.5, limit: 15) == .laneReset,
                         "2.6.0: a stall is never declared before the model call limit has passed")
            // The race: a call that returns, a call that never returns (ignores cancellation), a late return.
            final class Box: @unchecked Sendable { var outcome = ""; var late = 0.0 }
            // @Sendable: a closure written here would otherwise run on the main actor, which the test thread blocks below.
            func race(limit: Double, _ work: @escaping @Sendable () async throws -> Int, box: Box) {
                let done = DispatchSemaphore(value: 0)
                // Detached: the test thread blocks below, so the race must not need the main actor.
                Task.detached {
                    let r = try? await ModelCallRace.run(limit: limit, onLateReturn: { box.late = $0 }, work)
                    switch r {
                    case .some(.value(let v)): box.outcome = "value \(v)"
                    case .some(.timedOut): box.outcome = "timedOut"
                    case .none: box.outcome = "error"
                    }
                    done.signal()
                }
                precondition(done.wait(timeout: .now() + 10) == .success, "2.6.0: the race test did not finish in 10 s")
            }
            let prompt = Box()
            race(limit: 2, { 42 }, box: prompt)
            precondition(prompt.outcome == "value 42", "2.6.0: a call that returns gives its value, got \(prompt.outcome)")
            let hung = Box()
            race(limit: 0.2, { await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }; return 1 }, box: hung)
            precondition(hung.outcome == "timedOut", "2.6.0: a call that never returns is abandoned at the limit, got \(hung.outcome)")
            let slowCall = Box()
            race(limit: 0.1, { try await Task.sleep(nanoseconds: 400_000_000); return 7 }, box: slowCall)
            precondition(slowCall.outcome == "timedOut", "2.6.0: a call slower than the limit is abandoned, got \(slowCall.outcome)")
            let failing = Box()
            race(limit: 2, { () async throws -> Int in throw CancellationError() }, box: failing)
            precondition(failing.outcome == "error", "2.6.0: a failing call fails, it is not a timeout, got \(failing.outcome)")
            let gate = ResumeGate()
            precondition(gate.claim() && !gate.claim() && gate.isClaimed, "2.6.0: only one outcome gets through")
            // Automatic quality signals work on the text alone.
            var signals = CaptionSignals()
            precondition(signals.observe(original: "Hello there my friend how are you", translated: "Ola meu amigo como vai voce", at: 0).isEmpty,
                         "2.6.0: a normal caption has no flag")
            precondition(signals.observe(original: "Hello there my friend how are you", translated: "Ola, meu amigo: como vai voce!", at: 3) == [.reshownSame],
                         "2.6.0: the same sentence again (spacing, case and punctuation do not matter)")
            precondition(signals.observe(original: "Hello there my friend how are you today", translated: "Ola meu amigo como vai voce hoje", at: 5) == [.rewrittenSoon],
                         "2.6.0: the same sentence rewritten soon after")
            var numbers = CaptionSignals()
            precondition(numbers.observe(original: "Pay 1500 dollars now please", translated: "Pague dolares agora por favor", at: 0) == [.digitsLost],
                         "2.6.0: a number that went missing")
            precondition(numbers.observe(original: "Pay 1500 dollars now please", translated: "Pague 1500 dolares agora", at: 30).isEmpty,
                         "2.6.0: a number that is kept is not flagged")
            precondition(numbers.observe(original: "abcdefghij klm", translated: "abcdefghij klm", at: 60) == [.unchanged],
                         "2.6.0: nothing was translated")
            precondition(numbers.observe(original: "one two three four five", translated: "um um um dois tres", at: 90) == [.repeatedWord],
                         "2.6.0: a word repeated three times")
            var ratio = CaptionSignals()
            for i in 0..<40 {
                _ = ratio.observe(original: "alpha beta gamma delta \(i) epsilon", translated: "alfa beta gama delta \(i) epsilon", at: Double(i) * 10)
            }
            precondition(ratio.observe(original: "alpha beta gamma delta zeta", translated: String(repeating: "x", count: 400), at: 1_000) == [.lengthOutlier],
                         "2.6.0: a length far from this run's usual ratio, learned from the run")
            ratio.forgetShown()
            precondition(ratio.recent.isEmpty, "2.6.0: a cleared screen forgets recent captions")
            // Miss classification: near misses are found without any label, language or layout rule.
            var loose = LooseUnitIndex()
            precondition(loose.classifyMiss("Hello there.") == .new, "2.6.0: first sight")
            precondition(loose.classifyMiss("hello  there!") == .nearMiss, "2.6.0: case, spacing and punctuation only")
            precondition(loose.classifyMiss("hello  there!") == .repeatedExact, "2.6.0: the same unit again")
            loose.noteSeen("Good morning")
            precondition(loose.classifyMiss("GOOD MORNING?") == .nearMiss, "2.6.0: a memory hit counts as seen")
            precondition(loose.classifyMiss("") == .new && loose.classifyMiss("...") == .new, "2.6.0: nothing to compare")
            precondition(loose.classifyMiss("Good evening") == .new, "2.6.0: different words are not a near miss")
            // 2.6.1: loose reuse policy and its switch.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.looseMemoryReuse, "2.6.1 switch defaults to on")
            standard.set(false, forKey: "looseMemoryReuse")
            precondition(TranslationHotPathAB.looseMemoryReuse, "the 2.6.1 switch does not apply mid-run")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.looseMemoryReuse && TranslationHotPathAB.stallWatchdog, "the 2.6.1 switch turns off alone")
            standard.removeObject(forKey: "looseMemoryReuse")
            for item in TranslationHotPathAB.v261Switches + TranslationHotPathAB.v263Switches + TranslationHotPathAB.v264Switches + TranslationHotPathAB.v265Switches { standard.removeObject(forKey: item.pinned) }
            precondition(LooseReuse.key("Olá, MEU  amigo!") == "ol\u{00E1}meuamigo", "2.6.1: the loose key keeps letters and numbers only")
            precondition(LooseReuse.key("Ola\u{0301}") == LooseReuse.key("Ol\u{00E1}"), "2.6.1: canonical forms give one loose key")
            precondition(LooseReuse.terminal("Hello there?! ") == "?!" && LooseReuse.terminal("Hello") == "", "2.6.1: closing punctuation")
            precondition(LooseReuse.adapt(storedSource: "Hello there.", storedTranslation: "Ola.", requestedSource: "hello there!") == "Ola!", "2.6.1: punctuation follows the new source")
            precondition(LooseReuse.adapt(storedSource: "Hello there?!", storedTranslation: "Ola?!", requestedSource: "hello there") == "Ola", "2.6.1: no closing punctuation in the new source")
            precondition(LooseReuse.adapt(storedSource: "Hello there.", storedTranslation: "Ola.", requestedSource: "HELLO THERE.") == "Ola.", "2.6.1: same punctuation keeps the saved text")
            // 2.6.3: memory care policy and its switch.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.memoryCare, "2.6.3 switch defaults to on")
            standard.set(false, forKey: "memoryCare")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.memoryCare && TranslationHotPathAB.looseMemoryReuse, "2.6.3: the switch turns off alone")
            standard.removeObject(forKey: "memoryCare")
            for item in TranslationHotPathAB.v263Switches + TranslationHotPathAB.v264Switches + TranslationHotPathAB.v265Switches { standard.removeObject(forKey: item.pinned) }
            let careKey = "v4|" + String(repeating: "a", count: 64) + "|pt>en|3:a=b|Pague 1500 agora|ja"
            precondition(MemoryCare.unitSource(careKey) == "Pague 1500 agora|ja", "2.6.3: the source text is the last field, even with a bar inside")
            precondition(MemoryCare.target(careKey) == "en" && MemoryCare.unitSource("v2|pt>en|0:|Oi") == "Oi", "2.6.3: target and old key form")
            precondition(MemoryCare.unitSource("nonsense") == nil, "2.6.3: not a unit key")
            precondition(MemoryCare.defects(source: "Pague 1500 dolares", translation: "Pay dollars") == [.digitsLost], "2.6.3: a lost number")
            precondition(MemoryCare.defects(source: "Pague 1500 dolares", translation: "Pay 1500 dollars").isEmpty, "2.6.3: a kept number is fine")
            precondition(MemoryCare.defects(source: "Maria Fernanda", translation: "Maria Fernanda").isEmpty, "2.6.3: a name may stay unchanged")
            precondition(MemoryCare.defects(source: "isso nao foi traduzido", translation: "Isso nao foi traduzido!") == [.unchanged], "2.6.3: a sentence returned unchanged")
            precondition(MemoryCare.defects(source: "nao nao", translation: "no no no no") == [.repeatedWord], "2.6.3: a repeated word")
            // 2.6.4: display stability (another reading of the shown line, a flip back) and its switch.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.stableDisplay, "2.6.4 switch defaults to on")
            standard.set(false, forKey: "stableDisplay")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.stableDisplay && TranslationHotPathAB.memoryCare, "2.6.4: the switch turns off alone")
            standard.removeObject(forKey: "stableDisplay")
            for item in TranslationHotPathAB.v264Switches { standard.removeObject(forKey: item.pinned) }
            var steady = DisplayStability()
            let sisterLine = "..oque sobrou em um Local... vc me decepciona Irm\u{00E3}"
            precondition(steady.decide(sisterLine, now: 0) == .show, "2.6.4: nothing shown yet")
            steady.shown(sisterLine, now: 0)
            precondition(steady.decide("oque sobrou em um Local... vc me decepciona Irm\u{0103}", now: 0.3) == .holdVariant, "2.6.4: another accent is another reading")
            precondition(steady.decide("OQUE SOBROU EM UM LOCAL, VC ME DECEPCIONA IRMA", now: 5) == .holdVariant, "2.6.4: case and punctuation")
            precondition(steady.decide("oque sobrou em um Local vc me decepciona Irma", now: 7) == .show, "2.6.4: after 6 s another reading may show")
            precondition(steady.decide("Finalmente Eles Estao cara a Cara", now: 1) == .show, "2.6.4: new text is shown at once")
            steady.shown("Goa aiky", now: 1)
            precondition(steady.decide(sisterLine, now: 1.5) == .holdFlip, "2.6.4: a flip back within 2 s is held")
            // 2.6.5: the early start confidence is learned from first readings; the hang limit is sooner.
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.learnedEarlyStart && TranslationHotPathAB.quickHangLimit, "2.6.5 switches default to on")
            standard.set(false, forKey: "learnedEarlyStart")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.learnedEarlyStart && TranslationHotPathAB.quickHangLimit && TranslationHotPathAB.stableDisplay, "2.6.5: the switch turns off alone")
            standard.removeObject(forKey: "learnedEarlyStart")
            for item in TranslationHotPathAB.v265Switches { standard.removeObject(forKey: item.pinned) }
            var learner = SpecConfidenceLearner()
            precondition(learner.threshold(fallback: 0.85) == 0.85, "2.6.5: nothing learned yet keeps the fixed limit")
            for _ in 0..<20 { learner.record(confidence: 0.72, matched: true) }
            precondition(learner.threshold(fallback: 0.85) == 0.85, "2.6.5: too few samples keep the fixed limit")
            for _ in 0..<10 { learner.record(confidence: 0.95, matched: true) }
            precondition(abs(learner.threshold(fallback: 0.85) - 0.55) < 0.001, "2.6.5: first readings that were all final lower the limit to the floor")
            var mixed = SpecConfidenceLearner()
            for _ in 0..<12 { mixed.record(confidence: 0.6, matched: false) }
            for _ in 0..<12 { mixed.record(confidence: 0.9, matched: true) }
            let learnedMixed = mixed.threshold(fallback: 0.85)
            precondition(learnedMixed > 0.6 && learnedMixed <= 0.9, "2.6.5: wrong readings at low confidence keep the limit above them")
            var hopeless = SpecConfidenceLearner()
            for _ in 0..<30 { hopeless.record(confidence: 0.97, matched: false) }
            precondition(hopeless.threshold(fallback: 0.85) == 0.85, "2.6.5: when nothing qualifies the fixed limit stays")
            hopeless.forget()
            precondition(hopeless.samples.isEmpty && hopeless.recordedTotal == 30, "2.6.5: forget clears the window, not the totals")
            var book = FirstReadingBook()
            book.noteFirst(candidate: "a", confidence: 0.7, identity: "oi mundo")
            book.noteFirst(candidate: "a", confidence: 0.2, identity: "changed")
            precondition(book.take(candidate: "a") == FirstReadingNote(confidence: 0.7, identity: "oi mundo"), "2.6.5: only the first reading of a caption is kept")
            precondition(book.take(candidate: "a") == nil, "2.6.5: a note is taken once")
            var evictedCount = 0
            for n in 0..<(FirstReadingBook.capacity + 3) { evictedCount += book.noteFirst(candidate: "c\(n)", confidence: 0.5, identity: "x\(n)").count }
            precondition(evictedCount == 3, "2.6.5: captions never confirmed fall out and are reported")
            // The hang limit: the sooner one by default, the 2.6.0 one with the switch off.
            var quick = ModelStallLimit()
            for _ in 0..<10 { quick.record(seconds: 0.5) }
            precondition(quick.limitSeconds == ModelStallLimit.quickFloorSeconds, "2.6.5: a fast device gets the sooner floor")
            var quickSlow = ModelStallLimit()
            for _ in 0..<10 { quickSlow.record(seconds: 2) }
            precondition(abs(quickSlow.limitSeconds - 8) < 0.001, "2.6.5: four times the slow end")
            standard.set(false, forKey: "quickHangLimitPinned")
            precondition(quick.limitSeconds == ModelStallLimit.floorSeconds && abs(quickSlow.limitSeconds - 12) < 0.001, "2.6.5: switch off gives the 2.6.0 limit")
            standard.removeObject(forKey: "quickHangLimitPinned")
            precondition(steady.decide(sisterLine, now: 3.2) == .show, "2.6.4: after 2 s the earlier caption may come back")
            precondition(steady.decide("ok", now: 1.2) == .show, "2.6.4: very short text is not judged")
            steady.forget()
            precondition(steady.history.isEmpty && steady.decide(sisterLine, now: 2) == .show, "2.6.4: reset")
            // 2.8.0: own window, steady translation, sentence-end growth release, cost-aware early start.
            for item in TranslationHotPathAB.v280Switches { standard.removeObject(forKey: item.pinned) }
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.ownWindowCapture && TranslationHotPathAB.stableTranslation &&
                         TranslationHotPathAB.growthPunctuationRelease && TranslationHotPathAB.costAwareEarlyStart, "2.8.0 switches default to on")
            standard.set(false, forKey: "stableTranslation")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.stableTranslation && TranslationHotPathAB.ownWindowCapture, "2.8.0: the switch turns off alone")
            standard.removeObject(forKey: "stableTranslation")
            for item in TranslationHotPathAB.v280Switches { standard.removeObject(forKey: item.pinned) }
            precondition(!OwnWindowCapture.pausesAll(visible: false, window: nil, rotated: false), "2.8.0: an app in the background never pauses")
            precondition(OwnWindowCapture.pausesAll(visible: true, window: nil, rotated: false), "2.8.0: unknown window pauses as before")
            precondition(OwnWindowCapture.pausesAll(visible: true, window: [0, 0, 1, 1], rotated: false), "2.8.0: full screen pauses")
            CaptionZoneChecks.run()
            ReadingEvidenceChecks.run()
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.captionZone && TranslationHotPathAB.readingEvidence, "3.0.0: on by default")
            standard.set(false, forKey: "captionZone"); TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.captionZone && TranslationHotPathAB.readingEvidence, "3.0.0: turns off alone")
            standard.removeObject(forKey: "captionZone")
            for item in TranslationHotPathAB.v300Switches { standard.removeObject(forKey: item.pinned) }
            precondition(Set(TranslationHotPathAB.v300Switches.map(\.report)) == Set(TranslationHotPathAB.v300ReportLabels.map(\.key)), "3.0.0: labels")
            // 2.8.3: target-language gate, Vision time limit, switch.
            let en283 = ["en": 0.97, "pt": 0.01], pt283 = ["pt": 0.95, "en": 0.03], mixed283 = ["en": 0.92, "pt": 0.07]
            precondition(TargetLanguageGate.isAlreadyTarget("Stranger things react to Will as Jason", hypotheses: en283, target: "en", source: "pt"), "2.8.3: English UI text skipped")
            precondition(!TargetLanguageGate.isAlreadyTarget("Piper: Coitado, era só uma criança", hypotheses: pt283, target: "en", source: "pt"), "2.8.3: Portuguese is translated")
            precondition(!TargetLanguageGate.isAlreadyTarget("LIVE SIR COP", hypotheses: en283, target: "en", source: "pt"), "2.8.3: short text is translated")
            precondition(!TargetLanguageGate.isAlreadyTarget("Stranger things react to Will as Jason", hypotheses: mixed283, target: "en", source: "pt"), "2.8.3: some source language: translated")
            precondition(!TargetLanguageGate.isAlreadyTarget("Stranger things react to Will as Jason", hypotheses: en283, target: "en-US", source: "en"), "2.8.3: same language pair: never skipped")
            precondition(TargetLanguageGate.isAlreadyTarget("Stranger things react to Will as Jason", hypotheses: en283, target: "en-US", source: "auto"), "2.8.3: auto source")
            precondition(!TargetLanguageGate.isAlreadyTarget("Stranger things react to Will as Jason", hypotheses: ["en": 0.8], target: "en", source: "pt"), "2.8.3: unsure: translated")
            precondition(TargetLanguageGate.base("zh-Hans") == "zh" && TargetLanguageGate.base("pt_BR") == "pt")
            precondition(VisionReadLimit.seconds(VisionReadLimit.normal) == 4 && VisionReadLimit.seconds(0.1) == 1 && VisionReadLimit.seconds(.infinity) == 4 && VisionReadLimit.seconds(100) == 30, "2.8.3: Vision limit")
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.skipTargetLanguage, "2.8.3: on by default")
            standard.set(false, forKey: "skipTargetLanguage"); TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.skipTargetLanguage && TranslationHotPathAB.stableTranslation, "2.8.3: turns off alone")
            standard.removeObject(forKey: "skipTargetLanguage")
            for item in TranslationHotPathAB.v283Switches { standard.removeObject(forKey: item.pinned) }
            precondition(Set(TranslationHotPathAB.v283Switches.map(\.report)) == Set(TranslationHotPathAB.v283ReportLabels.map(\.key)), "2.8.3: labels")
            // 2.8.1: frame shape against the screen, and frames that arrive without any read.
            precondition(OwnWindowCapture.frameMatchesScreen(frameWidth: 2732, frameHeight: 2048, screenLandscape: true), "2.8.1: same shape")
            precondition(!OwnWindowCapture.frameMatchesScreen(frameWidth: 2048, frameHeight: 2732, screenLandscape: true), "2.8.1: portrait frame, landscape screen")
            precondition(OwnWindowCapture.frameMatchesScreen(frameWidth: 2048, frameHeight: 2732, screenLandscape: nil), "2.8.1: older app keeps the 2.8.0 rule")
            precondition(!OwnWindowCapture.frameMatchesScreen(frameWidth: 0, frameHeight: 2732, screenLandscape: false), "2.8.1: empty frame")
            // 2.8.1: a changed translated word is shown; a changed copied name may stay.
            var wordCheck = TranslationStability()
            wordCheck.record(source: "Ele vai para a estação amanhã", translation: "He is going to the train station tomorrow morning", now: 0)
            precondition(!wordCheck.holds(source: "Ela vai para a estação amanhã", translation: "She is going to the train station tomorrow morning", now: 1), "2.8.1: he/she is shown")
            wordCheck.record(source: "Obrigada por tudo o que fizeste por nós, Tia Cassipsi", translation: "Thank you for everything you did for us, Aunt Cassipsi", now: 2)
            precondition(wordCheck.holds(source: "Obrigada por tudo o que fizeste por nós, Tia Cassipsl", translation: "Thank you for everything you did for us, Aunt Cassipsl", now: 3), "2.8.1: a misread copied name may stay")
            precondition(wordCheck.holds(source: "Obrigada por tudo o que fizeste por nós, Tia Cassipsi", translation: "Thank you for everything you did for us, aunt Cassipsi.", now: 3), "2.8.1: case and punctuation only")
            precondition(!wordCheck.holds(source: "Obrigada por tudo o que fizeste por nós, Tia Cassipsl", translation: "Thank you for everything you did for me, Aunt Cassipsl", now: 3), "2.8.1: a translated word changed")
            var readWatch = CaptureReadingWatch()
            precondition(!readWatch.observe(frames: 0, passes: 5, paused: 0, intervalSeconds: 0.3, at: 0))
            precondition(!readWatch.observe(frames: 30, passes: 5, paused: 0, intervalSeconds: 0.3, at: 5), "2.8.1: not yet 8 s")
            precondition(readWatch.observe(frames: 40, passes: 5, paused: 0, intervalSeconds: 0.3, at: 9) && readWatch.stuck, "2.8.1: frames, no reads, 8 s")
            precondition(!readWatch.observe(frames: 50, passes: 5, paused: 0, intervalSeconds: 0.3, at: 12), "2.8.1: said once")
            precondition(!readWatch.observe(frames: 51, passes: 6, paused: 0, intervalSeconds: 0.3, at: 13) && !readWatch.stuck, "2.8.1: a read ends it")
            precondition(!readWatch.observe(frames: 90, passes: 6, paused: 40, intervalSeconds: 0.3, at: 30), "2.8.1: paused frames are not stuck")
            precondition(!readWatch.observe(frames: 3, passes: 0, paused: 0, intervalSeconds: 0.3, at: 31), "2.8.1: a new broadcast starts again")
            var slowWatch = CaptureReadingWatch()
            _ = slowWatch.observe(frames: 0, passes: 1, paused: 0, intervalSeconds: 4, at: 0)
            precondition(!slowWatch.observe(frames: 40, passes: 1, paused: 0, intervalSeconds: 4, at: 10), "2.8.1: a slow cadence gets 3 intervals")
            precondition(!OwnWindowCapture.pausesAll(visible: true, window: [0.5, 0, 0.5, 1], rotated: false), "2.8.0: Split View half keeps reading")
            precondition(OwnWindowCapture.pausesAll(visible: true, window: [0.5, 0, 0.5, 1], rotated: true), "2.8.0: a rotated capture pauses as before")
            precondition(OwnWindowCapture.excludes(x: 0.75, yFromBottom: 0.1, window: [0.5, 0, 0.5, 1]), "2.8.0: text in the own window is dropped")
            precondition(!OwnWindowCapture.excludes(x: 0.25, yFromBottom: 0.1, window: [0.5, 0, 0.5, 1]), "2.8.0: text beside it is kept")
            precondition(OwnWindowCapture.excludes(x: 0.5, yFromBottom: 0.9, window: [0.3, 0, 0.4, 0.2]) && !OwnWindowCapture.excludes(x: 0.5, yFromBottom: 0.1, window: [0.3, 0, 0.4, 0.2]), "2.8.0: top-left window against bottom-origin lines")
            var steadyText = TranslationStability()
            precondition(!steadyText.holds(source: "Tia Cassipsi U-uma arma", translation: "Aunt Cassipsi U-a gun.", now: 0), "2.8.0: nothing shown yet")
            steadyText.record(source: "Tia Cassipsi U-uma arma", translation: "Aunt Cassipsi U-a gun.", now: 0)
            precondition(steadyText.holds(source: "Tia Cassipsi U-uma arma.", translation: "Aunt Cassipsi U-a gun..", now: 1), "2.8.0: punctuation only is held")
            precondition(!steadyText.holds(source: "Tia Cassipsi U-uma arma", translation: "Aunt Cassipsi U-a gun.", now: 7), "2.8.0: after 6 s it may show again")
            precondition(!steadyText.holds(source: "Tia Cassipsi não tem arma", translation: "Aunt Cassipsi has no gun.", now: 1), "2.8.0: a negation change is shown")
            precondition(!steadyText.holds(source: "Tia Cassipsi U-uma arma 2", translation: "Aunt Cassipsi U-a gun 2.", now: 1), "2.8.0: a number change is shown")
            precondition(!steadyText.holds(source: "Tia Cassipsi U-uma arma, Hiro, para com isso agora", translation: "Aunt Cassipsi U-a gun, Hiro, stop this now.", now: 1), "2.8.0: a more complete reading is shown")
            precondition(!steadyText.holds(source: "Finalmente eles estao cara a cara", translation: "Finally they are face to face", now: 1), "2.8.0: new text is shown")
            steadyText.forget()
            precondition(steadyText.shown == nil, "2.8.0: reset")
            precondition(GrowthRelease.endsSentence("Ele foi embora.") && GrowthRelease.endsSentence("O quê?!\"") && GrowthRelease.endsSentence("Espera…"), "2.8.0: sentence ends")
            precondition(!GrowthRelease.endsSentence("Ele foi") && !GrowthRelease.endsSentence(""), "2.8.0: no sentence end")
            precondition(abs(GrowthRelease.wait(0.5, elapsed: 0.3) - 0.3) < 0.001 && abs(GrowthRelease.wait(0.2, elapsed: 0) - 0.2) < 0.001, "2.8.0: total wait at most 0.6 s")
            precondition(GrowthRelease.wait(0.5, elapsed: 0.7) == 0.05, "2.8.0: a minimum step remains")
            precondition(CostAwareEarlyStart.requiredMatchRate(medianModelSeconds: nil) == SpecConfidenceLearner.requiredMatchRate, "2.8.0: unknown cost keeps 90 %")
            precondition(CostAwareEarlyStart.requiredMatchRate(medianModelSeconds: 0.058) == 0.7, "2.8.0: a cheap call (iPad) needs 70 %")
            precondition(CostAwareEarlyStart.requiredMatchRate(medianModelSeconds: 0.38) == 0.8, "2.8.0: a costly call (iPhone) needs 80 %")
            var seventy = SpecConfidenceLearner()
            for n in 0..<30 { seventy.record(confidence: 0.9, matched: n % 10 < 7) }
            precondition(seventy.threshold(fallback: 0.85) == 0.85, "2.8.0: 70 % final first readings do not meet 90 %")
            precondition(abs(seventy.threshold(fallback: 0.85, requiredMatchRate: 0.7) - 0.55) < 0.001, "2.8.0: they meet 70 %")
            var timed = ModelStallLimit()
            precondition(timed.median == nil, "2.8.0: no median before five calls")
            for v in [0.05, 0.06, 0.07, 0.40, 0.04] { timed.record(seconds: v) }
            precondition(abs((timed.median ?? 0) - 0.06) < 0.0001, "2.8.0: median of recent calls")
            // 2.6.1: a guard turns a switch off for the session only, and pinning at session start clears it.
            precondition(!SwitchGuard.growthShouldTrip(held: 11, dropped: 11), "2.6.1: too few held readings to judge")
            precondition(!SwitchGuard.growthShouldTrip(held: 20, dropped: 11), "2.6.1: 55% dropped is below the limit")
            precondition(SwitchGuard.growthShouldTrip(held: 20, dropped: 12), "2.6.1: 60% dropped trips the guard")
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.growthSettle, "2.6.1: the switch is on before the guard trips")
            TranslationHotPathAB.sessionOff.insert("growthSettle")
            precondition(!TranslationHotPathAB.growthSettle && TranslationHotPathAB.captionJoin, "2.6.1: the guard turns off that switch only")
            precondition((standard.object(forKey: "growthSettlePinned") as? Bool) == true, "2.6.1: the pinned setting is not changed")
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.growthSettle && TranslationHotPathAB.sessionOff.isEmpty, "2.6.1: a new session starts clean")
            // The growth tracker recognises a revealed subtitle whatever it looks like: a label, a bracket, no
            // punctuation, another script. One rule for all, no layout or punctuation exception.
            let revealed = ["Maria: the quick brown fox jumps over the lazy dog",
                            "the quick brown fox jumps over the lazy dog",
                            "[music] the quick brown fox jumps over the lazy dog today",
                            "NARRATOR - the quick brown fox jumps over the lazy dog",
                            "素早い茶色の狐が怠け者の犬を飛び越える",
                            "o rapido cachorro marrom pula sobre a raposa preguicosa"]
            for sample in revealed {
                var tracker = CaptionGrowthTracker()
                let characters = Array(sample)
                var steps = Array(stride(from: 6, to: characters.count, by: 3))
                steps.append(characters.count)
                for (index, count) in steps.enumerated() {
                    let step = tracker.observe(String(characters[0..<count]), at: Double(index) * 0.2)
                    precondition(step == (index == 0 ? .different : .extended), "2.6.0: a revealed subtitle is growth at every step")
                }
                precondition(tracker.observe(String(characters) + String(characters), at: 10) == .different,
                             "2.6.0: after a long pause it is not growth")
            }
            var unrelated = CaptionGrowthTracker()
            for (index, sample) in revealed.enumerated() {
                precondition(unrelated.observe(sample, at: Double(index) * 0.2) == .different, "2.6.0: different captions are never growth")
            }
            precondition(CaptionSignals.key("Ola, MUNDO!") == "olamundo" && CaptionSignals.digitRuns("a 12 b 3 c 456") == ["12", "456"],
                         "2.6.0: key and digit runs")

            // 2.5.1: new Legacy defaults, the one-time reset of saved values, and the pure policies.
            for key in [LegacyV251Defaults.appliedKey, "legacyConfirmedOwnLanePinned", "deferArmedSpeculationPinned",
                        "legacyEagerSpeculationPinned"] { standard.removeObject(forKey: key) }
            precondition(TranslationHotPathAB.legacyEagerSpeculation && TranslationHotPathAB.legacyConfirmedOwnLane &&
                         !TranslationHotPathAB.deferArmedSpeculation, "2.5.1 Legacy defaults")
            standard.set(true, forKey: "deferArmedSpeculation"); standard.set(false, forKey: "legacyConfirmedOwnLane")
            TranslationHotPathAB.pinSettings()
            precondition(!TranslationHotPathAB.deferArmedSpeculation && TranslationHotPathAB.legacyConfirmedOwnLane,
                         "values saved before 2.5.1 are reset once to the new defaults")
            standard.set(true, forKey: "deferArmedSpeculation")
            TranslationHotPathAB.pinSettings()
            precondition(TranslationHotPathAB.deferArmedSpeculation, "after the reset the toggle works again")
            for key in ["deferArmedSpeculation", "legacyConfirmedOwnLane", LegacyV251Defaults.appliedKey,
                        "legacyConfirmedOwnLanePinned", "deferArmedSpeculationPinned"] { standard.removeObject(forKey: key) }
            for item in TranslationHotPathAB.v250Switches + TranslationHotPathAB.v251Switches + TranslationHotPathAB.v254Switches + TranslationHotPathAB.v255Switches + TranslationHotPathAB.v256Switches + TranslationHotPathAB.v260Switches + TranslationHotPathAB.v261Switches + TranslationHotPathAB.v263Switches + TranslationHotPathAB.v264Switches + TranslationHotPathAB.v265Switches { standard.removeObject(forKey: item.pinned) }
            for key in [TranslationHotPathAB.planPinnedKey, TranslationHotPathAB.unitsPinnedKey,
                        TranslationHotPathAB.availabilityRefreshPinnedKey, TranslationHotPathAB.independentHeartbeatPinnedKey] {
                standard.removeObject(forKey: key)
            }
            precondition(HeadStartText.matches("Eu não sei\nde nada", "Eu não sei de nada"), "line breaks do not matter")
            precondition(!HeadStartText.matches("Eu nao sei de nada", "Eu não sei de nada"), "a different letter is a miss")
            precondition(!HeadStartText.matches("", ""), "empty never matches")
            precondition(EagerSpeculationPolicy.mayQueueBehindConfirmed(enabled: true, busy: true, confirmedRunning: true, confirmedQueued: false))
            precondition(!EagerSpeculationPolicy.mayQueueBehindConfirmed(enabled: true, busy: true, confirmedRunning: true, confirmedQueued: true),
                         "never while a confirmed caption waits")
            precondition(!EagerSpeculationPolicy.mayQueueBehindConfirmed(enabled: true, busy: true, confirmedRunning: false, confirmedQueued: false),
                         "never behind another early translation")
            precondition(!EagerSpeculationPolicy.mayQueueBehindConfirmed(enabled: false, busy: true, confirmedRunning: true, confirmedQueued: false))
            // 2.5.2
            precondition(TranslationHotPathAB.finishRunningCaption, "2.5.2 switch defaults to on")
            precondition(ConfirmedHandoffPolicy.holdWhileOwnCallRuns(enabled: true, busy: true, confirmedRunning: true, captionQueued: false) == ConfirmedHandoffPolicy.maximumHold)
            precondition(ConfirmedHandoffPolicy.maximumHold < 1.2, "a held caption must be replayed before the 1.2 s replay limit")
            precondition(ConfirmedHandoffPolicy.holdWhileOwnCallRuns(enabled: true, busy: true, confirmedRunning: true, captionQueued: true) == 0,
                         "no hold when the running call is an older caption's")
            precondition(ConfirmedHandoffPolicy.holdWhileOwnCallRuns(enabled: true, busy: true, confirmedRunning: false, captionQueued: false) == 0)
            precondition(ConfirmedHandoffPolicy.holdWhileOwnCallRuns(enabled: false, busy: true, confirmedRunning: true, captionQueued: false) == 0)
        }
        #endif

        print("v1.9.6 timed software A/B matrix passed: LL, Legacy, exact multi-line plans, correction, memory and late model completion")
        print("Synthetic values are not physical Apple model latency measurements")
    }
}


/// 3.0.0: a simulated screen (lines with a place and a time) read the way the capture extension reads it.
private enum CaptionZoneChecks {
    struct Text { var line: CaptionZone.Line; var from: Double; var to: Double }
    struct Result { var whole = 0; var narrow = 0; var seen: [String: Double] = [:]; var kept: [[String]] = [] }

    static func line(_ t: String, _ y: Double, x: Double = 0.5, h: Double = 0.04) -> CaptionZone.Line {
        CaptionZone.Line(text: t, x: x, y: y, h: h)
    }

    static func play(_ screen: [Text], seconds: Double, step: Double = 0.2, urgent: (Double) -> Bool = { _ in false }) -> Result {
        var zone = CaptionZone(), out = Result(), t = 0.0
        while t < seconds {
            let scan = zone.scan(at: t, y0: 0, y1: 1, context: "a", urgent: urgent(t))
            let visible = screen.filter { $0.from <= t && t < $0.to }.map(\.line)
                .filter { $0.y >= scan.y0 && $0.y <= scan.y1 }
            if scan.narrow { out.narrow += 1 } else { out.whole += 1 }
            switch zone.observe(visible, scan: scan, at: t) {
            case .readAll: t += 0.03
            case .use(let lines, let keep):
                precondition(lines.count == keep.count && zip(lines, keep).allSatisfy { visible[$1] == $0 })
                for l in lines where out.seen[l.text] == nil { out.seen[l.text] = t }
                out.kept.append(lines.map(\.text))
                t += step
            }
        }
        return out
    }

    static func run() {
        let words = ["Ele foi embora ontem", "Por que você fez isso", "Nunca mais volte aqui", "A cidade está em chamas",
                     "Precisamos fugir agora", "Onde está a minha irmã", "O rei quer falar contigo", "Isto é uma armadilha",
                     "Corre para o barco", "Ninguém vai acreditar", "Tudo acabou para nós", "Olha para o céu"]
        // Subtitles at the bottom, a watermark at the top.
        var video = words.enumerated().map { Text(line: line($1, 0.12), from: Double($0) * 2.4 + 0.5, to: Double($0) * 2.4 + 2.6) }
        video.append(Text(line: line("NYARZ", 0.92), from: 0, to: 99))
        let film = play(video, seconds: 29)
        for (i, w) in words.enumerated() {
            guard let at = film.seen[w] else { preconditionFailure("3.0.0 zone: lost a subtitle: \(w)") }
            precondition(at - (Double(i) * 2.4 + 0.5) <= 0.45, "3.0.0 zone: \(w) seen after \(at)")
        }
        precondition(film.narrow > film.whole, "3.0.0 zone: mostly narrow reads (\(film.narrow) of \(film.narrow + film.whole))")
        precondition(film.kept.suffix(30).allSatisfy { !$0.contains("NYARZ") }, "3.0.0 zone: background is left out consistently")
        // Text everywhere (a feed being scrolled): never a zone.
        var feed: [Text] = []
        for i in 0..<14 { for (k, y) in [0.15, 0.4, 0.65, 0.9].enumerated() {
            feed.append(Text(line: line("\(words[(i * 5 + k * 3) % 12]) \(words[(i + k * 7) % 12])", y), from: Double(i) * 1.5, to: Double(i + 1) * 1.5)) } }
        precondition(play(feed, seconds: 20).narrow == 0, "3.0.0 zone: a changing page is read whole")
        // A line far outside the zone is found in time, also while every read is urgent.
        var surprise = video
        surprise.append(Text(line: line("CAPÍTULO SETE O REGRESSO", 0.8), from: 20.1, to: 26))
        for hurry in [false, true] {
            let found = play(surprise, seconds: 29, urgent: { _ in hurry }).seen["CAPÍTULO SETE O REGRESSO"]
            precondition(found != nil && found! - 20.1 <= (hurry ? 1.9 : 1.1), "3.0.0 zone: outside text seen in time \(String(describing: found))")
        }
        // A cut line, an empty zone, a new context.
        var zone = CaptionZone()
        for i in 0..<6 {
            let t = Double(i) * 2
            let scan = zone.scan(at: t, y0: 0, y1: 1, context: "a", urgent: false)
            precondition(!scan.narrow)
            _ = zone.observe([line(words[i], 0.4)], scan: scan, at: t)
        }
        let narrow = zone.scan(at: 10.2, y0: 0, y1: 1, context: "a", urgent: false)
        precondition(narrow.narrow && narrow.y0 < 0.36 && narrow.y1 > 0.44 && narrow.y1 - narrow.y0 < 0.4, "3.0.0 zone: \(narrow)")
        precondition(zone.observe([line("Uma linha cortada", narrow.y1 - 0.01)], scan: narrow, at: 10.2) == .readAll, "3.0.0 zone: a cut line is read again")
        let again = zone.scan(at: 10.25, y0: 0, y1: 1, context: "a", urgent: true)
        precondition(!again.narrow, "3.0.0 zone: the whole area follows at once")
        _ = zone.observe([line(words[5], 0.4)], scan: again, at: 10.25)
        let third = zone.scan(at: 10.4, y0: 0, y1: 1, context: "a", urgent: false)
        precondition(third.narrow && zone.observe([], scan: third, at: 10.4) == .readAll, "3.0.0 zone: vanished text is checked on the whole area")
        let gone = zone.scan(at: 10.5, y0: 0, y1: 1, context: "a", urgent: false)
        precondition(!gone.narrow && zone.observe([], scan: gone, at: 10.5) == .use([], keep: []))
        let calm = zone.scan(at: 10.7, y0: 0, y1: 1, context: "a", urgent: false)
        precondition(calm.narrow && zone.observe([], scan: calm, at: 10.7) == .use([], keep: []), "3.0.0 zone: a quiet screen is read cheaply")
        precondition(!zone.scan(at: 10.8, y0: 0, y1: 1, context: "b", urgent: true).narrow, "3.0.0 zone: rotation, area or language start again")
        // Same line: OCR noise and counters; different line: other words.
        precondition(CaptionZone.isKnown(line("12:34", 0.9), line("12:35", 0.9)) && CaptionZone.isKnown(line("NYARZ", 0.9), line("NYAR2", 0.905)))
        precondition(!CaptionZone.isKnown(line(words[0], 0.1), line(words[1], 0.1)) && !CaptionZone.isKnown(line("NYARZ", 0.9), line("NYARZ", 0.2)))
        precondition(BoundedEdit.distance(Array("kitten"), Array("sitting"), limit: 5) == 3 && BoundedEdit.distance(Array("abc"), Array("xyz"), limit: 1) == 2 && BoundedEdit.distance([], Array("ab"), limit: 5) == 2)
        print("3.0.0 caption zone: \(film.narrow) of \(film.narrow + film.whole) simulated reads were narrow, no subtitle lost")
    }
}

private enum ReadingEvidenceChecks {
    static func run() {
        var e = ReadingEvidence()
        for t in ["Tia Cassipsi chegou agora", "Onde está a Cassipsi hoje", "Foi a Cassipsi que disse", "A Drexler fugiu para longe"] { e.learn(t) }
        let shown = "Obrigada por tudo Tia Cassipsi amiga"
        precondition(e.isWorse("Obrigada por tudo Tia Cassiosi amiga", than: shown, age: 1), "3.0.0 evidence: known word turned into an unknown look-alike")
        precondition(!e.isWorse(shown, than: "Obrigada por tudo Tia Cassiosi amiga", age: 1), "3.0.0 evidence: the correction always goes through")
        precondition(!e.isWorse("Obrigada por tudo Tia Cassiosi amiga", than: shown, age: 5), "3.0.0 evidence: only the subtitle on screen")
        precondition(!e.isWorse("Obrigada por tudo Tia Cassiosi amiga hoje", than: shown, age: 1), "3.0.0 evidence: more words are new text")
        precondition(!e.isWorse(shown, than: shown, age: 1), "3.0.0 evidence: identical text is not its business")
        for _ in 0..<4 { e.learn("menino bonito correu depressa"); e.learn("outra frase muito diferente") }
        precondition(!e.isWorse("o menina bonito correu", than: "o menino bonito correu", age: 1), "3.0.0 evidence: a word ending is meaning")
        precondition(!e.isWorse("o gato 1234 correu", than: "o gato 1235 correu", age: 1), "3.0.0 evidence: numbers")
        var repeated = ReadingEvidence()
        for _ in 0..<5 { repeated.learn("Tia Cassipsi chegou agora") }
        precondition(repeated.sightings("Cassipsi") == 0, "3.0.0 evidence: a caption is not evidence for itself")
        repeated.learn("Outra frase muito diferente")
        precondition(repeated.sightings("Cassipsi") == 1, "3.0.0 evidence: re-reads count once")
        // A misread caption on screen: the correct reading that follows is recognised as the better one.
        e.learn("Obrigada por tudo Tia Cassiosi amiga")
        precondition(e.isWorse("Obrigada por tudo Tia Cassiosi amiga", than: shown, age: 0), "3.0.0 evidence: shown misread, then corrected")
        e.forget()
        precondition(e.sightings("Cassipsi") == 0)
        print("3.0.0 reading evidence passed")
    }
}
