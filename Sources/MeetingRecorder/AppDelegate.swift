import AppKit
import Combine
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = AppModel()
    private var status: NSStatusItem!
    private var popup: NSPanel?
    private var window: NSWindow?
    private var changelog: NSWindow?
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ n: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        installMainMenu()

        model.$askToRecord.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] ask in
            MainActor.assumeIsolated { ask ? self?.showPopup() : self?.closePopup() }
        }.store(in: &bag)
        model.$recordingID.combineLatest(model.$micState).receive(on: RunLoop.main).sink { [weak self] id, _ in
            MainActor.assumeIsolated { self?.drawIcon(recording: id != nil) }
        }.store(in: &bag)
        model.$alert.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self] text in
            MainActor.assumeIsolated { self?.show(alert: text) }
        }.store(in: &bag)

        model.start()
        showWindow()
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { showWindow(); return true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Chiude bene i file: al riavvio la call si potrà trascrivere con Riprova.
        if model.recordingID != nil { model.stopRecording() }
        return .terminateNow
    }

    private func drawIcon(recording: Bool) {
        let image = NSImage(
            systemSymbolName: recording ? "record.circle.fill" : "waveform", accessibilityDescription: "Meeting Recorder")
        image?.isTemplate = !recording
        status.button?.image = recording
            ? image?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) : image
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, _ key: String = "") {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self
            menu.addItem(i)
        }
        if model.recordingID != nil {
            let t = Date().timeIntervalSince(model.startedAt ?? Date())
            add("In registrazione · \(Meeting.clock(t))", nil)
            add(model.micState.label, nil)
            add("Ferma registrazione", #selector(stop))
        } else {
            add("Registra adesso", #selector(record))
        }
        menu.addItem(.separator())
        add("Apri trascrizioni", #selector(showWindow), "o")
        let login = NSMenuItem(title: "Apri all'avvio del Mac", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        add("Novità della versione \(Version.current)…", #selector(showChangelog))
        menu.addItem(NSMenuItem(title: "Esci", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc private func record() { Task { await model.startRecording() } }
    @objc private func stop() { model.stopRecording() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { show(alert: "Impostazione non modificata: \(error.localizedDescription)") }
    }

    /// Barra dei menu, visibile mentre la finestra è aperta.
    private func installMainMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            main.addItem(item)
            return m
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = target
            return i
        }
        _ = submenu("Meeting Recorder", [
            item("Informazioni su Meeting Recorder", #selector(about), target: self),
            .separator(),
            item("Nascondi Meeting Recorder", #selector(NSApplication.hide(_:)), "h"),
            item("Esci da Meeting Recorder", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("Modifica", [
            item("Annulla", Selector(("undo:")), "z"),
            .separator(),
            item("Taglia", #selector(NSText.cut(_:)), "x"),
            item("Copia", #selector(NSText.copy(_:)), "c"),
            item("Incolla", #selector(NSText.paste(_:)), "v"),
            item("Seleziona tutto", #selector(NSText.selectAll(_:)), "a"),
        ])
        _ = submenu("Finestra", [
            item("Chiudi", #selector(NSWindow.performClose(_:)), "w"),
            item("Riduci a icona", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        let version = item("Versione \(Version.current)", nil)
        version.isEnabled = false
        NSApp.helpMenu = submenu("Aiuto", [
            version,
            item("Novità della versione…", #selector(showChangelog), target: self),
        ])
        NSApp.mainMenu = main
    }

    @objc private func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
                string: "Registra e trascrive le call di Microsoft Teams, in locale.",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        ])
    }

    @objc func showChangelog() {
        if changelog == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 480),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "Novità di Meeting Recorder"
            w.isReleasedWhenClosed = false
            w.delegate = self
            let scroll = NSTextView.scrollableTextView()
            let text = scroll.documentView as! NSTextView
            text.isEditable = false
            text.textContainerInset = NSSize(width: 18, height: 18)
            text.textStorage?.setAttributedString(Version.changelog())
            w.contentView = scroll
            w.center()
            changelog = w
        }
        showInMenuBar()
        changelog?.makeKeyAndOrderFront(nil)
    }

    /// Con una finestra aperta l'app compare nel Dock e ha la sua barra dei menu; senza, resta solo l'icona in alto.
    private func showInMenuBar() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ n: Notification) {
        let closing = n.object as? NSWindow
        let others = [window, changelog].compactMap { $0 }.filter { $0 !== closing && $0.isVisible }
        if others.isEmpty { NSApp.setActivationPolicy(.accessory) }
    }

    // MARK: Finestre

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 620),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "Meeting Recorder"
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 720, height: 420)
            w.contentView = MainView.host(model)
            w.setContentSize(NSSize(width: 960, height: 620))
            w.center()
            w.delegate = self
            window = w
        }
        showInMenuBar()
        window?.makeKeyAndOrderFront(nil)
    }

    private func showPopup() {
        guard popup == nil else { return }
        let p = NSPanel(
            contentRect: .zero, styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: PopupView().environmentObject(model).environmentObject(model.api))
        p.contentViewController = host
        p.setContentSize(host.view.fittingSize)
        if let s = NSScreen.main?.visibleFrame {
            p.setFrameTopLeftPoint(NSPoint(x: s.maxX - p.frame.width - 20, y: s.maxY - 20))
        }
        p.orderFrontRegardless()
        popup = p
    }

    private func closePopup() {
        popup?.close()
        popup = nil
    }

    private func show(alert text: String) {
        model.alert = nil
        let a = NSAlert()
        a.messageText = "Meeting Recorder"
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

extension AppModel.MicState {
    var label: String {
        switch self {
        case .recording: "Microfono: registrato, anche quando sei in muto su Teams"
        case .mutedInTeams: "Microfono: spento su Teams, non registrato"
        case .mutedOnMac: "Microfono: spento sul Mac"
        case .unknown: "Microfono: non registrato (stato del muto non disponibile)"
        }
    }
}
