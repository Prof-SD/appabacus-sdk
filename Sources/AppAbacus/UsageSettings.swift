#if canImport(SwiftUI)
import SwiftUI

/// Place inside the host app's Settings form. Uses the same actor as the root view.
public struct AppAbacusUsageSettings: View {
    private let analytics: AppAbacus
    private let privacyURL: URL?
    fileprivate var noticeOnly = false
    @State private var status: AppAbacus.UsageStatus?
    @State private var saving = false
    @State private var failed = false
    @Environment(\.scenePhase) private var phase

    public init(_ analytics: AppAbacus, privacyURL: URL? = nil) {
        self.analytics = analytics
        self.privacyURL = privacyURL
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("To improve this app, we share active days, return visits and selected feature counts with AppAbacus. You can change this in Settings at any time.")
            if let privacyURL { Link("Privacy policy", destination: privacyURL) }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func save(_ change: @escaping @Sendable (AppAbacus) async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await change(analytics)
                status = await analytics.usageStatus
            } catch {
                status = await analytics.usageStatus
                failed = true
            }
        }
    }

    @ViewBuilder
    private func notice(_ status: AppAbacus.UsageStatus) -> some View {
        if status.showNotice {
            VStack(alignment: .leading, spacing: 10) {
                Text(status.isEnabled ? "Usage analytics are on" : "Share usage analytics?")
                    .font(.headline)
                explanation
                HStack(spacing: 16) {
                    if status.isEnabled {
                        Button("Turn off") { save { try await $0.setUsageEnabled(false) } }
                        Button("Dismiss") { save { try await $0.dismissUsageNotice() } }
                    } else {
                        Button("Don’t share") { save { try await $0.setUsageEnabled(false) } }
                        Button("Share") { save { try await $0.setUsageEnabled(true) } }
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
        }
    }

    private func settings(_ status: AppAbacus.UsageStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Share usage analytics", isOn: Binding(get: { status.isEnabled }, set: { value in
                save { try await $0.setUsageEnabled(value) }
            }))
            .disabled(status.mode == .disabled)
            if status.mode == .disabled {
                Text("Usage analytics are unavailable.").font(.footnote)
            } else {
                explanation
                if status.isEnabled && status.offersDetails {
                    Divider()
                    Toggle("Include detailed reports", isOn: Binding(get: { status.includesDetails }, set: { value in
                        save { try await $0.setDetailedReportsEnabled(value) }
                    }))
                    Text("Also share app version, progress, event details and any reported purchases with AppAbacus to understand how features are used.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let status {
                if noticeOnly { notice(status) }
                else { settings(status) }
            }
        }
        .disabled(saving)
        .task(id: ObjectIdentifier(analytics)) {
            for await update in await analytics.usageUpdates() {
                if Task.isCancelled { return }
                status = update
            }
        }
        .task(id: status?.isEnabled) {
            // An opt-in from Settings can happen without a new foreground transition.
            if noticeOnly && status?.isEnabled == true && phase == .active { try? await analytics.active() }
        }
        .alert("Couldn’t save your analytics settings", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your device storage and try again in Settings.")
        }
    }
}

extension View {
    /// Attach once to the root of the app. Includes activity reporting and a nonmodal first-use choice.
    public func appAbacusUsage(_ analytics: AppAbacus, privacyURL: URL? = nil) -> some View {
        var notice = AppAbacusUsageSettings(analytics, privacyURL: privacyURL)
        notice.noticeOnly = true
        return appAbacusActivity(analytics).safeAreaInset(edge: .bottom, spacing: 0) { notice }
    }
}
#endif
