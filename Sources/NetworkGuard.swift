import AppKit
import ServiceManagement

private enum LocalMode {
    case protected
    case developer(minutes: Int)
    case attention
}

private enum FallbackMode: String {
    case inactive
    case active
    case stale
}

private struct NetworkState {
    let primaryKind: String
    let primaryName: String
    let wifiActive: Bool
    let iphoneActive: Bool
    let fallbackMode: FallbackMode
    let fallbackMinutes: Int
}

private struct CommandResult {
    let status: Int32
    let output: String
}

@main
final class NetworkGuardApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let localStatusItem = NSMenuItem(title: "Checking protection…", action: nil, keyEquivalent: "")
    private let warpStatusItem = NSMenuItem(title: "Checking WARP…", action: nil, keyEquivalent: "")
    private let networkStatusItem = NSMenuItem(title: "Checking connection…", action: nil, keyEquivalent: "")
    private let timerStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let fallbackStatusItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: nil, keyEquivalent: "")
    private lazy var useIphoneItem = item(title: "Use iPhone for 60 Minutes", action: #selector(useIphoneForOneHour), key: "i")
    private lazy var restoreWifiItem = item(title: "Restore Wi-Fi Now", action: #selector(restoreWifi), key: "w")
    private var refreshTimer: Timer?
    private var actionInProgress = false
    private var attemptedStaleRecovery = false

    private var guardScript: URL? {
        Bundle.main.url(forResource: "Network Guard", withExtension: "command")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureStatusItem()
        configureMenu()
        refreshStatus()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshStatus()
    }

    private func configureStatusItem() {
        statusItem.button?.image = symbol(named: "shield.fill")
        statusItem.button?.toolTip = "Network Guard"
        statusItem.menu = menu
    }

    private func configureMenu() {
        menu.delegate = self

        localStatusItem.isEnabled = false
        warpStatusItem.isEnabled = false
        networkStatusItem.isEnabled = false
        timerStatusItem.isEnabled = false
        fallbackStatusItem.isEnabled = false
        timerStatusItem.isHidden = true
        fallbackStatusItem.isHidden = true
        menu.addItem(localStatusItem)
        menu.addItem(warpStatusItem)
        menu.addItem(networkStatusItem)
        menu.addItem(timerStatusItem)
        menu.addItem(fallbackStatusItem)
        menu.addItem(.separator())

        menu.addItem(item(title: "Protect Now", action: #selector(protectNow), key: "p"))
        menu.addItem(item(title: "Share for 60 Minutes", action: #selector(shareForOneHour), key: "s"))
        menu.addItem(.separator())
        menu.addItem(useIphoneItem)
        menu.addItem(restoreWifiItem)
        menu.addItem(item(title: "Refresh Status", action: #selector(refreshFromMenu), key: "r"))
        menu.addItem(.separator())

        launchAtLoginItem.target = self
        launchAtLoginItem.action = #selector(toggleLaunchAtLogin)
        menu.addItem(launchAtLoginItem)
        menu.addItem(item(title: "Open Cloudflare WARP", action: #selector(openWarp), key: ""))
        menu.addItem(.separator())
        menu.addItem(item(title: "Quit Network Guard", action: #selector(quit), key: "q"))
    }

    private func item(title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func symbol(named name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Network Guard")
        image?.isTemplate = true
        return image
    }

    @objc private func protectNow() {
        performGuardAction(arguments: ["--protect-quiet"], successTitle: "Protected mode is active")
    }

    @objc private func shareForOneHour() {
        performGuardAction(arguments: ["--developer-quiet"], successTitle: "Developer sharing is active")
    }

    @objc private func useIphoneForOneHour() {
        performGuardAction(arguments: ["--iphone-fallback-quiet", "3600"], successTitle: "iPhone fallback is active")
    }

    @objc private func restoreWifi() {
        performGuardAction(arguments: ["--restore-network-quiet"], successTitle: "The prior network order is restored")
    }

    @objc private func refreshFromMenu() {
        refreshStatus()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled:
                try SMAppService.mainApp.unregister()
            case .notRegistered, .notFound:
                try SMAppService.mainApp.register()
            case .requiresApproval:
                SMAppService.openSystemSettingsLoginItems()
            @unknown default:
                SMAppService.openSystemSettingsLoginItems()
            }
            updateLaunchAtLoginState()
        } catch {
            showAlert(title: "Launch at Login could not be changed", message: error.localizedDescription)
        }
    }

    @objc private func openWarp() {
        let url = URL(fileURLWithPath: "/Applications/Cloudflare WARP.app")
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func performGuardAction(arguments: [String], successTitle: String) {
        guard !actionInProgress else { return }
        guard let script = guardScript else {
            showAlert(title: "Network Guard is incomplete", message: "The firewall command resource is missing from the app.")
            return
        }

        actionInProgress = true
        statusItem.button?.image = symbol(named: "clock.arrow.circlepath")
        statusItem.button?.toolTip = "Network Guard is changing protection"

        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [script.path] + arguments
        process.standardOutput = pipe
        process.standardError = pipe

        process.terminationHandler = { [weak self] finishedProcess in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                guard let self else { return }
                self.actionInProgress = false
                self.refreshStatus()
                if finishedProcess.terminationStatus == 0 {
                    self.showAlert(title: successTitle, message: output)
                } else {
                    self.showAlert(
                        title: "Network Guard could not change protection",
                        message: output.isEmpty ? "The administrator request was cancelled or failed." : output
                    )
                }
            }
        }

        do {
            try process.run()
        } catch {
            actionInProgress = false
            refreshStatus()
            showAlert(title: "Network Guard could not start", message: error.localizedDescription)
        }
    }

    private func refreshStatus() {
        guard !actionInProgress else { return }

        let guardResult: CommandResult
        if let script = guardScript {
            guardResult = Self.run("/bin/zsh", arguments: [script.path, "--status-plain"])
        } else {
            guardResult = CommandResult(status: 1, output: "Missing firewall command resource")
        }

        let mode = parseLocalMode(guardResult)
        let networkResult: CommandResult
        if let script = guardScript {
            networkResult = Self.run("/bin/zsh", arguments: [script.path, "--network-status-plain"])
        } else {
            networkResult = CommandResult(status: 1, output: "")
        }
        let networkState = parseNetworkState(networkResult)
        let warpResult = Self.run(
            "/Applications/Cloudflare WARP.app/Contents/Resources/warp-cli",
            arguments: ["status"]
        )
        let warpConnected = warpResult.status == 0 && warpResult.output.localizedCaseInsensitiveContains("Connected")

        switch mode {
        case .protected:
            localStatusItem.title = "Protection: Protected"
            timerStatusItem.isHidden = true
            statusItem.button?.image = symbol(named: warpConnected ? "shield.fill" : "exclamationmark.shield.fill")
        case .developer(let minutes):
            localStatusItem.title = "Protection: Developer Sharing"
            timerStatusItem.title = "Returns to protected mode in \(minutes) min"
            timerStatusItem.isHidden = false
            statusItem.button?.image = symbol(named: "lock.open.fill")
        case .attention:
            localStatusItem.title = "Protection: Needs Attention"
            timerStatusItem.isHidden = true
            statusItem.button?.image = symbol(named: "exclamationmark.triangle.fill")
        }

        warpStatusItem.title = warpConnected ? "WARP: Connected" : "WARP: Not Connected"
        switch networkState.primaryKind {
        case "wifi":
            networkStatusItem.title = "Connection: Wi-Fi"
        case "iphone":
            networkStatusItem.title = "Connection: iPhone USB"
        case "other":
            networkStatusItem.title = "Connection: \(networkState.primaryName)"
        default:
            networkStatusItem.title = "Connection: Unavailable"
        }

        switch networkState.fallbackMode {
        case .active:
            fallbackStatusItem.title = "iPhone fallback ends in \(networkState.fallbackMinutes) min"
            fallbackStatusItem.isHidden = false
            useIphoneItem.title = "Extend iPhone to 60 Minutes"
            useIphoneItem.isEnabled = networkState.iphoneActive && !actionInProgress
            restoreWifiItem.isEnabled = !actionInProgress
            attemptedStaleRecovery = false
        case .stale:
            fallbackStatusItem.title = "iPhone fallback needs restoration"
            fallbackStatusItem.isHidden = false
            useIphoneItem.title = "Use iPhone for 60 Minutes"
            useIphoneItem.isEnabled = false
            restoreWifiItem.isEnabled = !actionInProgress
            if !attemptedStaleRecovery {
                attemptedStaleRecovery = true
                DispatchQueue.main.async { [weak self] in
                    self?.restoreWifi()
                }
            }
        case .inactive:
            fallbackStatusItem.isHidden = true
            useIphoneItem.title = "Use iPhone for 60 Minutes"
            useIphoneItem.isEnabled = networkState.iphoneActive && !actionInProgress
            restoreWifiItem.isEnabled = false
            attemptedStaleRecovery = false
        }

        let localDescription: String
        switch mode {
        case .protected:
            localDescription = "Protected"
        case .developer:
            localDescription = "Developer Sharing"
        case .attention:
            localDescription = "Needs Attention"
        }
        let connectionDescription = networkState.primaryName.isEmpty ? "Unavailable" : networkState.primaryName
        statusItem.button?.toolTip = "Network Guard: \(localDescription), WARP \(warpConnected ? "Connected" : "Not Connected"), \(connectionDescription)"
        updateLaunchAtLoginState()
    }

    private func parseNetworkState(_ result: CommandResult) -> NetworkState {
        guard result.status == 0 else {
            return NetworkState(
                primaryKind: "unavailable",
                primaryName: "Unavailable",
                wifiActive: false,
                iphoneActive: false,
                fallbackMode: .inactive,
                fallbackMinutes: 0
            )
        }

        var values: [String: String] = [:]
        for line in result.output.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 {
                values[parts[0]] = parts[1]
            }
        }

        return NetworkState(
            primaryKind: values["primary_kind"] ?? "unavailable",
            primaryName: values["primary_name"] ?? "Unavailable",
            wifiActive: values["wifi_active"] == "1",
            iphoneActive: values["iphone_active"] == "1",
            fallbackMode: FallbackMode(rawValue: values["fallback_status"] ?? "") ?? .inactive,
            fallbackMinutes: Int(values["fallback_minutes"] ?? "0") ?? 0
        )
    }

    private func parseLocalMode(_ result: CommandResult) -> LocalMode {
        guard result.status == 0 else { return .attention }
        let output = result.output
        let firewallEnabled = output.contains("Firewall is enabled")
        let stealthEnabled = output.contains("stealth mode is on")
        let blockedCount = output.components(separatedBy: "is blocked.").count - 1
        let guestDisabled = output.contains("guest access:\t0") || output.contains("guest access: 0")

        if let range = output.range(of: #"Developer-sharing time remaining: ([0-9]+) minutes"#, options: .regularExpression) {
            let line = String(output[range])
            let digits = line.filter(\.isNumber)
            if let minutes = Int(digits), minutes > 0, blockedCount >= 1 {
                return .developer(minutes: minutes)
            }
        }

        if firewallEnabled && stealthEnabled && blockedCount >= 4 && guestDisabled {
            return .protected
        }
        return .attention
    }

    private func updateLaunchAtLoginState() {
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLoginItem.state = .on
            launchAtLoginItem.title = "Launch at Login"
        case .requiresApproval:
            launchAtLoginItem.state = .mixed
            launchAtLoginItem.title = "Approve Launch at Login…"
        case .notRegistered, .notFound:
            launchAtLoginItem.state = .off
            launchAtLoginItem.title = "Launch at Login"
        @unknown default:
            launchAtLoginItem.state = .off
        }
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private static func run(_ executable: String, arguments: [String]) -> CommandResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return CommandResult(
                status: process.terminationStatus,
                output: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } catch {
            return CommandResult(status: 1, output: error.localizedDescription)
        }
    }
}
