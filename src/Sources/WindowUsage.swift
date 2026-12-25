import AppKit
import ApplicationServices

/// Pamiec kolejnosci uzywania okien - to, czego brakowalo, zeby przelacznik zachowywal sie
/// jak Alt+Tab w Windows: pierwsza pozycja to okno biezace, druga to poprzednie, dalej
/// coraz starsze. Spis systemowy `CGWindowList` podaje kolejnosc rysowania na ekranie,
/// a nie kolejnosc uzywania - dla okien z innych pulpitow i zminimalizowanych sa to
/// zupelnie rozne rzeczy.
final class WindowUsageTracker {
    private var sequence: [CGWindowID: UInt64] = [:]
    private var owner: [CGWindowID: pid_t] = [:]
    private var counter: UInt64 = 0
    private var pendingBump: DispatchWorkItem?

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appTerminated(_:)),
            name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        // Aktywacje programow i zmiany okna w ich srodku zbiera `SpisAX`.
        SpisAX.shared.poZmianieFokusu = { [weak self] pid in self?.scheduleBump(pid: pid) }
        seedFromScreenOrder()
    }

    // MARK: - Odczyt

    /// Wieksza wartosc = uzywane pozniej. `nil` oznacza okno, ktorego jeszcze nie widzielismy.
    func order(for windowID: CGWindowID) -> UInt64? {
        guard windowID != 0 else { return nil }
        return sequence[windowID]
    }

    /// Najswiezsze okno danej aplikacji - uzywane przy sortowaniu kart przegladarki,
    /// ktore nie maja wlasnego identyfikatora okna systemowego.
    func appOrder(for pid: pid_t) -> UInt64? {
        var best: UInt64?
        for (windowID, windowOwner) in owner where windowOwner == pid {
            guard let value = sequence[windowID] else { continue }
            if best == nil || value > best! { best = value }
        }
        return best
    }

    // MARK: - Zapis

    func bump(windowID: CGWindowID, pid: pid_t) {
        guard windowID != 0 else { return }
        counter &+= 1
        sequence[windowID] = counter
        owner[windowID] = pid
        pruneIfNeeded()
    }

    /// Potwierdzone przelaczenie z naszej listy. Karta przegladarki i okno bez numeru
    /// nie mowia, ktore okno wyszlo na wierzch - to odczytamy za chwile z ekranu.
    func noteSelection(windowID: CGWindowID, pid: pid_t) {
        if windowID != 0 {
            bump(windowID: windowID, pid: pid)
        } else {
            scheduleBump(pid: pid, delay: 0.25)
        }
    }

    private func pruneIfNeeded() {
        guard sequence.count > 400 else { return }
        // Zostawiamy dwiescie najswiezszych - reszta i tak nigdy nie trafi na widoczna liste.
        let keep = sequence.sorted { $0.value > $1.value }.prefix(200)
        sequence = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        owner = owner.filter { sequence[$0.key] != nil }
    }

    /// Przy starcie nie mamy historii, wiec bierzemy to, co widac na ekranie:
    /// okno na spodzie dostaje najstarszy numer, okno na wierzchu najswiezszy.
    private func seedFromScreenOrder() {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        var entries: [(CGWindowID, pid_t)] = []
        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let number = entry[kCGWindowNumber as String] as? CGWindowID else { continue }
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t else { continue }
            entries.append((number, pid))
        }
        for (number, pid) in entries.reversed() {
            bump(windowID: number, pid: pid)
        }
    }

    // MARK: - Zdarzenia

    @objc private func appTerminated(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        let dead = owner.filter { $0.value == pid }.map { $0.key }
        for windowID in dead {
            sequence.removeValue(forKey: windowID)
            owner.removeValue(forKey: windowID)
        }
    }

    /// Kolejnosc okien na ekranie uklada sie chwile po zmianie fokusu, wiec patrzymy na nia
    /// z malym opoznieniem. Kolejne zdarzenia kasuja poprzednie sprawdzenie.
    ///
    /// Liczy sie tylko program, ktory NAPRAWDE jest na wierzchu: programy w tle tez zmieniaja
    /// swoje okno glowne (przegladarka po wczytaniu strony, edytor po zapisie) i dawniej
    /// wskakiwaly przez to na poczatek listy, choc nikt do nich nie zagladal.
    private func scheduleBump(pid: pid_t, delay: TimeInterval = 0.05) {
        pendingBump?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // Nasze wlasne przelaczenie zapisze sie samo, gdy zostanie potwierdzone.
            guard Wierzch.wDrodze == nil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let okno = Wierzch.czoloOkna(pid: pid) else { return }
            self?.bump(windowID: okno, pid: pid)
        }
        pendingBump = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// MARK: - Akcje na oknach

enum WindowActions {
    /// Rozmowa z programem idzie w tle: pytanie „zapisac zmiany?" potrafi wstrzymac
    /// odpowiedz, dopoki ktos na nie nie odpowie.
    private static let kolejka = DispatchQueue(label: "pl.klyo.switcher.akcje", qos: .userInitiated,
                                               attributes: .concurrent)

    /// Zamkniecie okna to nacisniecie jego czerwonej kropki - dokladnie to samo,
    /// co zrobilby uzytkownik, wiec aplikacja zdazy zapytac o niezapisane zmiany.
    static func close(_ item: SwitcherItem) {
        let uchwyt: AXUIElement?
        switch item.target {
        case .browserTab(let tab):
            kolejka.async { closeBrowserTab(tab) }
            return
        case .window(let window): uchwyt = window
        case .processWindow(let numer): uchwyt = SpisAX.shared.okno(numer, pid: item.pid)?.uchwyt
        }
        guard let uchwyt else { return }
        kolejka.async {
            AXUIElementSetMessagingTimeout(uchwyt, 1.0)
            guard let przycisk = axElement(uchwyt, "AXCloseButton") else { return }
            AXUIElementPerformAction(przycisk, "AXPress" as CFString)
        }
    }

    @discardableResult
    private static func closeBrowserTab(_ tab: BrowserTab) -> Bool {
        guard let definition = BrowserSupport.definition(for: tab.bundleID) else { return false }
        let source: String
        switch definition.kind {
        case .chromium:
            source = """
            tell application id "\(definition.bundleID)"
                close (tab \(tab.tabIndex) of (first window whose id is \(tab.windowID)))
            end tell
            """
        case .safari:
            source = """
            tell application id "\(definition.bundleID)"
                close (tab \(tab.tabIndex) of (first window whose id is \(tab.windowID)))
            end tell
            """
        }
        guard let script = NSAppleScript(source: source) else { return false }
        var errorInfo: NSDictionary?
        _ = script.executeAndReturnError(&errorInfo)
        return errorInfo == nil
    }

    /// Zwykle zakonczenie aplikacji - takie samo jak ⌘Q w jej wlasnym menu (aplikacja
    /// zdazy zapytac o niezapisane zmiany). `force` to odpowiednik "Wymus koniec" -
    /// tylko na wyrazne zyczenie (⌥ razem z Q), bo pomija zapis.
    @discardableResult
    static func quitApplication(pid: pid_t, force: Bool = false) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return force ? app.forceTerminate() : app.terminate()
    }
}

// MARK: - Ulubione: do czego naprawde wracasz

/// Liczy, jak czesto wybierasz poszczegolne programy, i wskazuje trzy ulubione.
///
/// Licznik jest TRWALY (przezywa restart) i prowadzony per program, nie per okno:
/// okna powstaja i znikaja, a przyzwyczajenie zostaje przy programie. Dzieki temu
/// nowo otwarte okno Chrome od razu dostaje gwiazdke, jesli do Chrome wracasz
/// najczesciej.
///
/// Stare wybory tanieja: co 500 wyborow wszystkie liczniki sa polowione. Bez tego
/// program uzywany intensywnie przez jeden tydzien zostalby „ulubionym" na zawsze,
/// a lista przestalaby odpowiadac temu, jak pracujesz TERAZ.
enum Ulubione {
    private static let kluczLicznikow = "ulubione.liczniki"
    private static let kluczSumy = "ulubione.suma"
    private static let progPolowienia = 500
    private static let ile = 3

    /// Kolejnosc miejsca: 0 = najczesciej wybierany, 1 = drugi, 2 = trzeci.
    /// `nil`, gdy program nie miesci sie w pierwszej trojce.
    static func miejsce(programu identyfikator: String) -> Int? {
        czolowka().firstIndex(of: identyfikator)
    }

    static func zapiszWybor(identyfikator: String) {
        guard !identyfikator.isEmpty else { return }
        var liczniki = UserDefaults.standard.dictionary(forKey: kluczLicznikow) as? [String: Int] ?? [:]
        liczniki[identyfikator, default: 0] += 1

        var suma = UserDefaults.standard.integer(forKey: kluczSumy) + 1
        if suma >= progPolowienia {
            // Polowienie zamiast kasowania: program, do ktorego wracales przez rok,
            // nie znika z listy po tygodniu przerwy - tylko traci przewage.
            for (klucz, wartosc) in liczniki {
                let nowa = wartosc / 2
                if nowa > 0 { liczniki[klucz] = nowa } else { liczniki.removeValue(forKey: klucz) }
            }
            suma = 0
        }
        UserDefaults.standard.set(liczniki, forKey: kluczLicznikow)
        UserDefaults.standard.set(suma, forKey: kluczSumy)
        pamiec = nil
    }

    /// Pierwsza trojka, przeliczana najwyzej raz na sesje pokazania listy.
    /// Lista otwiera sie setki razy dziennie - sortowanie slownika przy kazdym
    /// wierszu byloby praca bez powodu.
    private static var pamiec: [String]?

    static func odswiez() { pamiec = nil }

    private static func czolowka() -> [String] {
        if let pamiec { return pamiec }
        let liczniki = UserDefaults.standard.dictionary(forKey: kluczLicznikow) as? [String: Int] ?? [:]
        // Gwiazdka ma znaczyc „wracasz tu naprawde czesto". Przy dwoch wyborach
        // nie znaczy nic - dlatego prog minimalny.
        let policzone = liczniki
            .filter { $0.value >= 3 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map(\.key)
        // Przypiete RECZNIE ida pierwsze i nie daja sie wypchnac przez liczniki -
        // decyzja czlowieka wazy wiecej niz statystyka. Reszte miejsc dopelnia
        // czolowka liczona z uzycia.
        var wynik = przypiete
        for identyfikator in policzone where !wynik.contains(identyfikator) {
            guard wynik.count < ile else { break }
            wynik.append(identyfikator)
        }
        pamiec = Array(wynik.prefix(ile))
        return pamiec ?? []
    }

    // MARK: - Przypinanie reczne

    private static let kluczPrzypietych = "ulubione.przypiete"

    /// Programy przypiete recznie, w kolejnosci przypinania.
    ///
    /// Do 1.43.0 ulubionych nie dalo sie ani dodac, ani cofnac - program liczyl je
    /// sam. Znak byl, sterowania nim nie bylo, wiec pytanie „jak dodac i jak
    /// wycofac" nie mialo odpowiedzi. Teraz ma: ⌘D na karcie albo klikniecie
    /// gwiazdki.
    static var przypiete: [String] {
        UserDefaults.standard.stringArray(forKey: kluczPrzypietych) ?? []
    }

    static func czyPrzypiety(_ identyfikator: String) -> Bool {
        przypiete.contains(identyfikator)
    }

    /// Przypina program albo cofa przypiecie. Zwraca stan PO zmianie.
    @discardableResult
    static func przelaczPrzypiecie(_ identyfikator: String) -> Bool {
        guard !identyfikator.isEmpty else { return false }
        var lista = przypiete
        let bylo = lista.contains(identyfikator)
        if let miejsce = lista.firstIndex(of: identyfikator) {
            lista.remove(at: miejsce)
        } else {
            lista.append(identyfikator)
            // Miejsca sa trzy i tyle zostaje: czwarte przypiecie wypycha najstarsze,
            // zeby wyroznienie dalej cokolwiek znaczylo.
            if lista.count > ile { lista.removeFirst(lista.count - ile) }
        }
        UserDefaults.standard.set(lista, forKey: kluczPrzypietych)
        pamiec = nil
        return !bylo
    }
}
