import Foundation

/// Why a step was not sent.
enum SceneFailure: Equatable {
    /// The write went out and nothing answered; it may still have landed.
    case noResponse
    /// The target was already busy with another command.
    case busy
    case refused, offline, cannotDo, notFound
    /// An earlier step on the same target failed, or the run was cancelled.
    case skipped

    /// Said after the target's name: "Master fan didn't respond".
    var phrase: String {
        switch self {
        case .noResponse: return String(localized: "scene.phrase.noResponse")
        case .busy: return String(localized: "scene.phrase.busy")
        case .refused: return String(localized: "scene.phrase.refused")
        case .offline: return String(localized: "scene.phrase.offline")
        case .cannotDo: return String(localized: "scene.phrase.cannotDo")
        case .notFound: return String(localized: "scene.phrase.notFound")
        case .skipped: return String(localized: "scene.phrase.skipped")
        }
    }

    /// Only a definite failure skips the target's later steps; a write with an
    /// unknown outcome or a busy target does not.
    var blocksTarget: Bool { self != .noResponse && self != .busy }
}

enum SceneStepStatus: Equatable {
    case done
    /// Sent, nothing from the device confirms it yet.
    case unconfirmed
    case failed(SceneFailure)
    /// A wait cut short because the run was stopped. Not a failure of any target.
    case stopped

    var wasSent: Bool {
        switch self {
        case .failed, .stopped: return false
        case .done, .unconfirmed: return true
        }
    }
}

struct SceneStepOutcome: Identifiable, Equatable {
    let stepId: UUID
    let targetKey: String
    let targetName: String
    /// What the step asked for, worded for the screen ("Brightness 40%").
    let summary: String
    let status: SceneStepStatus
    /// A wait step: it has no target, so its line is worded without one.
    var isWait = false
    var id: UUID { stepId }
}

/// What a scene run did: one outcome per step, in the scene's order.
struct SceneRunResult: Equatable {
    let sceneName: String
    let outcomes: [SceneStepOutcome]
    /// The user stopped the run before it finished.
    var wasStopped = false

    var sentCount: Int { outcomes.filter { $0.status.wasSent }.count }
    var allSent: Bool { !outcomes.isEmpty && sentCount == outcomes.count }

    /// Targets with a failed step, once each, in step order, with the first failure.
    private var failures: [(name: String, failure: SceneFailure)] {
        var seen = Set<String>()
        var list: [(name: String, failure: SceneFailure)] = []
        for outcome in outcomes {
            guard case .failed(let failure) = outcome.status, seen.insert(outcome.targetKey).inserted else { continue }
            list.append((outcome.targetName, failure))
        }
        return list
    }

    /// The short outcome only (Siri, the Home strip): "Study done" or
    /// "Good night done, Master fan didn't respond". "Done" rather than "on":
    /// a scene such as Good night mostly switches things off.
    var spokenText: String {
        if outcomes.isEmpty { return String(localized: "scene.spoken.noSteps \(sceneName)") }
        if wasStopped { return String(localized: "scene.spoken.stopped \(sceneName)") }
        if allSent { return String(localized: "scene.spoken.done \(sceneName)") }
        // Several missing targets share one name: say each problem once.
        var said = Set<String>()
        let problems = ListFormatter.localizedString(byJoining: failures.map {
            String(localized: "scene.problem \($0.name) \($0.failure.phrase)")
        }.filter { said.insert($0).inserted })
        return sentCount > 0 ? String(localized: "scene.spoken.partial \(sceneName) \(problems)")
                             : String(localized: "scene.spoken.failed \(sceneName) \(problems)")
    }

    /// The full per-step account for the screen.
    var detailText: String {
        if outcomes.isEmpty { return String(localized: "scene.detail.noSteps \(sceneName)") }
        var lines = [wasStopped ? String(localized: "scene.detail.stopped \(sceneName) \(sentCount) \(outcomes.count)")
                                : String(localized: "scene.detail.header \(sceneName) \(sentCount) \(outcomes.count)")]
        for outcome in outcomes {
            let state: String
            switch outcome.status {
            case .done: state = String(localized: "scene.status.done")
            case .unconfirmed: state = String(localized: "scene.status.unconfirmed")
            case .failed(let failure): state = failure.phrase
            case .stopped: state = String(localized: "scene.status.stopped")
            }
            lines.append(outcome.isWait
                ? String(localized: "scene.detail.wait \(outcome.summary) \(state)")
                : String(localized: "scene.detail.line \(outcome.targetName) \(outcome.summary) \(state)"))
        }
        return lines.joined(separator: "\n")
    }
}
