import AppKit
import Carbon.HIToolbox
import CoreGraphics
import os

enum ArrowDirection {
    case left
    case right
    case up
    case down
}

/// Jedno nacisniecie ⌘⇥ albo ⌘`.
struct KrokListy {
    let doPrzodu: Bool
    /// Klawisz jest trzymany, a nie nacisniety od nowa. Lista staje wtedy na koncu
    /// zamiast zawijac sie w kolko - inaczej nie da sie w nic trafic.
    let trzymany: Bool
    /// Tylko okna programu, w ktorym czlowiek wlasnie pracuje.
    let tylkoProgram: Bool
}

/// Globalny podsluch klawiatury na poziomie HID. Wpiety na poczatku lancucha zdarzen,
/// dzieki czemu przechwytuje ⌘+Tab zanim zobaczy je Dock i pokaze systemowy przelacznik.
/// Jeden tap obsluguje wszystkie skroty aplikacji - przelacznik, zrzut ekranu
/// i skroty do aplikacji - zeby system nie musial utrzymywac kilku podsluchow.
///
/// PODSLUCH MA WLASNY WATEK. Do 1.56 siedzial w glownej petli, tej samej, w ktorej
/// program pytal cudze aplikacje o ich okna. Kazde takie pytanie wstrzymywalo wtedy
/// klawiature CALEGO Maca: system czeka na odpowiedz podsluchu, zanim odda klawisz
/// komukolwiek. Zmierzone 25.12.2026 na dzienniku wlasciciela: zbieranie okien trwalo
/// zwykle 111 ms, co dziesiaty raz ponad 230 ms, a raz 592 ms. Tyle stala klawiatura.
///
/// Dwie zasady, ktore z tego wynikaja:
///   1. `handle` czyta wylacznie `Stan` spod zamka - zadnego modelu, okna ani UserDefaults,
///   2. kazde dzialanie idzie do glownej kolejki przez `wykonaj` i zachowuje KOLEJNOSC
///      klawiszy: ⌘⇥ i puszczenie ⌘ zawsze dochodza w tej samej kolejnosci, w ktorej
///      nacisnal je czlowiek, nawet gdy glowny watek byl akurat zajety.
final class HotkeyRouter {
    enum Key {
        static let tab: Int64 = 48
        static let escape: Int64 = 53
        static let returnKey: Int64 = 36
        static let keypadEnter: Int64 = 76
        static let arrowLeft: Int64 = 123
        static let arrowRight: Int64 = 124
        static let arrowUp: Int64 = 126
        static let arrowDown: Int64 = 125
        static let backtick: Int64 = 50
        static let w: Int64 = 13
        static let q: Int64 = 12
        static let backspace: Int64 = 51
        static let v: Int64 = 9
        static let d: Int64 = 2
        static let m: Int64 = 46
        static let p: Int64 = 35
        static let c: Int64 = 8
        static let x: Int64 = 7
    }

    /// Klawisze 1…9 w gornym rzedzie - skok do pozycji na liscie.
    static let digitKeys: [Int64: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9
    ]

    // MARK: - Dzialania (wolane zawsze na glownym watku)

    /// Litera dopisana do szukanej frazy podczas otwartej listy.
    var onSzukaj: ((String) -> Void)?
    /// Skasowanie ostatniego znaku frazy (klawisz cofania).
    var onKasujZnak: (() -> Void)?
    var onCycle: ((KrokListy) -> Void)?
    var onArrow: ((ArrowDirection) -> Void)?
    var onSelectIndex: ((Int) -> Void)?
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onScreenshot: (() -> Void)?
    var onHistoriaSchowka: (() -> Void)?
    /// Nacisnieto ⌘C albo ⌘X. Klawisz idzie dalej, my tylko wiemy, ze zaraz bedzie co zapisac.
    var onKopiowanie: (() -> Void)?
    /// Skrot miksera dzwieku - lista tego, co gra, i wyciszanie po jednym.
    var onMikser: (() -> Void)?
    var onCzystyTekst: (() -> Void)?
    /// Zwykle ⌘V, gdy uzytkownik wlaczyl przerabianie wklejanej tresci.
    var onWklejenie: (() -> Void)?
    var onAppShortcut: ((AppShortcut) -> Void)?
    /// ⌘D na otwartej liscie - przypiecie programu do ulubionych albo cofniecie.
    var onPrzypnijUlubione: (() -> Void)?
    /// ⌘M na otwartej liscie - wyciszenie programu wybranej karty.
    var onWyciszenie: (() -> Void)?
    /// ⌘P na otwartej liscie - pokazanie wybranego okna na telefonie.
    var onNaTelefon: (() -> Void)?
    var onCloseSelected: (() -> Void)?
    /// `true` = wymuszone zakonczenie (⌥ razem z Q) - dla aplikacji, ktora nie odpowiada.
    var onQuitSelected: ((Bool) -> Void)?
    var onPermissionGranted: (() -> Void)?
    /// Przytrzymanie samego modyfikatora - otwarcie panelu szybkich akcji.
    var onSzybkieAkcje: (() -> Void)?
    /// Zgoda widnieje w Ustawieniach, ale system jej NIE honoruje. Tak dzieje sie
    /// po podmianie programu na wersje z innym podpisem: wpis w Ustawieniach
    /// zostaje przypisany do starej tozsamosci, a nowy program go nie dziedziczy.
    /// Bez tego sygnalu program wyglada na zepsuty: ikona jest, zgoda „jest",
    /// a ⌘ Tab dalej otwiera systemowy przelacznik.
    var onZgodaNieDziala: (() -> Void)?

    // MARK: - Stan czytany przez watek klawiatury

    private struct Stan {
        var wstrzymany = false
        /// Lista jest otwarta albo wlasnie sie otwiera.
        var sesja = false
        /// Czlowiek zaczal pisac nazwe. Od tej chwili W, Q, D, M i P sa literami.
        /// Bez tego „whatsapp" wpisane na liscie zamykalo okno juz pierwsza litera
        /// po „w", a „q" w srodku nazwy konczylo wybrany program.
        var pisze = false
        /// Liste otwarto klawiszem ` (obok 1), wiec pokazuje okna jednego programu.
        var sesjaProgramu = false
        var pomijamWklejenie = false
        var modyfikator: CGEventFlags = .maskCommand
        var zrzut: KeyCombo = .unset
        var schowek: KeyCombo = .unset
        var mikser: KeyCombo = .unset
        var czystyTekst: KeyCombo = .unset
        var wklejanie = false
        var akcje = false
        var akcjeFlaga: CGEventFlags = .maskControl
        var akcjeKod: Int64 = 59
        var akcjeCzas: TimeInterval = 0.4
        var skroty: [AppShortcut] = []
    }

    private let stan = OSAllocatedUnfairLock(initialState: Stan())

    /// Wstrzymanie na czas nagrywania nowego skrotu w oknie ustawien -
    /// inaczej pierwszy wcisniety skrot od razu by sie wykonal.
    var isSuspended: Bool {
        get { stan.withLock { $0.wstrzymany } }
        set { stan.withLock { $0.wstrzymany = newValue } }
    }

    /// Przepustka dla NASZEGO wlasnego ⌘V wysylanego po przerobieniu schowka -
    /// bez niej podsluch przechwycilby je jeszcze raz i program krecilby sie w kolko.
    var pomijamWklejenie: Bool {
        get { stan.withLock { $0.pomijamWklejenie } }
        set { stan.withLock { $0.pomijamWklejenie = newValue } }
    }

    /// Kontroler zamknal liste sam (klikniecie, zamkniecie ostatniego okna, Esc).
    /// Od tej chwili klawisze wracaja do programu, w ktorym czlowiek pracuje.
    func sesjaZamknieta() {
        stan.withLock { $0.sesja = false; $0.pisze = false }
    }

    /// Fraza skasowana do zera - litery W, Q, D, M, P znow sa poleceniami.
    func frazaWyczyszczona() {
        stan.withLock { $0.pisze = false }
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watek: WatekKlawiatury?
    private var permissionTimer: Timer?
    private(set) var isInstalled = false

    /// Zadanie czekajace na uplyw czasu przytrzymania. Kazdy inny klawisz je kasuje.
    /// Dotyka go wylacznie watek klawiatury.
    private var akcjeOczekiwanie: DispatchWorkItem?

    init() {
        reloadSettings()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsChanged), name: .klyoSettingsChanged, object: nil
        )
        // Po uspieniu i po powrocie z innego konta system potrafi zostawic podsluch
        // wylaczony, i to bez zadnego zdarzenia. Sprawdzamy dokladnie w tych chwilach.
        let system = NSWorkspace.shared.notificationCenter
        for nazwa in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                      NSWorkspace.sessionDidBecomeActiveNotification] {
            system.addObserver(self, selector: #selector(obudz), name: nazwa, object: nil)
        }
    }

    deinit {
        uninstall()
    }

    @objc private func settingsChanged() {
        reloadSettings()
    }

    @objc private func obudz() {
        guard let tap = eventTap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Ustawienia sa czytane raz przy zmianie i trzymane pod zamkiem - sciezka goraca
    /// nie dotyka `UserDefaults` ani razu.
    private func reloadSettings() {
        let modyfikator = Settings.modifier.eventFlag
        let zrzut = Settings.screenshotEnabled ? Settings.screenshotCombo : .unset
        let schowek = Settings.historiaSchowkaWlaczona ? Settings.skrotHistoriiSchowka : .unset
        let mikser = Settings.mikserWlaczony ? Settings.skrotMiksera : .unset
        let czystyTekst = Settings.skrotCzystegoTekstu
        let wklejanie = Wklejanie.wlaczone
        let akcje = Settings.szybkieAkcjeWlaczone
        let akcjeModyfikator = Settings.szybkieAkcjeModyfikator
        let akcjeCzas = Double(Settings.szybkieAkcjeCzasMs) / 1000.0
        let skroty = Settings.appShortcuts.filter { $0.combo.isSet }
        stan.withLock {
            $0.modyfikator = modyfikator
            $0.zrzut = zrzut
            $0.schowek = schowek
            $0.mikser = mikser
            $0.czystyTekst = czystyTekst
            $0.wklejanie = wklejanie
            $0.akcje = akcje
            $0.akcjeFlaga = akcjeModyfikator.eventFlag
            $0.akcjeKod = akcjeModyfikator.kodKlawisza
            $0.akcjeCzas = akcjeCzas
            $0.skroty = skroty
        }
    }

    /// Fizyczny stan klawiatury wprost z systemu - prawda, a nie ostatnie zdarzenie,
    /// ktore mogloby zginac.
    var isSwitcherModifierHeld: Bool {
        CGEventSource.flagsState(.hidSystemState).contains(stan.withLock { $0.modyfikator })
    }

    // MARK: - Instalacja

    /// Probuje wpiac tap. Jesli brakuje zgody "Dostepnosc", czeka na systemowe
    /// rozgloszenie o zmianie zgod i wpina sie automatycznie - bez restartu aplikacji.
    func install() {
        guard !isInstalled else { return }
        guard Permissions.accessibilityGranted else {
            startPermissionWatch()
            return
        }
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let router = Unmanaged<HotkeyRouter>.fromOpaque(refcon).takeUnretainedValue()
            return router.handle(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            // Zgoda jest nadana (sprawdzone wyzej), a mimo to system nie pozwala
            // podsluchiwac klawiatury. To NIE jest brak zgody - to zgoda martwa.
            onZgodaNieDziala?()
            startPermissionWatch()
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let nowyWatek = WatekKlawiatury()
        nowyWatek.uruchom()
        CFRunLoopAddSource(nowyWatek.petla, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        watek = nowyWatek
        eventTap = tap
        runLoopSource = source
        isInstalled = true
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    func uninstall() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        DistributedNotificationCenter.default().removeObserver(self)
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource, let watek {
            CFRunLoopRemoveSource(watek.petla, source, .commonModes)
        }
        watek?.zatrzymaj()
        watek = nil
        eventTap = nil
        runLoopSource = nil
        isInstalled = false
    }

    private func startPermissionWatch() {
        guard permissionTimer == nil else { return }
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(accessibilityDatabaseChanged),
            name: NSNotification.Name("com.apple.accessibility.api"),
            object: nil
        )
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard Permissions.accessibilityGranted else { return }
            timer.invalidate()
            self.permissionTimer = nil
            self.install()
            self.onPermissionGranted?()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    @objc private func accessibilityDatabaseChanged() {
        // Rozgloszenie przychodzi chwile przed aktualizacja bazy zaufania.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, Permissions.accessibilityGranted else { return }
            DistributedNotificationCenter.default().removeObserver(self)
            self.install()
            self.onPermissionGranted?()
        }
    }

    // MARK: - Sciezka goraca (watek klawiatury)

    /// Dzialanie na glownym watku, zawsze w kolejnosci nacisniec.
    @inline(__always)
    private func wykonaj(_ dzialanie: @escaping (HotkeyRouter) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            dzialanie(self)
        }
    }

    /// Wywolywana dla kazdego zdarzenia klawiatury w systemie, wiec typowy przypadek
    /// (zwykle pisanie) konczy sie na paru porownaniach i zwrocie wskaznika.
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            // W czasie, gdy podsluch lezal, moglo zginac puszczenie modyfikatora.
            // Lista wisialaby wtedy na ekranie, dopoki ktos nie nacisnie ⌘ jeszcze raz.
            if stan.withLock({ $0.sesja }), !isSwitcherModifierHeld { zakonczWyborem() }
            return Unmanaged.passUnretained(event)
        }
        let s = stan.withLock { $0 }
        if s.wstrzymany { return Unmanaged.passUnretained(event) }
        // Wlasnych zdarzen nie przechwytujemy NIGDY. Program wysyla ⌘V (po
        // przerobieniu tresci i po wybraniu wpisu z historii) oraz Ctrl+strzalki
        // (przejscie na inne biurko) - gdyby wracaly do nas jako cudze, zamknelyby
        // sie w petli albo, przy otwartej liscie, zostaly wziete za ruch wyboru.
        if Wklejanie.nasze(event) { return Unmanaged.passUnretained(event) }

        switch type {
        case .keyDown:
            return klawisz(event, s)

        case .flagsChanged:
            rozpoznajPrzytrzymanie(event, s)
            if s.sesja, !event.flags.contains(s.modyfikator) { zakonczWyborem() }
            return Unmanaged.passUnretained(event)

        case .keyUp:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if s.sesja, keyCode == Key.tab || keyCode == Key.backtick { return nil }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func zakonczWyborem() {
        stan.withLock { $0.sesja = false; $0.pisze = false }
        wykonaj { $0.onCommit?() }
    }

    private func klawisz(_ event: CGEvent, _ s: Stan) -> Unmanaged<CGEvent>? {
        // Modyfikator uzyty RAZEM z klawiszem to zwykly skrot, nie przytrzymanie.
        anulujOczekiwanieAkcji()
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let trzymany = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if keyCode == Key.tab || keyCode == Key.backtick,
           flags.contains(s.modyfikator), !flags.contains(.maskControl) {
            // ⌘⇥ chodzi po wszystkich oknach, ⌘` po oknach biezacego programu. To drugie
            // ma i macOS, ale bez listy i tylko na jednym biurku - przy czterech oknach
            // Klyo Studio na trzech biurkach nie da sie nim nigdzie dojsc.
            // Na liscie otwartej przez ⌘⇥ klawisz ` cofa, tak jak w systemie.
            let programowa = s.sesja ? s.sesjaProgramu : keyCode == Key.backtick
            let odwrotnie = keyCode == Key.backtick && !programowa
            let krok = KrokListy(doPrzodu: flags.contains(.maskShift) == odwrotnie,
                                 trzymany: trzymany, tylkoProgram: programowa)
            stan.withLock {
                if !$0.sesja { $0.pisze = false; $0.sesjaProgramu = programowa }
                $0.sesja = true
            }
            wykonaj { $0.onCycle?(krok) }
            return nil
        }

        if s.sesja { return klawiszNaLiscie(event, keyCode: keyCode, flags: flags, trzymany: trzymany, s) }

        // Skroty jednorazowe sprawdzamy dopiero, gdy zdarzenie ma jakikolwiek
        // modyfikator - to odsiewa cale zwykle pisanie jednym testem bitowym.
        guard flags.rawValue & KeyCombo.significantMask != 0, !trzymany else {
            return Unmanaged.passUnretained(event)
        }

        if keyCode == Key.c || keyCode == Key.x,
           flags.rawValue & KeyCombo.significantMask == CGEventFlags.maskCommand.rawValue {
            wykonaj { $0.onKopiowanie?() }
            return Unmanaged.passUnretained(event)
        }

        // ⌘V samo, bez innych modyfikatorow. Gdy przerabianie jest wylaczone
        // (domyslnie), kosztuje tyle, co nic.
        if s.wklejanie, keyCode == Key.v,
           flags.rawValue & KeyCombo.significantMask == CGEventFlags.maskCommand.rawValue {
            if s.pomijamWklejenie { return Unmanaged.passUnretained(event) }
            wykonaj { $0.onWklejenie?() }
            return nil
        }
        if s.zrzut.matches(keyCode: keyCode, flags: flags) { wykonaj { $0.onScreenshot?() }; return nil }
        if s.schowek.matches(keyCode: keyCode, flags: flags) { wykonaj { $0.onHistoriaSchowka?() }; return nil }
        if s.mikser.matches(keyCode: keyCode, flags: flags) { wykonaj { $0.onMikser?() }; return nil }
        if s.czystyTekst.matches(keyCode: keyCode, flags: flags) { wykonaj { $0.onCzystyTekst?() }; return nil }
        for skrot in s.skroty where skrot.combo.matches(keyCode: keyCode, flags: flags) {
            wykonaj { $0.onAppShortcut?(skrot) }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func klawiszNaLiscie(_ event: CGEvent, keyCode: Int64, flags: CGEventFlags,
                                 trzymany: Bool, _ s: Stan) -> Unmanaged<CGEvent>? {
        switch keyCode {
        case Key.escape:
            wykonaj { $0.onCancel?() }
            return nil
        case Key.arrowRight:
            wykonaj { $0.onArrow?(.right) }
            return nil
        case Key.arrowLeft:
            wykonaj { $0.onArrow?(.left) }
            return nil
        case Key.arrowDown:
            wykonaj { $0.onArrow?(.down) }
            return nil
        case Key.arrowUp:
            wykonaj { $0.onArrow?(.up) }
            return nil
        case Key.returnKey, Key.keypadEnter:
            zakonczWyborem()
            return nil
        case Key.backspace:
            wykonaj { $0.onKasujZnak?() }
            return nil
        default:
            break
        }

        if flags.contains(s.modyfikator), !s.pisze {
            // Polecenia dzialaja raz na nacisniecie. Przytrzymane ⌘W zamykaloby
            // okno za oknem, dopoki ktos nie zdazylby puscic klawisza.
            var polecenie: ((HotkeyRouter) -> Void)?
            switch keyCode {
            case Key.w: polecenie = { $0.onCloseSelected?() }
            case Key.q:
                let wymus = flags.contains(.maskAlternate)
                polecenie = { $0.onQuitSelected?(wymus) }
            case Key.d: polecenie = { $0.onPrzypnijUlubione?() }
            case Key.m: polecenie = { $0.onWyciszenie?() }
            case Key.p: polecenie = { $0.onNaTelefon?() }
            default:
                if let cyfra = HotkeyRouter.digitKeys[keyCode] {
                    polecenie = { $0.onSelectIndex?(cyfra - 1) }
                }
            }
            if let polecenie {
                if !trzymany { wykonaj(polecenie) }
                return nil
            }
        }

        // Wszystko inne, co ma czytelny znak, dopisuje sie do szukanej frazy.
        // Uzytkownik trzyma modyfikator, wiec system i tak nie dostalby tych
        // klawiszy do niczego pozytecznego, a pisanie jest najszybszym sposobem
        // znalezienia jednego okna wsrod trzydziestu.
        if !flags.contains(.maskControl), let znak = event.znakBezModyfikatorow(), !znak.isEmpty {
            stan.withLock { $0.pisze = true }
            wykonaj { $0.onSzukaj?(znak) }
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Przytrzymanie modyfikatora

    /// Panel akcji otwiera sie po przytrzymaniu SAMEGO modyfikatora przez zadany
    /// czas. Warunek „sam" jest istotny: ⌃⇥ i ⌃1…9 maja dalej dzialac normalnie,
    /// wiec kazde nacisniecie klawisza kasuje odliczanie.
    private func rozpoznajPrzytrzymanie(_ event: CGEvent, _ s: Stan) {
        guard s.akcje else { return }
        let flagi = event.flags
        var inneModyfikatory: CGEventFlags = [.maskCommand, .maskAlternate]
        inneModyfikatory.insert(.maskControl)
        inneModyfikatory.insert(.maskShift)
        inneModyfikatory.remove(s.akcjeFlaga)
        let samNasz = flagi.contains(s.akcjeFlaga) && flagi.intersection(inneModyfikatory).isEmpty
        let tenKlawisz = event.getIntegerValueField(.keyboardEventKeycode) == s.akcjeKod

        anulujOczekiwanieAkcji()
        guard samNasz, tenKlawisz else { return }
        let flaga = s.akcjeFlaga, czas = s.akcjeCzas
        let zadanie = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Sprawdzenie u zrodla: klawisz musi byc DALEJ wcisniety. Zdarzenie
            // zwolnienia potrafi zginac, a panel otwarty po fakcie wyglada
            // jak przypadkowe wyskoczenie okna.
            guard CGEventSource.flagsState(.hidSystemState).contains(flaga) else { return }
            // ⌃ z kliknieciem to prawy przycisk, a ⌃ z rolka to lupa. W obu wypadkach
            // czlowiek trzyma klawisz do czegos innego i panel tylko by przeszkodzil.
            for ruch in [CGEventType.leftMouseDown, .rightMouseDown, .scrollWheel]
            where CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: ruch) <= czas {
                return
            }
            self.onSzybkieAkcje?()
        }
        akcjeOczekiwanie = zadanie
        DispatchQueue.main.asyncAfter(deadline: .now() + czas, execute: zadanie)
    }

    private func anulujOczekiwanieAkcji() {
        akcjeOczekiwanie?.cancel()
        akcjeOczekiwanie = nil
    }
}

// MARK: - Watek klawiatury

/// Watek, na ktorym zyje podsluch. Nie robi NIC poza odbieraniem klawiszy, wiec
/// system dostaje odpowiedz w mikrosekundach, niezaleznie od tego, czym zajety
/// jest interfejs programu i czy ktoras z otwartych aplikacji akurat wisi.
private final class WatekKlawiatury {
    private(set) var petla: CFRunLoop!
    private let gotowy = DispatchSemaphore(value: 0)

    func uruchom() {
        let watek = Thread { [weak self] in
            self?.petla = CFRunLoopGetCurrent()
            // Puste zrodlo trzyma petle przy zyciu, zanim dolaczy podsluch.
            var kontekst = CFRunLoopSourceContext()
            let podtrzymanie = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &kontekst)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), podtrzymanie, .commonModes)
            self?.gotowy.signal()
            CFRunLoopRun()
        }
        watek.name = "pl.klyo.switcher.klawiatura"
        watek.qualityOfService = .userInteractive
        watek.start()
        gotowy.wait()
    }

    func zatrzymaj() {
        CFRunLoopStop(petla)
    }
}

// MARK: - Kto zabral klawiature

/// Gdy kursor stoi w polu hasla, macOS wlacza „bezpieczne wpisywanie" i nie oddaje
/// klawiszy ZADNEMU programowi, ktory ich slucha. ⌘ Tab otwiera wtedy systemowy
/// przelacznik. Zwykle trwa to chwile, ale program, ktory zapomni to wylaczyc,
/// potrafi zablokowac klawiature na godziny - i wyglada to na usterke u nas.
enum BezpieczneWpisywanie {
    /// Program, ktory trzyma klawiature, albo `nil`, gdy nikt jej nie trzyma.
    static var ktoTrzyma: (nazwa: String, pid: pid_t)? {
        guard IsSecureEventInputEnabled() else { return nil }
        let sesja = CGSessionCopyCurrentDictionary() as? [String: Any]
        guard let pid = (sesja?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value, pid > 0 else { return nil }
        return (NSRunningApplication(processIdentifier: pid)?.localizedName ?? "proces \(pid)", pid)
    }
}

extension CGEvent {
    /// Znak, ktory ten klawisz dalby BEZ wcisnietych modyfikatorow. Dzieki temu
    /// „⌘ + S" podczas otwartej listy dopisuje do frazy litere „s", a nie znak
    /// sterujacy, i dziala tak samo na kazdym ukladzie klawiatury.
    func znakBezModyfikatorow() -> String? {
        var dlugosc = 0
        var bufor = [UniChar](repeating: 0, count: 4)
        let kopia = self.copy()
        kopia?.flags = []
        kopia?.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &dlugosc, unicodeString: &bufor)
        guard dlugosc > 0 else { return nil }
        let tekst = String(utf16CodeUnits: bufor, count: dlugosc)
        // Znaki sterujace (esc, enter, tabulator) maja wlasna obsluge wyzej.
        guard let pierwszy = tekst.unicodeScalars.first, pierwszy.value >= 32, pierwszy.value != 127 else { return nil }
        return tekst
    }
}
