import AppKit
import ApplicationServices

// MARK: - Wiedza o oknach zbierana w tle
//
// Systemowy spis okien (`CGWindowList`) odpowiada w 1-2 ms, ale nie da sie nim okna
// podniesc ani dowiedziec, czy jest zminimalizowane. To wie tylko sam program, przez
// Accessibility - a pytanie programu trwa tyle, ile ON ma ochote odpowiadac. Zmierzone
// 25.12.2026: Klyo Studio 58 ms, Finder 40 ms, Chrome 27 ms; program, ktory akurat
// czyta pamiec z dysku, potrafi milczec sekundami.
//
// Dlatego odpowiedzi zbieramy ZAWCZASU i w tle, kazdy program osobno, a ⌘⇥ bierze to,
// co juz wiadomo. Program, ktory milczy, nie opoznia nikogo: zostaje przy nim ostatnia
// znana odpowiedz.
//
// Druga korzysc jest cicha, a wieksza. Accessibility pytane zwyczajnie oddaje tylko okna
// z BIEZACEGO biurka, wiec po przeskoku program szukal okna od nowa (do szesciu pytan po
// 0,15 s). Uchwyt raz zdobyty dziala jednak dalej, a okna z pozostalych biurek da sie
// poznac po numerach - patrz `zInnychBiurek`. Po przeskoku nie ma juz czego szukac.
//
// Pol dotyka wylacznie glowny watek; kolejka robocza oddaje gotowe wyniki.

struct OknoAX {
    let uchwyt: AXUIElement
    let tytul: String
    let podrola: String?
    let zminimalizowane: Bool

    /// Palety narzedzi i dymki nie sa oknami, do ktorych ktokolwiek chce wracac.
    var pomocnicze: Bool {
        podrola == "AXFloatingWindow" || podrola == "AXSystemFloatingWindow"
    }
}

final class SpisAX {
    static let shared = SpisAX()

    private(set) var okna: [pid_t: [CGWindowID: OknoAX]] = [:]
    /// Okna, ktorym Accessibility nie podalo numeru - bez niego nie da sie ich
    /// dopasowac do spisu systemowego.
    private(set) var bezNumeru: [pid_t: [OknoAX]] = [:]
    /// Wolane, gdy w programie zmienilo sie okno z fokusem.
    var poZmianieFokusu: ((pid_t) -> Void)?

    /// Okna, ktorych szukalismy po numerach i ktorych nie ma jak znalezc. Drugi raz
    /// nie szukamy - trafia do spisu same, gdy czlowiek wejdzie na ich biurko.
    private var bezUchwytu: Set<CGWindowID> = []
    private var obserwatorzy: [pid_t: AXObserver] = [:]
    private var zakladane: Set<pid_t> = []
    private var wToku: Set<pid_t> = []
    private var jeszczeRaz: Set<pid_t> = []
    private var zaplanowane: Set<pid_t> = []
    private var czekajacy: [() -> Void] = []
    private var dziala = false
    private let kolejka = DispatchQueue(label: "pl.klyo.switcher.ax", qos: .userInitiated,
                                        attributes: .concurrent)

    /// Tyle czekamy na jedna odpowiedz programu. Czekamy w tle, wiec moze byc hojnie.
    private static let cierpliwosc: Float = 0.6

    func okno(_ numer: CGWindowID, pid: pid_t) -> OknoAX? { okna[pid]?[numer] }

    // MARK: Kiedy pytac

    /// Pierwszy spis i sluchanie zmian. Dalej pytamy tylko wtedy, gdy cos sie stalo:
    /// program wystartowal, wyszedl na wierzch, otworzyl okno albo zmienilo sie biurko.
    func start() {
        guard !dziala else { return }
        dziala = true
        let system = NSWorkspace.shared.notificationCenter
        system.addObserver(self, selector: #selector(programWystartowal(_:)),
                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        system.addObserver(self, selector: #selector(programNaWierzchu(_:)),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)
        system.addObserver(self, selector: #selector(programZakonczony(_:)),
                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        system.addObserver(self, selector: #selector(biurkoZmienione),
                           name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        odswiezWszystkie()
    }

    @objc private func programWystartowal(_ n: Notification) {
        guard let pid = SpisAX.pid(n) else { return }
        // Program tuz po starcie nie odpowiada na pytania - dajemy mu chwile.
        zaplanuj(pid, za: 1.0)
    }

    @objc private func programNaWierzchu(_ n: Notification) {
        guard let pid = SpisAX.pid(n) else { return }
        zaplanuj(pid, za: 0.08)
        poZmianieFokusu?(pid)
    }

    @objc private func programZakonczony(_ n: Notification) {
        guard let pid = SpisAX.pid(n) else { return }
        zapomnij(pid)
    }

    @objc private func biurkoZmienione() {
        odswiezWszystkie()
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { poZmianieFokusu?(pid) }
    }

    private static func pid(_ n: Notification) -> pid_t? {
        guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != getpid() else { return nil }
        return app.processIdentifier
    }

    /// Kilka zdarzen z jednego programu pod rzad daje jedno pytanie.
    private func zaplanuj(_ pid: pid_t, za czas: TimeInterval) {
        guard zaplanowane.insert(pid).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + czas) { [weak self] in
            self?.zaplanowane.remove(pid)
            self?.odswiez(pid)
        }
    }

    /// Pyta wszystkie zwykle programy naraz. `gotowe` przychodzi, gdy odpowie ostatni.
    func odswiezWszystkie(gotowe: (() -> Void)? = nil) {
        guard Permissions.accessibilityGranted else { gotowe?(); return }
        let nasz = getpid()
        let programy = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != nasz }
            .map(\.processIdentifier)
        let zywe = Set(programy)
        for pid in okna.keys where !zywe.contains(pid) { zapomnij(pid) }
        if let gotowe { czekajacy.append(gotowe) }
        programy.forEach(odswiez)
        oglosGdyCisza()
    }

    func odswiez(_ pid: pid_t) {
        guard Permissions.accessibilityGranted, pid != getpid() else { return }
        obserwuj(pid)
        // Program, ktory jeszcze nie odpowiedzial na poprzednie pytanie, nie dostaje
        // drugiego: zapytania do zawieszonego programu tylko by sie spietrzyly.
        guard wToku.insert(pid).inserted else { jeszczeRaz.insert(pid); return }
        let znane = bezUchwytu.union(okna[pid].map { Set($0.keys) } ?? [])
        kolejka.async { [weak self] in
            let odpowiedz = SpisAX.zapytaj(pid, znane: znane)
            DispatchQueue.main.async { self?.przyjmij(odpowiedz, pid: pid) }
        }
    }

    private func zapomnij(_ pid: pid_t) {
        okna.removeValue(forKey: pid)
        bezNumeru.removeValue(forKey: pid)
        zakladane.remove(pid)
        if let obserwator = obserwatorzy.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obserwator), .commonModes)
        }
    }

    private func przyjmij(_ odpowiedz: Odpowiedz?, pid: pid_t) {
        wToku.remove(pid)
        if let odpowiedz {
            // Dopisujemy, nie podmieniamy: okna z innych biurek nie przychodza w zwyklej
            // odpowiedzi, a ich uchwyty sa dalej dobre. Zamkniete wypadaja, bo nie ma ich
            // juz w spisie systemowym.
            var lista = okna[pid] ?? [:]
            lista.merge(odpowiedz.okna) { $1 }
            okna[pid] = lista.filter { odpowiedz.istniejace.contains($0.key) }
            bezNumeru[pid] = odpowiedz.bezNumeru
            bezUchwytu.formUnion(odpowiedz.nieznalezione)
            bezUchwytu.subtract(odpowiedz.okna.keys)
        }
        if jeszczeRaz.remove(pid) != nil { odswiez(pid) }
        oglosGdyCisza()
    }

    private func oglosGdyCisza() {
        guard wToku.isEmpty, !czekajacy.isEmpty else { return }
        let lista = czekajacy
        czekajacy = []
        lista.forEach { $0() }
    }

    // MARK: Sluchanie zmian w programie

    private static let zdarzeniaFokusu: Set<String> = [
        "AXFocusedWindowChanged", "AXMainWindowChanged", "AXApplicationActivated"
    ]
    private static let zdarzeniaListy = ["AXWindowCreated", "AXWindowMiniaturized", "AXWindowDeminiaturized"]

    private func obserwuj(_ pid: pid_t) {
        guard obserwatorzy[pid] == nil, zakladane.insert(pid).inserted else { return }
        kolejka.async { [weak self] in
            let obserwator = SpisAX.zaloz(pid)
            DispatchQueue.main.async {
                guard let self, self.zakladane.remove(pid) != nil else { return }
                // Program, ktory jeszcze wstaje, odmawia. Sprobujemy przy nastepnym pytaniu.
                guard let obserwator else { return }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obserwator), .commonModes)
                self.obserwatorzy[pid] = obserwator
            }
        }
    }

    /// Zapis na powiadomienia to rozmowa z programem, wiec tez idzie w tle.
    private static func zaloz(_ pid: pid_t) -> AXObserver? {
        let odbior: AXObserverCallback = { _, element, nazwa, _ in
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            SpisAX.shared.zdarzenie(nazwa as String, pid: pid)
        }
        var nowy: AXObserver?
        guard AXObserverCreate(pid, odbior, &nowy) == .success, let obserwator = nowy else { return nil }
        let program = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(program, cierpliwosc)
        var przyjete = 0
        for nazwa in zdarzeniaFokusu.sorted() + zdarzeniaListy {
            let wynik = AXObserverAddNotification(obserwator, program, nazwa as CFString, nil)
            if wynik == .success { przyjete += 1 }
            if wynik == .cannotComplete { break }
        }
        return przyjete > 0 ? obserwator : nil
    }

    private func zdarzenie(_ nazwa: String, pid: pid_t) {
        if SpisAX.zdarzeniaFokusu.contains(nazwa) { poZmianieFokusu?(pid) } else { zaplanuj(pid, za: 0.06) }
    }

    // MARK: Rozmowa z programem (kolejka robocza)

    private struct Odpowiedz {
        var okna: [CGWindowID: OknoAX] = [:]
        var bezNumeru: [OknoAX] = []
        /// Wszystkie okna programu znane systemowi w chwili pytania.
        var istniejace: Set<CGWindowID> = []
        var nieznalezione: Set<CGWindowID> = []
    }

    private static let pytania = [AXKey.title, AXKey.subrole, AXKey.minimized] as CFArray

    /// `nil`, gdy program nie odpowiedzial - to co innego niz „nie ma okien".
    private static func zapytaj(_ pid: pid_t, znane: Set<CGWindowID>) -> Odpowiedz? {
        let program = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(program, cierpliwosc)
        var surowe: CFTypeRef?
        guard AXUIElementCopyAttributeValue(program, AXKey.windows as CFString, &surowe) == .success,
              let lista = surowe as? [AXUIElement] else { return nil }
        var wynik = Odpowiedz()
        for uchwyt in lista {
            guard let okno = opisz(uchwyt) else { continue }
            let numer = axWindowID(uchwyt)
            if numer != 0 { wynik.okna[numer] = okno } else { wynik.bezNumeru.append(okno) }
        }
        let wszystkie = oknaProgramu(pid)
        wynik.istniejace = wszystkie.union(wynik.okna.keys)
        // Okno bez biurka jest schowane przez sam program (Chrome trzyma takie stale),
        // wiec nie ma czego szukac.
        let brakuje = wszystkie.subtracting(znane).subtracting(wynik.okna.keys)
            .filter { Spaces.space(of: $0) != nil }
        if !brakuje.isEmpty {
            let znalezione = zInnychBiurek(pid, szukane: brakuje)
            wynik.okna.merge(znalezione) { $1 }
            wynik.nieznalezione = brakuje.subtracting(znalezione.keys)
        }
        return wynik
    }

    /// Trzy cechy jednym pytaniem zamiast trzech rozmow z programem.
    private static func opisz(_ uchwyt: AXUIElement) -> OknoAX? {
        AXUIElementSetMessagingTimeout(uchwyt, cierpliwosc)
        var cechy: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(uchwyt, pytania, [], &cechy) == .success,
              let wartosci = cechy as? [Any], wartosci.count == 3 else { return nil }
        return OknoAX(uchwyt: uchwyt,
                      tytul: wartosci[0] as? String ?? "",
                      podrola: wartosci[1] as? String,
                      zminimalizowane: (wartosci[2] as? NSNumber)?.boolValue ?? false)
    }

    private static func oknaProgramu(_ pid: pid_t) -> Set<CGWindowID> {
        guard let spis = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        var wynik = Set<CGWindowID>()
        for wpis in spis where (wpis[kCGWindowOwnerPID as String] as? pid_t) == pid
            && (wpis[kCGWindowLayer as String] as? Int) == 0 {
            if let numer = wpis[kCGWindowNumber as String] as? CGWindowID { wynik.insert(numer) }
        }
        return wynik
    }

    // MARK: Okna z pozostalych biurek

    private typealias UtworzZTokenu = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private static let utworzZTokenu: UtworzZTokenu? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "_AXUIElementCreateWithRemoteToken") else { return nil }
        return unsafeBitCast(symbol, to: UtworzZTokenu.self)
    }()

    /// Okna, ktorych program sam nie oddal, bo stoja na innym biurku.
    ///
    /// Kazdy element programu ma kolejny numer, a okna powstaja wczesnie, wiec maja
    /// numery male. Pytamy po kolei, az znajdziemy wszystkie brakujace. Zmierzone
    /// 25.12.2026 na macOS 27: cztery okna Klyo Studio z trzech biurek w 132 ms, Chrome
    /// i Code w 60 ms - w tle i tylko wtedy, gdy pojawilo sie okno, ktorego nie znamy.
    private static func zInnychBiurek(_ pid: pid_t, szukane: Set<CGWindowID>) -> [CGWindowID: OknoAX] {
        guard let utworz = utworzZTokenu else { return [:] }
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
        var wynik: [CGWindowID: OknoAX] = [:]
        let koniec = CFAbsoluteTimeGetCurrent() + 0.35
        for numer in UInt64(0)..<2000 {
            if wynik.count == szukane.count || CFAbsoluteTimeGetCurrent() > koniec { break }
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: numer) { Data($0) })
            guard let element = utworz(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, 0.1)
            var podrola: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, AXKey.subrole as CFString, &podrola) == .success,
                  let nazwa = podrola as? String,
                  nazwa == AXKey.standardWindow || nazwa == AXKey.dialog else { continue }
            let okno = axWindowID(element)
            guard szukane.contains(okno), let opis = opisz(element) else { continue }
            wynik[okno] = opis
        }
        return wynik
    }
}
