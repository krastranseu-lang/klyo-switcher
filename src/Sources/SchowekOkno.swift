import AppKit
import SwiftUI

// MARK: - Okno schowka
//
// Dwie kolumny: po lewej wszystko, co ostatnio skopiowano, po prawej ulubione. Obie widac
// naraz, wiec rzecz uzywana codziennie jest zawsze pod tym samym klawiszem, niezaleznie od
// tego, ile sie w miedzyczasie skopiowalo.
//
// Okno przyjmuje klawisze, ale NIE aktywuje programu. Edytor pod spodem caly czas jest tym
// aktywnym, z kursorem w tym samym miejscu - dlatego wklejenie trafia tam, gdzie czlowiek
// pisal. Do 1.56 program wychodzil na wierzch, oddawal pierwszenstwo i liczyl, ze po 0,12 s
// kursor wroci na swoje miejsce.

final class ModelSchowka: ObservableObject {
    enum Kolumna { case historia, ulubione }

    enum Filtr: CaseIterable {
        case wszystko, tekst, linki, kod, obrazy, pliki

        var nazwa: String {
            switch self {
            case .wszystko: return "Wszystko"
            case .tekst: return "Tekst"
            case .linki: return "Linki"
            case .kod: return "Kod"
            case .obrazy: return "Obrazy"
            case .pliki: return "Pliki"
            }
        }

        func pasuje(_ rodzaj: RodzajWpisu) -> Bool {
            switch self {
            case .wszystko: return true
            case .tekst: return rodzaj == .tekst || rodzaj == .kolor
            case .linki: return rodzaj == .link
            case .kod: return rodzaj == .kod
            case .obrazy: return rodzaj == .obraz
            case .pliki: return rodzaj == .pliki
            }
        }
    }

    struct Edycja: Equatable {
        /// `nil` = nowy wpis pisany recznie.
        var id: UUID?
        var nazwa = ""
        var tekst = ""
        var grupa = ""
        /// Obrazu i plikow nie da sie przepisac, mozna je tylko nazwac.
        var zTrescia = true
    }

    @Published var fraza = "" { didSet { if fraza != oldValue { przelicz(); wybierzPierwszy() } } }
    @Published var filtr = Filtr.wszystko { didSet { if filtr != oldValue { przelicz(); wybierzPierwszy() } } }
    @Published private(set) var historia: [WpisSchowka] = []
    @Published private(set) var ulubione: [WpisSchowka] = []
    @Published private(set) var filtry: [Filtr] = []
    @Published var kolumna = Kolumna.historia
    /// Ostatni wskazany wpis kazdej kolumny. Po numerze, nie po pozycji: nowe kopiowanie
    /// w tle przesuwa liste, a wybor ma zostac na tym samym wpisie.
    @Published var wHistorii: UUID?
    @Published var wUlubionych: UUID?
    /// Zaznaczone dodatkowo (⇧↑↓ albo ⌘klik) - wklejaja sie razem.
    @Published var dodatkowe: Set<UUID> = []
    @Published var podglad = false
    @Published var odslonie = false
    @Published var edycja: Edycja?
    /// Okno zostaje po wklejeniu i po kliknieciu obok.
    @Published var zostaje = false

    private var szukane: [UUID: (tresc: Int, tekst: String)] = [:]

    func otworz() {
        fraza = ""
        filtr = .wszystko
        kolumna = .historia
        dodatkowe = []
        podglad = false
        odslonie = false
        edycja = nil
        przelicz()
        wybierzPierwszy()
        wUlubionych = ulubione.first?.id
    }

    func przelicz() {
        let magazyn = HistoriaSchowka.shared
        let slowa = SwitcherModel.uprosc(fraza).split(separator: " ").map(String.init)
        func pasuje(_ w: WpisSchowka) -> Bool {
            slowa.isEmpty || { let t = uproszczony(w); return slowa.allSatisfy(t.contains) }()
        }
        let cala = magazyn.historia
        filtry = Filtr.allCases.filter { f in f == .wszystko || cala.contains { f.pasuje($0.rodzaj) } }
        if filtry.count <= 2 { filtry = [] }
        historia = cala.filter { filtr.pasuje($0.rodzaj) && pasuje($0) }
        ulubione = magazyn.ulubione.filter(pasuje)
        if !historia.contains(where: { $0.id == wHistorii }) { wHistorii = historia.first?.id }
        if !ulubione.contains(where: { $0.id == wUlubionych }) { wUlubionych = ulubione.first?.id }
        dodatkowe = dodatkowe.filter { id in lista.contains { $0.id == id } }
    }

    /// Tresc bez ogonkow i wielkich liter liczy sie raz na wpis, nie przy kazdej literze.
    private func uproszczony(_ w: WpisSchowka) -> String {
        let znak = w.doSzukania.hashValue
        if let gotowe = szukane[w.id], gotowe.tresc == znak { return gotowe.tekst }
        let tekst = SwitcherModel.uprosc(w.doSzukania)
        szukane[w.id] = (znak, tekst)
        return tekst
    }

    private func wybierzPierwszy() {
        wHistorii = historia.first?.id
        wUlubionych = ulubione.first?.id
        dodatkowe = []
        // Fraza trafila tylko w ulubione - wybor idzie za nia, zamiast zostac w pustej liscie.
        if !fraza.isEmpty { kolumna = historia.isEmpty && !ulubione.isEmpty ? .ulubione : .historia }
    }

    var lista: [WpisSchowka] { kolumna == .historia ? historia : ulubione }
    var wybranyID: UUID? { kolumna == .historia ? wHistorii : wUlubionych }
    var wybrany: WpisSchowka? { lista.first { $0.id == wybranyID } }

    /// To, co pojdzie do wklejenia: zaznaczone razem, w kolejnosci listy, albo sam wybrany.
    var doWklejenia: [WpisSchowka] {
        dodatkowe.isEmpty ? wybrany.map { [$0] } ?? [] : lista.filter { dodatkowe.contains($0.id) || $0.id == wybranyID }
    }

    func wybierz(_ id: UUID, w kolumna: Kolumna) {
        if self.kolumna != kolumna { dodatkowe = [] }
        self.kolumna = kolumna
        if kolumna == .historia { wHistorii = id } else { wUlubionych = id }
        odslonie = false
    }

    func przesun(_ krok: Int, zaznaczajac: Bool = false) {
        let l = lista
        guard !l.isEmpty else { return }
        let teraz = l.firstIndex { $0.id == wybranyID } ?? 0
        let nowy = max(0, min(teraz + krok, l.count - 1))
        if zaznaczajac {
            if dodatkowe.contains(l[nowy].id) { dodatkowe.remove(l[teraz].id) }
            else { dodatkowe.formUnion([l[teraz].id, l[nowy].id]) }
        } else {
            dodatkowe = []
        }
        wybierz(l[nowy].id, w: kolumna)
    }

    func zmienKolumne(na cel: Kolumna? = nil) {
        let nowa = cel ?? (kolumna == .historia ? .ulubione : .historia)
        guard nowa != kolumna, nowa == .historia || !ulubione.isEmpty else { return }
        dodatkowe = []
        kolumna = nowa
        podglad = podglad && wybrany != nil
        odslonie = false
    }

    // MARK: Zmiany

    func przelaczUlubiony() {
        guard let w = wybrany else { return }
        HistoriaSchowka.shared.przelaczUlubiony(w.id)
        przelicz()
    }

    func usun() {
        let l = lista
        let cele = doWklejenia
        guard let pierwszy = cele.first, let miejsce = l.firstIndex(where: { $0.id == pierwszy.id }) else { return }
        for w in cele {
            if kolumna == .historia { HistoriaSchowka.shared.usunZHistorii(w.id) }
            else { HistoriaSchowka.shared.przelaczUlubiony(w.id) }
        }
        dodatkowe = []
        podglad = false
        przelicz()
        if lista.isEmpty { zmienKolumne() } else { wybierz(lista[min(miejsce, lista.count - 1)].id, w: kolumna) }
    }

    func edytuj(_ w: WpisSchowka?) {
        guard let w else { edycja = Edycja(); return }
        let zTrescia = w.rodzaj != .obraz && w.rodzaj != .pliki
        edycja = Edycja(id: w.id, nazwa: w.nazwa ?? "", tekst: zTrescia ? HistoriaSchowka.shared.pelnyTekst(w) : "",
                        grupa: w.grupa ?? "", zTrescia: zTrescia)
    }

    func zapiszEdycje() {
        guard let e = edycja else { return }
        guard !e.zTrescia || !e.tekst.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let id = HistoriaSchowka.shared.zapiszUlubiony(e.id, nazwa: e.nazwa, tekst: e.zTrescia ? e.tekst : nil, grupa: e.grupa)
        edycja = nil
        przelicz()
        if ulubione.contains(where: { $0.id == id }) { wybierz(id, w: .ulubione) }
    }
}

/// Panel przyjmuje klawisze, choc program nie jest aktywny - tak samo dziala Spotlight.
private final class PanelSchowka: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class SchowekOknoController: NSObject, NSWindowDelegate {
    static let shared = SchowekOknoController()

    private var okno: PanelSchowka?
    private let model = ModelSchowka()
    private var podsluch: Any?
    private var zmiany: NSObjectProtocol?
    /// Skrot jest dalej trzymany od chwili otwarcia. Kolejne V przesuwa wtedy wybor w dol,
    /// a puszczenie klawiszy wkleja - jak ⌘⇥, tylko dla schowka.
    private var trzymany = false
    private var przesuniety = false

    private override init() { super.init() }

    private var widoczne: Bool { okno?.isVisible == true }

    /// Skrot: otwiera, przy trzymaniu wybiera nastepny, a nacisniety ponownie zamyka.
    func przelacz() {
        if widoczne, trzymany {
            przesuniety = true
            model.przesun(1)
        } else if widoczne, okno?.isKeyWindow == true {
            schowaj()
        } else {
            pokaz()
            trzymany = !HotkeyModifier.wcisniete.isEmpty
        }
    }

    func pokaz() {
        HistoriaSchowka.shared.sprawdz()
        trzymany = false
        przesuniety = false
        if !widoczne { model.otworz() }
        let panel = przygotujOkno()
        let mysz = NSEvent.mouseLocation
        let ekran = NSScreen.screens.first { NSMouseInRect(mysz, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let widok = ekran.visibleFrame
        let rozmiar = NSSize(width: min(1040, widok.width - 60), height: min(660, widok.height - 80))
        if !widoczne || panel.screen != ekran {
            panel.setFrame(NSRect(x: widok.midX - rozmiar.width / 2, y: widok.midY - rozmiar.height / 2 + widok.height * 0.03,
                                  width: rozmiar.width, height: rozmiar.height), display: true)
        }
        panel.makeKeyAndOrderFront(nil)
        if podsluch == nil {
            podsluch = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] zdarzenie in
                self?.klawisz(zdarzenie) ?? zdarzenie
            }
        }
    }

    func schowaj() {
        trzymany = false
        okno?.orderOut(nil)
        if let podsluch { NSEvent.removeMonitor(podsluch) }
        podsluch = nil
        model.zostaje = false
        model.edycja = nil
    }

    private func przygotujOkno() -> PanelSchowka {
        if let okno { return okno }
        let panel = PanelSchowka(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
                                 styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel, .resizable],
                                 backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for przycisk in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(przycisk)?.isHidden = true
        }
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.minSize = NSSize(width: 760, height: 460)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: WidokSchowka(model: model, dzialania: self))
        okno = panel
        zmiany = NotificationCenter.default.addObserver(forName: .klyoSchowekZmieniony, object: nil, queue: .main) { [weak self] _ in
            if self?.widoczne == true { self?.model.przelicz() }
        }
        return panel
    }

    /// Klikniecie obok zamyka, tak jak w Spotlight. Przypiete okno zostaje.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.widoczne, !self.model.zostaje, self.okno?.isKeyWindow == false,
                  self.okno?.attachedSheet == nil, NSEvent.pressedMouseButtons == 0 else { return }
            self.schowaj()
        }
    }

    // MARK: - Klawisze

    private func klawisz(_ e: NSEvent) -> NSEvent? {
        guard okno?.isKeyWindow == true else { return e }
        let mod = e.modifierFlags.intersection([.command, .shift, .option, .control])

        if e.type == .flagsChanged {
            if trzymany, HotkeyModifier.wcisniete.isEmpty {
                trzymany = false
                if przesuniety { wklej() }
            }
            return e
        }

        if model.edycja != nil {
            switch (e.keyCode, mod) {
            case (53, _): model.edycja = nil
            case (36, .command), (76, .command): model.zapiszEdycje()
            default: return e
            }
            return nil
        }

        // Pole szukania ma zaznaczony kawalek tekstu - ⌘C i ⌘X naleza wtedy do niego.
        let pole = okno?.firstResponder as? NSTextView
        let zaznaczenieWPolu = (pole?.selectedRange().length ?? 0) > 0

        switch (e.keyCode, mod) {
        case (53, _):                                        // esc
            if model.podglad { model.podglad = false }
            else if !model.dodatkowe.isEmpty { model.dodatkowe = [] }
            else if !model.fraza.isEmpty { model.fraza = "" }
            else { schowaj() }
        case (125, []): model.przesun(1)                     // strzalki
        case (126, []): model.przesun(-1)
        case (125, .shift): model.przesun(1, zaznaczajac: true)
        case (126, .shift): model.przesun(-1, zaznaczajac: true)
        case (125, .command): model.przesun(10_000)
        case (126, .command): model.przesun(-10_000)
        case (121, _): model.przesun(6)
        case (116, _): model.przesun(-6)
        case (48, []), (48, .shift): model.zmienKolumne()    // tab
        case (124, []) where model.fraza.isEmpty: model.zmienKolumne(na: .ulubione)
        case (123, []) where model.fraza.isEmpty: model.zmienKolumne(na: .historia)
        case (36, []), (76, _): wklej()                      // enter
        case (36, .shift): wklej(samTekst: true)
        case (49, []) where model.fraza.isEmpty && model.wybrany != nil: model.podglad.toggle()
        case (8, .command) where !zaznaczenieWPolu: skopiuj() // C
        case (2, .command): model.przelaczUlubiony()         // D
        case (14, .command): if let w = model.wybrany { model.edytuj(w) }  // E
        case (45, .command): model.edytuj(nil)               // N
        case (31, .command): otworz()                        // O
        case (51, .command): model.usun()                    // cofanie
        case (43, .command): ustawienia()                    // przecinek
        default:
            // ⌘1…9 wkleja z historii, ⌥1…9 z ulubionych.
            if mod == .command || mod == .option, let cyfra = HotkeyRouter.digitKeys[Int64(e.keyCode)] {
                let l = mod == .command ? model.historia : model.ulubione
                if l.indices.contains(cyfra - 1) { wklej([l[cyfra - 1]]) }
                return nil
            }
            return e
        }
        return nil
    }

    // MARK: - Dzialania

    func wklej(_ wpisy: [WpisSchowka]? = nil, samTekst: Bool = false) {
        let lista = wpisy ?? model.doWklejenia
        guard let pierwszy = lista.first else { return }
        let gotowe = lista.count > 1 ? HistoriaSchowka.shared.wstawDoSchowka(razem: lista)
            : HistoriaSchowka.shared.wstawDoSchowka(pierwszy, samTekst: samTekst)
        guard gotowe else {
            ToastPresenter.shared.show(brakTresci(pierwszy, samTekst: samTekst), symbol: "exclamationmark.triangle.fill")
            return
        }
        // Panel musi przestac przyjmowac klawisze, zanim pojdzie ⌘V - inaczej wkleilibysmy
        // do wlasnego pola szukania. Edytor pod spodem jest aktywny caly czas.
        let zostaje = model.zostaje
        if zostaje { okno?.orderOut(nil) } else { schowaj() }
        Wklejanie.wklejGdyPuszczone {
            if zostaje { self.okno?.orderFrontRegardless() }
        }
    }

    func skopiuj() {
        let lista = model.doWklejenia
        guard !lista.isEmpty, HistoriaSchowka.shared.wstawDoSchowka(razem: lista) else { return }
        ToastPresenter.shared.show(lista.count > 1 ? "Skopiowane razem: \(lista.count)" : "Skopiowane", symbol: "doc.on.doc.fill")
        if !model.zostaje { schowaj() }
    }

    /// Link w przegladarce, plik w Finderze, a tresc ze strony - na tej stronie.
    func otworz() {
        guard let w = model.wybrany else { return }
        if w.rodzaj == .link, let url = RozpoznanieTresci.adres(w.tekst.trimmingCharacters(in: .whitespacesAndNewlines)) {
            NSWorkspace.shared.open(url)
        } else if let pliki = w.sciezki {
            NSWorkspace.shared.activateFileViewerSelecting(pliki.map { URL(fileURLWithPath: $0) })
        } else if let adres = w.adresZrodla.flatMap(RozpoznanieTresci.adres) {
            NSWorkspace.shared.open(adres)
        } else {
            return
        }
        schowaj()
    }

    func ustawienia() {
        schowaj()
        SettingsWindowController.shared.show(tab: .schowek)
    }

    private func brakTresci(_ w: WpisSchowka, samTekst: Bool) -> String {
        if w.rodzaj == .obraz, samTekst { return "Na tym obrazie nie ma tekstu do wklejenia" }
        if w.rodzaj == .pliki { return "Tego pliku nie ma już na dysku" }
        return "Tej treści nie ma już na dysku"
    }
}

extension HotkeyModifier {
    /// Modyfikatory fizycznie wcisniete w tej chwili.
    static var wcisniete: CGEventFlags {
        CGEventSource.flagsState(.hidSystemState)
            .intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
    }
}

extension Notification.Name {
    static let klyoSchowekZmieniony = Notification.Name("klyo.schowek-zmieniony")
}
