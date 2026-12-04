// TK Display Bridge – macht den iMac zum Bildschirm für andere Geräte.
// © 2026 Tekin Kaplan · TK Display Bridge · Seriennummer TKDB-2026-0001
// Alle Rechte vorbehalten.

import AppKit
import AVFoundation

let APP_NAME = "TK Display Bridge"
let FASSUNG = "1.0.0"
let SERIENNUMMER = "TKDB-2026-0001"
let COPYRIGHT = "© 2026 Tekin Kaplan · TK Display Bridge"
let HP_RDP = NSString(string: "~/Desktop/HP.rdp").expandingTildeInPath
let AIRPLAY_EINSTELLUNG = "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension"

// MARK: - Geräte

/// Namen, die keine echten Bildquellen sind (Programme, die sich als Kamera ausgeben).
let KEINE_QUELLE = ["virtual", "teams", "obs", "zoom", "snap", "desk view", "schreibtischansicht"]

func istBildquelle(_ g: AVCaptureDevice) -> Bool {
    let n = g.localizedName.lowercased()
    if g.isContinuityCamera || n.contains("iphone") || n.contains("ipad") { return false } // Kamera, kein Bildschirm
    if g.transportType == 0x76697274 { return false } // 'virt': Programm, kein Gerät
    return !KEINE_QUELLE.contains { n.contains($0) }
}

/// Alle angesteckten Bildquellen (HDMI-/USB-Aufnahmegeräte). Eingebaute Kamera und iPhone-Kamera zählen nicht.
func bildquellen() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
        .devices.filter(istBildquelle)
}

func tonquellen() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        .devices
}

let USB: Int32 = 0x75736220 // 'usb '

/// Sucht den Ton, der zum Bildgerät gehört: gleicher Name, sonst das einzige fremde USB-Tongerät.
func passenderTon(zu bild: AVCaptureDevice) -> AVCaptureDevice? {
    let alle = tonquellen().filter { g in
        let n = g.localizedName.lowercased()
        return !n.contains("iphone") && !n.contains("imac") && !KEINE_QUELLE.contains { n.contains($0) }
    }
    let name = bild.localizedName.lowercased()
    if let t = alle.first(where: { $0.localizedName.lowercased() == name }) { return t }
    if let t = alle.first(where: { $0.modelID == bild.modelID && !bild.modelID.isEmpty }) { return t }
    let worte = name.split(separator: " ").map(String.init).filter { $0.count > 3 }
    if let t = alle.first(where: { g in worte.contains { g.localizedName.lowercased().contains($0) } }) { return t }
    let usb = alle.filter { $0.transportType == USB }
    return usb.count == 1 ? usb[0] : nil
}

/// Größtes Bild, dann höchste Bildrate (höchstens 60).
func bestesFormat(_ g: AVCaptureDevice) -> (AVCaptureDevice.Format, Double)? {
    var best: (AVCaptureDevice.Format, Double, Int)?
    for f in g.formats {
        let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
        let flaeche = Int(d.width) * Int(d.height)
        let rate = min(60, f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 30)
        if best == nil || flaeche > best!.2 || (flaeche == best!.2 && rate > best!.1) {
            best = (f, rate, flaeche)
        }
    }
    return best.map { ($0.0, $0.1) }
}

func formatText(_ f: AVCaptureDevice.Format, _ rate: Double) -> String {
    let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
    return "\(d.width) × \(d.height), \(Int(rate.rounded())) Bilder/s"
}

// MARK: - Aufnahme

final class Aufnahme {
    let sitzung = AVCaptureSession()
    private var tonAusgang: AVCaptureAudioPreviewOutput?
    private(set) var bild: AVCaptureDevice?
    private(set) var beschreibung = ""
    private let reihe = DispatchQueue(label: "de.tekin.displaybridge.aufnahme")

    var lautstaerke: Float {
        get { tonAusgang?.volume ?? 0 }
        set { tonAusgang?.volume = newValue }
    }

    func starten(bild: AVCaptureDevice, ton: AVCaptureDevice?, fertig: @escaping (String?) -> Void) {
        reihe.async {
            var fehler: String?
            self.sitzung.beginConfiguration()
            self.sitzung.inputs.forEach { self.sitzung.removeInput($0) }
            self.sitzung.outputs.forEach { self.sitzung.removeOutput($0) }
            self.tonAusgang = nil
            do {
                let ein = try AVCaptureDeviceInput(device: bild)
                guard self.sitzung.canAddInput(ein) else { throw NSError(domain: "tkdb", code: 1) }
                self.sitzung.addInput(ein)
                if let ton = ton, let tonEin = try? AVCaptureDeviceInput(device: ton), self.sitzung.canAddInput(tonEin) {
                    self.sitzung.addInput(tonEin)
                    let aus = AVCaptureAudioPreviewOutput()
                    aus.volume = 1
                    if self.sitzung.canAddOutput(aus) {
                        self.sitzung.addOutput(aus)
                        self.tonAusgang = aus
                    }
                }
            } catch {
                fehler = "Das Gerät „\(bild.localizedName)“ lässt sich nicht öffnen. Ist es noch angesteckt oder von einem anderen Programm belegt?"
            }
            self.sitzung.commitConfiguration()
            if fehler == nil {
                // Format erst nach dem Zusammenbau setzen und das Gerät bis zum Start gesperrt halten,
                // sonst stellt macOS wieder ein kleineres Bild ein.
                var gesperrt = false
                if let (f, rate) = bestesFormat(bild), (try? bild.lockForConfiguration()) != nil {
                    gesperrt = true
                    bild.activeFormat = f
                    if let bereich = f.videoSupportedFrameRateRanges.first(where: { $0.maxFrameRate >= rate - 0.5 }) {
                        bild.activeVideoMinFrameDuration = bereich.minFrameDuration
                    }
                    self.beschreibung = formatText(f, rate)
                }
                self.sitzung.startRunning()
                if gesperrt { bild.unlockForConfiguration() }
                self.bild = bild
                if !self.sitzung.isRunning { fehler = "Das Bild von „\(bild.localizedName)“ startet nicht." }
            }
            DispatchQueue.main.async { fertig(fehler) }
        }
    }

    func stoppen() {
        bild = nil
        reihe.async {
            if self.sitzung.isRunning { self.sitzung.stopRunning() }
            self.sitzung.beginConfiguration()
            self.sitzung.inputs.forEach { self.sitzung.removeInput($0) }
            self.sitzung.outputs.forEach { self.sitzung.removeOutput($0) }
            self.sitzung.commitConfiguration()
        }
    }
}

// MARK: - Ansichten

final class BildAnsicht: NSView {
    let vorschau: AVCaptureVideoPreviewLayer
    let hinweis = NSTextField(labelWithString: "")
    private var ausblenden: DispatchWorkItem?

    init(sitzung: AVCaptureSession) {
        vorschau = AVCaptureVideoPreviewLayer(session: sitzung)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        vorschau.videoGravity = .resizeAspect
        vorschau.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(vorschau)

        hinweis.font = .systemFont(ofSize: 15, weight: .medium)
        hinweis.textColor = .white
        hinweis.drawsBackground = true
        hinweis.backgroundColor = NSColor.black.withAlphaComponent(0.65)
        hinweis.alignment = .center
        hinweis.translatesAutoresizingMaskIntoConstraints = false
        hinweis.isHidden = true
        addSubview(hinweis)
        NSLayoutConstraint.activate([
            hinweis.centerXAnchor.constraint(equalTo: centerXAnchor),
            hinweis.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        vorschau.frame = bounds
        CATransaction.commit()
    }

    func melde(_ text: String, sekunden: Double = 4) {
        hinweis.stringValue = "  \(text)  "
        hinweis.isHidden = false
        ausblenden?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.hinweis.isHidden = true }
        ausblenden = w
        DispatchQueue.main.asyncAfter(deadline: .now() + sekunden, execute: w)
    }

    override func mouseMoved(with event: NSEvent) { NSCursor.setHiddenUntilMouseMoves(true) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.toggleFullScreen(nil) }
    }
}

final class Kachel: NSButton {
    var auftrag: (() -> Void)?
    init(titel: String, unter: String, zeichen: String, auftrag: @escaping () -> Void) {
        super.init(frame: .zero)
        self.auftrag = auftrag
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.07).cgColor
        title = ""
        target = self
        action = #selector(gedrueckt)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 72).isActive = true

        let bildchen = NSImageView()
        bildchen.image = NSImage(systemSymbolName: zeichen, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 26, weight: .regular))
        bildchen.contentTintColor = NSColor(calibratedRed: 0.45, green: 0.75, blue: 1, alpha: 1)
        let t = NSTextField(labelWithString: titel)
        t.font = .systemFont(ofSize: 16, weight: .semibold)
        t.textColor = .white
        let u = NSTextField(labelWithString: unter)
        u.font = .systemFont(ofSize: 12)
        u.textColor = NSColor(white: 1, alpha: 0.6)
        u.lineBreakMode = .byTruncatingTail
        let texte = NSStackView(views: [t, u])
        texte.orientation = .vertical
        texte.alignment = .leading
        texte.spacing = 3
        let zeile = NSStackView(views: [bildchen, texte])
        zeile.spacing = 16
        zeile.translatesAutoresizingMaskIntoConstraints = false
        addSubview(zeile)
        NSLayoutConstraint.activate([
            bildchen.widthAnchor.constraint(equalToConstant: 40),
            zeile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            zeile.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            zeile.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityLabel(titel)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func gedrueckt() { auftrag?() }
}

// MARK: - Programm

final class Programm: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var fenster: NSWindow!
    let aufnahme = Aufnahme()
    var bildAnsicht: BildAnsicht!
    var start = NSView()
    var liste = NSStackView()
    var status = NSTextField(labelWithString: "")
    var sofort = NSButton(checkboxWithTitle: "Bild sofort zeigen, wenn ein Gerät angesteckt wird", target: nil, action: nil)
    var wach: NSObjectProtocol?
    var zeigtBild = false
    var tastenWaechter: Any?
    var probe = false

    var sofortZeigen: Bool {
        get { UserDefaults.standard.object(forKey: "sofortZeigen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sofortZeigen") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        baueMenue()
        fenster = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        fenster.title = APP_NAME
        fenster.titlebarAppearsTransparent = true
        fenster.appearance = NSAppearance(named: .darkAqua)
        fenster.backgroundColor = NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.13, alpha: 1)
        fenster.collectionBehavior = [.fullScreenPrimary]
        fenster.minSize = NSSize(width: 520, height: 460)
        fenster.delegate = self
        fenster.isReleasedWhenClosed = false
        fenster.acceptsMouseMovedEvents = true
        fenster.center()
        fenster.setFrameAutosaveName("TKDisplayBridge")

        bildAnsicht = BildAnsicht(sitzung: aufnahme.sitzung)
        baueStart()
        zeigeStart()
        if probe { return }
        fenster.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(angesteckt(_:)), name: AVCaptureDevice.wasConnectedNotification, object: nil)
        nc.addObserver(self, selector: #selector(abgezogen(_:)), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        nc.addObserver(self, selector: #selector(laufFehler(_:)), name: AVCaptureSession.runtimeErrorNotification, object: aufnahme.sitzung)

        tastenWaechter = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            self?.taste(e) == true ? nil : e
        }

        if sofortZeigen, let einziges = bildquellen().first, bildquellen().count == 1 {
            zeige(einziges)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Menü

    func baueMenue() {
        let haupt = NSMenu()
        let app = NSMenuItem(); haupt.addItem(app)
        let m = NSMenu()
        m.addItem(withTitle: "Über \(APP_NAME)", action: #selector(ueber), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "\(APP_NAME) ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        m.addItem(withTitle: "\(APP_NAME) beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = m
        let dar = NSMenuItem(); haupt.addItem(dar)
        let d = NSMenu(title: "Darstellung")
        d.addItem(withTitle: "Vollbild ein/aus", action: #selector(vollbild), keyEquivalent: "f")
        d.addItem(withTitle: "Zur Quellenwahl", action: #selector(zurQuellenwahl), keyEquivalent: "b")
        d.addItem(withTitle: "Ton an/aus", action: #selector(tonUmschalten), keyEquivalent: "m")
        d.addItem(.separator())
        d.addItem(withTitle: "Fenster schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        dar.submenu = d
        NSApp.mainMenu = haupt
    }

    @objc func ueber() {
        let a = NSAlert()
        a.messageText = APP_NAME
        a.informativeText = "Fassung \(FASSUNG)\nSeriennummer \(SERIENNUMMER)\n\n\(COPYRIGHT)\nAlle Rechte vorbehalten.\n\nMacht den iMac zum Bildschirm für andere Geräte."
        a.runModal()
    }
    @objc func vollbild() { fenster.toggleFullScreen(nil) }
    @objc func zurQuellenwahl() { beendeBild() }
    @objc func tonUmschalten() {
        guard zeigtBild else { return }
        aufnahme.lautstaerke = aufnahme.lautstaerke > 0 ? 0 : 1
        bildAnsicht.melde(aufnahme.lautstaerke > 0 ? "Ton an" : "Ton aus", sekunden: 2)
    }

    /// true = Taste verbraucht
    func taste(_ e: NSEvent) -> Bool {
        guard zeigtBild, !e.modifierFlags.contains(.command) else { return false }
        switch e.keyCode {
        case 53: // esc
            if fenster.styleMask.contains(.fullScreen) { fenster.toggleFullScreen(nil) } else { beendeBild() }
            return true
        case 3: vollbild(); return true          // F
        case 46: tonUmschalten(); return true    // M
        default: return false
        }
    }

    // MARK: Startansicht

    func baueStart() {
        let titel = NSTextField(labelWithString: APP_NAME)
        titel.font = .systemFont(ofSize: 28, weight: .bold)
        titel.textColor = .white
        let unter = NSTextField(labelWithString: "Der iMac als Bildschirm für andere Geräte")
        unter.font = .systemFont(ofSize: 14)
        unter.textColor = NSColor(white: 1, alpha: 0.65)

        liste.orientation = .vertical
        liste.alignment = .leading
        liste.spacing = 10

        status.font = .systemFont(ofSize: 12)
        status.textColor = NSColor(calibratedRed: 1, green: 0.75, blue: 0.4, alpha: 1)
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.preferredMaxLayoutWidth = 560

        sofort.target = self
        sofort.action = #selector(sofortGeaendert)
        sofort.state = sofortZeigen ? .on : .off
        sofort.contentTintColor = .white

        let fuss = NSTextField(labelWithString: "\(COPYRIGHT) · Seriennummer \(SERIENNUMMER) · Fassung \(FASSUNG)")
        fuss.font = .systemFont(ofSize: 11)
        fuss.textColor = NSColor(white: 1, alpha: 0.45)

        let alles = NSStackView(views: [titel, unter, liste, status, sofort])
        alles.orientation = .vertical
        alles.alignment = .leading
        alles.spacing = 10
        alles.setCustomSpacing(22, after: unter)
        alles.setCustomSpacing(16, after: liste)
        alles.translatesAutoresizingMaskIntoConstraints = false
        fuss.translatesAutoresizingMaskIntoConstraints = false
        start.addSubview(alles)
        start.addSubview(fuss)
        NSLayoutConstraint.activate([
            alles.topAnchor.constraint(equalTo: start.topAnchor, constant: 52),
            alles.leadingAnchor.constraint(equalTo: start.leadingAnchor, constant: 36),
            alles.trailingAnchor.constraint(equalTo: start.trailingAnchor, constant: -36),
            liste.widthAnchor.constraint(equalTo: alles.widthAnchor),
            fuss.leadingAnchor.constraint(equalTo: start.leadingAnchor, constant: 36),
            fuss.bottomAnchor.constraint(equalTo: start.bottomAnchor, constant: -16),
            alles.bottomAnchor.constraint(lessThanOrEqualTo: fuss.topAnchor, constant: -12),
        ])
    }

    func fuelleListe() {
        liste.arrangedSubviews.forEach { liste.removeArrangedSubview($0); $0.removeFromSuperview() }
        var kacheln: [Kachel] = []
        let quellen = bildquellen()
        for g in quellen {
            let fmt = bestesFormat(g).map { formatText($0.0, $0.1) } ?? "Bild"
            let ton = passenderTon(zu: g) != nil ? "mit Ton" : "ohne Ton"
            kacheln.append(Kachel(titel: g.localizedName, unter: "HDMI/USB-Eingang · \(fmt) · \(ton)", zeichen: "cable.connector") { [weak self] in
                self?.zeige(g)
            })
        }
        if quellen.isEmpty {
            let k = Kachel(titel: "HDMI-Eingang: kein Aufnahmegerät angesteckt",
                           unter: "Für Fire TV, Laptop, Konsole: HDMI-USB-Aufnahmestecker an den iMac stecken – das Bild erscheint von selbst.",
                           zeichen: "cable.connector.slash") {}
            k.isEnabled = false
            k.alphaValue = 0.75
            kacheln.append(k)
        }
        if FileManager.default.fileExists(atPath: HP_RDP) {
            kacheln.append(Kachel(titel: "HP", unter: "Schreibtisch des HP über das Netz (Fernsitzung, ohne Kabel)", zeichen: "desktopcomputer") { [weak self] in
                if !NSWorkspace.shared.open(URL(fileURLWithPath: HP_RDP)) {
                    self?.status.stringValue = "Die Fernsitzung zum HP ließ sich nicht öffnen (\(HP_RDP))."
                }
            })
        }
        kacheln.append(Kachel(titel: "iPhone, iPad oder Mac",
                              unter: "Am Gerät: Kontrollzentrum › Bildschirmsynchronisierung › diesen iMac wählen (AirPlay)",
                              zeichen: "airplayvideo") {
            if let u = URL(string: AIRPLAY_EINSTELLUNG) { NSWorkspace.shared.open(u) }
        })
        for k in kacheln {
            liste.addArrangedSubview(k)
            k.widthAnchor.constraint(equalTo: liste.widthAnchor).isActive = true
        }
    }

    func zeigeStart() {
        zeigtBild = false
        fuelleListe()
        fenster.contentView = start
        fenster.title = APP_NAME
        if let w = wach { ProcessInfo.processInfo.endActivity(w); wach = nil }
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    @objc func sofortGeaendert() { sofortZeigen = sofort.state == .on }

    // MARK: Bild zeigen

    func zeige(_ g: AVCaptureDevice) {
        status.stringValue = ""
        erlaubnis(.video) { [weak self] ok in
            guard let self = self else { return }
            guard ok else {
                self.status.stringValue = "macOS erlaubt der App die Bildquelle nicht. Systemeinstellungen › Datenschutz & Sicherheit › Kamera › „\(APP_NAME)“ einschalten."
                return
            }
            let ton = passenderTon(zu: g)
            let weiter: (Bool) -> Void = { tonOk in
                self.aufnahme.starten(bild: g, ton: tonOk ? ton : nil) { fehler in
                    if let f = fehler {
                        self.status.stringValue = f
                        self.zeigeStart()
                        return
                    }
                    self.zeigtBild = true
                    self.fenster.contentView = self.bildAnsicht
                    self.fenster.title = "\(g.localizedName) – \(APP_NAME)"
                    self.fenster.makeFirstResponder(self.bildAnsicht)
                    self.wach = ProcessInfo.processInfo.beginActivity(
                        options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Bild von \(g.localizedName)")
                    if !self.fenster.styleMask.contains(.fullScreen) { self.fenster.toggleFullScreen(nil) }
                    var text = "\(g.localizedName) · \(self.aufnahme.beschreibung)"
                    text += (tonOk && ton != nil) ? " · Ton an" : " · ohne Ton"
                    self.bildAnsicht.melde(text + "   –   esc: zurück · F: Vollbild · M: Ton", sekunden: 6)
                }
            }
            if ton != nil { self.erlaubnis(.audio, weiter) } else { weiter(false) }
        }
    }

    func erlaubnis(_ art: AVMediaType, _ dann: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: art) {
        case .authorized: dann(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: art) { ok in DispatchQueue.main.async { dann(ok) } }
        default: dann(false)
        }
    }

    func beendeBild() {
        guard zeigtBild else { return }
        aufnahme.stoppen()
        if fenster.styleMask.contains(.fullScreen) { fenster.toggleFullScreen(nil) }
        zeigeStart()
    }

    // MARK: An- und Abstecken

    @objc func angesteckt(_ n: Notification) {
        DispatchQueue.main.async {
            guard let g = n.object as? AVCaptureDevice else { return }
            if !self.zeigtBild { self.fuelleListe() }
            // Nur echte Bildquellen, nie eingebaute Kamera oder iPhone.
            guard g.hasMediaType(.video), self.sofortZeigen, !self.zeigtBild,
                  bildquellen().contains(where: { $0.uniqueID == g.uniqueID }) else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.fenster.makeKeyAndOrderFront(nil)
            self.zeige(g)
        }
    }

    @objc func abgezogen(_ n: Notification) {
        DispatchQueue.main.async {
            guard let g = n.object as? AVCaptureDevice else { return }
            if self.zeigtBild, g.uniqueID == self.aufnahme.bild?.uniqueID {
                self.beendeBild()
                self.status.stringValue = "„\(g.localizedName)“ wurde abgezogen."
            } else if !self.zeigtBild {
                self.fuelleListe()
            }
        }
    }

    @objc func laufFehler(_ n: Notification) {
        DispatchQueue.main.async {
            guard self.zeigtBild else { return }
            self.beendeBild()
            self.status.stringValue = "Das Bild ist abgerissen. Gerät prüfen und erneut wählen."
        }
    }

    func windowWillClose(_ n: Notification) { aufnahme.stoppen() }
}

// MARK: - Werkzeuge für den Bau (ohne Fenster)

func diagnose() {
    print("\(APP_NAME) \(FASSUNG) · \(SERIENNUMMER)")
    print("Erlaubnis Bild: \(AVCaptureDevice.authorizationStatus(for: .video).rawValue) · Ton: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) (0 = noch nicht gefragt, 3 = erlaubt)")
    let alle = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera, .continuityCamera],
                                                mediaType: .video, position: .unspecified).devices
    let gewaehlt = Set(bildquellen().map { $0.uniqueID })
    print("Bildgeräte:")
    for g in alle {
        let f = bestesFormat(g).map { formatText($0.0, $0.1) } ?? "-"
        print("  [\(gewaehlt.contains(g.uniqueID) ? "Quelle" : "kein  ")] \(g.localizedName) · \(g.deviceType.rawValue) · \(f) · Ton: \(passenderTon(zu: g)?.localizedName ?? "-")")
    }
    print("Tongeräte:")
    for g in tonquellen() { print("  \(g.localizedName) · Anschluss \(g.transportType == USB ? "USB" : String(g.transportType))") }
    print("HP-Fernsitzung: \(FileManager.default.fileExists(atPath: HP_RDP) ? HP_RDP : "nicht gefunden")")
}

func maleSymbol(_ pfad: String) {
    let s = 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: s, pixelsHigh: s, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let rahmen = NSRect(x: 100, y: 100, width: 824, height: 824)
    let form = NSBezierPath(roundedRect: rahmen, xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.16, blue: 0.30, alpha: 1),
               ending: NSColor(calibratedRed: 0.03, green: 0.05, blue: 0.10, alpha: 1))!.draw(in: form, angle: -90)
    // Bildschirm
    let schirm = NSBezierPath(roundedRect: NSRect(x: 250, y: 420, width: 524, height: 330), xRadius: 34, yRadius: 34)
    NSColor.white.setStroke(); schirm.lineWidth = 34; schirm.stroke()
    NSColor(calibratedRed: 0.35, green: 0.70, blue: 1, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 290, y: 460, width: 444, height: 250), xRadius: 12, yRadius: 12).fill()
    NSColor.white.setFill()
    NSBezierPath(rect: NSRect(x: 482, y: 330, width: 60, height: 80)).fill()
    NSBezierPath(roundedRect: NSRect(x: 392, y: 300, width: 240, height: 34), xRadius: 17, yRadius: 17).fill()
    // Brücke
    let bogen = NSBezierPath()
    bogen.move(to: NSPoint(x: 250, y: 215))
    bogen.curve(to: NSPoint(x: 774, y: 215), controlPoint1: NSPoint(x: 400, y: 290), controlPoint2: NSPoint(x: 624, y: 290))
    NSColor(calibratedRed: 0.35, green: 0.70, blue: 1, alpha: 1).setStroke()
    bogen.lineWidth = 30; bogen.lineCapStyle = .round; bogen.stroke()
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pfad))
}

let args = CommandLine.arguments
if args.contains("--diagnose") { diagnose(); exit(0) }
if let i = args.firstIndex(of: "--symbol"), i + 1 < args.count { maleSymbol(args[i + 1]); exit(0) }

let app = NSApplication.shared
let programm = Programm()
if let i = args.firstIndex(of: "--probe"), i + 1 < args.count {
    // Baut die Startansicht ohne Fenster auf dem Bildschirm und legt sie als Bild ab (Prüfung nach dem Bau).
    programm.probe = true
    programm.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    let v = programm.start
    v.wantsLayer = true
    v.layer?.backgroundColor = programm.fenster.backgroundColor.cgColor
    v.layoutSubtreeIfNeeded()
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
    print("Ansicht \(Int(v.bounds.width)) × \(Int(v.bounds.height))")
    for k in programm.liste.arrangedSubviews {
        print("  Kachel \(k.accessibilityLabel() ?? "?") · \(Int(k.frame.width)) × \(Int(k.frame.height)) bei y \(Int(k.frame.minY))")
    }
    exit(0)
}
app.delegate = programm
app.setActivationPolicy(.regular)
app.run()
