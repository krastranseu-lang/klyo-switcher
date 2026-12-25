import AppKit
import SwiftUI

/// Znacznik "juz nieaktualne" bezpieczny miedzy watkami - watek miniatur sprawdza go
/// przed kazdym zrzutem, wiec szybkie ⌘⇥ nie zostawia za soba sekundy pracy w tle.
final class CancelToken {
    private let lock = NSLock()
    private var flag = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

/// Steruje cala sesja przelaczania: zbiera okna, pokazuje HUD, przesuwa zaznaczenie
/// i na koniec przenosi fokus na wybrane okno lub karte przegladarki.
///
/// Sesja ma dwa etapy:
///   1. PRZYGOTOWANA - lista juz jest, ale nikt jej nie widzi. Krotkie ⌘⇥ konczy sie tutaj:
///      okna zamieniaja sie miejscami bez migania czymkolwiek po ekranie,
///   2. WIDOCZNA - klawisz jest trzymany dluzej niz `zwlokaPokazania` albo czlowiek
///      nacisnal cos, co ma sens tylko z lista przed oczami (strzalka, litera, cyfra).
///
/// Klawisze przychodza z `HotkeyRouter` w kolejnosci nacisniec, na glownym watku.
final class SwitcherController {
    let hotkey = HotkeyRouter()
    let browsers = BrowserTabIndex()
    let usage = WindowUsageTracker()

    private let model = SwitcherModel()
    private let enumerator = WindowEnumerator()

    private struct Przygotowana {
        let okna: [SwitcherItem]
        var wybor: Int
    }

    private var przygotowana: Przygotowana?
    private var widoczna = false
    /// Okno, z ktorego czlowiek wychodzi. Przy szukaniu nie proponujemy go jako pierwszego.
    private var skad: CGWindowID = 0
    /// Nie `nil`, gdy lista pokazuje okna jednego programu (⌘`).
    private var tylkoProgram: pid_t?

    /// Zwykle „tam i z powrotem" trwa krocej, wiec lista w ogole sie nie pokazuje.
    private static let zwlokaPokazania = 0.09
    private var pokazanie: DispatchWorkItem?

    private var panel: NSPanel?
    private var generation = 0
    private var thumbnailToken: CancelToken?
    /// Znacznik zamowienia duzego podgladu - kazde nowe uniewaznia poprzednie.
    private var podgladToken: CancelToken?
    private var dozor: Timer?
    private var sprzatanie: Timer?

    private var trwa: Bool { przygotowana != nil || widoczna }

    func start() {
        model.onPick = { [weak self] index in
            self?.model.selection = index
            self?.commit()
            self?.hotkey.sesjaZamknieta()
        }
        model.onClose = { [weak self] index in self?.closeItem(at: index) }
        model.onQuit = { [weak self] index in self?.quitApplication(at: index, force: false) }
        model.onPrzypnij = { [weak self] index in self?.przelaczUlubione(at: index) }
        model.onWyciszenie = { [weak self] index in self?.przelaczWyciszenie(at: index) }

        hotkey.onCycle = { [weak self] krok in self?.cycle(krok) }
        hotkey.onArrow = { [weak self] kierunek in self?.naLiscie { $0.model.zapamietajKursor(); $0.model.move(kierunek) } }
        hotkey.onSelectIndex = { [weak self] index in
            self?.naLiscie { if $0.model.items.indices.contains(index) { $0.model.zapamietajKursor(); $0.model.selection = index } }
        }
        hotkey.onSzukaj = { [weak self] znak in
            self?.naLiscie {
                $0.model.dopiszDoFrazy(znak, pomijajac: $0.skad)
                $0.przeliczRozmiar()
            }
        }
        hotkey.onKasujZnak = { [weak self] in
            self?.naLiscie {
                $0.model.skasujZnakFrazy(pomijajac: $0.skad)
                if $0.model.fraza.isEmpty { $0.hotkey.frazaWyczyszczona() }
                $0.przeliczRozmiar()
            }
        }
        hotkey.onCommit = { [weak self] in self?.commit() }
        hotkey.onCancel = { [weak self] in self?.cancel() }
        hotkey.onWyciszenie = { [weak self] in self?.naLiscie { $0.przelaczWyciszenie(at: $0.model.selection) } }
        hotkey.onPrzypnijUlubione = { [weak self] in self?.naLiscie { $0.przelaczUlubione(at: $0.model.selection) } }
        hotkey.onCloseSelected = { [weak self] in self?.naLiscie { $0.closeItem(at: $0.model.selection) } }
        hotkey.onQuitSelected = { [weak self] force in
            self?.naLiscie { $0.quitApplication(at: $0.model.selection, force: force) }
        }
        // Panel szybkich akcji: przytrzymanie modyfikatora. Spis okien bierze
        // stad, zeby nie zbierac go drugi raz wlasnym kodem.
        hotkey.onNaTelefon = { [weak self] in self?.naLiscie { $0.wyslijNaTelefon($0.model.selection) } }
        hotkey.onSzybkieAkcje = { [weak self] in
            guard let self else { return }
            SzybkieAkcjeController.shared.zbierzOkna = { [weak self] in self?.spisOkienDlaAkcji() ?? [] }
            SzybkieAkcjeController.shared.przegladarki = self.browsers
            SzybkieAkcjeController.shared.przelacz()
        }

        hotkey.onPermissionGranted = { [weak self] in
            self?.browsers.attachPendingObservers()
            self?.browsers.refresh(after: 0.3)
            SpisAX.shared.odswiezWszystkie()
        }

        // Wybrana karta zamawia OSTRY zrzut tego jednego okna. Robimy go dopiero
        // na zadanie, bo w takiej rozdzielczosci wszystkie karty naraz zajelyby
        // dziesiatki megabajtow - a czyta sie i tak jedno okno naraz.
        model.onZmianaWyboru = { [weak self] in self?.zamowPodglad() }

        // Kolejnosc kart zmienia sie wylacznie po POTWIERDZONYM przelaczeniu.
        Wierzch.poUdanymPrzelaczeniu = { [weak self] windowID, pid in
            self?.usage.noteSelection(windowID: windowID, pid: pid)
        }

        // Przelaczanie biurek wlaczone -> systemowe skroty „Przelacz na Biurko N"
        // maja byc gotowe, zanim ktos pierwszy raz wybierze okno z innego biurka.
        // Liczba biurek moze urosnac miedzy startami, stad sprawdzanie przy kazdym.
        if PrzelaczanieBiurek.wlaczone {
            DispatchQueue.global(qos: .utility).async {
                SkrotyBiurekSystemu.wlacz(ile: max(1, Spaces.map().desktopNumbers.count))
            }
        }

        usage.start()
        SpisAX.shared.start()
        browsers.start()
        // Okno zgod nie ma jak zapytac systemu o zgode „Automatyzacja" wprost,
        // wiec patrzy na skutek: czy karty przegladarek naprawde sie czytaja.
        browsers.onZmianaKart = { ile in
            HistoriaKartPrzegladarki.brakKart = (ile == 0)
        }
        hotkey.install()

        // Okno listy buduje sie raz, gdy nikt na nie nie czeka. Pierwsze ⌘⇥ po starcie
        // jest dzieki temu tak samo szybkie jak setne.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            _ = self?.ensurePanel()
        }
    }

    /// Spis okien dla panelu szybkich akcji - ten sam, ktory widzi ⌘⇥.
    func spisOkienDlaAkcji() -> [SwitcherItem] {
        enumerator.snapshot(browsers: browsers, usage: usage)
    }

    // MARK: - Sesja

    private func cycle(_ krok: KrokListy) {
        guard trwa else {
            // Przytrzymane ⌘⇥ po zamknieciu listy (Esc, klikniecie) nie otwiera jej od nowa.
            if krok.trzymany { hotkey.sesjaZamknieta() } else { zacznij(krok) }
            return
        }
        if var p = przygotowana {
            // Trzymany klawisz rusza zaznaczenie dopiero, gdy widac, po czym sie porusza.
            if krok.trzymany { return }
            p.wybor = SwitcherModel.nastepny(p.wybor, z: p.okna.count, krok)
            przygotowana = p
            return
        }
        model.zapamietajKursor()
        model.selection = SwitcherModel.nastepny(model.selection, z: model.items.count, krok)
    }

    private func zacznij(_ krok: KrokListy) {
        // Lista zaczyna sie od okna, w ktorym czlowiek jest TERAZ - sprawdzonego na ekranie,
        // a nie zapamietanego. Klikniecie w inne okno ulamek sekundy wczesniej juz sie liczy.
        // W trakcie przelaczania „teraz" znaczy: okno, na ktore wlasnie idziemy.
        let przod = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let biezace = Wierzch.wDrodze ?? przod.flatMap { pid in Wierzch.czoloOkna(pid: pid).map { ($0, pid) } }
        if let biezace { usage.bump(windowID: biezace.okno, pid: biezace.pid) }
        skad = biezace?.okno ?? 0
        tylkoProgram = krok.tylkoProgram ? (biezace?.pid ?? przod) : nil

        let okna = enumerator.snapshot(browsers: browsers, usage: usage, tylko: tylkoProgram)
        guard let pierwsze = okna.first else {
            hotkey.sesjaZamknieta()
            return
        }
        // Zwykle pierwsza karta to okno biezace, wiec wybor staje na drugiej. Gdy na wierzchu
        // nie ma zadnego okna z listy (puste biurko), chodzi o okno uzywane ostatnio: pierwsza.
        let odBiezacego = pierwsze.windowID != 0 ? pierwsze.windowID == skad : pierwsze.pid == biezace?.pid
        let wybor = !krok.doPrzodu ? okna.count - 1 : (odBiezacego && okna.count > 1 ? 1 : 0)
        przygotowana = Przygotowana(okna: okna, wybor: wybor)

        let zadanie = DispatchWorkItem { [weak self] in self?.pokaz() }
        pokazanie = zadanie
        DispatchQueue.main.asyncAfter(deadline: .now() + SwitcherController.zwlokaPokazania, execute: zadanie)
    }

    /// Klawisz, ktory ma sens tylko z lista przed oczami, pokazuje ja od razu.
    private func naLiscie(_ dzialanie: (SwitcherController) -> Void) {
        if przygotowana != nil { pokaz() }
        guard widoczna else { return }
        dzialanie(self)
    }

    private func pokaz() {
        guard let p = przygotowana else { return }
        pokazanie?.cancel()
        pokazanie = nil
        przygotowana = nil
        sprzatanie?.invalidate()
        sprzatanie = nil
        generation &+= 1

        let ekran = activeScreen()
        model.miejsc = HUDLayout.pojemnosc(ekranu: ekran)
        model.ustawWszystkie(p.okna.map { okno in
            var z = okno
            z.thumbnail = Miniatury.shared.obraz(okno.windowID)
            return z
        }, wybor: p.wybor)
        model.wyczyscPodswietlenie()
        model.zapamietajKursor()
        ustawRamke(na: ekran)
        ensurePanel().orderFrontRegardless()
        widoczna = true
        zamowPodglad()
        pilnujModyfikatora()
        zrobMiniatury(generation)

        // Kto gra i jak teraz nazywaja sie okna - obie odpowiedzi przychodza z cudzych
        // programow, wiec dochodza do gotowej listy, zamiast ja wstrzymywac.
        let pokolenie = generation
        Dzwiek.odswiezWTle { [weak self] in
            guard let self, self.widoczna, self.generation == pokolenie else { return }
            self.model.odswiezUlubione()
        }
        SpisAX.shared.odswiezWszystkie { [weak self] in
            guard let self, self.widoczna, self.generation == pokolenie else { return }
            self.uzgodnijZeStanem()
        }
    }

    private func commit() {
        let wybrane: SwitcherItem?
        if let p = przygotowana {
            pokazanie?.cancel()
            pokazanie = nil
            przygotowana = nil
            wybrane = p.okna.indices.contains(p.wybor) ? p.okna[p.wybor] : nil
        } else if widoczna {
            wybrane = model.selectedItem
            hide()
        } else {
            return
        }
        if let wybrane { switchTo(wybrane) }
        browsers.refresh(after: 0.7)
    }

    private func cancel() {
        if przygotowana != nil {
            pokazanie?.cancel()
            pokazanie = nil
            przygotowana = nil
        } else if widoczna {
            // Pomylka w pisaniu nie moze kosztowac calej sesji: pierwszy Esc kasuje
            // fraze, dopiero drugi zamyka liste.
            if !model.fraza.isEmpty {
                model.wyczyscFraze()
                hotkey.frazaWyczyszczona()
                przeliczRozmiar()
                return
            }
            hide()
            browsers.refresh(after: 0.7)
        }
        hotkey.sesjaZamknieta()
    }

    private func switchTo(_ item: SwitcherItem) {
        // Wybrane okno, w ktorym juz jestesmy (jedyne na liscie albo Tab dookola).
        if item.windowID != 0, item.windowID == skad, Wierzch.wDrodze == nil,
           Wierzch.czoloOkna() == item.windowID { return }
        // Każdy wybór buduje obraz tego, do czego naprawdę wracasz - stąd biorą
        // się gwiazdki na kartach.
        Ulubione.zapiszWybor(identyfikator: item.bundleID)
        WindowActivator.activate(item, browsers: browsers)
        // Karta przegladarki nie ma numeru okna, wiec nie ma czego potwierdzic.
        if case .browserTab = item.target { usage.noteSelection(windowID: 0, pid: item.pid) }
    }

    private func hide() {
        widoczna = false
        dozor?.invalidate()
        dozor = nil
        thumbnailToken?.cancel()
        thumbnailToken = nil
        podgladToken?.cancel()
        podgladToken = nil
        panel?.orderOut(nil)
        model.ostre = [:]
        posprzatajPozniej()
    }

    /// Po minucie bezczynnosci oddajemy karty i miniatury. Samo okno ZOSTAJE: budowanie
    /// go od nowa kosztowalo zauwazalna chwile dokladnie przy pierwszym ⌘⇥ po przerwie.
    private func posprzatajPozniej() {
        sprzatanie?.invalidate()
        let timer = Timer(timeInterval: 60.0, repeats: false) { [weak self] _ in
            guard let self, !self.trwa else { return }
            self.sprzatanie = nil
            self.model.ustawWszystkie([], wybor: 0)
            self.panel?.setFrame(NSRect(x: 0, y: 0, width: 400, height: 200), display: false)
            Miniatury.shared.przytnij()
        }
        RunLoop.main.add(timer, forMode: .common)
        sprzatanie = timer
    }

    /// Dopoki lista jest na ekranie, patrzymy, czy modyfikator jest naprawde wcisniety.
    /// Zdarzenie puszczenia potrafi zginac (uspienie, przelaczenie konta) - lista nie moze
    /// wtedy zostac na wierzchu, a wybor jest wart tyle samo, co przy zwyklym puszczeniu.
    private func pilnujModyfikatora() {
        dozor?.invalidate()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let self, self.widoczna, !self.hotkey.isSwitcherModifierHeld else { return }
            self.commit()
            self.hotkey.sesjaZamknieta()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        dozor = timer
    }

    // MARK: - Polecenia na liscie

    /// ⌘P: wybrane okno otwiera sie na telefonie, a na Macu wszystko zostaje na miejscu.
    private func wyslijNaTelefon(_ index: Int) {
        guard Settings.telefonWidoczny, model.items.indices.contains(index) else { return }
        let item = model.items[index]
        cancel()
        guard item.windowID != 0 else {
            ToastPresenter.shared.show("Na telefon wysyła się całe okno, a nie kartę przeglądarki", symbol: "iphone")
            return
        }
        PilotMac.shared.wyslij(okno: item.windowID, nazwa: item.subtitle.isEmpty ? item.title : item.subtitle)
    }

    private func closeItem(at index: Int) {
        guard widoczna, model.items.indices.contains(index) else { return }
        let item = model.items[index]
        WindowActions.close(item)
        usun([item.id])
    }

    private func quitApplication(at index: Int, force: Bool) {
        guard widoczna, model.items.indices.contains(index) else { return }
        let pid = model.items[index].pid
        WindowActions.quitApplication(pid: pid, force: force)
        usun(Set(model.wszystkie.filter { $0.pid == pid }.map(\.id)))
    }

    /// Lista kurczy sie w miejscu - uzytkownik wciaz trzyma modyfikator, wiec HUD
    /// zostaje otwarty i tylko przelicza swoj rozmiar. Po chwili sprawdzamy, czy okna
    /// naprawde zniknely: program mogl zapytac o zapisanie zmian i zostac.
    private func usun(_ identyfikatory: Set<String>) {
        model.usun(identyfikatory)
        browsers.refresh(after: 0.7)
        guard !model.wszystkie.isEmpty else {
            hide()
            hotkey.sesjaZamknieta()
            return
        }
        przeliczRozmiar()
        let pokolenie = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.widoczna, self.generation == pokolenie else { return }
            self.uzgodnijZeStanem()
        }
    }

    /// Przypiecie programu wybranej karty do ulubionych albo cofniecie przypiecia.
    /// Lista przerysowuje sie od razu, wiec czlowiek widzi skutek, zanim puscil ⌘.
    private func przelaczUlubione(at index: Int) {
        guard widoczna, model.items.indices.contains(index) else { return }
        let pozycja = model.items[index]
        guard !pozycja.bundleID.isEmpty else { return }
        let przypiety = Ulubione.przelaczPrzypiecie(pozycja.bundleID)
        model.odswiezUlubione()
        ToastPresenter.shared.show(
            przypiety ? "\(pozycja.subtitle) w ulubionych" : "\(pozycja.subtitle) już nie w ulubionych",
            symbol: przypiety ? "star.fill" : "star.slash"
        )
    }

    /// Wyciszenie programu wybranej karty (albo przywrocenie mu dzwieku).
    private func przelaczWyciszenie(at index: Int) {
        guard widoczna, model.items.indices.contains(index) else { return }
        let pozycja = model.items[index]
        GlosnoscAplikacji.posprzatajPoZamknietych()
        let wyciszony = GlosnoscAplikacji.przelaczWyciszenie(pid: pozycja.pid)
        model.odswiezUlubione()   // przerysowanie kart - znak przy glosniku sie zmienil
        ToastPresenter.shared.show(
            wyciszony ? "\(pozycja.subtitle) wyciszony" : "\(pozycja.subtitle) znów gra",
            symbol: wyciszony ? "speaker.slash.fill" : "speaker.wave.2.fill"
        )
    }

    /// Dopasowuje otwarta liste do tego, co jest naprawde, NIE zmieniajac kolejnosci kart:
    /// zaznaczenie nie moze uciec spod palca, bo ktorys program odpowiedzial pozniej.
    private func uzgodnijZeStanem() {
        let ile = model.items.count
        model.uzgodnij(z: enumerator.snapshot(browsers: browsers, usage: usage, tylko: tylkoProgram))
        guard !model.wszystkie.isEmpty else {
            hide()
            hotkey.sesjaZamknieta()
            return
        }
        if model.items.count != ile {
            przeliczRozmiar()
            zrobMiniatury(generation)
        }
    }

    // MARK: - Okno HUD

    private func activeScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Po zmianie frazy albo zamknieciu okna lista ma inna dlugosc - bez przeliczenia
    /// zostaje puste miejsce albo karty wychodza poza ramke.
    private func przeliczRozmiar() {
        guard widoczna else { return }
        ustawRamke(na: panel?.screen ?? activeScreen())
    }

    private func ustawRamke(na ekran: NSScreen) {
        // W trakcie pisania panel stoi w miejscu: skaczaca ramka gubila wzrok, a wolne miejsce
        // po odfiltrowanych kartach nie przeszkadza.
        let liczba = max(1, model.items.count, model.fraza.isEmpty ? 0 : min(model.wszystkie.count, model.miejsc))
        let zPodgladem = Settings.trybPodgladu == .duzy && Settings.showThumbnails && Permissions.screenRecordingGranted
        let uklad = HUDLayout.uklad(okien: liczba, ekran: ekran, zPodgladem: zPodgladem)
        if model.uklad != uklad { model.uklad = uklad }
        let rozmiar = HUDLayout.panelSize(count: liczba, uklad: uklad)
        let widok = ekran.visibleFrame
        ensurePanel().setFrame(
            NSRect(x: widok.midX - rozmiar.width / 2, y: widok.midY - rozmiar.height / 2,
                   width: rozmiar.width, height: rozmiar.height),
            display: true
        )
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.isReleasedWhenClosed = false
        created.level = .popUpMenu
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.isMovable = false
        created.ignoresMouseEvents = false
        created.animationBehavior = .none
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let hosting = NSHostingView(rootView: SwitcherView(model: model))
        hosting.autoresizingMask = [.width, .height]
        created.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        panel = created
        return created
    }

    // MARK: - Obrazy okien

    private func zrobMiniatury(_ pokolenie: Int) {
        guard Settings.showThumbnails, Permissions.screenRecordingGranted else { return }
        thumbnailToken?.cancel()
        let token = CancelToken()
        thumbnailToken = token
        Miniatury.shared.zrob(model.items.map(\.windowID).filter { $0 != 0 }, token: token) { [weak self] gotowe in
            guard let self, self.widoczna, self.generation == pokolenie else { return }
            self.model.setThumbnails(gotowe)
        }
    }

    /// Zamawia ostry zrzut wybranego okna. Krotka zwloka przed zrzutem jest po to, zeby
    /// przejscie przez pol listy nie zamawialo dziesieciu zrzutow po drodze - liczy sie okno,
    /// na ktorym wybor ZOSTAL.
    private func zamowPodglad() {
        podgladToken?.cancel()
        guard widoczna, let pole = model.uklad.podglad, let wybrane = model.selectedItem,
              wybrane.windowID != 0, model.ostre[wybrane.id] == nil else { return }
        let token = CancelToken()
        podgladToken = token
        let (okno, id, pokolenie) = (wybrane.windowID, wybrane.id, generation)
        let pikseli = pole.width * (panel?.screen?.backingScaleFactor ?? 2)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard !token.isCancelled, let obraz = WindowThumbnails.capture(windowID: okno, maxWidth: pikseli) else { return }
            DispatchQueue.main.async {
                guard let self, self.widoczna, self.generation == pokolenie else { return }
                if self.model.ostre.count >= 8 { self.model.ostre = [:] }
                self.model.ostre[id] = obraz
            }
        }
    }
}
