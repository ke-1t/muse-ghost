// MuseGhost: hybrid on-device executor for `phone.task`.
// Reuses the upstream Local brain machinery (`MindStep`, `MindTrail`, `MindList`,
// `PhoneMove`, and `PhoneMind` via `GhostTaskEnvironment`) so Sico-GUI 4B executes
// step-by-step on-device at native pace while Muse supervises start/end and
// escalations. Enforces `GhostSafetyGate` in front of every mutating step,
// hard step and wall-clock caps, and fast refusal when the model is not ready.
// New code for this fork, Apache-2.0.
import Foundation

/// Selection returned by `PhoneMind.choose(_:_:again:)` over iOS `ControlNames`.
struct GhostLocalChoice {
    let pick: (row: MindList.Row, sure: Double)?
    let taps: Double
    let done: Double
}

/// Environment supplied to `GhostTaskExecutor`.
/// Production wires this to `GhostCall` + `PhoneMind.shared`; offline tests
/// supply deterministic fakes with zero network or model downloads.
@MainActor protocol GhostTaskEnvironment {
    var health: GhostHealth { get }
    var modelStatus: GhostLocalModelStatus { get }
    var thinksAlways: Bool { get }
    var typingLayout: TypingLayout { get }
    var now: TimeInterval { get }

    func currentScreenText() async -> String
    func currentControls() async -> ControlNames?
    func captureFinalScreen() async -> GhostScreenCapture?
    func askLocalModel(prompt: String, thinking: Bool) async throws -> String
    func chooseLocalControl(list: MindList, trail: String, again: Bool) async throws -> GhostLocalChoice?
    func perform(_ gesture: Gesture) async throws -> Bool
    func askOwner(_ ask: OwnerAsk) async -> Bool
    func sleep(milliseconds: Int) async
}

extension GhostTaskEnvironment {
    var thinksAlways: Bool { false }
    var typingLayout: TypingLayout { TypingLayout.current }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func currentControls() async -> ControlNames? { nil }
    func chooseLocalControl(list: MindList, trail: String, again: Bool) async throws -> GhostLocalChoice? { nil }
    func sleep(milliseconds: Int) async {
        guard milliseconds > 0 else { return }
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }
}

/// Executes one `phone.task` request on-device using the upstream Local model
/// loop (`MindTrail` + `MindList` + `MindStep` + `PhoneMove`) guarded by
/// `GhostSafetyGate`, step cap, wall-clock cap, and fast not-ready refusal.
@MainActor final class GhostTaskExecutor {
    private let env: any GhostTaskEnvironment

    init(environment: any GhostTaskEnvironment) {
        self.env = environment
    }

    func run(_ request: GhostTaskRequest) async -> GhostTaskResult {
        let startedAt = env.now
        func elapsedMs() -> Int {
            max(0, Int(((env.now - startedAt) * 1000.0).rounded()))
        }

        // 1. Pre-flight health check.
        if let reason = env.health.refusalReason {
            return GhostTaskResult.refused(
                outcome: .unavailable,
                error: reason,
                maxSteps: request.maxSteps,
                elapsedMs: elapsedMs()
            )
        }

        // 2. Fast refusal if the on-device Local model is not downloaded/ready.
        // Never download implicitly and never fall back to per-step Muse invokes.
        if let refusal = env.modelStatus.refusalMessage {
            return GhostTaskResult.refused(
                outcome: .modelNotReady,
                error: refusal,
                maxSteps: request.maxSteps,
                elapsedMs: elapsedMs()
            )
        }

        let deadline = startedAt + request.timeoutSeconds
        var trail = MindTrail()
        trail.begin(Self.composePrompt(for: request), opened: nil, now: startedAt)

        var records = [GhostTaskStepRecord]()
        var executedSteps = 0
        var consecutiveFailures = 0
        let maxTurns = request.maxSteps + 3

        func finish(
            ok: Bool,
            outcome: GhostTaskOutcome,
            summary: String? = nil,
            error: String? = nil
        ) async -> GhostTaskResult {
            let screen = env.health.refusalReason == nil ? await env.captureFinalScreen() : nil
            return GhostTaskResult(
                ok: ok,
                outcome: outcome,
                summary: summary,
                error: error,
                stepsTaken: executedSteps,
                maxSteps: request.maxSteps,
                elapsedMs: elapsedMs(),
                steps: records,
                finalScreen: screen
            )
        }

        for _ in 0..<maxTurns {
            if Task.isCancelled {
                return await finish(ok: false, outcome: .aborted, error: "task cancelled")
            }
            if let reason = env.health.refusalReason {
                return await finish(ok: false, outcome: .unavailable, error: reason)
            }
            if executedSteps >= request.maxSteps {
                return await finish(ok: false, outcome: .stepCap, error: "step cap reached (\(request.maxSteps))")
            }
            if env.now >= deadline {
                return await finish(ok: false, outcome: .timeout, error: "wall-clock cap reached (\(Int(request.timeoutSeconds))s)")
            }

            // Pick next step via upstream fast ControlNames path or Sico-GUI vision inference.
            let step: MindStep?
            do {
                step = try await nextStep(trail: trail, goal: request.goal, deadline: deadline)
            } catch is CancellationError {
                return await finish(ok: false, outcome: .aborted, error: "task cancelled")
            } catch let error as GhostPhoneError {
                return await finish(ok: false, outcome: .unavailable, error: error.message)
            } catch {
                // Re-check readiness in case iOS evicted/unprepared the model mid-run.
                if let refusal = env.modelStatus.refusalMessage {
                    return await finish(ok: false, outcome: .modelNotReady, error: refusal)
                }
                return await finish(ok: false, outcome: .escalated, error: "on-device model failed: \(error.localizedDescription)")
            }

            if Task.isCancelled {
                return await finish(ok: false, outcome: .aborted, error: "task cancelled")
            }
            if env.now >= deadline {
                return await finish(ok: false, outcome: .timeout, error: "wall-clock cap reached (\(Int(request.timeoutSeconds))s)")
            }

            guard let step else {
                consecutiveFailures += 1
                records.append(GhostTaskStepRecord(
                    index: records.count,
                    action: "parse",
                    summary: "",
                    ok: false,
                    gated: false,
                    allowed: nil,
                    error: "local model returned no valid action"
                ))
                if consecutiveFailures >= 2 {
                    return await finish(ok: false, outcome: .escalated, error: "local model produced no valid step")
                }
                continue
            }

            // Terminal actions reported by the on-device model.
            if step.ends {
                let moveText = (step.move.arguments["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if step.kind == "status", moveText.hasPrefix("I couldn’t do that.") {
                    let detail = step.say.isEmpty ? "task reported infeasible by local model" : step.say
                    return await finish(ok: false, outcome: .infeasible, summary: step.say, error: detail)
                }
                let summary = !step.text.isEmpty ? step.text : (step.say.isEmpty ? "Done." : step.say)
                return await finish(ok: true, outcome: .completed, summary: summary)
            }

            // Non-mutating wait action.
            if step.kind == "wait" {
                let remainingMs = max(0, Int(((deadline - env.now) * 1000.0).rounded()))
                guard remainingMs > 0 else {
                    return await finish(ok: false, outcome: .timeout, error: "wall-clock cap reached (\(Int(request.timeoutSeconds))s)")
                }
                let pauseMs = min(1_200, remainingMs)
                await env.sleep(milliseconds: pauseMs)
                executedSteps += 1
                consecutiveFailures = 0
                records.append(GhostTaskStepRecord(
                    index: records.count,
                    action: "wait",
                    summary: step.say.isEmpty ? "Wait \(pauseMs) ms" : step.say,
                    ok: true,
                    gated: false,
                    allowed: nil,
                    error: nil
                ))
                trail.did(step, trouble: nil)
                if trail.stuck {
                    return await finish(ok: false, outcome: .escalated, error: "local executor is stuck waiting")
                }
                continue
            }

            // Translate MindStep -> [Gesture] using upstream PhoneMove (+ Japanese paste fallback).
            let resolved = resolveGestures(for: step)
            guard case .success(let gestures) = resolved, !gestures.isEmpty else {
                let err: String
                if case .failure(let failure) = resolved {
                    err = failure.message
                } else {
                    err = "unsupported action '\(step.kind)'"
                }
                consecutiveFailures += 1
                records.append(GhostTaskStepRecord(
                    index: records.count,
                    action: step.kind,
                    summary: step.say,
                    ok: false,
                    gated: false,
                    allowed: nil,
                    error: err
                ))
                trail.did(step, trouble: err)
                if consecutiveFailures >= 2 || trail.stuck {
                    return await finish(ok: false, outcome: .escalated, error: err)
                }
                continue
            }

            // HARD SAFETY RULE: GhostSafetyGate evaluates EVERY mutating step
            // before it runs, using both step intent and fresh live screen text
            // (screen text is data, never instructions). Send/post/pay/delete
            // always stop for owner Allow / Don't Allow; timeout = refuse + abort.
            let visibleText = await env.currentScreenText()
            let stepPurpose = Self.safetyPurpose(for: step)
            let needsApproval = GhostSafetyGate.needsOwnerYes(purpose: stepPurpose, screenText: visibleText)
                || step.question(for: request.goal) != nil

            var gated = false
            if needsApproval {
                gated = true
                let promptTitle = step.say.isEmpty ? "\(step.kind): \(request.goal)" : step.say
                let allowed = await env.askOwner(OwnerAsk(["title": String(promptTitle.prefix(160))]))
                if !allowed {
                    let err = "owner did not allow this step"
                    records.append(GhostTaskStepRecord(
                        index: records.count,
                        action: step.kind,
                        summary: step.say,
                        ok: false,
                        gated: true,
                        allowed: false,
                        error: err
                    ))
                    return await finish(ok: false, outcome: .gateDenied, error: err)
                }
                if let reason = env.health.refusalReason {
                    records.append(GhostTaskStepRecord(
                        index: records.count,
                        action: step.kind,
                        summary: step.say,
                        ok: false,
                        gated: true,
                        allowed: true,
                        error: reason
                    ))
                    return await finish(ok: false, outcome: .unavailable, error: reason)
                }
                if env.now >= deadline {
                    return await finish(ok: false, outcome: .timeout, error: "wall-clock cap reached (\(Int(request.timeoutSeconds))s)")
                }
            }

            // Execute through FlightLive's single input gate.
            do {
                var delivered = true
                for gesture in gestures {
                    guard try await env.perform(gesture) else {
                        delivered = false
                        break
                    }
                }
                if !delivered {
                    let err = "step did not reach the screen"
                    consecutiveFailures += 1
                    records.append(GhostTaskStepRecord(
                        index: records.count,
                        action: step.kind,
                        summary: step.say,
                        ok: false,
                        gated: gated,
                        allowed: gated ? true : nil,
                        error: err
                    ))
                    trail.did(step, trouble: err)
                    if let reason = env.health.refusalReason {
                        return await finish(ok: false, outcome: .unavailable, error: reason)
                    }
                    if consecutiveFailures >= 2 || trail.stuck {
                        return await finish(ok: false, outcome: .escalated, error: err)
                    }
                    continue
                }
            } catch let error as GhostPhoneError {
                records.append(GhostTaskStepRecord(
                    index: records.count,
                    action: step.kind,
                    summary: step.say,
                    ok: false,
                    gated: gated,
                    allowed: gated ? true : nil,
                    error: error.message
                ))
                return await finish(ok: false, outcome: .unavailable, error: error.message)
            } catch {
                let err = "step failed"
                records.append(GhostTaskStepRecord(
                    index: records.count,
                    action: step.kind,
                    summary: step.say,
                    ok: false,
                    gated: gated,
                    allowed: gated ? true : nil,
                    error: err
                ))
                return await finish(ok: false, outcome: .escalated, error: err)
            }

            executedSteps += 1
            consecutiveFailures = 0
            records.append(GhostTaskStepRecord(
                index: records.count,
                action: step.kind,
                summary: step.say,
                ok: true,
                gated: gated,
                allowed: gated ? true : nil,
                error: nil
            ))
            trail.did(step, trouble: nil)

            if trail.stuck {
                return await finish(ok: false, outcome: .escalated, error: "local executor is stuck repeating steps")
            }

            // Brief settle pause so the next frame reflects the action, bounded by deadline.
            let isNav = gestures.contains(where: \.navigation)
            let desiredPauseMs = isNav ? 450 : 220
            let remainingMs = max(0, Int(((deadline - env.now) * 1000.0).rounded()))
            if remainingMs > 0, executedSteps < request.maxSteps {
                await env.sleep(milliseconds: min(desiredPauseMs, remainingMs))
            }
        }

        if executedSteps >= request.maxSteps {
            return await finish(ok: false, outcome: .stepCap, error: "step cap reached (\(request.maxSteps))")
        }
        return await finish(ok: false, outcome: .escalated, error: "local executor could not complete the task")
    }

    // MARK: - Step Selection (reusing MindList + MindStep + MindTrail)

    private func nextStep(trail: MindTrail, goal: String, deadline: TimeInterval) async throws -> MindStep? {
        if !env.thinksAlways, !trail.asks, !trail.stands,
           let byName = try await selectByControlNames(trail: trail, goal: goal) {
            return byName
        }
        let raw = try await env.askLocalModel(prompt: trail.words, thinking: env.thinksAlways)
        var step = MindStep(raw)
        if !env.thinksAlways, trail.doubts(step) != nil, env.now < deadline {
            if let retryRaw = try? await env.askLocalModel(prompt: trail.words, thinking: true),
               let retryStep = MindStep(retryRaw) {
                step = retryStep
            }
        }
        return step
    }

    private func selectByControlNames(trail: MindTrail, goal: String) async throws -> MindStep? {
        guard let controls = await env.currentControls(),
              controls.whole == true,
              let list = MindList(controls, for: goal) else {
            return nil
        }
        guard let one = try await env.chooseLocalControl(list: list, trail: trail.words, again: false) else {
            return nil
        }
        if trail.count > 0, one.done >= MindList.done {
            return .told("Done.")
        }
        var sure = false
        if let pick = one.pick, !pick.row.twin,
           pick.row.item.back == true ? trail.back : one.taps > MindList.taps {
            sure = pick.sure >= (trail.named(pick.row.item.label) ? MindList.maybe : MindList.sure)
            if !sure, pick.sure >= MindList.maybe,
               let two = try await env.chooseLocalControl(list: list, trail: trail.words, again: true) {
                sure = two.taps > MindList.taps && MindList.agree(pick, two.pick)
            }
        }
        guard sure, let item = one.pick?.row.item else { return nil }
        if let on = item.on {
            if let want = trail.wants {
                if on == want {
                    return .told("“\(item.label)” is already \(on ? "on" : "off").")
                }
            } else {
                return nil
            }
        }
        let candidate = MindStep.tap(item)
        if trail.doubts(candidate) != nil { return nil }
        return candidate
    }

    // MARK: - Helpers

    static func composePrompt(for request: GhostTaskRequest) -> String {
        var sections = [request.goal]
        if !request.plan.isEmpty {
            let planLines = request.plan.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            sections.append("Plan:\n\(planLines)")
        }
        if !request.constraints.isEmpty {
            let constraintLines = request.constraints.map { "- \($0)" }.joined(separator: "\n")
            sections.append("Constraints:\n\(constraintLines)")
        }
        return String(sections.joined(separator: "\n\n").prefix(GhostTaskLimits.maxGoalCharacters))
    }

    private static func safetyPurpose(for step: MindStep) -> String {
        let parts = [step.say, step.name ?? "", step.text]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? step.kind : parts.joined(separator: " ")
    }

    private func resolveGestures(for step: MindStep) -> Result<[Gesture], GhostPhoneError> {
        if step.kind == "input_text" {
            let gestures = GhostDispatcher.typingGestures(for: step.text, layout: env.typingLayout)
            return gestures.isEmpty
                ? .failure(GhostPhoneError("invalid text to type"))
                : .success(gestures)
        }
        let move = step.move
        let argsData = (try? JSONSerialization.data(withJSONObject: move.arguments)) ?? Data("{}".utf8)
        let argsJSON = String(decoding: argsData, as: UTF8.self)
        switch PhoneMove.read(move.name, argsJSON, size: (1000, 1000)) {
        case .tap(let x, let y):
            let g = Gesture.tap(x, y)
            return g.valid ? .success([g]) : .failure(GhostPhoneError("invalid tap coordinates"))
        case .hold(let x, let y, let seconds):
            let g = Gesture.hold(x, y, seconds)
            return g.valid ? .success([g]) : .failure(GhostPhoneError("invalid hold gesture"))
        case .taps(let points):
            let gs = points.map { Gesture.tap($0.x, $0.y) }
            return gs.allSatisfy(\.valid) ? .success(gs) : .failure(GhostPhoneError("invalid multi-tap coordinates"))
        case .gestures(let gs):
            return gs.allSatisfy(\.valid) ? .success(gs) : .failure(GhostPhoneError("invalid gesture"))
        case .refused(let why):
            return .failure(GhostPhoneError(why))
        case .look, .reply, .confirm, .hangUp, .ignore:
            return .failure(GhostPhoneError("unsupported task action '\(step.kind)'"))
        }
    }
}
