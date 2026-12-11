import AppKit
import Combine
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = AppModel()
    private var status: NSStatusItem!
    private var popup: NSPanel?
    private var window: NSWindow?
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ n: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        installEditMenu()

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

    /// Senza menu Modifica, copia e incolla non funzionano nei campi di testo.
    private func installEditMenu() {
        let main = NSMenu(), app = NSMenuItem(), edit = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: "Esci", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let e = NSMenu(title: "Modifica")
        e.addItem(withTitle: "Annulla", action: Selector(("undo:")), keyEquivalent: "z")
        e.addItem(withTitle: "Taglia", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        e.addItem(withTitle: "Copia", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        e.addItem(withTitle: "Incolla", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        e.addItem(withTitle: "Seleziona tutto", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        e.addItem(withTitle: "Chiudi finestra", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        edit.submenu = e
        main.items = [app, edit]
        NSApp.mainMenu = main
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
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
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
        case .recording: "Microfono: registrato"
        case .mutedInTeams: "Microfono: spento su Teams, non registrato"
        case .mutedOnMac: "Microfono: spento sul Mac, non registrato"
        case .unknown: "Microfono: non registrato, Teams non è collegato"
        }
    }
}
