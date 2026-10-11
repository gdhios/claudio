import Foundation

/// What `GET /v1/models` says a model accepts, kept to the part a request
/// needs: whether thinking can be turned off, and whether effort can be
/// lowered when it can't. Shaped like the API's `capabilities` object
/// (platform.claude.com/docs, API reference "List Models", read
/// 2026-10-11), so it decodes from the answer and round-trips on disk;
/// every other capability is ignored.
///
/// This is what lets a model the app never shipped be called right on the
/// day the API lists it: Haiku 5.5 came that way, thinking by default, and
/// its thinking ate a correction's whole budget.
struct ModelCapabilities: Codable, Hashable, Sendable {
    struct Support: Codable, Hashable, Sendable {
        let supported: Bool
    }

    struct ThinkingTypes: Codable, Hashable, Sendable {
        let adaptive: Support?
        /// `false` exactly when a request sending it gets a 400.
        let disabled: Support?
    }

    struct Thinking: Codable, Hashable, Sendable {
        let supported: Bool
        let types: ThinkingTypes?
    }

    struct Effort: Codable, Hashable, Sendable {
        let supported: Bool
        let low: Support?
    }

    let thinking: Thinking?
    let effort: Effort?

    /// `"disabled"` when the model thinks and accepts being told not to.
    /// Nothing for a model that doesn't think: a body stays minimal.
    var thinkingOffType: String? {
        guard thinking?.supported == true,
              thinking?.types?.disabled?.supported == true else { return nil }
        return "disabled"
    }

    /// Thinks and refuses `disabled`: the only lever left is effort, and
    /// the budget needs headroom.
    var alwaysThinks: Bool {
        thinking?.supported == true
            && thinking?.types?.disabled?.supported == false
            && thinking?.types?.adaptive?.supported == true
    }

    var acceptsLowEffort: Bool {
        effort?.supported == true && effort?.low?.supported == true
    }
}
