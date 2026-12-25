import AppKit
import SwiftUI

enum HUDLayout {
    static let padding: CGFloat = 18
    static let cardWidth: CGFloat = 186
    static let cardHeight: CGFloat = 178
    /// Kadr 170×106 - proporcje zblizone do ekranu, wiec caly zrzut okna miesci sie
    /// bez ucinania, a miniatura jest na tyle duza, ze widac, co jest w oknie.
    static let previewHeight: CGFloat = 106
    static let gap: CGFloat = 12
    static let sectionGap: CGFloat = 14
    static let footerHeight: CGFloat = 40
    static let maxColumns: Int = 7
    /// Odstep miedzy kartami a podgladem wybranego okna.
    static let odstepPodgladu: CGFloat = 18

    /// Ile kart w rzedzie i ile miejsca na podglad wybranego okna.
    ///
    /// Podglad ma WLASNE miejsce obok kart. Do 1.56 wyskakiwal na nich: zaslanial pol listy,
    /// klikniecie w niego trafialo w niewidoczna karte pod spodem, a ruch mysza w jego strone
    /// przerzucal go na druga strone panelu.
    struct Uklad: Equatable {
        var kolumny: Int
        var podglad: CGSize?
    }

    static func uklad(okien ile: Int, ekran: NSScreen, zPodgladem: Bool) -> Uklad {
        uklad(okien: ile, szerokosc: ekran.frame.width, wysokosc: ekran.visibleFrame.height, zPodgladem: zPodgladem)
    }

    static func uklad(okien ile: Int, szerokosc: CGFloat, wysokosc: CGFloat, zPodgladem: Bool) -> Uklad {
        let zwykly = Uklad(kolumny: columns(for: ile, screenWidth: szerokosc), podglad: nil)
        guard zPodgladem, ile > 0 else { return zwykly }
        let najwiecej = maxRows(screenHeight: wysokosc + 90)
        let wygodnie = min(najwiecej, ile <= 6 ? 2 : (ile <= 12 ? 3 : 4))
        for rzedy in wygodnie...najwiecej {
            let kolumny = Int(ceil(Double(ile) / Double(rzedy)))
            let wysokoscKart = CGFloat(max(2, rzedy)) * (cardHeight + gap) - gap
            let wolne = szerokosc - 48 - padding * 2 - szerokoscKart(kolumny) - odstepPodgladu
            let podglad = min(wolne, min(820, max(560, szerokosc * 0.46)), wysokoscKart * 1.6)
            if podglad >= 380 { return Uklad(kolumny: kolumny, podglad: CGSize(width: podglad.rounded(), height: wysokoscKart)) }
        }
        // Okien jest tyle, ze czytelny podglad zabralby miejsce kartom. Wazniejsza jest lista.
        return zwykly
    }

    static func szerokoscKart(_ kolumny: Int) -> CGFloat {
        CGFloat(max(1, kolumny)) * (cardWidth + gap) - gap
    }

    static func columns(for count: Int, screenWidth: CGFloat) -> Int {
        guard count > 0 else { return 1 }
        let usable = screenWidth - 140 - padding * 2 + gap
        let fitting = Int(floor(usable / (cardWidth + gap)))
        return max(1, min(min(count, maxColumns), max(1, fitting)))
    }

    /// Ile rzedow kart zmiesci sie na ekranie bez wychodzenia poza jego krawedzie.
    static func maxRows(screenHeight: CGFloat) -> Int {
        let usable = screenHeight - 140 - padding * 2 - sectionGap - footerHeight + gap
        return max(1, Int(floor(usable / (cardHeight + gap))))
    }

    /// Ile kart zmiesci sie na tym ekranie naraz.
    static func pojemnosc(ekranu ekran: NSScreen) -> Int {
        columns(for: 1000, screenWidth: ekran.frame.width) * maxRows(screenHeight: ekran.visibleFrame.height)
    }

    static func panelSize(count: Int, uklad: Uklad) -> NSSize {
        let rows = max(1, Int(ceil(Double(count) / Double(max(1, uklad.kolumny)))))
        let karty = CGFloat(rows) * (cardHeight + gap) - gap
        return NSSize(width: padding * 2 + szerokoscKart(uklad.kolumny) + (uklad.podglad.map { $0.width + odstepPodgladu } ?? 0),
                      height: padding * 2 + max(karty, uklad.podglad?.height ?? 0) + sectionGap + footerHeight)
    }
}

final class SwitcherModel: ObservableObject {
    /// Pelna lista okien z tej sesji. `items` to jej przefiltrowany widok, wiec
    /// skasowanie frazy przywraca wszystko bez ponownego zbierania okien.
    private(set) var wszystkie: [SwitcherItem] = []
    /// Ile kart miesci sie na ekranie. Okna spoza tej liczby nie gina: znajduje je pisanie.
    var miejsc = Int.max
    /// Wybor sprzed szukania - wraca po skasowaniu frazy.
    private var wyborPoczatkowy = 0
    @Published private(set) var fraza: String = ""
    @Published var items: [SwitcherItem] = [] { didSet { przeliczPierwszeKarty(); zglosWybor() } }
    /// Karty, ktore sa PIERWSZYM oknem swojego programu na liscie.
    ///
    /// Ulubiony jest programem, nie oknem - wiec znak ulubionego nalezy sie jednej
    /// karcie, a nie kazdemu z pietnastu okien Chrome. Bez tego rozroznienia lista
    /// zapelnia sie gwiazdkami i przestaja one cokolwiek znaczyc.
    private(set) var pierwszeKarty: Set<String> = []
    @Published var selection: Int = 0 { didSet { zglosWybor() } }
    @Published var uklad = HUDLayout.Uklad(kolumny: 1, podglad: nil)
    var columns: Int { uklad.kolumny }
    /// Ostre zrzuty okien, ktore byly juz wybrane w tej sesji. Miniatura na karcie ma 170 px:
    /// widac po niej UKLAD okna, ale nie tresc, a przy kilku podobnych stronach to za malo.
    @Published var ostre: [String: NSImage] = [:]
    /// Wolane, gdy wybrana jest inna karta - obojetnie, czy klawiatura, czy mysza.
    var onZmianaWyboru: (() -> Void)?
    private var zgloszony: String?

    private func zglosWybor() {
        guard selectedItem?.id != zgloszony else { return }
        zgloszony = selectedItem?.id
        onZmianaWyboru?()
    }
    @Published var hoveredID: String?

    /// Mysz wybiera karte dopiero wtedy, gdy czlowiek nia RUSZY.
    ///
    /// Lista pokazuje sie pod kursorem, ktory akurat gdzies stoi. Kiedys samo to przestawialo
    /// wybor tuz przed puszczeniem klawisza i program przelaczal na zle okno, wiec mysz nie
    /// wybierala wcale - i wtedy najechanie na karte nie robilo nic. Ruch reki odroznia jedno
    /// od drugiego: kursor stojacy w miejscu nie znaczy nic, przesuniety znaczy „to okno".
    private var kursorNaPoczatku = NSPoint.zero
    static let ruchReki: CGFloat = 8
    /// Do podstawienia w probie.
    var polozenieKursora: () -> NSPoint = { NSEvent.mouseLocation }

    /// Nowa lista albo wybor klawiszem: od tej chwili mysz musi ruszyc sie na nowo.
    func zapamietajKursor() { kursorNaPoczatku = polozenieKursora() }

    func kursorNad(_ id: String) {
        if hoveredID != id { hoveredID = id }
        let teraz = polozenieKursora()
        guard hypot(teraz.x - kursorNaPoczatku.x, teraz.y - kursorNaPoczatku.y) >= SwitcherModel.ruchReki,
              let miejsce = index(of: id) else { return }
        kursorNaPoczatku = NSPoint(x: -10_000, y: -10_000)
        if selection != miejsce { selection = miejsce }
    }

    var onPick: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onQuit: ((Int) -> Void)?
    var onPrzypnij: ((Int) -> Void)?
    var onWyciszenie: ((Int) -> Void)?
    /// Licznik przerysowania po zmianie ulubionych - `Ulubione` trzyma stan poza
    /// modelem, wiec SwiftUI nie ma jak sam zauwazyc, ze gwiazdka sie przeniosla.
    @Published var wersjaUlubionych = 0

    func odswiezUlubione() {
        Ulubione.odswiez()
        wersjaUlubionych &+= 1
    }

    var rows: [[SwitcherItem]] {
        guard columns > 0, !items.isEmpty else { return [] }
        var result: [[SwitcherItem]] = []
        var index = 0
        while index < items.count {
            let end = min(index + columns, items.count)
            result.append(Array(items[index..<end]))
            index = end
        }
        return result
    }

    var selectedItem: SwitcherItem? {
        items.indices.contains(selection) ? items[selection] : nil
    }

    private func przeliczPierwszeKarty() {
        var widziane = Set<String>()
        var wynik = Set<String>()
        for pozycja in items {
            let klucz = pozycja.bundleID.isEmpty ? pozycja.subtitle : pozycja.bundleID
            if widziane.insert(klucz).inserted { wynik.insert(pozycja.id) }
        }
        pierwszeKarty = wynik
    }

    func ustawWszystkie(_ lista: [SwitcherItem], wybor: Int = 0) {
        wszystkie = lista
        fraza = ""
        items = Array(lista.prefix(miejsc))
        selection = max(0, min(wybor, items.count - 1))
        wyborPoczatkowy = selection
    }

    /// Nastepna pozycja listy. Przytrzymany klawisz staje na koncu zamiast zawijac:
    /// przy szybkim powtarzaniu nie da sie wtedy przestrzelic calej listy w kolko.
    static func nastepny(_ wybor: Int, z ile: Int, _ krok: KrokListy) -> Int {
        guard ile > 0 else { return 0 }
        let nowy = wybor + (krok.doPrzodu ? 1 : -1)
        if krok.trzymany { return max(0, min(nowy, ile - 1)) }
        return (nowy + ile) % ile
    }

    func usun(_ identyfikatory: Set<String>) {
        let miejsce = selection
        wszystkie.removeAll { identyfikatory.contains($0.id) }
        items.removeAll { identyfikatory.contains($0.id) }
        dopelnij()
        selection = max(0, min(miejsce, items.count - 1))
        wyborPoczatkowy = min(wyborPoczatkowy, max(0, wszystkie.count - 1))
        hoveredID = nil
    }

    /// Nowy stan okien naniesiony na otwarta liste. Karty zostaja na swoich miejscach:
    /// znikaja tylko okna, ktorych juz nie ma, a nowe dochodza na koncu.
    func uzgodnij(z nowe: [SwitcherItem]) {
        var swieze = Dictionary(nowe.map { ($0.id, $0) }, uniquingKeysWith: { pierwszy, _ in pierwszy })
        let wybrany = selectedItem?.id
        var lista: [SwitcherItem] = []
        for stare in wszystkie {
            guard var okno = swieze.removeValue(forKey: stare.id) else { continue }
            okno.thumbnail = stare.thumbnail
            lista.append(okno)
        }
        lista.append(contentsOf: nowe.filter { swieze[$0.id] != nil })
        wszystkie = lista
        przefiltruj()
        if let wybrany, let miejsce = items.firstIndex(where: { $0.id == wybrany }) {
            selection = miejsce
        } else {
            selection = max(0, min(selection, items.count - 1))
        }
    }

    // MARK: - Szukanie po nazwie

    /// `pomijajac` to okno, w ktorym czlowiek juz jest: wpisujac nazwe programu, z ktorego
    /// wychodzi, szuka jego DRUGIEGO okna, wiec biezace nie staje sie wyborem.
    func dopiszDoFrazy(_ znak: String, pomijajac biezace: CGWindowID) {
        zmienFraze(fraza + znak, pomijajac: biezace)
    }

    func skasujZnakFrazy(pomijajac biezace: CGWindowID) {
        guard !fraza.isEmpty else { return }
        zmienFraze(String(fraza.dropLast()), pomijajac: biezace)
    }

    func wyczyscFraze() { zmienFraze("", pomijajac: 0) }

    private func zmienFraze(_ nowa: String, pomijajac biezace: CGWindowID) {
        fraza = nowa
        przefiltruj()
        if nowa.isEmpty {
            selection = max(0, min(wyborPoczatkowy, items.count - 1))
        } else {
            selection = items.count > 1 && biezace != 0 && items[0].windowID == biezace ? 1 : 0
        }
        hoveredID = nil
    }

    /// Filtr dziala na tytule okna I nazwie programu, bez ogladania sie na wielkosc
    /// liter oraz na ogonki - „zlec" znajdzie „Zlecenia", a „lodz" znajdzie „Łódź".
    /// Pierwsze ida okna, w ktorych od frazy ZACZYNA SIE slowo: „co" to raczej Code
    /// niz „Notes" z tytulem „Porownanie kosztow".
    private func przefiltruj() {
        let szukane = SwitcherModel.uprosc(fraza)
        guard !szukane.isEmpty else {
            items = Array(wszystkie.prefix(miejsc))
            return
        }
        var trafienia: [(waga: Int, okno: SwitcherItem)] = []
        for okno in wszystkie {
            let program = SwitcherModel.uprosc(okno.subtitle), tytul = SwitcherModel.uprosc(okno.title)
            if SwitcherModel.zaczynaSlowo(program, szukane) { trafienia.append((0, okno)) }
            else if SwitcherModel.zaczynaSlowo(tytul, szukane) { trafienia.append((1, okno)) }
            else if program.contains(szukane) || tytul.contains(szukane) { trafienia.append((2, okno)) }
        }
        items = Array((0...2).flatMap { waga in trafienia.filter { $0.waga == waga }.map(\.okno) }.prefix(miejsc))
    }

    /// Po usunieciu karty w wolne miejsce wchodzi okno, ktore sie dotad nie miescilo.
    private func dopelnij() {
        if fraza.isEmpty, items.count < miejsc, items.count < wszystkie.count { przefiltruj() }
    }

    private static func zaczynaSlowo(_ tekst: String, _ szukane: String) -> Bool {
        if tekst.hasPrefix(szukane) { return true }
        var od = tekst.startIndex
        while let gdzie = tekst.range(of: szukane, range: od..<tekst.endIndex) {
            if !tekst[tekst.index(before: gdzie.lowerBound)].isLetter { return true }
            od = tekst.index(after: gdzie.lowerBound)
        }
        return false
    }

    static func uprosc(_ tekst: String) -> String {
        tekst.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pl_PL"))
    }

    /// Ile okien jest poza widokiem: odpadly przez fraze albo sie nie zmiescily. Stopka
    /// mowi o tym wprost, zeby nikt nie pomyslal, ze polowa okien zniknela z systemu.
    var pozaWidokiem: Int { max(0, wszystkie.count - items.count) }

    func index(of id: String) -> Int? {
        items.firstIndex { $0.id == id }
    }

    /// Miniatury wchodza paczkami - jedna zmiana `items` na paczke zamiast
    /// jednego przerysowania HUD-a na kazde okno.
    func setThumbnails(_ gotowe: [CGWindowID: NSImage]) {
        for index in wszystkie.indices {
            if let obraz = gotowe[wszystkie[index].windowID] { wszystkie[index].thumbnail = obraz }
        }
        var nowe = items
        var zmiana = false
        for index in nowe.indices {
            guard let obraz = gotowe[nowe[index].windowID] else { continue }
            nowe[index].thumbnail = obraz
            zmiana = true
        }
        if zmiana { items = nowe }
    }

    // MARK: - Mysz

    /// Nowa sesja zaczyna sie bez podswietlenia pod kursorem.
    func wyczyscPodswietlenie() {
        hoveredID = nil
    }

    // MARK: - Klawiatura

    /// Ruch po siatce: w poziomie po kolei z zawinieciem, w pionie o rzad w tej samej
    /// kolumnie - z ostatniego rzedu na pierwszy i odwrotnie.
    func move(_ direction: ArrowDirection) {
        let count = items.count
        guard count > 0 else { return }
        let cols = max(1, columns)
        switch direction {
        case .right:
            selection = (selection + 1) % count
        case .left:
            selection = (selection - 1 + count) % count
        case .down:
            let next = selection + cols
            selection = next < count ? next : selection % cols
        case .up:
            let previous = selection - cols
            if previous >= 0 {
                selection = previous
            } else {
                let column = selection % cols
                let lastRowStart = ((count - 1) / cols) * cols
                selection = min(lastRowStart + column, count - 1)
            }
        }
    }
}

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        VStack(alignment: .leading, spacing: HUDLayout.sectionGap) {
            HStack(alignment: .top, spacing: HUDLayout.odstepPodgladu) {
                VStack(alignment: .leading, spacing: HUDLayout.gap) {
                    ForEach(Array(model.rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: HUDLayout.gap) {
                            ForEach(row) { item in
                                card(for: item)
                            }
                            // Ostatni rzad bywa niepelny - rozpieracz trzyma go przy lewej
                            // krawedzi zamiast srodkowac wzgledem pelnych rzedow.
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(width: HUDLayout.szerokoscKart(model.columns), alignment: .topLeading)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: model.selection)
                .animation(.easeOut(duration: 0.14), value: model.items.count)

                if let pole = model.uklad.podglad { podglad(pole) }
            }
            .frame(maxHeight: .infinity, alignment: .top)

            footer
        }
        .padding(HUDLayout.padding)
        .background(
            ZStack {
                VisualEffectBackground()
                LinearGradient(
                    colors: [Color.white.opacity(0.06), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        // Dwie krawedzie zamiast jednej: bialy wlos tuz przy szkle (to on daje
        // wrazenie grubosci) i kolorowa obwodka na zewnatrz. Osobno, bo jedna
        // linia nie umie byc naraz jasna i barwna.
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .inset(by: -0.5)
                .strokeBorder(Barwy.obramowanieDelikatne, lineWidth: 1.2)
        )
        // Cien w dwoch warstwach: waski i ciemny tuz pod panelem (odklejenie od
        // tla) oraz szeroki i miekki (glebia). Jedna warstwa daje albo plaska
        // ramke, albo szara mgle - nigdy obu naraz.
        .shadow(color: Color.black.opacity(0.30), radius: 10, y: 4)
        .shadow(color: Color.black.opacity(0.26), radius: 38, y: 16)
    }

    /// O ile rosnie karta pod kursorem - zalezy od wybranego rysunkiem wariantu.
    private var skalaPodKursorem: CGFloat {
        switch Settings.trybPodgladu {
        case .duzy: return 1.0           // tresc widac w podgladzie obok
        case .powiekszenie: return 1.34  // cala robota robi sama karta
        case .brak: return 1.0
        }
    }

    // MARK: - Podglad wybranego okna

    /// Wybrane okno w takim rozmiarze, ze da sie przeczytac tresc.
    ///
    /// Powod istnienia jednym zdaniem wlasciciela projektu: „jak masz kilka podobnych stron
    /// otwartych, musisz przeczytac jakakolwiek tresc, zeby wiedziec, ktory Chrome otworzyc".
    /// Najpierw stoi tu miniatura z karty, po chwili w to samo miejsce wchodzi ostry zrzut -
    /// dzieki temu przy szybkim chodzeniu po liscie nic nie mruga. Klikniecie przelacza.
    private func podglad(_ pole: CGSize) -> some View {
        let okno = model.selectedItem
        let obraz = okno.flatMap { model.ostre[$0.id] ?? $0.thumbnail }
        return ZStack {
            if let obraz {
                Image(nsImage: obraz)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.32), radius: 14, y: 6)
            } else if let ikona = okno?.icon {
                Image(nsImage: ikona).resizable().frame(width: 112, height: 112)
                    .shadow(color: Color.black.opacity(0.3), radius: 12, y: 5)
            }
        }
        .frame(width: pole.width, height: pole.height)
        .contentShape(Rectangle())
        .onTapGesture { model.onPick?(model.selection) }
        .accessibilityHidden(true)
    }

    // MARK: - Stopka

    private var footer: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(model.selectedItem?.title
                         ?? (model.fraza.isEmpty ? "Brak otwartych okien" : "Nic nie pasuje do „\(model.fraza)”"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // Zapowiedz skutku: wybor tej karty przelaczy biurko.
                    if let label = model.selectedItem?.place.label {
                        Text("→ \(label)")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                            .fixedSize()
                    }
                }
                hints
            }
            Spacer(minLength: 8)
            if !model.fraza.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(model.fraza)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                    if model.pozaWidokiem > 0 {
                        Text("−\(model.pozaWidokiem)")
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                .fixedSize()
            }
            if !model.items.isEmpty {
                Text("\(model.selection + 1) / \(model.items.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.primary.opacity(0.09)))
            }
        }
        .frame(height: HUDLayout.footerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Podpowiedzi, ktore mieszcza sie w panelu. Przy dwoch oknach panel ma 420 pt
    /// i pelna lista skrotow lamala sie na kilka wierszy pod karta.
    private var hints: some View {
        let symbol = Settings.modifier.symbol
        let telefon = Settings.telefonWidoczny ? [("\(symbol)P", "na telefon")] : []
        let wszystkie: [(String, String)] = [
            ("pisz", "szukaj"), ("\(symbol)W", "zamknij okno"), ("\(symbol)Q", "zakończ program"),
            ("\(symbol)1–9", "skok"), ("\(symbol)`", "okna programu")
        ] + telefon + [("\(symbol)D", "ulubione"), ("\(symbol)M", "wycisz"), ("esc", "anuluj")]
        return ViewThatFits(in: .horizontal) {
            wiersz(wszystkie)
            wiersz(Array(wszystkie.prefix(6)))
            wiersz(Array(wszystkie.prefix(4)))
            wiersz(Array(wszystkie.prefix(3)))
            wiersz(Array(wszystkie.prefix(1)))
        }
        .foregroundStyle(.secondary)
    }

    private func wiersz(_ pary: [(String, String)]) -> some View {
        HStack(spacing: 7) {
            ForEach(pary, id: \.0) { para in hint(para.0, para.1) }
        }
        .fixedSize()
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                )
            Text(label)
                .font(.system(size: 10))
        }
    }

    // MARK: - Karta okna

    private func card(for item: SwitcherItem) -> some View {
        let isSelected = model.selectedItem?.id == item.id
        // Miejsce w ulubionych decyduje o obramowaniu i poświacie całej karty —
        // gwiazdka w rogu sama w sobie jest za mała, żeby rozpoznać ulubiony
        // program kątem oka w rzędzie kilkunastu kart.
        // Znak ulubionego dostaje tylko pierwsze okno danego programu na liscie.
        let podKursorem = model.hoveredID == item.id
        let pierwszaTegoProgramu = model.pierwszeKarty.contains(item.id)
        let ulubione = pierwszaTegoProgramu ? Ulubione.miejsce(programu: item.bundleID) : nil
        let barwaUlubionego = ulubione.map(PaletaUlubionych.barwa)
        // Przyciski widac ZAWSZE. Chowanie ich pod kursorem zmuszaloby do szukania
        // ich myszka, a mysz w tym oknie celowo nic nie wybiera.
        let showsControls = true

        // Wartosci GOTOWE, nie wyrazenia do rozwiazania w srodku lancucha
        // modyfikatorow — kompilator SwiftUI dusi sie na zagniezdzonych ternarach
        // zmieszanych z opcjonalnym `map`, tak jak przy oknie zgod (Uprawnienia.swift).
        // Obramowanie ulubionego jest CELOWO delikatne. Pierwsza wersja swiecila
        // mocno i wygladala dobrze na jednej karcie - ale ulubiony jest PROGRAM,
        // a nie okno, wiec przy pietnastu oknach Chrome pietnascie kart dostawalo
        // bursztynowa ramke i cala lista stawala sie zolta. Znak, ktory dostaje
        // polowa listy, przestaje byc znakiem.
        // Ulubione maja byc widoczne KATEM OKA, bo po to sa: zeby dalo sie w nie
        // trafic mysza bez czytania listy. Wczesniejsza wersja przygaszala je tak
        // mocno (0,34), ze przestaly cokolwiek mowic - ale wtedy znak dostawalo
        // kilkanascie kart naraz. Teraz znak ma tylko PIERWSZE okno programu,
        // wiec moze byc wyrazny bez zamieniania listy w choinke.
        let barwaObramowania: Color = isSelected
            ? Color.accentColor.opacity(0.95)
            : (barwaUlubionego ?? Color.white).opacity(barwaUlubionego != nil ? 0.95 : 0.055)
        let grubosc: CGFloat = isSelected ? 1.8 : (barwaUlubionego != nil ? 2.2 : 1)
        let poswiataBarwa: Color = barwaUlubionego ?? .clear
        let poswiataOpacja: Double = ulubione == 0 ? 0.55 : (barwaUlubionego != nil ? 0.35 : 0)
        let poswiataPromien: CGFloat = ulubione == 0 ? 12 : (barwaUlubionego != nil ? 8 : 0)
        // Tlo karty jako gradient, nie plaski kolor: plaska plama w kolorze akcentu
        // wyglada jak zaznaczenie w tabelce, a nie jak karta, ktora stoi wyzej.
        // Tlo karty ulubionego jest zabarwione jego kolorem - to widac wczesniej
        // niz obramowanie, bo zajmuje cala karte, a nie jej krawedz.
        let barwaTla: Color = barwaUlubionego ?? Color.primary
        let gornaBarwa: Color = isSelected
            ? Color.accentColor.opacity(0.38)
            : barwaTla.opacity(barwaUlubionego != nil ? 0.22 : 0.07)
        let dolnaBarwa: Color = isSelected
            ? Color.accentColor.opacity(0.16)
            : barwaTla.opacity(barwaUlubionego != nil ? 0.07 : 0.03)
        let tloKarty = LinearGradient(colors: [gornaBarwa, dolnaBarwa], startPoint: .top, endPoint: .bottom)
        // Niewybrane karty odrobine przygaszone - wzrok idzie tam, gdzie trzeba,
        // a lista nie zamienia sie w rownomierna sciane kwadratow.
        let przejrzystosc: Double = isSelected ? 1.0 : 0.93
        // Drugi wiersz powtarzajacy pierwszy to zmarnowany wiersz. Okno bez wlasnego
        // tytulu nazywa sie tak, jak program - wtedy pod spodem lepiej powiedziec,
        // GDZIE ono jest, niz drugi raz to samo.
        // Polozenie okna stoi juz na plakietce nad miniatura, wiec powtorzone pod
        // spodem byloby trzecim napisem o tym samym. Gdy nie ma czego napisac,
        // wiersz zostaje pusty - pusty wiersz czyta sie szybciej niz powtorzenie.
        let podtytul: String = {
            let tytul = item.title.trimmingCharacters(in: .whitespaces)
            let opis = item.subtitle.trimmingCharacters(in: .whitespaces)
            return opis == tytul ? "" : opis
        }()

        return VStack(alignment: .leading, spacing: 7) {
            preview(for: item, showsControls: showsControls, isSelected: isSelected)

            Text(item.title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .multilineTextAlignment(.leading)
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)

            HStack(spacing: 3) {
                if item.isMinimized {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 7.5))
                }
                Text(podtytul)
                    .font(.system(size: 9))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
            .opacity(podtytul.isEmpty ? 0 : 1)
        }
        .padding(9)
        .frame(width: HUDLayout.cardWidth, height: HUDLayout.cardHeight, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(tloKarty)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(barwaObramowania, lineWidth: grubosc)
        )
        // Wlos u gory karty - swiatlo padajace z gory. Bez niego karta na ciemnym
        // tle wyglada jak wyciety otwor, a nie jak plytka lezaca na szkle.
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .inset(by: 0.5)
                .strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.20), Color.clear],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
        )
        .opacity(przejrzystosc)
        // Wybrana karta stoi minimalnie blizej patrzacego. Czarny cien rysujemy
        // TYLKO pod nia: cien pod kazda karta zamienilby liste w szarą papkę
        // i kosztowal klatki na starszym sprzecie.
        .shadow(color: Color.black.opacity(isSelected ? 0.28 : 0), radius: isSelected ? 14 : 0, y: isSelected ? 5 : 0)
        // Kolorowa poświata ulubionego — osobna warstwa cienia, więc nie gasi
        // czarnego cienia karty wybranej. Świeci zawsze, także gdy karta jest
        // akurat zaznaczona, żeby zaznaczenie ulubionego nie „gubiło" koloru.
        .shadow(color: poswiataBarwa.opacity(poswiataOpacja), radius: poswiataPromien)
        .scaleEffect(max(podKursorem ? skalaPodKursorem : 1, isSelected ? 1.035 : 1))
        .shadow(color: Color.black.opacity(podKursorem && skalaPodKursorem > 1 ? 0.34 : 0), radius: podKursorem ? 22 : 0, y: podKursorem ? 10 : 0)
        .zIndex(podKursorem ? 2 : (isSelected ? 1 : 0))
        .animation(.spring(response: 0.24, dampingFraction: 0.8), value: podKursorem)
        .id("\(item.id)#\(model.wersjaUlubionych)")
        .contentShape(Rectangle())
        .onTapGesture {
            if let index = model.index(of: item.id) {
                model.onPick?(index)
            }
        }
        .onContinuousHover { ruch in
            switch ruch {
            case .active: model.kursorNad(item.id)
            case .ended: if model.hoveredID == item.id { model.hoveredID = nil }
            }
        }
    }

    /// Kadr o stalych proporcjach - dzieki temu rzad kart wyglada jak rzad, a nie
    /// jak zbior obrazkow o przypadkowych wysokosciach. Zrzut okna jest dopasowany
    /// Wspólna paleta ulubionych: bursztyn, srebro, brąz — jak miejsca na podium.
    /// Jedno miejsce definicji, używane przez gwiazdkę I przez obramowanie karty,
    /// żeby oba efekty zawsze mówiły to samo.
    enum PaletaUlubionych {
        static func barwa(_ miejsce: Int) -> Color {
            switch miejsce {
            case 0: return Color(red: 1.00, green: 0.78, blue: 0.28)   // bursztyn
            case 1: return Color(red: 0.83, green: 0.85, blue: 0.89)   // srebro
            default: return Color(red: 0.80, green: 0.60, blue: 0.42) // brąz
            }
        }
    }

    /// Znak programu, do którego wracasz najczęściej.
    ///
    /// Trzy stopnie, trzy barwy — bursztyn, srebro, brąz — jak miejsca na podium.
    /// Znak jest MAŁY i stoi w rogu, bo ma pomagać rozpoznać kartę kątem oka,
    /// a nie odciągać uwagę od miniatury okna. Gwiazdka wielkości połowy karty
    /// zakrzyczałaby to, po co człowiek tu patrzy.
    ///
    /// Ciemna obwódka pod spodem sprawia, że znak jest czytelny także na jasnej
    /// miniaturze — bez niej gubi się na białym tle strony.
    @ViewBuilder
    private func gwiazdkaUlubionego(_ miejsce: Int) -> some View {
        let barwa = PaletaUlubionych.barwa(miejsce)
        Image(systemName: "star.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(barwa)
            .shadow(color: Color.black.opacity(0.55), radius: 1.5, x: 0, y: 0.5)
            .help(miejsce == 0 ? "Najczęściej wybierany" : "Często wybierany")
    }

    /// w calosci (bez ucinania), jak w podgladzie Windows i Mission Control.
    private func preview(for item: SwitcherItem, showsControls: Bool, isSelected: Bool) -> some View {
        let symbol = Settings.modifier.symbol
        // Ten sam stan co w karcie - pusta gwiazdka „dodaj do ulubionych" ma sie
        // pokazywac tylko pod kursorem, zeby nie zasmiecac calej listy.
        let podKursorem = model.hoveredID == item.id
        return ZStack(alignment: .topLeading) {
            // Kadr bez zrzutu ma wygladac na zamierzony, a nie na pusty. Plaski
            // ciemny prostokat czyta sie jak „cos sie nie wczytalo"; delikatny
            // gradient z wieksza ikona wyglada jak karta programu.
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.black.opacity(0.30), Color.black.opacity(0.16)],
                        startPoint: .top, endPoint: .bottom
                    )
                )

            if let thumbnail = item.thumbnail {
                // Zrzut WYPELNIA kadr, zamiast miescic sie w nim w calosci.
                // Okna sa rozne, kadr jest jeden - przy mieszczeniu w calosci kazda
                // karta miala po bokach szare pasy roznej szerokosci i rzad kart
                // wygladal jak plot z nierownych desek. Gora okna (pasek tytulu,
                // karty, tresc) i tak niesie cala rozpoznawalnosc, wiec kadrujemy
                // od gory - nic wartego zapamietania nie znika.
                //
                // Rozmiar podany WPROST, nie `maxWidth: .infinity`: obraz wypelniajacy
                // kadr jest szerszy niz kadr, a wtedy „nieskonczona" szerokosc pozwala
                // mu rozepchnac cala warstwe. Plakietka biurka i ikona programu, ktore
                // stoja przy krawedziach, wyjezdzaly wtedy poza karte i system je
                // przycinał - „Biurko 3" na ekranie konczylo sie jako „Biurko".
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: HUDLayout.cardWidth - 18, height: HUDLayout.previewHeight, alignment: .top)
                    .clipped()
            } else if let icon = item.icon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 60, height: 60)
                    .shadow(color: Color.black.opacity(0.30), radius: 8, y: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if item.thumbnail != nil, let icon = item.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 20, height: 20)
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }

            if model.pierwszeKarty.contains(item.id), !item.bundleID.isEmpty {
                let miejsce = Ulubione.miejsce(programu: item.bundleID)
                Button {
                    if let index = model.index(of: item.id) { model.onPrzypnij?(index) }
                } label: {
                    if let miejsce {
                        gwiazdkaUlubionego(miejsce)
                    } else {
                        // Pusta gwiazdka pojawia sie pod kursorem - zeby dalo sie
                        // dodac program do ulubionych jednym klikiem, bez szukania
                        // ustawien. Bez kursora nie zasmieca listy.
                        Image(systemName: "star")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.9))
                            .padding(3)
                            .background(Circle().fill(Color.black.opacity(0.35)))
                            .opacity(podKursorem ? 1 : 0)
                    }
                }
                .buttonStyle(.plain)
                .help(miejsce == nil ? "Dodaj do ulubionych (⌘D)" : "Usuń z ulubionych (⌘D)")
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            // Glosnik: ta karta gra. Dwa zrodla pewnosci, w tej kolejnosci:
            //   1. tytul z glosnikiem - przegladarka sama wskazuje KARTE,
            //   2. CoreAudio - mowi tylko, ze gra PROGRAM, wiec znak dostaje
            //      pierwsza karta tego programu; inaczej glosnik zapalalby sie
            //      na wszystkich pietnastu oknach Chrome naraz i nie mowil nic.
            if Settings.oznaczajGrajace,
               Dzwiek.tytulMowiOGraniu(item.title)
                || Dzwiek.gra(pid: item.pid) && model.pierwszeKarty.contains(item.id)
                || GlosnoscAplikacji.czyWyciszony(pid: item.pid) {
                let wyciszony = GlosnoscAplikacji.czyWyciszony(pid: item.pid)
                Button {
                    guard GlosnoscAplikacji.dostepne else { return }
                    if let index = model.index(of: item.id) { model.onWyciszenie?(index) }
                } label: {
                    Image(systemName: wyciszony ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(4)
                        .background(Circle().fill(wyciszony
                                                  ? Color.red.opacity(0.85)
                                                  : Color.accentColor.opacity(0.92)))
                }
                .buttonStyle(.plain)
                .help(GlosnoscAplikacji.dostepne
                      ? (wyciszony ? "Przywróć dźwięk (⌘M)" : "Wycisz ten program (⌘M)")
                      : "Ten program gra (wyciszanie wymaga macOS 14.2)")
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            if let label = item.place.label {
                Text(label)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.92)))
                    // Plakietka nie moze sie zwezac razem z kadrem - przy waskiej
                    // karcie „Biurko 3" traci numer i zostaje samo „Biurko",
                    // czyli napis, ktory nie mowi juz nic.
                    .fixedSize()
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            if showsControls {
                HStack(spacing: 4) {
                    control("xmark", help: "Zamknij okno (\(symbol)W)") {
                        if let index = model.index(of: item.id) {
                            model.onClose?(index)
                        }
                    }
                    control("power", help: "Zakończ aplikację (\(symbol)Q; z ⌥ wymusza)") {
                        if let index = model.index(of: item.id) {
                            model.onQuit?(index)
                        }
                    }
                }
                .padding(4)
                // Przyciski zostaja widoczne zawsze (mysz w tym oknie nie wybiera,
                // wiec nie ma jak ich „wywolac"), ale w spoczynku sa ledwo widoczne -
                // dwadziescia osiem kart z wyraznymi krzyzykami to sciana ikon.
                .opacity(isSelected || model.hoveredID == item.id ? 1 : 0.28)
            }
        }
        .frame(width: HUDLayout.cardWidth - 18, height: HUDLayout.previewHeight)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
    }

    private func control(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(Color.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.black.opacity(0.62)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
