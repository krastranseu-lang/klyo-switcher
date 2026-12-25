import AppKit
import ApplicationServices

// Reka na Macu, ktora prowadzi telefon: klikniecia, przewijanie, pisanie i rozmiar okna.
//
// Kazdy ruch trafia do okna, ktore telefon oglada. Jesli to okno nie jest na wierzchu,
// najpierw wychodzi na wierzch (tym samym silnikiem co ⌘Tab), a ruchy czekaja w kolejce -
// inaczej klikniecie wpadloby w to, co akurat je zaslania.

final class SterowaniePilota {
    let okno: CGWindowID
    private let pid: pid_t
    private var kolejka: [() -> Void] = []
    private var czekam = false
    private var przedDopasowaniem: CGRect?
    private let zrodlo = CGEventSource(stateID: .combinedSessionState)

    /// Zero to caly ekran: wtedy nic nie wychodzi na wierzch, klika sie w to, co widac.
    init(okno: CGWindowID, pid: pid_t) { (self.okno, self.pid) = (okno, pid) }

    // MARK: Kolejka

    private var naWierzchu: Bool { okno == 0 || Wierzch.czoloOkna() == okno }

    private func wykonaj(_ ruch: @escaping () -> Void) {
        if kolejka.isEmpty, !czekam, naWierzchu { return ruch() }
        kolejka.append(ruch)
        guard !czekam else { return }
        czekam = true
        Wierzch.przelacz(okno: okno, pid: pid, uchwyt: nil, zminimalizowane: SpisAX.shared.okno(okno, pid: pid)?.zminimalizowane ?? false)
        czekaj(do: CFAbsoluteTimeGetCurrent() + 2.2)
    }

    private func czekaj(do koniec: Double) {
        if naWierzchu {
            czekam = false
            let gotowe = kolejka
            kolejka = []
            // Okno wlasnie wyszlo na wierzch. Jedna klatka zwloki, zeby program zdazyl to zauwazyc.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { gotowe.forEach { $0() } }
        } else if CFAbsoluteTimeGetCurrent() > koniec {
            // Lepiej zgubic klikniecie, niz trafic nim w obce okno.
            (czekam, kolejka) = (false, [])
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.czekaj(do: koniec) }
        }
    }

    private func punkt(_ x: Double, _ y: Double) -> CGPoint? {
        guard x.isFinite, y.isFinite else { return nil }
        let ramka = okno == 0 ? CGDisplayBounds(CGMainDisplayID()) : ObrazOkna.ramka(okno)
        guard let r = ramka else { return nil }
        // Skrajny piksel nalezy juz do sasiedniego okna albo do krawedzi zmiany rozmiaru.
        return CGPoint(x: min(max(r.minX + x * r.width, r.minX + 1), r.maxX - 2),
                       y: min(max(r.minY + y * r.height, r.minY + 1), r.maxY - 2))
    }

    // MARK: Mysz

    func dotyk(_ ruch: RuchPilota, x: Double, y: Double) {
        wykonaj { [self] in
            guard let p = punkt(x, y) else { return }
            switch ruch {
            case .klik: mysz(.mouseMoved, p); klik(p, .left, 1)
            // Pierwsze dotkniecie juz bylo klikniecem, telefon wysyla je bez czekania na drugie.
            case .dwuklik: klik(p, .left, 2)
            case .prawy: mysz(.mouseMoved, p); klik(p, .right, 1)
            case .nacisnij: mysz(.mouseMoved, p); mysz(.leftMouseDown, p, ktory: 1)
            case .przesun: mysz(.leftMouseDragged, p, ktory: 1)
            case .pusc: mysz(.leftMouseUp, p, ktory: 1)
            }
        }
    }

    private func klik(_ p: CGPoint, _ przycisk: CGMouseButton, _ ktory: Int64) {
        mysz(przycisk == .left ? .leftMouseDown : .rightMouseDown, p, przycisk, ktory: ktory)
        mysz(przycisk == .left ? .leftMouseUp : .rightMouseUp, p, przycisk, ktory: ktory)
    }

    private func mysz(_ typ: CGEventType, _ p: CGPoint, _ przycisk: CGMouseButton = .left, ktory: Int64 = 0) {
        let z = CGEvent(mouseEventSource: zrodlo, mouseType: typ, mouseCursorPosition: p, mouseButton: przycisk)
        z?.flags = []
        z?.setIntegerValueField(.mouseEventClickState, value: ktory)
        Wklejanie.oznacz(z)
        z?.post(tap: .cghidEventTap)
    }

    func przewin(x: Double, y: Double, dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        wykonaj { [self] in
            guard let p = punkt(x, y) else { return }
            // Przewijanie trafia tam, gdzie jest kursor, wiec kursor musi byc nad oknem.
            if let teraz = CGEvent(source: nil)?.location, abs(teraz.x - p.x) > 2 || abs(teraz.y - p.y) > 2 { mysz(.mouseMoved, p) }
            let z = CGEvent(scrollWheelEvent2Source: zrodlo, units: .pixel, wheelCount: 2,
                            wheel1: Int32(max(-4000, min(4000, dy))), wheel2: Int32(max(-4000, min(4000, dx))), wheel3: 0)
            z?.location = p
            z?.flags = []
            Wklejanie.oznacz(z)
            z?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Klawiatura

    private static let kody: [KlawiszPilota: CGKeyCode] = [
        .enter: 36, .escape: 53, .tab: 48, .usun: 51, .lewo: 123, .prawo: 124, .dol: 125, .gora: 126,
        .spacja: 49, .stronaWGore: 116, .stronaWDol: 121, .poczatek: 115, .koniec: 119
    ]

    func klawisz(_ klawisz: KlawiszPilota, _ modyfikatory: [ModyfikatorPilota]) {
        wykonaj { [self] in nacisnij(SterowaniePilota.kody[klawisz]!, flagi(modyfikatory)) }
    }

    /// Skrot z litera, na przyklad ⌘Z.
    func skrot(_ znak: String, _ modyfikatory: [ModyfikatorPilota]) {
        guard znak.count == 1, let kod = KeyNames.kod(znaku: znak) else { return }
        wykonaj { [self] in nacisnij(CGKeyCode(kod), flagi(modyfikatory)) }
    }

    private func flagi(_ m: [ModyfikatorPilota]) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.cmd) { f.insert(.maskCommand) }
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.alt) { f.insert(.maskAlternate) }
        if m.contains(.ctrl) { f.insert(.maskControl) }
        return f
    }

    private func nacisnij(_ kod: CGKeyCode, _ flagi: CGEventFlags) {
        for wDol in [true, false] {
            let z = CGEvent(keyboardEventSource: zrodlo, virtualKey: kod, keyDown: wDol)
            z?.flags = flagi
            Wklejanie.oznacz(z)
            z?.post(tap: .cghidEventTap)
        }
    }

    /// Krotki tekst wpisuje znak po znaku, dlugi wkleja. Znak konca wiersza wpisany jak litera
    /// bylby w rozmowie z agentem Enterem i wyslalby polowe wiadomosci.
    func tekst(_ tekst: String) {
        let tekst = String(tekst.prefix(100_000))
        guard !tekst.isEmpty else { return }
        wykonaj { [self] in
            if tekst.utf16.count > 80 || tekst.contains(where: \.isNewline) { return wklej(tekst) }
            let znaki = Array(tekst)
            var i = 0
            while i < znaki.count {
                // Zdarzenie przenosi najwyzej 20 jednostek, a znak zlozony (emoji) nie moze sie rozciac.
                var kawalek = ""
                while i < znaki.count, (kawalek + String(znaki[i])).utf16.count <= 20 || kawalek.isEmpty {
                    kawalek.append(znaki[i]); i += 1
                }
                let jednostki = Array(kawalek.utf16)
                for wDol in [true, false] {
                    let z = CGEvent(keyboardEventSource: zrodlo, virtualKey: 0, keyDown: wDol)
                    z?.flags = []
                    z?.keyboardSetUnicodeString(stringLength: jednostki.count, unicodeString: jednostki)
                    Wklejanie.oznacz(z)
                    z?.post(tap: .cghidEventTap)
                }
            }
        }
    }

    /// Wkleja i oddaje schowkowi to, co w nim bylo. Tekst z telefonu nie trafia do historii.
    private func wklej(_ tekst: String) {
        let schowek = NSPasteboard.general
        let bylo = (schowek.pasteboardItems ?? []).map { wpis -> NSPasteboardItem in
            let kopia = NSPasteboardItem()
            for typ in wpis.types { if let dane = wpis.data(forType: typ) { kopia.setData(dane, forType: typ) } }
            return kopia
        }
        schowek.clearContents()
        schowek.setString(tekst, forType: .string)
        schowek.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        HistoriaSchowka.shared.pominBiezacy()
        let nasz = schowek.changeCount
        Wklejanie.wyslijSkrotWklejenia()
        // Enter zaraz po wklejeniu wyslalby pusta wiadomosc: program musi zdazyc przeczytac schowek.
        czekam = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.czekaj(do: CFAbsoluteTimeGetCurrent() + 1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            guard schowek.changeCount == nasz else { return }
            schowek.clearContents()
            if !bylo.isEmpty { schowek.writeObjects(bylo) }
            HistoriaSchowka.shared.pominBiezacy()
        }
    }

    func wklejUlubiony(_ id: UUID) {
        guard let wpis = HistoriaSchowka.shared.ulubione.first(where: { $0.id == id && !$0.wrazliwy }) else { return }
        wykonaj { [self] in
            guard HistoriaSchowka.shared.wstawDoSchowka(wpis) else { return }
            Wklejanie.wyslijSkrotWklejenia()
            self.czekam = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.czekaj(do: CFAbsoluteTimeGetCurrent() + 1) }
        }
    }

    // MARK: Rozmiar okna

    /// Ustawia okno w proporcjach telefonu. Program uklada wtedy tresc w waska kolumne, wiec
    /// litery na telefonie sa duze bez powiekszania. Zwraca, czy sie udalo.
    func dopasuj(szerokosc: Int, wysokosc: Int) -> Bool {
        guard okno != 0, szerokosc > 100, wysokosc > 100, let uchwyt = SpisAX.shared.okno(okno, pid: pid)?.uchwyt,
              let teraz = ObrazOkna.ramka(okno) else { return false }
        let ekran = NSScreen.screens.first { $0.frame.contains(CGPoint(x: teraz.midX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - teraz.midY)) } ?? NSScreen.main
        guard let ekran, let pierwszy = NSScreen.screens.first else { return false }
        let pole = CGRect(x: ekran.visibleFrame.minX, y: pierwszy.frame.maxY - ekran.visibleFrame.maxY,
                          width: ekran.visibleFrame.width, height: ekran.visibleFrame.height)
        let proporcja = Double(wysokosc) / Double(szerokosc)
        var s = proporcja > 1 ? 520.0 : 900.0, w = s * proporcja
        if w > pole.height { (s, w) = (pole.height / proporcja, pole.height) }
        if s > pole.width { (s, w) = (pole.width, pole.width * proporcja) }
        if przedDopasowaniem == nil { przedDopasowaniem = teraz }
        let x = min(max(teraz.midX - s / 2, pole.minX), pole.maxX - s)
        ustaw(uchwyt, CGRect(x: x, y: pole.minY, width: s, height: w))
        return true
    }

    func przywrocRozmiar() {
        guard let bylo = przedDopasowaniem, let uchwyt = SpisAX.shared.okno(okno, pid: pid)?.uchwyt else { return }
        przedDopasowaniem = nil
        ustaw(uchwyt, bylo)
    }

    var dopasowane: Bool { przedDopasowaniem != nil }

    /// Rozmiar, miejsce i jeszcze raz rozmiar: przy krawedzi ekranu program potrafi przyciac
    /// okno, zanim zdazy sie przesunac.
    private func ustaw(_ uchwyt: AXUIElement, _ ramka: CGRect) {
        var miejsce = ramka.origin, rozmiar = ramka.size
        guard let m = AXValueCreate(.cgPoint, &miejsce), let r = AXValueCreate(.cgSize, &rozmiar) else { return }
        DispatchQueue.global(qos: .userInteractive).async {
            AXUIElementSetMessagingTimeout(uchwyt, 0.5)
            AXUIElementSetAttributeValue(uchwyt, kAXSizeAttribute as CFString, r)
            AXUIElementSetAttributeValue(uchwyt, kAXPositionAttribute as CFString, m)
            AXUIElementSetAttributeValue(uchwyt, kAXSizeAttribute as CFString, r)
        }
    }
}
