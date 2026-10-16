import AppKit
import Charts
import Combine
import CoreBluetooth
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case connection
    case mapping
    case statistics
    case permissions
    case about

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .connection: return "settings.section.connection"
        case .mapping: return "settings.section.buttons"
        case .statistics: return "settings.section.statistics"
        case .permissions: return "settings.section.permissions"
        case .about: return "settings.section.about"
        }
    }

    var systemImage: String {
        switch self {
        case .connection: return "link"
        case .mapping: return "keyboard"
        case .statistics: return "chart.bar.xaxis"
        case .permissions: return "shield.lefthalf.filled"
        case .about: return "info.circle"
        }
    }
}

private enum PermissionVisualState {
    case granted
    case pending

    func title(using localization: LocalizationStore) -> String {
        switch self {
        case .granted: return localization.text("permission.status.enabled")
        case .pending: return localization.text("permission.status.pending")
        }
    }

    var tint: Color {
        switch self {
        case .granted: return .green
        case .pending: return .orange
        }
    }
}

private struct ShortcutEditingTarget: Identifiable, Equatable {
    let button: RemoteButton
    let trigger: ButtonTrigger

    var id: String { "\(button.rawValue)-\(trigger.rawValue)" }
}

private struct ShortcutCaptureFeedback: Equatable {
    enum Result: Equatable {
        case succeeded
        case failed(ShortcutCaptureStartFailure)
    }

    let contextID: String
    let result: Result
}

private enum CustomApplicationLearningState: Equatable {
    case recording
    case succeeded
    case failed
    case applicationMissing
    case openFailed

    var messageKey: String {
        switch self {
        case .recording: return "custom_application.accessibility.learning"
        case .succeeded: return "custom_application.accessibility.learn_succeeded"
        case .failed: return "custom_application.accessibility.learn_failed"
        case .applicationMissing: return "custom_application.error.not_installed"
        case .openFailed: return "custom_application.error.open_failed"
        }
    }

    var tint: Color {
        switch self {
        case .recording: return .orange
        case .succeeded: return .green
        case .failed, .applicationMissing, .openFailed: return .red
        }
    }

    var systemImage: String {
        switch self {
        case .recording: return "timer"
        case .succeeded: return "checkmark.circle.fill"
        case .failed, .applicationMissing, .openFailed: return "exclamationmark.triangle.fill"
        }
    }
}

private struct ConfigurationStatus {
    let message: LocalizedMessage
    let tint: Color
    let systemImage: String
}

enum MappingSelectionPolicy {
    static func selection(
        current: RemoteButton,
        activeButtons: Set<RemoteButton>,
        isLocked: Bool
    ) -> RemoteButton {
        guard !isLocked else { return current }
        return RemoteButton.allCases.first(where: activeButtons.contains) ?? current
    }
}

enum MappingPermissionPolicy {
    static func requiresPrompt(
        enabled: Bool,
        inputMonitoringGranted: Bool,
        accessibilityGranted: Bool
    ) -> Bool {
        enabled && (!inputMonitoringGranted || !accessibilityGranted)
    }
}

struct SettingsView: View {
    @ObservedObject var model: BridgeAppModel
    @ObservedObject var settings: AppSettings
    @ObservedObject private var loginItemService: LoginItemService
    @ObservedObject private var updateInformation: UpdateInformationStore
    @EnvironmentObject private var localization: LocalizationStore

    private let checkForUpdates: () -> Void
    private let refreshUpdateInformation: () -> Void
    private let setDockIconVisible: (Bool) -> Void

    @State private var selectedSection: SettingsSection
    @State private var selectedRemoteButton: RemoteButton = .ok
    @State private var isMappingSelectionLocked = true
    @State private var selectedUsagePeriod: UsageStatisticsPeriod = .today
    @State private var mappingEditingTarget: ShortcutEditingTarget?
    @State private var isPresetApplicationActionsExpanded = false
    @State private var shortcutCaptureTarget: ShortcutEditingTarget?
    @State private var applicationShortcutCaptureProfileID: UUID?
    @State private var shortcutCaptureFeedback: ShortcutCaptureFeedback?
    @State private var customApplicationLearningStates: [UUID: CustomApplicationLearningState] = [:]
    @State private var bluetoothAuthorization = CBManager.authorization
    @State private var inputMonitoringGranted = HIDRemoteMonitor.isInputMonitoringGranted
    @State private var accessibilityGranted = KeyboardInjector.isAccessibilityTrusted
    @State private var configurationStatus: ConfigurationStatus?
    @State private var isReleaseHistoryPresented = false
    @State private var isMappingPermissionAlertPresented = false
    @State private var isWaitingForMappingPermissions = false

    init(
        model: BridgeAppModel,
        updateInformation: UpdateInformationStore,
        initialSection: SettingsSection = .connection,
        checkForUpdates: @escaping () -> Void = {},
        refreshUpdateInformation: @escaping () -> Void = {},
        setDockIconVisible: @escaping (Bool) -> Void = { _ in }
    ) {
        self.model = model
        settings = model.settings
        loginItemService = model.loginItemService
        self.updateInformation = updateInformation
        _selectedSection = State(initialValue: initialSection)
        self.checkForUpdates = checkForUpdates
        self.refreshUpdateInformation = refreshUpdateInformation
        self.setDockIconVisible = setDockIconVisible
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 108)
            Color(nsColor: .separatorColor)
                .frame(width: 1)
                .frame(maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: .top)
            selectedPage
        }
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .environment(\.locale, localization.locale)
        .frame(minWidth: 980, minHeight: 732)
        .onAppear {
            refreshPermissionStates()
            model.refreshDoubaoDriverState()
            model.refreshSiriRemoteNativeMicAvailability()
            loginItemService.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStates()
            model.refreshDoubaoDriverState()
            model.refreshSiriRemoteNativeMicAvailability()
            loginItemService.refresh()
            resumeCustomMappingIfPermissionsGranted()
        }
        .sheet(isPresented: $isReleaseHistoryPresented) {
            ReleaseHistorySheet()
        }
        .alert(
            localization.text("button_mapping.permission_prompt.title"),
            isPresented: $isMappingPermissionAlertPresented
        ) {
            Button("button_mapping.permission_prompt.open") {
                isWaitingForMappingPermissions = true
                selectedSection = .permissions
                model.applyHIDSettings()
            }
            Button("common.action.cancel", role: .cancel) {
                settings.customMappingEnabled = false
                model.applyHIDSettings()
            }
        } message: {
            Text("button_mapping.permission_prompt.message")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                WindowDragArea()

                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 36, height: 36)
                    .padding(.bottom, 8)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
                .frame(height: 56)
            ForEach(visibleSections) { section in
                sidebarButton(section)
            }
            Spacer(minLength: 0)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var visibleSections: [SettingsSection] {
        SettingsSection.allCases
    }

    private func sidebarButton(_ section: SettingsSection) -> some View {
        Button {
            selectedSection = section
        } label: {
            VStack(spacing: 7) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 21, weight: .semibold))
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .compatibilityFocusEffectDisabled()
        .foregroundStyle(selectedSection == section ? Color.accentColor : Color.secondary)
        .background(selectedSection == section ? Color.accentColor.opacity(0.10) : Color.clear)
        .accessibilityAddTraits(selectedSection == section ? .isSelected : [])
    }

    @ViewBuilder
    private var selectedPage: some View {
        switch selectedSection {
        case .connection:
            connectionPage
        case .mapping:
            mappingPage
        case .statistics:
            statisticsPage
        case .permissions:
            permissionsPage
        case .about:
            aboutPage
        }
    }

    private func settingsPage<Header: View, Content: View>(
        @ViewBuilder header: () -> Header,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            header()
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            ScrollView(.vertical, showsIndicators: false) {
                content()
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .compatibilityScrollEdgeEffect()
        }
    }

    private var connectionPage: some View {
        settingsPage {
            PageHeader(title: localization.text("connection.page.title"))
        } content: {
            CompatibilityGlassContainer(spacing: 14) {
                backendSelectionPanel
                HStack(alignment: .top, spacing: 14) {
                    connectionDevicePanel
                        .frame(width: 230)
                    VStack(spacing: 14) {
                        audioSettingsPanel
                        audioCompatibilityPanel
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }

    /// "连接设备"选择面板：Apple Siri Remote / 小米蓝牙遥控器 2 Pro
    private var backendSelectionPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("remote.backend.select.title")
                .font(.headline)

            HStack(spacing: 10) {
                backendChoiceCard(
                    kind: .xiaomi,
                    icon: "appletvremote.gen4.fill",
                    titleKey: "remote.backend.xiaomi",
                    detailKey: "connection.remote.xiaomi_detail"
                )
                backendChoiceCard(
                    kind: .siriRemote,
                    icon: "apple.logo",
                    titleKey: "remote.backend.siri_remote",
                    detailKey: "remote.backend.siri_detail"
                )
            }

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "waveform.badge.mic")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.activeBackendKind == .siriRemote
                         ? "remote.backend.siri_hint"
                         : "remote.backend.xiaomi_hint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(model.activeBackendKind == .siriRemote
                         ? "remote.backend.siri_voice_hint"
                         : "remote.backend.xiaomi_voice_hint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func backendChoiceCard(
        kind: RemoteBackendKind,
        icon: String,
        titleKey: String,
        detailKey: String
    ) -> some View {
        let isSelected = model.activeBackendKind == kind
        return Button {
            model.setActiveBackend(kind)
        } label: {
            HStack(spacing: 12) {
                if kind == .xiaomi, let photo = RC003ImageResource.image {
                    Image(nsImage: photo)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 34, height: 68)
                } else if kind == .siriRemote, let photo = SiriRemoteImageResource.image {
                    Image(nsImage: photo)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 34, height: 68)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        .frame(width: 34)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(localization.text(titleKey))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(localization.text(detailKey))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(height: 32, alignment: .topLeading)

                    let isConnected = kind == .siriRemote
                        ? model.isSiriRemoteConnected
                        : model.isConnected
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isConnected ? Color.green : Color.secondary)
                            .frame(width: 7, height: 7)
                        Text(localization.text(
                            isConnected ? "common.status.connected" : "remote.device.disconnected"
                        ))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 8)

                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 102, maxHeight: 102, alignment: .leading)
            .background(
                isSelected
                    ? Color.accentColor.opacity(0.09)
                    : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var connectionDevicePanel: some View {
        if model.activeBackendKind == .siriRemote {
            siriRemoteConnectionPanel
        } else {
            xiaomiConnectionDevicePanel
        }
    }

    private var xiaomiConnectionDevicePanel: some View {
        GlassPanel {
            VStack(spacing: 16) {
                remoteDeviceSelector(vertical: true)

                RC003Photo()
                    .frame(width: 82, height: 166)

                VStack(alignment: .leading, spacing: 9) {
                    connectionStatusLine(
                        symbol: "antenna.radiowaves.left.and.right",
                        text: model.connectionStatus.text(using: localization),
                        tint: connectionTint
                    )
                    connectionStatusLine(
                        symbol: "waveform",
                        text: localization.text(
                            model.isStreaming
                                ? "connection.status.voice_streaming"
                                : "connection.status.voice_ready"
                        ),
                        tint: model.isStreaming ? .orange : .blue
                    )
                    connectionStatusLine(
                        symbol: "mic.fill",
                        text: model.voiceShortcutStatus.text(using: localization),
                        tint: .blue
                    )
                }

                Button {
                    model.reconnect()
                } label: {
                    Text("connection.action.reconnect")
                        .foregroundStyle(.white)
                }
                    .compatibilityButtonStyle(.prominent)
                    .compatibilityRoundedButtonBorderShape(radius: 10)
                    .frame(maxWidth: .infinity)

            }
        }
    }

    private var siriRemoteNativeMicSetupCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: (model.isSiriRemoteUpstreamAudioReady ||
                                   model.isSiriRemoteNativeMicConfigured)
                      ? "checkmark.circle.fill"
                      : "waveform.badge.mic")
                    .foregroundStyle((model.isSiriRemoteUpstreamAudioReady ||
                                      model.isSiriRemoteNativeMicConfigured) ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("remote.backend.siri_native_setup_title")
                        .font(.system(size: 12, weight: .semibold))
                    Text(model.isSiriRemoteUpstreamAudioReady
                        ? "remote.backend.siri_upstream_ready"
                        : (model.isSiriRemoteNativeMicConfigured
                        ? (model.isSiriRemoteNativeMicCaptureRunning
                            ? "remote.backend.siri_native_capture_running"
                            : (model.isSiriRemoteBuiltinMicFallbackRunning
                               ? "remote.backend.siri_builtin_fallback_running"
                               : "remote.backend.siri_native_setup_enabled"))
                         : "remote.backend.siri_native_setup_disabled"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
            }

            Button {
                model.setSiriRemoteNativeMicConfigured(!model.isSiriRemoteNativeMicConfigured)
            } label: {
                if model.isSiriRemoteNativeMicSetupRunning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(model.isSiriRemoteNativeMicConfigured
                         ? "remote.backend.siri_native_setup_disable"
                         : "remote.backend.siri_native_setup_enable")
                }
            }
            .buttonStyle(.bordered)
            .disabled(model.isSiriRemoteNativeMicSetupRunning)

            if model.siriRemoteNativeMicSetupFailed {
                Text("remote.backend.siri_native_setup_failed")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            Text("remote.backend.siri_native_setup_hint")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !model.isSiriRemotePacketLoggerAvailable && !model.isSiriRemoteUpstreamAudioReady {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("remote.backend.siri_packetlogger_missing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("remote.backend.siri_packetlogger_guide") {
                    model.openSiriRemoteNativeMicGuide(using: localization)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                HStack(spacing: 8) {
                    Button("remote.backend.siri_packetlogger_download") {
                        model.openPacketLoggerDownloadPage()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("remote.backend.siri_packetlogger_refresh") {
                        model.refreshSiriRemoteNativeMicAvailability()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private var siriRemoteConnectionPanel: some View {
        GlassPanel {
            VStack(spacing: 16) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("remote.backend.siri_short_name")
                            .font(.system(size: 13, weight: .semibold))
                        Text(model.isSiriRemoteConnected
                             ? localization.text("remote.backend.siri_connected")
                             : localization.text("remote.backend.siri_disconnected"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor.opacity(0.65), lineWidth: 1)
                }

                SiriRemotePhoto()
                    .frame(width: 82, height: 166)

                VStack(alignment: .leading, spacing: 9) {
                    connectionStatusLine(
                        symbol: "antenna.radiowaves.left.and.right",
                        text: localization.text(
                            model.isSiriRemoteConnected
                                ? "remote.backend.siri_connected"
                                : "remote.backend.siri_disconnected"
                        ),
                        tint: model.isSiriRemoteConnected ? .green : .secondary
                    )
                    connectionStatusLine(
                        symbol: batterySymbol(for: model.siriRemoteBatteryLevel),
                        text: model.siriRemoteBatteryLevel.map {
                            String(format: localization.text("remote.backend.battery"), $0)
                        } ?? localization.text("remote.device.battery_unavailable"),
                        tint: batteryColor(for: model.siriRemoteBatteryLevel)
                    )
                    connectionStatusLine(
                        symbol: "mic.fill",
                        text: localization.text("remote.backend.siri_voice_fixed_detail"),
                        tint: .blue
                    )
                }

                siriRemoteNativeMicSetupCard

                Button {
                    model.reconnect()
                } label: {
                    Text("connection.action.reconnect")
                        .foregroundStyle(.white)
                }
                .compatibilityButtonStyle(.prominent)
                .compatibilityRoundedButtonBorderShape(radius: 10)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func connectionStatusLine(symbol: String, text: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 18)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var audioSettingsPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 13) {
                Text("audio.voice_output.section_title")
                    .font(.headline)

                HStack(spacing: 14) {
                    Text("audio.output.title")
                        .frame(width: 92, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { settings.selectedAudioDeviceUID },
                        set: { value in
                            settings.selectedAudioDeviceUID = value
                            model.applyAudioSettings()
                        }
                    )) {
                        Text("audio.output.disabled").tag("")
                        ForEach(model.audioDevices, id: \.uid) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 270)
                }

                HStack(spacing: 14) {
                    Text("audio.karaoke.title")
                        .frame(width: 92, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { settings.karaokeOutputDeviceUID },
                        set: { value in
                            settings.karaokeOutputDeviceUID = value
                            model.applyAudioSettings(reason: "karaoke_output_changed")
                        }
                    )) {
                        Text("audio.karaoke.disabled").tag("")
                        ForEach(model.audioDevices, id: \.uid) { device in
                            Text(device.name).tag(device.uid)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 270)
                }

                Text("audio.karaoke.help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 106)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 14) {
                        Text("audio.gain.title")
                            .frame(width: 92, alignment: .leading)
                        Slider(value: Binding(
                            get: { settings.gainDB },
                            set: { settings.gainDB = $0 }
                        ), in: 0...24, step: 1)
                        Text("\(Int(settings.gainDB)) dB")
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 54, alignment: .trailing)
                    }

                    Text("audio.gain.help")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 106)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(alignment: .firstTextBaseline) {
                    Text("audio.status.title")
                        .frame(width: 92, alignment: .leading)
                    Spacer(minLength: 10)
                    Text(model.audioStatus.text(using: localization))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }

                HStack(spacing: 10) {
                    Button {
                        model.refreshAudioDevices()
                    } label: {
                        Text("audio.action.refresh_devices")
                    }
                        .compatibilityButtonStyle(.standard)
                    Link("audio.action.learn_virtual_microphones", destination: URL(string: "https://existential.audio/blackhole/")!)
                        .compatibilityButtonStyle(.standard)
                    Button("audio.action.send_test_tone") { model.sendTestTone() }
                        .compatibilityButtonStyle(.standard)
                        .disabled(!model.canSendTestTone)
                }

                Text("audio.output.privacy_help")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Text(model.testToneStatus.text(using: localization))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    private var audioCompatibilityPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("audio.compatibility.section_title")
                            .font(.headline)
                        Text("audio.compatibility.microphone_label")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 16)
                    Text(model.doubaoAudioStatus.text(using: localization))
                        .font(.caption)
                        .foregroundStyle(model.hasDoubaoAudioDevice ? .green : .orange)
                        .multilineTextAlignment(.trailing)
                }

                HStack(spacing: 10) {
                    Button("audio.compatibility.select_microphone") { model.selectDoubaoAudioDevice() }
                        .compatibilityButtonStyle(.prominent)
                        .disabled(!model.hasDoubaoAudioDevice)
                    Button("audio.compatibility.open_install_guide") {
                        model.openDoubaoDriverInstructions(using: localization)
                    }
                    .compatibilityButtonStyle(.standard)
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: doubaoDriverIsInstalled ? "checkmark.shield.fill" : "shippingbox")
                        .foregroundStyle(doubaoDriverIsInstalled ? .green : .orange)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("audio.compatibility.driver_title")
                            .font(.system(size: 12, weight: .semibold))
                        Text(doubaoDriverStatusKey)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        Button("audio.compatibility.driver_install") {
                            model.installDoubaoDriver()
                        }
                        .compatibilityButtonStyle(.standard)
                        .disabled(
                            model.isDoubaoDriverOperationRunning ||
                            !DoubaoDriverInstallPolicy.canInstall(
                                state: model.doubaoDriverState,
                                sourceAvailable: DoubaoDriverManager.sourceURL() != nil
                            )
                        )
                        Button("audio.compatibility.driver_uninstall") {
                            model.uninstallDoubaoDriver()
                        }
                        .compatibilityButtonStyle(.standard)
                        .disabled(
                            model.isDoubaoDriverOperationRunning ||
                            !DoubaoDriverInstallPolicy.canUninstall(state: model.doubaoDriverState)
                        )
                    }
                }

                if model.isDoubaoDriverOperationRunning {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.doubaoDriverOperationFailed {
                    Text("audio.compatibility.driver_operation_failed")
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }

                Text("audio.compatibility.help_plain")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var doubaoDriverIsInstalled: Bool {
        if case .installed = model.doubaoDriverState { return true }
        return false
    }

    private var doubaoDriverStatusKey: LocalizedStringKey {
        switch model.doubaoDriverState {
        case .installed:
            return "audio.compatibility.driver_installed"
        case .notInstalled:
            return DoubaoDriverManager.sourceURL() == nil
                ? "audio.compatibility.driver_not_available"
                : "audio.compatibility.driver_not_installed"
        case .invalid:
            return "audio.compatibility.driver_invalid"
        }
    }

    private var mappingPage: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                PageHeader(title: localization.text("button_mapping.page.title"))
                Toggle("button_mapping.toggle.enabled", isOn: Binding(
                    get: { settings.customMappingEnabled },
                    set: { enabled in setCustomMappingEnabled(enabled) }
                ))
                .font(.system(size: 14, weight: .medium))
                .toggleStyle(.switch)
                Spacer()
                Group {
                    if model.activeBackendKind == .siriRemote {
                        siriRemoteMappingStatusCard
                    } else {
                        remoteDeviceSelector()
                    }
                }
                .frame(width: 400)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 16) {
                        RemoteMappingCanvas(
                            selectedButton: $selectedRemoteButton,
                            activeButtons: model.activeBackendKind == .siriRemote
                                ? model.activeSiriRemoteButtons
                                : model.activeRemoteButtons,
                            supportedButtons: Set(model.activeBackendKind.supportedButtons),
                            usesSiriRemotePhoto: model.activeBackendKind == .siriRemote,
                            voiceActive: model.isStreaming,
                            actionSummary: mappingActionSummary,
                            onEdit: beginMappingEdit
                        )
                        .onReceive(model.$activeRemoteButtons) { buttons in
                            guard model.activeBackendKind == .xiaomi else { return }
                            selectedRemoteButton = MappingSelectionPolicy.selection(
                                current: selectedRemoteButton,
                                activeButtons: buttons,
                                isLocked: isMappingSelectionLocked
                            )
                        }
                        .onReceive(model.$activeSiriRemoteButtons) { buttons in
                            guard model.activeBackendKind == .siriRemote else { return }
                            selectedRemoteButton = MappingSelectionPolicy.selection(
                                current: selectedRemoteButton,
                                activeButtons: buttons,
                                isLocked: isMappingSelectionLocked
                            )
                        }

                        if let target = mappingEditingTarget {
                            mappingEditorPanel(target)
                                .id("mapping-action-editor")
                        }

                        mappingFooter
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .compatibilityScrollEdgeEffect()
                .onChange(of: mappingEditingTarget?.id) { targetID in
                    guard targetID != nil else { return }
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo("mapping-action-editor", anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private var siriRemoteMappingGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "appletvremote.gen4.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("remote.backend.siri_mapping_title")
                        .font(.system(size: 18, weight: .semibold))
                    Text("remote.backend.siri_mapping_detail")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(
                    RemoteBackendKind.siriRemote.supportedButtons.filter { $0 != .voice }
                ) { button in
                    siriRemoteMappingCard(button)
                }
            }

            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(model.isStreaming ? Color.orange : Color.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text("remote.button.full.voice")
                        .font(.system(size: 13, weight: .semibold))
                    Text("remote.backend.siri_voice_fixed_detail")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(18)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 14))
    }

    private var siriRemoteMappingStatusCard: some View {
        HStack(spacing: 11) {
            Image(systemName: "apple.logo")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text("remote.backend.siri_remote")
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(model.isSiriRemoteConnected ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(model.isSiriRemoteConnected
                         ? localization.text("remote.backend.siri_connected")
                         : localization.text("remote.backend.siri_disconnected"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if let battery = model.siriRemoteBatteryLevel {
                        Text(String(format: localization.text("remote.backend.battery"), battery))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor.opacity(0.65), lineWidth: 1)
        }
    }

    private func siriRemoteMappingCard(_ button: RemoteButton) -> some View {
        let isActive = model.activeSiriRemoteButtons.contains(button)
        let isSelected = selectedRemoteButton == button
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: remoteButtonSymbol(button))
                    .frame(width: 16)
                Text(button.displayName(using: localization))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            HStack(spacing: 5) {
                ForEach(ButtonTrigger.allCases) { trigger in
                    Button {
                        beginMappingEdit(button, trigger)
                    } label: {
                        VStack(spacing: 2) {
                            Text(trigger.displayName(using: localization))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(mappingActionSummary(for: button, trigger: trigger))
                                .font(.system(size: 12, weight: trigger == .singleClick ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(
            isActive
                ? Color.orange.opacity(0.12)
                : isSelected
                    ? Color.accentColor.opacity(0.10)
                    : Color.primary.opacity(0.035),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isActive
                        ? Color.orange.opacity(0.65)
                        : isSelected
                            ? Color.accentColor.opacity(0.45)
                            : Color.secondary.opacity(0.15)
                )
        }
        .onTapGesture { selectedRemoteButton = button }
    }

    private func beginMappingEdit(_ button: RemoteButton, _ trigger: ButtonTrigger) {
        selectedRemoteButton = button
        isPresetApplicationActionsExpanded = false
        mappingEditingTarget = ShortcutEditingTarget(button: button, trigger: trigger)
    }

    private func remoteButtonSymbol(_ button: RemoteButton) -> String {
        switch button {
        case .power: return "power"
        case .up: return "chevron.up"
        case .left: return "chevron.left"
        case .ok: return "circle.circle"
        case .right: return "chevron.right"
        case .down: return "chevron.down"
        case .back: return "arrow.uturn.backward"
        case .volumeUp: return "speaker.plus"
        case .home: return "house"
        case .volumeDown: return "speaker.minus"
        case .menu: return "line.3.horizontal"
        case .tv: return "tv"
        case .playPause: return "playpause"
        case .mute: return "speaker.slash"
        case .voice: return "mic.fill"
        }
    }

    private func mappingEditorPanel(_ target: ShortcutEditingTarget) -> some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(target.button.displayName(using: localization))
                        .font(.system(size: 18, weight: .semibold))
                    Text(target.trigger.displayName(using: localization))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                    Spacer()
                    Toggle(
                        "button_mapping.action.disable_switch",
                        isOn: Binding(
                            get: {
                                settings.configuredAction(
                                    for: target.button,
                                    trigger: target.trigger
                                ).action == .disabled
                            },
                            set: { disabled in
                                settings.setAction(
                                    disabled ? .disabled : .escape,
                                    for: target.button,
                                    trigger: target.trigger
                                )
                                shortcutCaptureTarget = nil
                                applicationShortcutCaptureProfileID = nil
                            }
                        )
                    )
                    .font(.system(size: 15, weight: .semibold))
                    .toggleStyle(.switch)
                    .controlSize(.large)
                    .tint(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                    .disabled(
                        target.button == .power &&
                            target.trigger == .singleClick &&
                            settings.experimentalContinuousRecordingEnabled
                    )
                    Button("common.action.close") {
                        mappingEditingTarget = nil
                        shortcutCaptureTarget = nil
                        applicationShortcutCaptureProfileID = nil
                    }
                    .compatibilityButtonStyle(.standard)
                }

                mappingTriggerEditor(target.button, trigger: target.trigger)
            }
        }
    }

    private var mappingFooter: some View {
        GlassPanel {
            HStack(spacing: 16) {
                Label(
                    model.hidStatus.text(using: localization),
                    systemImage: "keyboard"
                )
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)

                Divider().frame(height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("button_mapping.selection_lock", isOn: $isMappingSelectionLocked)
                        .font(.system(size: 12, weight: .medium))
                        .toggleStyle(.switch)
                    Text("button_mapping.selection_lock_hint_short")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .help(localization.text("button_mapping.selection_lock_help"))

                Divider().frame(height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("connection.voice_fn_tap.enabled", isOn: Binding(
                        get: { settings.voiceFnTapModeEnabled },
                        set: { model.setVoiceFnTapModeEnabled($0) }
                    ))
                    .font(.system(size: 12, weight: .medium))
                    .toggleStyle(.switch)
                    Text("connection.voice_fn_tap.hint_short")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .help(localization.text("connection.voice_fn_tap.hint"))

                VStack(alignment: .leading, spacing: 2) {
                    Picker("connection.voice_key.mode.title", selection: Binding(
                        get: { settings.voiceKeyMode },
                        set: { model.setVoiceKeyMode($0) }
                    )) {
                        ForEach(VoiceKeyMode.allCases) { mode in
                            Text(localization.text(mode.localizationKey)).tag(mode)
                        }
                    }
                    .labelsHidden()
                    Text("connection.voice_key.mode.hint")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                Button("common.action.restore_defaults") {
                    settings.resetBindings()
                    selectedRemoteButton = .ok
                }
                .compatibilityButtonStyle(.standard)
            }
        }
    }

    @ViewBuilder
    private func remoteDeviceSelector(vertical: Bool = false) -> some View {
        if vertical {
            VStack(spacing: 8) {
                ForEach(settings.remoteDeviceProfiles) { profile in
                    remoteDeviceCard(profile, fillsWidth: true)
                }
            }
        } else {
            HStack(spacing: 8) {
                ForEach(settings.remoteDeviceProfiles) { profile in
                    remoteDeviceCard(profile)
                }
            }
        }
    }

    private func remoteDeviceCard(
        _ profile: RemoteDeviceProfile,
        fillsWidth: Bool = false
    ) -> some View {
        let selected = settings.selectedRemoteProfileID == profile.id
        let connected = model.isRemoteConnected(profile.id)
        let batteryLevel = model.batteryLevel(for: profile.id)
        return Button {
            model.selectRemoteProfile(profile.id)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(remoteDisplayName(profile))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .help(localization.text("remote.device.current"))
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        remoteConnectionLabel(connected: connected)
                        remoteBatteryLabel(
                            level: batteryLevel,
                            powerState: model.powerState(for: profile.id)
                        )
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            remoteConnectionLabel(connected: connected)
                            remoteBatteryLabel(
                                level: batteryLevel,
                                powerState: model.powerState(for: profile.id)
                            )
                        }
                    }
                }
                .font(.system(size: 12))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(width: fillsWidth ? nil : 232, alignment: .leading)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            // Keep the whole card responsive, including its padding and background.
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .background(
                selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.18))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func remoteConnectionLabel(connected: Bool) -> some View {
        Label(
            localization.text(connected ? "common.status.connected" : "remote.device.disconnected"),
            systemImage: "circle.fill"
        )
        .foregroundStyle(connected ? Color.green : Color.secondary)
    }

    private func remoteBatteryLabel(
        level: Int?,
        powerState: RemotePowerState?
    ) -> some View {
        HStack(spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: batterySymbol(for: level))
                    .font(.system(size: 13, weight: .medium))
                if powerState == .charging || powerState == .externalPower {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Color.green)
                        .padding(2)
                        .background(Color(nsColor: .windowBackgroundColor), in: Circle())
                        .offset(x: 3, y: 3)
                }
            }
            .frame(width: 20)

            Text(level.map { "\($0)%" } ?? "—")
        }
        .foregroundStyle(batteryColor(for: level))
        .help(remoteBatteryHelp(level: level, powerState: powerState))
    }

    private func batterySymbol(for level: Int?) -> String {
        guard let level else { return "battery.0percent" }
        switch level {
        case 76...: return "battery.100percent"
        case 51...: return "battery.75percent"
        case 26...: return "battery.50percent"
        case 11...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func batteryColor(for level: Int?) -> Color {
        guard let level else { return .secondary }
        if level <= 10 { return .red }
        if level <= 25 { return .orange }
        return .secondary
    }

    private func remoteBatteryHelp(
        level: Int?,
        powerState: RemotePowerState?
    ) -> String {
        switch powerState {
        case .charging:
            return localization.text("remote.device.power.charging")
        case .externalPower:
            return localization.text("remote.device.power.external")
        case .onBattery:
            return level == nil
                ? localization.text("remote.device.battery_unavailable")
                : localization.text("remote.device.power.battery")
        case .unknown:
            return localization.text("remote.device.power.unknown")
        case nil:
            return level == nil
                ? localization.text("remote.device.battery_unavailable")
                : localization.text("remote.device.power.battery")
        }
    }

    private func remoteDisplayName(_ profile: RemoteDeviceProfile) -> String {
        let base = localization.text(profile.displayNameFallbackKey)
        let peers = settings.remoteDeviceProfiles.filter { $0.model == profile.model }
        guard peers.count > 1,
              let index = peers.firstIndex(where: { $0.id == profile.id })
        else { return base }
        return "\(base) \(index + 1)"
    }

    private func mappingTriggerEditor(
        _ button: RemoteButton,
        trigger: ButtonTrigger
    ) -> some View {
        let configured = settings.configuredAction(for: button, trigger: trigger)
        let installedBundleIdentifiers = PresetApplication.installedBundleIdentifiers
        let actions = ButtonAction.pickerActions(
            installedBundleIdentifiers: installedBundleIdentifiers,
            current: configured.action,
            experimentalContinuousRecordingEnabled: settings.experimentalContinuousRecordingEnabled
        ).filter { $0 != .disabled }
        let isManagedPowerAction = button == .power &&
            trigger == .singleClick &&
            settings.experimentalContinuousRecordingEnabled
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(ButtonActionCategory.allCases) { category in
                let groupedActions = actions.filter { $0.category == category }
                if !groupedActions.isEmpty {
                    mappingActionGroup(
                        category: category,
                        actions: groupedActions,
                        selectedAction: configured.action,
                        installedBundleIdentifiers: installedBundleIdentifiers,
                        isManagedPowerAction: isManagedPowerAction,
                        onSelect: { action in
                            settings.setAction(action, for: button, trigger: trigger)
                            shortcutCaptureTarget = nil
                            applicationShortcutCaptureProfileID = nil
                        }
                    )
                }
            }

            if configured.action == .customShortcut {
                inlineShortcutEditor(
                    button: button,
                    trigger: trigger,
                    configured: configured
                )
            }

            if configured.action == .openCustomApplication {
                customApplicationEditor(
                    button: button,
                    trigger: trigger,
                    configured: configured
                )
            }

            if trigger == .singleClick,
               configured.action != .disabled,
               !configured.action.allowsRepeat {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("button_mapping.rapid_press", isOn: Binding(
                        get: { settings.allowsRapidPress(for: button) },
                        set: { settings.setAllowsRapidPress($0, for: button) }
                    ))
                    .font(.system(size: 13, weight: .medium))
                    .toggleStyle(.switch)
                    Text("button_mapping.rapid_press_hint_short")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                .help(localization.text("button_mapping.rapid_press_help"))
            }

            if button == .power && trigger == .singleClick && settings.experimentalContinuousRecordingEnabled {
                Text("button_mapping.continuous_recording_experiment.power_managed")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            } else if trigger == .doubleClick && configured.action != .disabled {
                Text("button_mapping.double_click.effect")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            } else if trigger == .longPress && configured.action != .disabled {
                Text("button_mapping.long_press.effect")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            } else if trigger == .singleClick {
                Text("button_mapping.single_click.help")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func mappingActionGroup(
        category: ButtonActionCategory,
        actions: [ButtonAction],
        selectedAction: ButtonAction,
        installedBundleIdentifiers: Set<String>,
        isManagedPowerAction: Bool,
        onSelect: @escaping (ButtonAction) -> Void
    ) -> some View {
        if category == .applications {
            DisclosureGroup(isExpanded: $isPresetApplicationActionsExpanded) {
                mappingActionGrid(
                    actions: actions,
                    selectedAction: selectedAction,
                    installedBundleIdentifiers: installedBundleIdentifiers,
                    isManagedPowerAction: isManagedPowerAction,
                    onSelect: onSelect
                )
                .padding(.top, 8)
            } label: {
                Text(localization.text(category.localizationKey))
                    .font(.system(size: 14, weight: .semibold))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(localization.text(category.localizationKey))
                    .font(.system(size: 14, weight: .semibold))

                mappingActionGrid(
                    actions: actions,
                    selectedAction: selectedAction,
                    installedBundleIdentifiers: installedBundleIdentifiers,
                    isManagedPowerAction: isManagedPowerAction,
                    onSelect: onSelect
                )
            }
        }
    }

    private func mappingActionGrid(
        actions: [ButtonAction],
        selectedAction: ButtonAction,
        installedBundleIdentifiers: Set<String>,
        isManagedPowerAction: Bool,
        onSelect: @escaping (ButtonAction) -> Void
    ) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 148), spacing: 8)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(actions) { action in
                let unavailableApplication = action.presetApplication.map {
                    !installedBundleIdentifiers.contains($0.bundleIdentifier)
                } ?? false
                let unavailableExperiment = action == .toggleLongRecording &&
                    !settings.experimentalContinuousRecordingEnabled
                Button {
                    onSelect(action)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: selectedAction == action ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedAction == action ? Color.accentColor : Color.secondary)
                        Text(
                            action.displayName(using: localization) +
                                (unavailableApplication
                                    ? localization.text("common.suffix.not_installed")
                                    : unavailableExperiment
                                        ? localization.text("common.suffix.experimental_disabled")
                                        : "")
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13, weight: selectedAction == action ? .semibold : .regular))
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .background(
                        selectedAction == action
                            ? Color.accentColor.opacity(0.13)
                            : Color.primary.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(
                                selectedAction == action
                                    ? Color.accentColor.opacity(0.55)
                                    : Color.secondary.opacity(0.16)
                            )
                    }
                }
                .buttonStyle(.plain)
                .disabled(isManagedPowerAction || unavailableApplication || unavailableExperiment)
            }
        }
    }

    @ViewBuilder
    private func inlineShortcutEditor(
        button: RemoteButton,
        trigger: ButtonTrigger,
        configured: ConfiguredButtonAction
    ) -> some View {
        let target = ShortcutEditingTarget(button: button, trigger: trigger)
        let contextID = target.id
        VStack(alignment: .leading, spacing: 10) {
            Text("shortcut.editor.click_first_help")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            if shortcutCaptureTarget == target {
                HStack(spacing: 10) {
                    Label("shortcut.editor.recording_prompt", systemImage: "keyboard.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 10)

                    Button("common.action.cancel") {
                        shortcutCaptureTarget = nil
                    }
                    .compatibilityButtonStyle(.standard)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                ShortcutCaptureView(
                    onCapture: { shortcut in
                        settings.setShortcut(shortcut, for: button, trigger: trigger)
                        AppLogger.shared.write("SHORTCUT CAPTURE completed target=button")
                        shortcutCaptureFeedback = ShortcutCaptureFeedback(
                            contextID: contextID,
                            result: .succeeded
                        )
                        shortcutCaptureTarget = nil
                    },
                    onFailure: { failure in
                        AppLogger.shared.write("SHORTCUT CAPTURE failed reason=\(failure)")
                        shortcutCaptureFeedback = ShortcutCaptureFeedback(
                            contextID: contextID,
                            result: .failed(failure)
                        )
                        shortcutCaptureTarget = nil
                        if failure == .accessibilityPermissionRequired {
                            _ = KeyboardInjector.requestAccessibilityAccess()
                        }
                    }
                )
                .frame(height: 1)
            } else {
                HStack(spacing: 10) {
                    Label {
                        Text(
                            configured.shortcut?.displayName(using: localization) ??
                                localization.text("shortcut.editor.not_recorded")
                        )
                    } icon: {
                        Image(systemName: configured.shortcut == nil ? "keyboard" : "keyboard.badge.checkmark")
                            .foregroundStyle(configured.shortcut == nil ? Color.secondary : Color.green)
                    }
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(configured.shortcut == nil ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))

                    Button(configured.shortcut == nil ? "shortcut.action.record" : "shortcut.action.record_again") {
                        applicationShortcutCaptureProfileID = nil
                        shortcutCaptureFeedback = nil
                        shortcutCaptureTarget = target
                    }
                    .compatibilityButtonStyle(.prominent)

                    Button("common.action.clear") {
                        settings.setShortcut(nil, for: button, trigger: trigger)
                        shortcutCaptureFeedback = nil
                    }
                    .compatibilityButtonStyle(.standard)
                    .disabled(configured.shortcut == nil)
                }

                shortcutCaptureFeedbackView(contextID: contextID)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func customApplicationEditor(
        button: RemoteButton,
        trigger: ButtonTrigger,
        configured: ConfiguredButtonAction
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("custom_application.target")
                .font(.system(size: 14, weight: .semibold))

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), spacing: 8)],
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(settings.customApplicationProfiles) { profile in
                    profileSelectionButton(
                        profile,
                        selected: configured.applicationProfileID == profile.id
                    ) {
                        settings.setApplicationProfileID(profile.id, for: button, trigger: trigger)
                    }
                }

                Button {
                    chooseCustomApplication(for: button, trigger: trigger)
                } label: {
                    Label("custom_application.add", systemImage: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .compatibilityButtonStyle(.standard)
            }

            if let profile = settings.customApplicationProfile(id: configured.applicationProfileID) {
                Divider()

                Text("custom_application.focus_strategy")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 8) {
                    ForEach(CustomApplicationFocusStrategy.allCases) { strategy in
                        Button {
                            var updated = profile
                            updated.focusStrategy = strategy
                            settings.updateCustomApplicationProfile(updated)
                            applicationShortcutCaptureProfileID = nil
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: profile.focusStrategy == strategy ? "checkmark.circle.fill" : "circle")
                                Text(strategy.displayName(using: localization))
                                    .lineLimit(1)
                            }
                            .font(.system(size: 13, weight: profile.focusStrategy == strategy ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(profile.focusStrategy == strategy ? Color.accentColor : Color.primary)
                        .background(
                            profile.focusStrategy == strategy
                                ? Color.accentColor.opacity(0.12)
                                : Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(
                                    profile.focusStrategy == strategy
                                        ? Color.accentColor.opacity(0.5)
                                        : Color.secondary.opacity(0.16)
                                )
                        }
                    }
                }

                if profile.focusStrategy == .keyboardShortcut {
                    inlineApplicationShortcutEditor(profile)
                }

                if profile.focusStrategy == .recordedAccessibility {
                    accessibilityLearningEditor(profile)
                }

                HStack {
                    Spacer()
                    Button("custom_application.test") {
                        _ = KeyboardInjector.send(
                            .openCustomApplication,
                            applicationProfile: profile
                        )
                    }
                    .compatibilityButtonStyle(.prominent)
                }
            } else {
                Text("custom_application.not_configured")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }

    private func profileSelectionButton(
        _ profile: CustomApplicationProfile,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: selected ? "checkmark.circle.fill" : "app")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(profile.displayName)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(
                selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(selected ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.16))
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func inlineApplicationShortcutEditor(_ profile: CustomApplicationProfile) -> some View {
        let contextID = "application-\(profile.id.uuidString)"
        VStack(alignment: .leading, spacing: 10) {
            Text("custom_application.shortcut.editor_instructions")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            if applicationShortcutCaptureProfileID == profile.id {
                HStack(spacing: 10) {
                    Label("shortcut.editor.recording_prompt", systemImage: "keyboard.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 10)

                    Button("common.action.cancel") {
                        applicationShortcutCaptureProfileID = nil
                    }
                    .compatibilityButtonStyle(.standard)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))

                ShortcutCaptureView(
                    onCapture: { shortcut in
                        guard var updated = settings.customApplicationProfile(id: profile.id) else { return }
                        updated.focusShortcut = shortcut
                        settings.updateCustomApplicationProfile(updated)
                        AppLogger.shared.write("SHORTCUT CAPTURE completed target=application_focus")
                        shortcutCaptureFeedback = ShortcutCaptureFeedback(
                            contextID: contextID,
                            result: .succeeded
                        )
                        applicationShortcutCaptureProfileID = nil
                    },
                    onFailure: { failure in
                        AppLogger.shared.write("SHORTCUT CAPTURE failed reason=\(failure)")
                        shortcutCaptureFeedback = ShortcutCaptureFeedback(
                            contextID: contextID,
                            result: .failed(failure)
                        )
                        applicationShortcutCaptureProfileID = nil
                        if failure == .accessibilityPermissionRequired {
                            _ = KeyboardInjector.requestAccessibilityAccess()
                        }
                    }
                )
                .frame(height: 1)
            } else {
                HStack(spacing: 10) {
                    Label {
                        Text(
                            profile.focusShortcut?.displayName(using: localization) ??
                                localization.text("shortcut.editor.not_recorded")
                        )
                    } icon: {
                        Image(systemName: profile.focusShortcut == nil ? "keyboard" : "keyboard.badge.checkmark")
                            .foregroundStyle(profile.focusShortcut == nil ? Color.secondary : Color.green)
                    }
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(profile.focusShortcut == nil ? Color.secondary : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                    .padding(.horizontal, 12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))

                    Button(profile.focusShortcut == nil ? "shortcut.action.record" : "shortcut.action.record_again") {
                        shortcutCaptureTarget = nil
                        shortcutCaptureFeedback = nil
                        applicationShortcutCaptureProfileID = profile.id
                    }
                    .compatibilityButtonStyle(.prominent)

                    Button("common.action.clear") {
                        var updated = profile
                        updated.focusShortcut = nil
                        settings.updateCustomApplicationProfile(updated)
                        shortcutCaptureFeedback = nil
                    }
                    .compatibilityButtonStyle(.standard)
                    .disabled(profile.focusShortcut == nil)
                }

                shortcutCaptureFeedbackView(contextID: contextID)
            }
        }
    }

    @ViewBuilder
    private func shortcutCaptureFeedbackView(contextID: String) -> some View {
        if shortcutCaptureFeedback?.contextID == contextID,
           let result = shortcutCaptureFeedback?.result {
            switch result {
            case .succeeded:
                Label("shortcut.editor.success", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
            case .failed(.accessibilityPermissionRequired):
                Label("shortcut.editor.permission_required", systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(.eventTapUnavailable):
                Label("shortcut.editor.capture_unavailable", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func accessibilityLearningEditor(_ profile: CustomApplicationProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("custom_application.accessibility.learn_help")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("custom_application.accessibility.learn") {
                    recordCustomApplicationInput(profileID: profile.id)
                }
                .compatibilityButtonStyle(.prominent)
                .disabled(customApplicationLearningStates[profile.id] == .recording)

                Text(
                    profile.accessibilityTarget == nil
                        ? localization.text("custom_application.accessibility.not_recorded")
                        : localization.text("custom_application.accessibility.recorded")
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(profile.accessibilityTarget == nil ? Color.orange : Color.green)
            }

            if let learningState = customApplicationLearningStates[profile.id] {
                Label(
                    localization.text(learningState.messageKey),
                    systemImage: learningState.systemImage
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(learningState.tint)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chooseCustomApplication(
        for button: RemoteButton,
        trigger: ButtonTrigger
    ) {
        let panel = NSOpenPanel()
        panel.title = localization.text("custom_application.picker.title")
        panel.prompt = localization.text("common.action.choose")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url),
              let bundleIdentifier = bundle.bundleIdentifier,
              !bundleIdentifier.isEmpty
        else { return }

        let existing = settings.customApplicationProfiles.first {
            $0.bundleIdentifier == bundleIdentifier
        }
        let profileID: UUID
        if let existing {
            var updated = existing
            updated.applicationPath = url.path
            settings.updateCustomApplicationProfile(updated)
            profileID = existing.id
        } else {
            let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            profileID = settings.addCustomApplicationProfile(
                CustomApplicationProfile(
                    displayName: displayName,
                    bundleIdentifier: bundleIdentifier,
                    applicationPath: url.path
                )
            )
        }
        settings.setApplicationProfileID(profileID, for: button, trigger: trigger)
    }

    private func recordCustomApplicationInput(profileID: UUID) {
        guard KeyboardInjector.isAccessibilityTrusted else {
            model.requestAccessibilityPermission()
            return
        }
        guard let profile = settings.customApplicationProfile(id: profileID) else { return }
        customApplicationLearningStates[profileID] = .recording
        let savedURL = URL(fileURLWithPath: profile.applicationPath)
        let applicationURL = Bundle(url: savedURL)?.bundleIdentifier == profile.bundleIdentifier
            ? savedURL
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: profile.bundleIdentifier)
        guard let applicationURL else {
            customApplicationLearningStates[profileID] = .applicationMissing
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration) { _, error in
            guard error == nil else {
                DispatchQueue.main.async {
                    customApplicationLearningStates[profileID] = .openFailed
                }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let target = KeyboardInjector.captureFocusedAccessibilityTarget(
                    bundleIdentifier: profile.bundleIdentifier
                )
                if let target, var updated = settings.customApplicationProfile(id: profileID) {
                    updated.accessibilityTarget = target
                    updated.focusStrategy = .recordedAccessibility
                    settings.updateCustomApplicationProfile(updated)
                }
                customApplicationLearningStates[profileID] = target == nil ? .failed : .succeeded
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func mappingActionSummary(for button: RemoteButton, trigger: ButtonTrigger) -> String {
        let configured = settings.configuredAction(for: button, trigger: trigger)
        guard configured.action != .disabled else {
            return localization.text("button_mapping.action.not_set")
        }
        if configured.action == .customShortcut, let shortcut = configured.shortcut {
            return shortcut.displayName(using: localization)
        }
        if configured.action == .openCustomApplication {
            return settings.customApplicationProfile(id: configured.applicationProfileID)?.displayName
                ?? localization.text("custom_application.not_configured")
        }
        switch configured.action {
        case .arrowUp: return "↑"
        case .arrowDown: return "↓"
        case .arrowLeft: return "←"
        case .arrowRight: return "→"
        case .deleteBackward: return "⌫"
        case .volumeUp: return "+"
        case .volumeDown: return "−"
        case .volumeMute: return "Mute"
        default: break
        }
        return configured.action.displayName(using: localization)
    }

    private var permissionsPage: some View {
        settingsPage {
            PageHeader(title: localization.text("permissions.page.title"))
        } content: {
            CompatibilityGlassContainer(spacing: 14) {
                GlassPanel {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("permissions.required.title")
                            .font(.headline)
                            .padding(.bottom, 8)

                        permissionRow(
                            index: 1,
                            symbol: "antenna.radiowaves.left.and.right",
                            title: localization.text("permission.bluetooth.title"),
                            detail: localization.text("permission.bluetooth.description"),
                            state: bluetoothPermissionState,
                            actionTitle: localization.text("permission.bluetooth.open_settings")
                        ) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                                NSWorkspace.shared.open(url)
                            }
                        }

                        Divider().padding(.leading, 62)

                        permissionRow(
                            index: 2,
                            symbol: "keyboard",
                            title: localization.text("permission.input_monitoring.title"),
                            detail: localization.text("permission.input_monitoring.description"),
                            state: inputMonitoringGranted ? .granted : .pending,
                            actionTitle: localization.text("permission.action.request")
                        ) {
                            model.requestInputMonitoringPermission()
                        }

                        Divider().padding(.leading, 62)

                        permissionRow(
                            index: 3,
                            symbol: "accessibility",
                            title: localization.text("permission.accessibility.title"),
                            detail: localization.text("permission.accessibility.description"),
                            state: accessibilityGranted ? .granted : .pending,
                            actionTitle: localization.text("permission.action.request")
                        ) {
                            model.requestAccessibilityPermission()
                        }
                    }
                }

                GlassPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("diagnostics.title")
                            .font(.headline)
                        HStack(spacing: 12) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 34, height: 34)
                                .compatibilityTintedGlass(
                                    tint: Color.accentColor.opacity(0.14),
                                    in: Circle()
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("diagnostics.logs.title")
                                Text("diagnostics.logs.privacy")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("diagnostics.logs.show_in_finder") { model.openLogFolder() }
                                .compatibilityButtonStyle(.standard)
                        }
                    }
                }
            }
        }
    }

    private var statisticsPage: some View {
        settingsPage {
            HStack(spacing: 14) {
                PageHeader(title: localization.text("statistics.page.title"))
                Spacer(minLength: 20)
                HStack(spacing: 8) {
                    ForEach(UsageStatisticsPeriod.allCases) { period in
                        Button {
                            selectedUsagePeriod = period
                        } label: {
                            Text(localization.text(usagePeriodLocalizationKey(period)))
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 92, height: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(
                            selectedUsagePeriod == period ? Color.white : Color.primary
                        )
                        .background(
                            selectedUsagePeriod == period
                                ? Color.accentColor
                                : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(
                                    selectedUsagePeriod == period
                                        ? Color.accentColor
                                        : Color(nsColor: .separatorColor).opacity(0.65),
                                    lineWidth: 1
                                )
                        }
                        .accessibilityAddTraits(
                            selectedUsagePeriod == period ? .isSelected : []
                        )
                    }
                }
                StatusPill(
                    text: localization.text("about.privacy.local_only"),
                    tint: .green
                )
            }
        } content: {
            CompatibilityGlassContainer(spacing: 14) {
                VStack(spacing: 14) {
                    statisticsProfileSummary
                    statisticsPeriodContent
                    voiceSessionRankingCard
                }
            }
        }
    }

    private var voiceSessionRankingCard: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "trophy.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                        .frame(width: 32, height: 32)
                        .compatibilityTintedGlass(tint: Color.orange.opacity(0.14), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("statistics.voice_ranking.title")
                            .font(.headline)
                        Text("statistics.voice_ranking.description")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if settings.voiceSessionRanking.isEmpty {
                    Text("statistics.voice_ranking.empty")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.voiceSessionRanking.enumerated()), id: \.element.id) {
                            index, record in
                            HStack(spacing: 12) {
                                Text("#\(index + 1)")
                                    .font(.system(.body, design: .rounded).weight(.semibold))
                                    .foregroundStyle(index < 3 ? Color.orange : Color.secondary)
                                    .monospacedDigit()
                                    .frame(width: 36, alignment: .leading)

                                Text(chartDurationText(
                                    seconds: UsageStatisticsPresentation.wholeSeconds(
                                        record.duration
                                    )
                                ))
                                .font(.system(.body, design: .rounded).weight(.semibold))
                                .monospacedDigit()

                                if let applicationName = record.applicationName,
                                   !applicationName.isEmpty {
                                    Text(applicationName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 12)

                                Text(voiceSessionDateText(record.endedAt))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 9)

                            if index < settings.voiceSessionRanking.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private var statisticsProfileSummary: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    UsageStatisticCard(
                        systemImage: "keyboard",
                        title: localization.text("statistics.metric.button_count"),
                        value: buttonPressCountText(for: .total),
                        tint: .blue
                    )
                    UsageStatisticCard(
                        systemImage: "waveform",
                        title: localization.text("statistics.metric.voice_duration"),
                        value: voiceDurationText(for: .total),
                        tint: .orange
                    )
                    UsageStatisticCard(
                        systemImage: "calendar",
                        title: localization.text("statistics.metric.week_button_count"),
                        value: localizedNumber(settings.usageStatistics(for: .thisWeek).buttonPressCount),
                        tint: .green
                    )
                }
                Text("statistics.calendar.title")
                    .font(.headline)
                ProfileActivityHeatmap(days: settings.dailyUsageStatistics(days: 180))
            }
        }
    }

    @ViewBuilder
    private var statisticsPeriodContent: some View {
        switch selectedUsagePeriod {
        case .today:
            HStack(alignment: .top, spacing: 14) {
                UsageBarChart(
                    title: localization.text("statistics.metric.button_count"),
                    subtitle: localization.text("statistics.chart.last_seven_days"),
                    systemImage: "button.programmable",
                    points: dailyUsageChartPoints,
                    metric: .buttonPressCount,
                    tint: .blue
                )
                UsageBarChart(
                    title: localization.text("statistics.metric.voice_duration"),
                    subtitle: localization.text("statistics.chart.last_seven_days"),
                    systemImage: "waveform",
                    points: dailyUsageChartPoints,
                    metric: .voiceDuration,
                    tint: .orange
                )
            }

        case .thisWeek:
            HStack(alignment: .top, spacing: 14) {
                UsageBarChart(
                    title: localization.text("statistics.metric.button_count"),
                    subtitle: localization.text("statistics.chart.weekly_history"),
                    systemImage: "button.programmable",
                    points: weeklyUsageChartPoints,
                    metric: .buttonPressCount,
                    tint: .blue
                )
                UsageBarChart(
                    title: localization.text("statistics.metric.voice_duration"),
                    subtitle: localization.text("statistics.chart.weekly_history"),
                    systemImage: "waveform",
                    points: weeklyUsageChartPoints,
                    metric: .voiceDuration,
                    tint: .orange
                )
            }

        case .total:
            GlassPanel {
                HStack(spacing: 14) {
                    UsageStatisticCard(
                        systemImage: "button.programmable",
                        title: localization.text("statistics.metric.button_count"),
                        value: buttonPressCountText(for: .total),
                        tint: .blue
                    )
                    UsageStatisticCard(
                        systemImage: "waveform",
                        title: localization.text("statistics.metric.voice_duration"),
                        value: voiceDurationText(for: .total),
                        tint: .orange
                    )
                }
            }
            .frame(minHeight: 330, alignment: .top)
        }
    }

    private var aboutPage: some View {
        settingsPage {
            PageHeader(title: localization.text("menu.about"))
        } content: {
            CompatibilityGlassContainer(spacing: 14) {
                VStack(spacing: 14) {
                    HStack(spacing: 18) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 72, height: 72)
                            .shadow(color: .black.opacity(0.14), radius: 10, y: 5)

                        VStack(alignment: .leading, spacing: 5) {
                            Text("app.name")
                                .font(.system(size: 28, weight: .semibold))
                            Text("about.page.hero_description")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 20)

                        Link(destination: localization.localizedWebsiteURL) {
                            Label("about.support.website", systemImage: "globe")
                                .frame(minWidth: 104)
                        }
                        .compatibilityButtonStyle(.prominent)

                        Link(destination: AppLinks.githubRepository) {
                            Label("about.support.github", systemImage: "link")
                                .frame(minWidth: 104)
                        }
                        .compatibilityButtonStyle(.standard)
                    }
                    .padding(.horizontal, 6)

                    GlassPanel {
                        VStack(spacing: 16) {
                            HStack(alignment: .top, spacing: 24) {
                                VStack(alignment: .leading, spacing: 14) {
                                    Text("about.version.title")
                                        .font(.headline)

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("about.version.current")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                        Text(currentVersionWithBuild)
                                            .font(.system(size: 28, weight: .semibold))
                                            .monospacedDigit()
                                            .contentShape(Rectangle())
                                    }

                                    if case let .available(update) = updateInformation.state {
                                        HStack(spacing: 8) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text("about.version.latest")
                                                    .font(.subheadline)
                                                    .foregroundStyle(.secondary)
                                                Text(update.displayVersion)
                                                    .font(.system(size: 28, weight: .semibold))
                                                    .monospacedDigit()
                                            }
                                            StatusPill(
                                                text: localization.text("about.version.available"),
                                                tint: .green
                                            )
                                        }

                                        HStack(spacing: 10) {
                                            Button(action: checkForUpdates) {
                                                Text(String(
                                                    format: localization.text("about.version.update_to"),
                                                    locale: localization.locale,
                                                    arguments: [update.displayVersion]
                                                ))
                                                .frame(maxWidth: .infinity)
                                            }
                                            .compatibilityButtonStyle(.prominent)

                                            Button(
                                                "about.version.recheck",
                                                action: refreshUpdateInformation
                                            )
                                            .compatibilityButtonStyle(.standard)
                                        }
                                    } else {
                                        HStack(spacing: 10) {
                                            Button(action: checkForUpdates) {
                                                Label(
                                                    "menu.check_for_updates",
                                                    systemImage: "arrow.triangle.2.circlepath"
                                                )
                                                .frame(maxWidth: .infinity)
                                            }
                                            .compatibilityButtonStyle(.prominent)

                                            Button(
                                                "about.version.recheck",
                                                action: refreshUpdateInformation
                                            )
                                            .compatibilityButtonStyle(.standard)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Divider()

                                VStack(alignment: .leading, spacing: 12) {
                                    updateInformationContent
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            Divider()

                            HStack(spacing: 20) {
                                Button {
                                    isReleaseHistoryPresented = true
                                } label: {
                                    Label("about.version.history", systemImage: "clock.arrow.circlepath")
                                }
                                .compatibilityButtonStyle(.standard)

                                Spacer()

                            }
                        }
                    }

                    GlassPanel {
                        VStack(spacing: 0) {
                            HStack(spacing: 14) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("about.configuration.export")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.configuration.export_description")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("about.configuration.export", action: exportConfiguration)
                                    .compatibilityButtonStyle(.standard)
                                    .frame(width: 92)
                            }
                            .padding(.vertical, 10)

                            Divider()

                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.forward")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("about.preferences.launch_at_login")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.preferences.launch_at_login_help")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if loginItemService.requiresApproval {
                                        Text("about.preferences.launch_at_login_requires_approval")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                            .fixedSize(horizontal: false, vertical: true)
                                    } else if loginItemService.didFailToUpdate {
                                        Text("about.preferences.launch_at_login_update_failed")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                Spacer(minLength: 16)
                                VStack(alignment: .trailing, spacing: 8) {
                                    Toggle("", isOn: Binding(
                                        get: { loginItemService.isEnabled },
                                        set: { loginItemService.setEnabled($0) }
                                    ))
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                                    if loginItemService.requiresApproval {
                                        Button(
                                            "about.preferences.launch_at_login_open_system_settings",
                                            action: loginItemService.openLoginItemsSettings
                                        )
                                        .compatibilityButtonStyle(.standard)
                                    }
                                }
                            }
                            .padding(.vertical, 10)

                            Divider()

                            HStack(spacing: 14) {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("about.configuration.import")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.configuration.import_description")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("about.configuration.import", action: importConfiguration)
                                    .compatibilityButtonStyle(.standard)
                                    .frame(width: 92)
                            }
                            .padding(.vertical, 10)

                            if let configurationStatus {
                                Divider()
                                Label(
                                    configurationStatus.message.text(using: localization),
                                    systemImage: configurationStatus.systemImage
                                )
                                .font(.caption)
                                .foregroundStyle(configurationStatus.tint)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                            }

                            Divider()

                            HStack(spacing: 14) {
                                Image(systemName: "dock.rectangle")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("about.preferences.show_dock_icon")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.preferences.show_dock_icon_help")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { settings.showDockIcon },
                                    set: { setDockIconVisible($0) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                            }
                            .padding(.vertical, 10)

                            Divider()

                            HStack(spacing: 14) {
                                Image(systemName: "macwindow")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("about.preferences.open_main_window_at_launch")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.preferences.open_main_window_help")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Toggle("", isOn: $settings.openMainWindowAtLaunch)
                                    .labelsHidden()
                                    .toggleStyle(.switch)
                            }
                            .padding(.vertical, 10)

                            Divider()

                            HStack(spacing: 14) {
                                Image(systemName: "globe")
                                    .font(.title3)
                                    .foregroundStyle(.green)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("about.preferences.language")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.preferences.language_description")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 20)
                                Picker("about.preferences.language", selection: Binding(
                                    get: { localization.language },
                                    set: { localization.select($0) }
                                )) {
                                    ForEach(AppLanguage.allCases) { language in
                                        Text(languageTitle(language)).tag(language)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 400)
                            }
                            .padding(.vertical, 10)

                            Divider()

                            HStack(spacing: 14) {
                                Image(systemName: "arrow.counterclockwise.circle")
                                    .font(.title3)
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("about.preferences.restart_onboarding")
                                        .font(.subheadline.weight(.semibold))
                                    Text("about.preferences.restart_onboarding_help")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 20)
                                Button("about.preferences.restart_onboarding_action") {
                                    settings.restartOnboarding()
                                }
                                .compatibilityButtonStyle(.standard)
                            }
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
        }
        .onAppear(perform: refreshUpdateInformation)
    }

    @ViewBuilder
    private var updateInformationContent: some View {
        switch updateInformation.state {
        case .idle:
            Text("about.version.information_title")
                .font(.headline)
            Text("about.version.information_idle")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .checking:
            Text("about.version.information_title")
                .font(.headline)
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("about.version.checking")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .upToDate:
            Label("about.version.up_to_date", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)
            Text("about.version.up_to_date_description")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .unavailable:
            Label("about.version.information_unavailable", systemImage: "wifi.exclamationmark")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("about.version.information_unavailable_description")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case let .available(update):
            Text(String(
                format: localization.text("about.version.release_notes_title"),
                locale: localization.locale,
                arguments: [update.displayVersion]
            ))
            .font(.headline)

            if update.releaseNotes.isEmpty {
                Text("about.version.release_notes_unavailable")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(update.releaseNotes.enumerated()), id: \.offset) { index, note in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 24)
                            .background(Color.accentColor.opacity(0.13), in: Circle())
                        Text(note)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var currentVersion: String {
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? localization.text("common.value.unknown")
    }

    private var currentVersionWithBuild: String {
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !build.isEmpty else {
            return currentVersion
        }
        return String(
            format: localization.text("about.version.current_with_build"),
            locale: localization.locale,
            arguments: [currentVersion, build]
        )
    }

    private func languageTitle(_ language: AppLanguage) -> String {
        language == .system ? localization.text("language.system") : language.nativeDisplayName
    }

    private func buttonPressCountText(for period: UsageStatisticsPeriod) -> String {
        localizedNumber(settings.usageStatistics(for: period).buttonPressCount)
    }

    private func voiceDurationText(for period: UsageStatisticsPeriod) -> String {
        let statistics = settings.usageStatistics(for: period)
        let totalSeconds = max(
            0,
            Int(min(statistics.voiceDuration.rounded(), Double(Int.max)))
        )
        let hours = totalSeconds / 3_600
        let minutes = totalSeconds % 3_600 / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(
                format: localization.text("usage.duration.hours_minutes"),
                locale: localization.locale,
                arguments: [localizedNumber(UInt64(hours)), localizedNumber(UInt64(minutes))]
            )
        }
        if minutes > 0 {
            return String(
                format: localization.text("usage.duration.minutes_seconds"),
                locale: localization.locale,
                arguments: [localizedNumber(UInt64(minutes)), localizedNumber(UInt64(seconds))]
            )
        }
        return String(
            format: localization.text("usage.duration.seconds"),
            locale: localization.locale,
            arguments: [localizedNumber(UInt64(seconds))]
        )
    }

    private var dailyUsageChartPoints: [UsageChartPoint] {
        usageChartPoints(
            from: settings.dailyUsageStatistics(days: 7),
            dateFormatTemplate: "EEE"
        )
    }

    private var weeklyUsageChartPoints: [UsageChartPoint] {
        let series = settings.weeklyUsageStatisticsSeries(recentWeeks: 7)
        let hasEarlierStatistics = series.earlierStatistics.buttonPressCount > 0 ||
            series.earlierStatistics.voiceDuration > 0
        let statistics = (hasEarlierStatistics ? [series.earlierStatistics] : []) +
            series.weeklyBuckets.map(\.statistics)
        let visibleVoiceDuration = statistics.reduce(0) { result, statistics in
            result + max(0, statistics.voiceDuration)
        }
        let displayedVoiceSeconds = UsageStatisticsPresentation.apportionedWholeSeconds(
            statistics.map(\.voiceDuration),
            totalDuration: visibleVoiceDuration
        )
        let formatter = DateFormatter()
        formatter.locale = localization.locale
        formatter.setLocalizedDateFormatFromTemplate("Md")
        let dates = (hasEarlierStatistics ? [Date.distantPast] : []) +
            series.weeklyBuckets.map(\.startDate)
        let labels = (hasEarlierStatistics
            ? [localization.text("statistics.chart.earlier")]
            : []) + series.weeklyBuckets.map { formatter.string(from: $0.startDate) }
        return statistics.indices.map { index in
            usageChartPoint(
                date: dates[index],
                label: labels[index],
                statistics: statistics[index],
                displayedVoiceSeconds: displayedVoiceSeconds[index]
            )
        }
    }

    private func usageChartPoint(
        date: Date,
        label: String,
        statistics: UsageStatistics,
        displayedVoiceSeconds: Int? = nil
    ) -> UsageChartPoint {
        UsageChartPoint(
            date: date,
            label: label,
            buttonPressCount: Double(statistics.buttonPressCount),
            buttonPressCountLabel: localizedNumber(statistics.buttonPressCount),
            voiceDuration: max(0, statistics.voiceDuration),
            voiceDurationLabel: chartDurationText(
                seconds: displayedVoiceSeconds ?? UsageStatisticsPresentation.wholeSeconds(
                    statistics.voiceDuration
                )
            )
        )
    }

    private func usageChartPoints(
        from buckets: [UsageStatisticsBucket],
        dateFormatTemplate: String
    ) -> [UsageChartPoint] {
        let formatter = DateFormatter()
        formatter.locale = localization.locale
        formatter.setLocalizedDateFormatFromTemplate(dateFormatTemplate)
        return buckets.map { bucket in
            usageChartPoint(
                date: bucket.startDate,
                label: formatter.string(from: bucket.startDate),
                statistics: bucket.statistics
            )
        }
    }

    private func chartDurationText(seconds totalSeconds: Int) -> String {
        let hours = totalSeconds / 3_600
        let minutes = totalSeconds % 3_600 / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(
                format: "%d:%02d:%02d",
                locale: localization.locale,
                hours,
                minutes,
                seconds
            )
        }
        return String(
            format: "%d:%02d",
            locale: localization.locale,
            minutes,
            seconds
        )
    }

    private func voiceSessionDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = localization.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private func usagePeriodLocalizationKey(_ period: UsageStatisticsPeriod) -> String {
        switch period {
        case .today: return "statistics.period.today"
        case .thisWeek: return "statistics.period.this_week"
        case .total: return "statistics.period.total"
        }
    }

    private func localizedNumber(_ value: UInt64) -> String {
        let formatter = NumberFormatter()
        formatter.locale = localization.locale
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private func exportConfiguration() {
        configurationStatus = nil
        guard let url = ConfigurationFilePanel.exportURL(
            title: localization.text("configuration.export.panel_title"),
            prompt: localization.text("configuration.export.prompt")
        ) else { return }
        do {
            let data = try settings.exportedConfigurationData()
            try data.write(to: url, options: .atomic)
            configurationStatus = ConfigurationStatus(
                message: LocalizedMessage("configuration.export.success"),
                tint: .green,
                systemImage: "checkmark.circle.fill"
            )
        } catch {
            configurationStatus = ConfigurationStatus(
                message: LocalizedMessage("configuration.export.write_failed"),
                tint: .red,
                systemImage: "exclamationmark.triangle.fill"
            )
        }
    }

    private func importConfiguration() {
        configurationStatus = nil
        guard let url = ConfigurationFilePanel.importURL(
            title: localization.text("configuration.import.panel_title"),
            prompt: localization.text("configuration.import.prompt")
        ) else { return }
        do {
            try settings.importConfiguration(from: Data(contentsOf: url))
            localization.select(settings.applicationLanguage)
            setDockIconVisible(settings.showDockIcon)
            model.applyAudioSettings(reason: "configuration_import")
            model.applyHIDSettings()
            configurationStatus = ConfigurationStatus(
                message: LocalizedMessage("configuration.import.success"),
                tint: .green,
                systemImage: "checkmark.circle.fill"
            )
        } catch AppConfigurationError.unsupportedVersion {
            configurationStatus = ConfigurationStatus(
                message: LocalizedMessage("configuration.import.unsupported_version"),
                tint: .red,
                systemImage: "exclamationmark.triangle.fill"
            )
        } catch {
            configurationStatus = ConfigurationStatus(
                message: LocalizedMessage("configuration.import.invalid_file"),
                tint: .red,
                systemImage: "exclamationmark.triangle.fill"
            )
        }
    }

    private func permissionRow(
        index: Int,
        symbol: String,
        title: String,
        detail: String,
        state: PermissionVisualState,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 14) {
            Text("\(index)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())

            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 42, height: 42)
                .compatibilityTintedGlass(
                    tint: Color.accentColor.opacity(0.14),
                    in: Circle()
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 16)
            StatusPill(text: state.title(using: localization), tint: state.tint)
            Button(actionTitle, action: action)
                .compatibilityButtonStyle(.standard)
                .frame(width: 112)
        }
        .padding(.vertical, 12)
    }

    private var connectionBadge: String {
        localization.text(model.isConnected ? "common.status.connected" : "common.status.connecting")
    }

    private var connectionTint: Color {
        model.isConnected ? .green : .orange
    }

    private var voiceTriggerBadge: String {
        localization.text(model.isVoiceTriggerEnabled ? "common.status.enabled" : "common.status.preparing")
    }

    private var bluetoothPermissionState: PermissionVisualState {
        bluetoothAuthorization == .allowedAlways ? .granted : .pending
    }

    private func refreshPermissionStates() {
        bluetoothAuthorization = CBManager.authorization
        inputMonitoringGranted = HIDRemoteMonitor.isInputMonitoringGranted
        accessibilityGranted = KeyboardInjector.isAccessibilityTrusted
    }

    private func setCustomMappingEnabled(_ enabled: Bool) {
        refreshPermissionStates()
        settings.customMappingEnabled = enabled
        guard MappingPermissionPolicy.requiresPrompt(
            enabled: enabled,
            inputMonitoringGranted: inputMonitoringGranted,
            accessibilityGranted: accessibilityGranted
        ) else {
            isWaitingForMappingPermissions = false
            model.applyHIDSettings()
            return
        }
        isMappingPermissionAlertPresented = true
    }

    private func resumeCustomMappingIfPermissionsGranted() {
        guard
            isWaitingForMappingPermissions,
            inputMonitoringGranted,
            accessibilityGranted
        else { return }
        isWaitingForMappingPermissions = false
        model.applyHIDSettings()
    }
}

enum UsageStatisticsPresentation {
    static func wholeSeconds(_ duration: TimeInterval) -> Int {
        guard !duration.isNaN, duration > 0 else { return 0 }
        guard duration.isFinite else { return .max }
        let roundedDuration = duration.rounded()
        guard roundedDuration < Double(Int.max) else { return .max }
        return Int(roundedDuration)
    }

    static func apportionedWholeSeconds(
        _ durations: [TimeInterval],
        totalDuration: TimeInterval
    ) -> [Int] {
        guard !durations.isEmpty else { return [] }
        let sanitizedDurations = durations.map { duration in
            duration.isFinite ? max(0, duration) : 0
        }
        var result = sanitizedDurations.map(flooredWholeSeconds)
        let targetTotal = wholeSeconds(totalDuration)
        let currentTotal = result.reduce(0) { partialResult, value in
            let (sum, overflow) = partialResult.addingReportingOverflow(value)
            return overflow ? .max : sum
        }
        let secondsToDistribute = min(
            result.count,
            max(0, targetTotal - currentTotal)
        )
        let indicesByRemainder = sanitizedDurations.indices.sorted { lhs, rhs in
            let lhsRemainder = sanitizedDurations[lhs] - sanitizedDurations[lhs].rounded(.down)
            let rhsRemainder = sanitizedDurations[rhs] - sanitizedDurations[rhs].rounded(.down)
            if lhsRemainder == rhsRemainder { return lhs < rhs }
            return lhsRemainder > rhsRemainder
        }
        for index in indicesByRemainder.prefix(secondsToDistribute) {
            result[index] += 1
        }
        return result
    }

    private static func flooredWholeSeconds(_ duration: TimeInterval) -> Int {
        guard duration > 0 else { return 0 }
        let roundedDuration = duration.rounded(.down)
        guard roundedDuration < Double(Int.max) else { return .max }
        return Int(roundedDuration)
    }
}

private struct ReleaseHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var localization: LocalizationStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(localization.text("about.version.history"))
                    .font(.title2.weight(.semibold))
                Spacer()
                Button(localization.text("common.action.close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)

            Divider()

            ScrollView(.vertical, showsIndicators: false) {
                if let sections = releaseHistorySections {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(section.title)
                                    .font(.title3.weight(.semibold).monospacedDigit())

                                ForEach(Array(section.entries.enumerated()), id: \.offset) { _, entry in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text("•")
                                        Text(entry)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .textSelection(.enabled)
                    .padding(24)
                } else {
                    Text(localization.text("about.version.history_load_failed"))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(24)
                }
            }
        }
        .frame(width: 640, height: 520)
    }

    private var releaseHistorySections: [ReleaseHistorySection]? {
        guard let url = localization.localizedURL(
            forResource: "ReleaseHistory",
            withExtension: "md"
        ),
        let markdown = try? String(contentsOf: url, encoding: .utf8)
        else {
            return nil
        }

        var sections: [ReleaseHistorySection] = []
        var title: String?
        var entries: [String] = []

        func appendSection() {
            guard let title, !entries.isEmpty else { return }
            sections.append(ReleaseHistorySection(title: title, entries: entries))
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                appendSection()
                title = String(line.dropFirst(3))
                entries = []
            } else if line.hasPrefix("- "), title != nil {
                entries.append(String(line.dropFirst(2)))
            }
        }
        appendSection()

        return sections.isEmpty ? nil : sections
    }
}

private struct ReleaseHistorySection: Identifiable {
    let title: String
    let entries: [String]

    var id: String { title }
}

private final class WindowDragNSView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

private struct ShortcutCaptureView: NSViewRepresentable {
    let onCapture: (CustomKeyboardShortcut) -> Void
    let onFailure: (ShortcutCaptureStartFailure) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, onFailure: onFailure)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.startMonitoring()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onCapture = onCapture
        context.coordinator.onFailure = onFailure
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }

    final class Coordinator {
        var onCapture: (CustomKeyboardShortcut) -> Void
        var onFailure: (ShortcutCaptureStartFailure) -> Void
        private var monitor: ShortcutCaptureMonitor?

        init(
            onCapture: @escaping (CustomKeyboardShortcut) -> Void,
            onFailure: @escaping (ShortcutCaptureStartFailure) -> Void
        ) {
            self.onCapture = onCapture
            self.onFailure = onFailure
        }

        func startMonitoring() {
            guard monitor == nil else { return }
            let capture = onCapture
            let monitor = ShortcutCaptureMonitor(onCapture: capture)
            self.monitor = monitor
            if case let .failure(failure) = monitor.start() {
                self.monitor = nil
                DispatchQueue.main.async { [weak self] in
                    self?.onFailure(failure)
                }
            }
        }

        func stopMonitoring() {
            monitor?.stop()
            monitor = nil
        }

        deinit {
            stopMonitoring()
        }
    }
}

private enum CompatibilityButtonStyle {
    case standard
    case prominent
}

private struct CompatibilityGlassContainer<Content: View>: View {
    let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private struct CompatibilityButtonStyleModifier: ViewModifier {
    let style: CompatibilityButtonStyle

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            switch style {
            case .standard:
                content.buttonStyle(.glass)
            case .prominent:
                content.buttonStyle(.glassProminent)
            }
        } else {
            switch style {
            case .standard:
                content.buttonStyle(.bordered)
            case .prominent:
                content.buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct CompatibilityScrollEdgeEffectModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

private struct CompatibilityFocusEffectDisabledModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

private struct CompatibilityRoundedButtonBorderShapeModifier: ViewModifier {
    let radius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.buttonBorderShape(.roundedRectangle(radius: radius))
        } else {
            content
        }
    }
}

private struct CompatibilityTintedGlassModifier<GlassShape: Shape>: ViewModifier {
    let tint: Color
    let shape: GlassShape
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if interactive {
                content.glassEffect(.clear.tint(tint).interactive(), in: shape)
            } else {
                content.glassEffect(.clear.tint(tint), in: shape)
            }
        } else {
            content
                .background(tint, in: shape)
                .overlay(
                    shape.stroke(
                        Color(nsColor: .separatorColor).opacity(0.45),
                        lineWidth: 1
                    )
                )
        }
    }
}

private extension View {
    func compatibilityButtonStyle(_ style: CompatibilityButtonStyle) -> some View {
        modifier(CompatibilityButtonStyleModifier(style: style))
    }

    func compatibilityScrollEdgeEffect() -> some View {
        modifier(CompatibilityScrollEdgeEffectModifier())
    }

    func compatibilityFocusEffectDisabled() -> some View {
        modifier(CompatibilityFocusEffectDisabledModifier())
    }

    func compatibilityRoundedButtonBorderShape(radius: CGFloat) -> some View {
        modifier(CompatibilityRoundedButtonBorderShapeModifier(radius: radius))
    }

    func compatibilityTintedGlass<GlassShape: Shape>(
        tint: Color,
        in shape: GlassShape,
        interactive: Bool = false
    ) -> some View {
        modifier(
            CompatibilityTintedGlassModifier(
                tint: tint,
                shape: shape,
                interactive: interactive
            )
        )
    }
}

private struct PageHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 25, weight: .semibold))
    }
}

private struct GlassPanel<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .padding(16)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .padding(16)
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape.stroke(
                        Color(nsColor: .separatorColor).opacity(0.45),
                        lineWidth: 1
                    )
                )
        }
    }
}

private struct UsageStatisticCard: View {
    let systemImage: String
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .compatibilityTintedGlass(tint: tint.opacity(0.14), in: Circle())

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Spacer(minLength: 8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .compatibilityTintedGlass(
            tint: tint.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }
}

private struct ProfileActivityHeatmap: View {
    let days: [UsageStatisticsBucket]

    private var maximum: UInt64 {
        max(1, days.map { $0.statistics.buttonPressCount }.max() ?? 1)
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 30), spacing: 3) {
            ForEach(days) { day in
                let ratio = Double(day.statistics.buttonPressCount) / Double(maximum)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor.opacity(day.statistics.buttonPressCount == 0 ? 0.08 : 0.2 + 0.75 * ratio))
                    .frame(height: 9)
                    .help("\(day.statistics.buttonPressCount)")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recent activity")
    }
}

private struct UsageChartPoint: Identifiable {
    let date: Date
    let label: String
    let buttonPressCount: Double
    let buttonPressCountLabel: String
    let voiceDuration: Double
    let voiceDurationLabel: String

    var id: Date { date }
}

private enum UsageChartMetric {
    case buttonPressCount
    case voiceDuration

    func value(for point: UsageChartPoint) -> Double {
        switch self {
        case .buttonPressCount: return point.buttonPressCount
        case .voiceDuration: return point.voiceDuration
        }
    }

    func label(for point: UsageChartPoint) -> String {
        switch self {
        case .buttonPressCount: return point.buttonPressCountLabel
        case .voiceDuration: return point.voiceDurationLabel
        }
    }
}

private struct UsageBarChart: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let points: [UsageChartPoint]
    let metric: UsageChartMetric
    let tint: Color

    private var maximumValue: Double {
        max(1, points.map { metric.value(for: $0) }.max() ?? 0) * 1.25
    }

    var body: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: systemImage)
                        .font(.headline)
                        .foregroundStyle(tint)
                        .frame(width: 32, height: 32)
                        .compatibilityTintedGlass(tint: tint.opacity(0.14), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.headline)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Chart(points) { point in
                    BarMark(
                        x: .value(subtitle, point.label),
                        y: .value(title, metric.value(for: point))
                    )
                    .foregroundStyle(tint.gradient)
                    .cornerRadius(5)
                    .annotation(position: .top, spacing: 4) {
                        Text(metric.label(for: point))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .chartYScale(domain: 0...maximumValue)
                .chartYAxis(.hidden)
                .frame(height: 250)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }
}

@MainActor
private enum ConfigurationFilePanel {
    static func exportURL(title: String, prompt: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.prompt = prompt
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Remote-Mic-Settings.json"
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func importURL(title: String, prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

private struct StatusPill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .compatibilityTintedGlass(tint: tint.opacity(0.14), in: Capsule())
    }
}

private struct DeviceStatusStep: View {
    let symbol: String
    let title: String
    let detail: String
    let badge: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .compatibilityTintedGlass(tint: tint.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 4)
                    StatusPill(text: badge, tint: tint)
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private enum RC003ImageResource {
    static let image: NSImage? = {
        guard let url = Bundle.main.url(
            forResource: "RC003-remote-photo",
            withExtension: "png"
        ) else { return nil }
        return NSImage(contentsOf: url)
    }()
}

private enum SiriRemoteImageResource {
    static let image: NSImage? = {
        guard let url = Bundle.main.url(
            forResource: "SiriRemote-photo",
            withExtension: "png"
        ) else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()
}

private struct SiriRemotePhoto: View {
    var body: some View {
        Group {
            if let photo = SiriRemoteImageResource.image {
                Image(nsImage: photo)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(RemoteMappingLayout.siriRemoteScale)
                    .clipped()
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "appletvremote.gen4.fill")
                            .font(.system(size: 54))
                            .foregroundStyle(.secondary)
                    }
            }
        }
    }
}

private struct RC003Photo: View {
    var body: some View {
        Group {
            if let photo = RC003ImageResource.image {
                Image(nsImage: photo)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.quaternary)
                    .overlay {
                        Text("remote.photo.missing")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
            }
        }
    }
}
