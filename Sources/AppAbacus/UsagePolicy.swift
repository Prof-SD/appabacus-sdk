import Foundation

extension AppAbacus {
    /// The host supplies both decisions for this installation. No location lookup is performed.
    public struct UsagePolicy: Sendable, Equatable {
        public enum Rule: Sendable {
            case optOutAllowed, optInRequired, unknown, disabled
        }

        public let apple: Rule
        public let localLaw: Rule
        /// Only property-free counts of these events are included in basic usage.
        public let countEvents: Set<String>
        /// Offer a separate, initially off switch for progress, properties and release reporting.
        public let offersDetails: Bool
        /// Change this when the purposes, recipients or disclosures change.
        public let version: String

        public init(apple: Rule = .unknown, localLaw: Rule = .unknown,
                    countEvents: Set<String> = [], offersDetails: Bool = false, version: String = "1") {
            self.apple = apple
            self.localLaw = localLaw
            self.countEvents = countEvents
            self.offersDetails = offersDetails
            self.version = version
        }

        public var rule: Rule {
            if apple == .disabled || localLaw == .disabled { return .disabled }
            return apple == .optOutAllowed && localLaw == .optOutAllowed ? .optOutAllowed : .optInRequired
        }
    }

    public struct UsageStatus: Sendable, Equatable {
        public enum Mode: Sendable {
            case disabled, awaitingChoice, automatic, optedIn, optedOut
        }

        public let mode: Mode
        public let showNotice: Bool
        public let offersDetails: Bool
        public let includesDetails: Bool
        public var isEnabled: Bool { mode == .automatic || mode == .optedIn }
    }

    // A decision belongs to the host app, independently of keys and reporting environment.
    // Never infer permission from an existing event queue, the storefront, or an ATT result.
    struct UsageControl: Sendable {
        struct Preferences: Codable, Equatable {
            var choice: Bool?
            var details = false
            var noticeSeen = false
            var version: String
            var countEvents: Set<String>
        }

        let file: URL
        var policy: UsagePolicy
        var preferences: Preferences

        init(file: URL, policy: UsagePolicy, previousChoice: Bool?) throws {
            self.file = file
            self.policy = policy
            if FileManager.default.fileExists(atPath: file.path) {
                preferences = try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: file))
            } else {
                preferences = Preferences(choice: previousChoice, version: policy.version, countEvents: policy.countEvents)
            }
        }

        /// A refusal survives a change of purpose. Permission for an old scope does not.
        mutating func reconcile(_ next: UsagePolicy) -> Bool {
            let changed = preferences.version != next.version || preferences.countEvents != next.countEvents
            let clear = changed || (preferences.details && !next.offersDetails)
            if changed || next.rule == .disabled {
                preferences = Preferences(choice: preferences.choice == false ? false : nil,
                                          version: next.version, countEvents: next.countEvents)
            }
            policy = next
            if !next.offersDetails || !status.isEnabled { preferences.details = false }
            return clear || !status.isEnabled
        }

        var status: UsageStatus {
            let mode: UsageStatus.Mode
            if policy.rule == .disabled { mode = .disabled }
            else if let choice = preferences.choice { mode = choice ? .optedIn : .optedOut }
            else { mode = policy.rule == .optOutAllowed ? .automatic : .awaitingChoice }
            return UsageStatus(mode: mode,
                               showNotice: mode == .awaitingChoice || (mode == .automatic && !preferences.noticeSeen),
                               offersDetails: policy.offersDetails,
                               includesDetails: (mode == .optedIn || mode == .automatic) && preferences.details && policy.offersDetails)
        }

        func save() throws {
            try JSONEncoder().encode(preferences).write(to: file, options: .atomic)
        }
    }
}
