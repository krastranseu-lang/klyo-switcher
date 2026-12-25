import AppKit
import ApplicationServices
import os

// MARK: - Postawienie KONKRETNEGO okna na wierzchu
//
// Kazde przelaczenie to ZLECENIE z numerem. Nowsze uniewaznia starsze na kazdym kroku:
// przed poleceniem dla okna, przed aktywacja programu i przed poprawka. Do 1.56 numerow
// nie bylo i dwa szybkie ⌘⇥ bily sie ze soba - starsze zlecenie sprawdzalo po 0,3 s, czy
// JEGO okno jest na wierzchu, widzialo okno wybrane pozniej i wyciagalo swoje z powrotem.
// W dzienniku wlasciciela widac to 25.12.2026 o 12:21:37 i 16:29:23.
//
// Nic tu nie czeka „na wszelki wypadek". Do 1.56 miedzy puszczeniem ⌘ a oknem stala
// przerwa 0,12 s, a po przeskoku na inne biurko trzy takie. Zamiast czekac, patrzymy co
// 25 ms, jak jest naprawde, i poprawiamy dopiero, gdy okna nie ma.
//
// Rozmowa z programem (Accessibility) idzie poza glownym watkiem. Program, ktory nie
// odpowiada, nie wstrzyma ani klawiatury, ani nastepnego przelaczenia.
//
// Niezmienniki:
//   - wynik SPRAWDZAMY po numerze okna, nigdy nie zakladamy, ze sie udalo,
//   - okna stojacego na innym biurku NIE DOTYKAMY, dopoki system nie potwierdzi, ze tam
//     jestesmy: podniesione wczesniej przychodzi do nas, zamiast zabrac nas do siebie.
//
// Pol dotyka wylacznie glowny watek.

enum Wierzch {
    /// Wywolywane WYLACZNIE po potwierdzonym przelaczeniu. Historia uzycia decyduje
    /// o kolejnosci kart, wiec zapisujemy fakt, a nie zamiar.
    static var poUdanymPrzelaczeniu: ((CGWindowID, pid_t) -> Void)?

    private struct Zlecenie {
        let numer: Int
        let okno: CGWindowID
        let pid: pid_t
        var uchwyt: AXUIElement?
        let zminimalizowane: Bool
        let poczatek = CFAbsoluteTimeGetCurrent()
        var przeskoki = 0
    }

    private struct Przeskok {
        let cel: SpaceID
        let poczatek = CFAbsoluteTimeGetCurrent()
        var ponowiony = false
        var zapasowy = false
    }

    private static var biezace: Zlecenie?
    private static var przeskok: Przeskok?
    /// Numer najnowszego zlecenia, czytany takze przez kolejke robocza.
    private static let najnowsze = OSAllocatedUnfairLock(initialState: 0)
    private static let kolejka = DispatchQueue(label: "pl.klyo.switcher.wierzch", qos: .userInteractive,
                                               attributes: .concurrent)
    private static let cierpliwosc: Float = 0.35

    /// Okno, na ktore wlasnie przechodzimy. Kolejne ⌘⇥ liczy od niego, a nie od okna,
    /// ktore za chwile zniknie: dwa szybkie nacisniecia wracaja tam, skad wyszly.
    static var wDrodze: (okno: CGWindowID, pid: pid_t)? {
        biezace.map { ($0.okno, $0.pid) }
    }

    /// Czlowiek wybral cos innego - starsze zlecenie nie ma juz nic do zrobienia.
    static func porzuc() {
        najnowsze.withLock { $0 &+= 1 }
        biezace = nil
    }

    private static func aktualne(_ z: Zlecenie) -> Bool { najnowsze.withLock { $0 } == z.numer }

    // MARK: Co jest na wierzchu

    /// Okno, do ktorego da sie wrocic: na zwyklej warstwie, widoczne i wieksze niz dymek.
    static func zwykleOkno(_ wpis: [String: Any]) -> Bool {
        guard (wpis[kCGWindowLayer as String] as? Int) == 0,
              (wpis[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { return false }
        guard let ramka = wpis[kCGWindowBounds as String] as? [String: Any],
              let szerokosc = ramka["Width"] as? Double, let wysokosc = ramka["Height"] as? Double else { return true }
        return szerokosc >= 96 && wysokosc >= 64
    }

    /// Okna widoczne na ekranie, od wierzchu. Pytamy spis systemowy, bo tylko on zna
    /// kolejnosc rysowania - `frontmostApplication` mowi o PROGRAMIE.
    private static func naEkranie() -> [(okno: CGWindowID, pid: pid_t)] {
        guard let lista = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return [] }
        return lista.compactMap { wpis in
            guard zwykleOkno(wpis), let numer = wpis[kCGWindowNumber as String] as? CGWindowID,
                  let pid = wpis[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            return (numer, pid)
        }
    }

    /// Numer okna na samym wierzchu; z `pid` - wierzchnie okno tego programu.
    static func czoloOkna(pid: pid_t? = nil) -> CGWindowID? {
        naEkranie().first { pid == nil || $0.pid == pid }?.okno
    }

    // MARK: Zlecenie

    static func przelacz(okno: CGWindowID, pid: pid_t, uchwyt: AXUIElement?, zminimalizowane: Bool) {
        let numer = najnowsze.withLock { stan -> Int in stan &+= 1; return stan }
        let z = Zlecenie(numer: numer, okno: okno, pid: pid,
                         uchwyt: uchwyt ?? SpisAX.shared.okno(okno, pid: pid)?.uchwyt,
                         zminimalizowane: zminimalizowane)
        if let app = NSRunningApplication(processIdentifier: pid), app.isHidden { app.unhide() }

        guard okno != 0 else {
            // Okno bez numeru: nie ma czego sprawdzic ani na ktorym biurku stoi.
            biezace = nil
            wskaz(z) { WindowActivator.activateApp(pid: pid) }
            poUdanymPrzelaczeniu?(0, pid)
            return
        }
        biezace = z
        // Trwa przejscie na inne biurko, zlecone przed chwila. Pytanie „gdzie jestesmy"
        // dostaloby teraz odpowiedz sprzed przejscia, wiec czekamy na jego koniec -
        // `pilnujPrzeskoku` samo podejmie najnowsze zlecenie.
        if przeskok == nil { idz(z) }
    }

    /// Droga zalezy od tego, czy okno stoi na biurku, na ktore patrzy czlowiek.
    private static func idz(_ z: Zlecenie) {
        guard aktualne(z) else { return }
        let mapa = Spaces.map()
        if mapa.isAvailable, let biurko = Spaces.space(of: z.okno), !mapa.current.contains(biurko) {
            if z.przeskoki < 2 { przejdz(z, na: biurko, mapa: mapa) } else { zakoncz(z, udane: false, proba: 0) }
        } else {
            podnies(z, proba: 1)
        }
    }

    // MARK: To samo biurko

    /// Po ilu sekundach od polecenia zakladamy, ze trzeba je powtorzyc.
    private static let cierpliwoscProby: [Double] = [0.12, 0.25, 0.45]

    private static func podnies(_ z: Zlecenie, proba: Int) {
        guard aktualne(z) else { return }
        // Serwer okien umie wystawic jedno konkretne okno i nie pyta przy tym programu
        // o zdanie - dziala wiec takze wtedy, gdy program akurat nie odpowiada.
        WindowFocus.bring(windowID: z.okno, pid: z.pid)
        // Program musi sam wiedziec, ktore z jego okien jest glowne - inaczej klawiatura
        // trafia do poprzedniego. Dopiero po tym zwykla aktywacja: w odwrotnej kolejnosci
        // macOS wynosi na wierzch WSZYSTKIE okna programu.
        wskaz(z) {
            guard aktualne(z), proba > 1 || !naWierzchu(z) else { return }
            WindowActivator.activateApp(pid: z.pid)
        }
        pilnuj(z, proba: proba, do: CFAbsoluteTimeGetCurrent() + cierpliwoscProby[proba - 1])
    }

    private static func wskaz(_ z: Zlecenie, potem: @escaping () -> Void) {
        guard let uchwyt = z.uchwyt else { potem(); return }
        kolejka.async {
            guard z.okno == 0 || aktualne(z) else { return }
            let program = AXUIElementCreateApplication(z.pid)
            AXUIElementSetMessagingTimeout(program, cierpliwosc)
            AXUIElementSetMessagingTimeout(uchwyt, cierpliwosc)
            if z.zminimalizowane {
                AXUIElementSetAttributeValue(uchwyt, AXKey.minimized as CFString, kCFBooleanFalse)
            }
            // Pierwsza odmowa z powodu ciszy konczy rozmowe: kolejne pytania do programu,
            // ktory nie odpowiada, tylko opoznilyby wszystko o nastepne 0,35 s.
            let wynik = AXUIElementSetAttributeValue(uchwyt, AXKey.main as CFString, kCFBooleanTrue)
            if wynik != .cannotComplete, z.okno == 0 || aktualne(z) {
                AXUIElementSetAttributeValue(program, AXKey.focusedWindow as CFString, uchwyt)
                AXUIElementPerformAction(uchwyt, AXKey.raise as CFString)
            }
            DispatchQueue.main.async(execute: potem)
        }
    }

    private static func naWierzchu(_ z: Zlecenie) -> Bool {
        czoloOkna() == z.okno && NSWorkspace.shared.frontmostApplication?.processIdentifier == z.pid
    }

    private static func pilnuj(_ z: Zlecenie, proba: Int, do koniec: CFAbsoluteTime) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
            guard aktualne(z) else { return }
            if naWierzchu(z) { zakoncz(z, udane: true, proba: proba); return }
            guard CFAbsoluteTimeGetCurrent() > koniec else { pilnuj(z, proba: proba, do: koniec); return }

            // Nad wybranym oknem stoi inne okno TEGO SAMEGO programu, na przyklad pytanie
            // o zapis. Program jest na wierzchu i pokazuje to, co chcial pokazac.
            let widoczne = naEkranie()
            if proba > 1, widoczne.first?.pid == z.pid, widoczne.contains(where: { $0.okno == z.okno }) {
                zakoncz(z, udane: true, proba: proba)
                return
            }
            guard proba < cierpliwoscProby.count else { zakoncz(z, udane: false, proba: proba); return }
            var nastepne = z
            if nastepne.uchwyt == nil { nastepne.uchwyt = SpisAX.shared.okno(z.okno, pid: z.pid)?.uchwyt }
            // Okno wyjete z Docka potrafi stanac na biurku, z ktorego je schowano.
            let mapa = Spaces.map()
            if mapa.isAvailable, let biurko = Spaces.space(of: z.okno), !mapa.current.contains(biurko) {
                idz(nastepne)
            } else {
                podnies(nastepne, proba: proba + 1)
            }
        }
    }

    private static func zakoncz(_ z: Zlecenie, udane: Bool, proba: Int) {
        guard aktualne(z) else { return }
        biezace = nil
        let ms = Int((CFAbsoluteTimeGetCurrent() - z.poczatek) * 1000)
        DziennikBiurek.zapisz("okno \(z.okno) (pid \(z.pid)): \(udane ? "UDANE" : "NIEUDANE") po \(ms) ms"
            + " (proba \(proba)\(z.przeskoki > 0 ? ", przez inne biurko" : "")\(z.uchwyt == nil ? ", bez uchwytu" : ""))")
        if udane {
            poUdanymPrzelaczeniu?(z.okno, z.pid)
            return
        }
        // Cisza w tym miejscu wyglada jak usterka przelacznika.
        let nazwa = NSRunningApplication(processIdentifier: z.pid)?.localizedName ?? "Program"
        ToastPresenter.shared.show("\(nazwa) teraz nie odpowiada", symbol: "hourglass")
    }

    // MARK: Inne biurko
    //
    // PRZENOSIMY CZLOWIEKA, NIGDY OKNO - decyzja wlasciciela projektu po tym, jak dawna
    // wersja porozrzucala mu okna po biurkach. Przejscie wykonuje sam macOS swoim skrotem
    // „Przelacz na Biurko N"; biurka bez numeru (pelny ekran) przelacza serwer okien.

    private static func przejdz(_ z: Zlecenie, na cel: SpaceID, mapa: SpaceMap) {
        var w = z
        w.przeskoki += 1
        biezace = w
        przeskok = Przeskok(cel: cel)
        let zrodlo = mapa.current.first
        let poprzedni = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let numer = mapa.desktopNumbers[cel]
        if numer == nil || !SkrotyBiurekSystemu.przejdzNaBiurko(numer: numer!) {
            WindowFocus.bring(windowID: z.okno, pid: z.pid)
        }
        pilnujPrzeskoku(numer: numer, zrodlo: zrodlo, poprzedni: poprzedni, pid: z.pid)
    }

    private static func pilnujPrzeskoku(numer: Int?, zrodlo: SpaceID?, poprzedni: pid_t?, pid: pid_t) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            guard var p = przeskok else { return }
            if Spaces.map().current.contains(p.cel) {
                przeskok = nil
                // Przeskok zapisuje nasz wybor jako „program na wierzchu" takze na biurku,
                // z ktorego wyszlismy. Bez cofniecia tego po powrocie czekaloby tam inne okno.
                if let zrodlo, let poprzedni, poprzedni != pid {
                    WindowFocus.przywrocPoprzednieBiurko(space: zrodlo, pid: poprzedni)
                }
                if let z = biezace { idz(z) }
                return
            }
            let minelo = CFAbsoluteTimeGetCurrent() - p.poczatek
            if minelo > 0.5, !p.ponowiony {
                p.ponowiony = true
                przeskok = p
                if let numer { SkrotyBiurekSystemu.przejdzNaBiurko(numer: numer, spokojnie: true) }
            } else if minelo > 1.1, !p.zapasowy {
                p.zapasowy = true
                przeskok = p
                WindowActivator.activateApp(pid: pid)
            } else if minelo > 1.9 {
                przeskok = nil
                guard let z = biezace else { return }
                biezace = nil
                DziennikBiurek.zapisz("okno \(z.okno): biurko \(p.cel) NIE potwierdzone. \(DziennikBiurek.stanBiurek())")
                ToastPresenter.shared.show("macOS nie przeszedł na biurko z tym oknem", symbol: "rectangle.on.rectangle")
                return
            }
            pilnujPrzeskoku(numer: numer, zrodlo: zrodlo, poprzedni: poprzedni, pid: pid)
        }
    }
}
