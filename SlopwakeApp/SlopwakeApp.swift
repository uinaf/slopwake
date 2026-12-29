import SlopwakeCore
import SwiftUI

@main
@MainActor
struct SlopwakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = WakeServices.shared.map { services in
        WakeMenuModel(
            controller: services.controller,
            automaticMonitor: services.automaticMonitor,
            batteryMonitor: services.batteryMonitor,
            preferenceStore: services.preferences,
            loginItemController: services.loginItemController
        )
    }

    var body: some Scene {
        let menu = if model == nil {
            MenuBarExtra(isInserted: .constant(false)) {
                menuContent
            } label: {
                menuLabel
            }
        } else {
            MenuBarExtra {
                menuContent
            } label: {
                menuLabel
            }
        }
        menu.menuBarExtraStyle(.menu)
    }

    @ViewBuilder
    private var menuContent: some View {
        if let model, let services = WakeServices.shared {
            WakeMenu(model: model, updater: services.updater)
        }
    }

    @ViewBuilder
    private var menuLabel: some View {
        if let model {
            Image(model.isHolding ? "MenuActive" : "MenuIdle")
                .renderingMode(.template)
                .accessibilityLabel("slopwake")
                .accessibilityValue(model.statusText)
        }
    }
}

struct DetectorMenuGroup: Hashable {
    let title: String
    let desktop: AgentSurface
    let cli: AgentSurface

    static let all = [
        DetectorMenuGroup(title: "OpenCode", desktop: .opencodeDesktop, cli: .opencodeCLI),
        DetectorMenuGroup(title: "Codex", desktop: .codexDesktop, cli: .codexCLI),
        DetectorMenuGroup(title: "Claude", desktop: .claudeDesktop, cli: .claudeCLI),
        DetectorMenuGroup(title: "Grok Build", desktop: .grokBuildDesktop, cli: .grokBuildCLI),
    ]
}

private struct WakeMenu: View {
    let model: WakeMenuModel
    let updater: AppUpdater

    var body: some View {
        Label {
            Text(model.statusText)
        } icon: {
            Image(systemName: statusSymbol)
                .accessibilityHidden(true)
        }
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(model.isHolding ? UinafTokens.phosphor : Color.secondary)

        ForEach(model.policyState.sources, id: \.surface) { source in
            Text("\(source.surface.displayName.lowercased()) · \(source.evidence.rawValue)")
                .font(.system(.caption, design: .monospaced))
        }

        if let errorMessage = model.errorMessage {
            Text(errorMessage)
                .font(.system(.caption, design: .monospaced))
            if model.wakeErrorMessage != nil {
                Button("retry wake hold", action: model.retryWakeHold)
            }
        }

        Divider()

        manualMenu
        automaticMenu
        detectorMenu
        optionMenu

        Divider()

        Button("about slopwake", action: SlopwakeAboutPanel.present)
        Menu(updater.ready ? "update ready" : "updates") {
            if updater.previousInstallFailed { Text("last install failed · check app permissions") }
            if let status = updater.status { Text(status) }
            if updater.ready || updater.checking {
                Button("cancel update", action: updater.cancel)
            } else {
                Button("check for updates…", action: updater.check)
            }
            Toggle("automatic updates", isOn: Binding(
                get: { updater.automatic }, set: updater.setAutomatic
            ))
            Text("download from GitHub and install on quit")
        }

        Button(updater.ready ? "quit and install update" : "quit slopwake", action: model.quit)
            .keyboardShortcut("q")
    }

    private var manualMenu: some View {
        Menu("manual hold") {
            ForEach(ManualHoldDuration.allCases, id: \.rawValue) { duration in
                Button(duration.displayName) {
                    model.startManualHold(duration)
                }
            }
            if model.policyState.isManualActive {
                Divider()
                Button("end manual hold", action: model.endManualHold)
            }
        }
    }

    private var automaticMenu: some View {
        Menu("automatic detection") {
            if model.policyState.isAutomaticPaused {
                Button("resume", action: model.resumeAutomatic)
                Divider()
            }
            Button("pause for 30 minutes") {
                model.pauseAutomatic(.thirtyMinutes)
            }
            Button("pause for 1 hour") {
                model.pauseAutomatic(.oneHour)
            }
            Button("pause until resumed", action: model.pauseAutomaticUntilResumed)
        }
    }

    private var detectorMenu: some View {
        Menu("detectors") {
            ForEach(DetectorMenuGroup.all, id: \.self) { group in
                detectorSection(group.title, desktop: group.desktop, cli: group.cli)
            }
        }
    }

    @ViewBuilder
    private func detectorSection(
        _ title: String,
        desktop: AgentSurface,
        cli: AgentSurface
    ) -> some View {
        Section(title) {
            detectorMenu("desktop", surface: desktop, isCLI: false)
            detectorMenu("command line", surface: cli, isCLI: true)
        }
    }

    private func detectorMenu(
        _ title: String,
        surface: AgentSurface,
        isCLI: Bool
    ) -> some View {
        let mode = model.preferences.detectionModes[surface]
        return Menu {
            Picker(title, selection: Binding(
                get: { model.preferences.detectionModes[surface] },
                set: { model.setDetectionMode($0, for: surface) }
            )) {
                ForEach(DetectionMode.allCases, id: \.self) { choice in
                    Text(choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.inline)
            Divider()
            Text("while running keeps the Mac and display awake")
            if isCLI {
                Text("background services can keep both awake indefinitely")
            }
        } label: {
            Label("\(title) · \(mode.rawValue)", systemImage: isCLI ? "terminal" : "macwindow")
        }
    }

    private var optionMenu: some View {
        Menu("options") {
            Toggle(
                "keep display awake",
                isOn: Binding(
                    get: { model.preferences.preventsDisplaySleep },
                    set: { enabled in
                        model.setPreventsDisplaySleep(enabled)
                    }
                )
            )

            Picker(
                "battery cutoff",
                selection: Binding(
                    get: { model.preferences.batteryCutoffPercentage },
                    set: { cutoff in
                        model.setBatteryCutoffPercentage(cutoff)
                    }
                )
            ) {
                ForEach(WakePreferences.supportedBatteryCutoffs, id: \.self) { cutoff in
                    Text(cutoff.map { "\($0)%" } ?? "off").tag(cutoff)
                }
            }

            Toggle(
                "start at login",
                isOn: Binding(
                    get: { model.startsAtLogin },
                    set: { enabled in
                        model.setStartsAtLogin(enabled)
                    }
                )
            )

            if model.loginItemMessage != nil {
                Divider()
                Button("open Login Items settings", action: model.openLoginItemSettings)
            }
        }
    }

    private var statusSymbol: String {
        model.isHolding ? "circle.fill" : "circle"
    }

}
