import AppKit
import Foundation
import ServiceManagement

@main
struct LumeDeskApp {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--log-stdout") {
            Log.shared.logToStdout = true
        }

        if args.contains("--test") {
            Log.shared.logToStdout = true
            let controller = Controller()
            let ok = controller.runCLITest()
            exit(ok ? 0 : 1)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = Controller()
    private var statusItem: NSStatusItem!
    private var menu: NSMenu!

    private var connectionItem: NSMenuItem!
    private var mediaItem: NSMenuItem!
    private var weatherItem: NSMenuItem!

    private var permissionsMenuItem: NSMenuItem!
    private var permBluetoothItem: NSMenuItem!
    private var permAutomationItem: NSMenuItem!
    private var permFullDiskItem: NSMenuItem!
    private var permAccessibilityItem: NSMenuItem!

    private var pairBLEItem: NSMenuItem!
    private var forgetBLEItem: NSMenuItem!
    private var snapshotItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private var resetItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        initializeLaunchAtLoginIfNeeded()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setupMenu()
        updateUI()

        controller.onUIUpdate = { [weak self] in
            self?.updateUI()
        }
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    private var isRunningInAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private func initializeLaunchAtLoginIfNeeded() {
        guard isRunningInAppBundle else { return }
        guard !controller.settings.hasInitializedLaunchAtLogin else { return }
        controller.settings.hasInitializedLaunchAtLogin = true
        do {
            try SMAppService.mainApp.register()
            Log.shared.info("início automático no login ativado", category: "app")
        } catch {
            Log.shared.warning("não foi possível ativar início automático: \(error.localizedDescription)", category: "app")
        }
    }

    private func setupMenu() {
        menu = NSMenu()
        menu.autoenablesItems = false

        connectionItem = NSMenuItem(title: ConnectionState.disconnected.statusTitle, action: nil, keyEquivalent: "")
        connectionItem.isEnabled = false
        menu.addItem(connectionItem)

        mediaItem = NSMenuItem(title: "Nenhuma mídia tocando", action: nil, keyEquivalent: "")
        mediaItem.isEnabled = false
        menu.addItem(mediaItem)

        weatherItem = NSMenuItem(title: "Tempo: carregando…", action: nil, keyEquivalent: "")
        weatherItem.isEnabled = false
        menu.addItem(weatherItem)

        menu.addItem(.separator())

        permissionsMenuItem = NSMenuItem(title: "Permissões", action: nil, keyEquivalent: "")
        let permSubmenu = NSMenu()

        permBluetoothItem = NSMenuItem(title: "Bluetooth: verificando…", action: #selector(didTapOpenBluetoothSettings), keyEquivalent: "")
        permBluetoothItem.target = self
        permSubmenu.addItem(permBluetoothItem)

        permAutomationItem = NSMenuItem(title: "Automação (Spotify): verificando…", action: #selector(didTapOpenAutomationSettings), keyEquivalent: "")
        permAutomationItem.target = self
        permSubmenu.addItem(permAutomationItem)

        permFullDiskItem = NSMenuItem(title: "Notificações (Acesso Total ao Disco): verificando…", action: #selector(didTapOpenFullDiskSettings), keyEquivalent: "")
        permFullDiskItem.target = self
        permSubmenu.addItem(permFullDiskItem)

        permAccessibilityItem = NSMenuItem(title: "Acessibilidade (botões YouTube/navegador): verificando…", action: #selector(didTapOpenAccessibilitySettings), keyEquivalent: "")
        permAccessibilityItem.target = self
        permSubmenu.addItem(permAccessibilityItem)

        permSubmenu.addItem(.separator())

        let recheckItem = NSMenuItem(title: "Verificar permissões", action: #selector(didTapRecheckPermissions), keyEquivalent: "")
        recheckItem.target = self
        permSubmenu.addItem(recheckItem)

        permissionsMenuItem.submenu = permSubmenu
        menu.addItem(permissionsMenuItem)

        pairBLEItem = NSMenuItem(title: "Parear Bluetooth…", action: #selector(didTapPairBLE), keyEquivalent: "")
        pairBLEItem.target = self
        menu.addItem(pairBLEItem)

        forgetBLEItem = NSMenuItem(title: "Esquecer gadget", action: #selector(didTapForgetBLE), keyEquivalent: "")
        forgetBLEItem.target = self
        menu.addItem(forgetBLEItem)

        menu.addItem(.separator())

        let nextPageItem = NSMenuItem(title: "Próxima página", action: #selector(didTapNextPage), keyEquivalent: "")
        nextPageItem.target = self
        menu.addItem(nextPageItem)

        snapshotItem = NSMenuItem(title: "Capturar tela do gadget", action: #selector(didTapCaptureSnapshot), keyEquivalent: "")
        snapshotItem.target = self
        menu.addItem(snapshotItem)

        let testItem = NSMenuItem(title: "Enviar teste", action: #selector(didTapSendTest), keyEquivalent: "")
        testItem.target = self
        menu.addItem(testItem)

        pauseItem = NSMenuItem(title: "Pausar (soltar a porta serial)", action: #selector(didTapTogglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        resetItem = NSMenuItem(title: "Reiniciar gadget", action: #selector(didTapResetGadget), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        launchAtLoginItem = NSMenuItem(title: "Iniciar com o Mac", action: #selector(didTapToggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        menu.addItem(launchAtLoginItem)

        let logItem = NSMenuItem(title: "Abrir log", action: #selector(didTapOpenLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let quitItem = NSMenuItem(title: "Sair", action: #selector(didTapQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func updateUI() {
        connectionItem.title = controller.connectionState.statusTitle
        mediaItem.title = controller.mediaSummary
        weatherItem.title = controller.weatherSummary

        permissionsMenuItem.title = controller.permissions.hasMissingPermissions ? "Permissões (ação necessária)" : "Permissões"

        switch controller.permissions.bluetooth {
        case .denied:
            permBluetoothItem.title = "Bluetooth: sem permissão (Abrir Ajustes…)"
        default:
            permBluetoothItem.title = "Bluetooth: \(controller.permissions.bluetooth.label)"
        }

        switch controller.permissions.automationSpotify {
        case .denied:
            permAutomationItem.title = "Automação (Mídia/Spotify): falta (Abrir Ajustes…)"
        default:
            permAutomationItem.title = "Automação (Mídia/Spotify): \(controller.permissions.automationSpotify.label)"
        }

        switch controller.permissions.fullDiskAccess {
        case .denied:
            permFullDiskItem.title = "Notificações: sem Acesso Total ao Disco (Abrir Ajustes…)"
        case .error(let msg):
            permFullDiskItem.title = "Notificações: \(msg)"
        default:
            permFullDiskItem.title = "Notificações (Acesso Total ao Disco): \(controller.permissions.fullDiskAccess.label)"
        }

        switch controller.permissions.accessibility {
        case .denied:
            permAccessibilityItem.title = "Acessibilidade (botões YouTube/navegador): opcional — Abrir Ajustes…"
        default:
            permAccessibilityItem.title = "Acessibilidade (botões YouTube/navegador): \(controller.permissions.accessibility.label)"
        }

        if controller.isBLEScanning {
            pairBLEItem.title = "Procurando Lume Desk…"
            pairBLEItem.isEnabled = false
        } else if let notice = controller.bleNotice {
            pairBLEItem.title = "Parear Bluetooth… (\(notice))"
            pairBLEItem.isEnabled = true
        } else {
            pairBLEItem.title = "Parear Bluetooth…"
            pairBLEItem.isEnabled = true
        }

        forgetBLEItem.isEnabled = controller.hasPairedBLEDevice || controller.connectionState == .bluetooth

        let usbReady = controller.connectionState.isUSB && !controller.isPaused
        if controller.isCapturingSnapshot {
            snapshotItem.title = "Capturando tela do gadget…"
            snapshotItem.isEnabled = false
        } else {
            snapshotItem.title = "Capturar tela do gadget"
            snapshotItem.isEnabled = usbReady
        }
        resetItem.isEnabled = usbReady

        pauseItem.title = controller.isPaused ? "Retomar (abrir porta serial)" : "Pausar (soltar a porta serial)"

        if isRunningInAppBundle {
            launchAtLoginItem.isEnabled = true
            launchAtLoginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        } else {
            launchAtLoginItem.isEnabled = false
            launchAtLoginItem.state = .off
        }

        statusItem.button?.image = makeStatusIcon(for: controller.connectionState)
    }

    private func makeStatusIcon(for state: ConnectionState) -> NSImage {
        let dotColor: NSColor
        switch state {
        case .usb:
            dotColor = .systemGreen
        case .bluetooth:
            dotColor = .systemBlue
        case .disconnected, .paused:
            dotColor = .systemGray
        }

        let size = NSSize(width: 22, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            if let symbol = NSImage(systemSymbolName: "display", accessibilityDescription: "Lume Desk") {
                let sizeConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
                let colorConfig = NSImage.SymbolConfiguration(hierarchicalColor: .labelColor)
                let configured = symbol.withSymbolConfiguration(sizeConfig.applying(colorConfig)) ?? symbol
                let symRect = NSRect(x: 1, y: 2, width: 16, height: 14)
                configured.draw(in: symRect)
            }
            dotColor.setFill()
            let dotRect = NSRect(x: 15, y: 2, width: 6, height: 6)
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    @objc private func didTapOpenBluetoothSettings() {
        Permissions.openBluetoothSettings()
    }

    @objc private func didTapOpenAutomationSettings() {
        Permissions.openAutomationSettings()
    }

    @objc private func didTapOpenFullDiskSettings() {
        Permissions.openFullDiskAccessSettings()
    }

    @objc private func didTapOpenAccessibilitySettings() {
        Permissions.openAccessibilitySettings()
    }

    @objc private func didTapRecheckPermissions() {
        controller.recheckPermissions()
    }

    @objc private func didTapPairBLE() {
        controller.startBLEPairing()
    }

    @objc private func didTapForgetBLE() {
        controller.forgetBLEDevice()
    }

    @objc private func didTapNextPage() {
        controller.sendNextPage()
    }

    @objc private func didTapCaptureSnapshot() {
        controller.captureSnapshot()
    }

    @objc private func didTapSendTest() {
        controller.sendTestPayload()
    }

    @objc private func didTapTogglePause() {
        controller.togglePause()
    }

    @objc private func didTapResetGadget() {
        controller.resetGadget()
    }

    @objc private func didTapToggleLaunchAtLogin() {
        guard isRunningInAppBundle else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
                Log.shared.info("início automático no login desativado", category: "app")
            } else {
                try SMAppService.mainApp.register()
                Log.shared.info("início automático no login ativado", category: "app")
            }
        } catch {
            Log.shared.warning("erro alterando início automático: \(error.localizedDescription)", category: "app")
        }
        updateUI()
    }

    @objc private func didTapOpenLog() {
        let url = Log.logFileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            Log.shared.info("log aberto pelo menu", category: "app")
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func didTapQuit() {
        NSApplication.shared.terminate(nil)
    }
}
