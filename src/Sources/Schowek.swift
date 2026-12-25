import AppKit
import CryptoKit

// MARK: - Historia schowka
//
// macOS nie ma zdarzenia „schowek sie zmienil". Jedyne, co system udostepnia, to
// licznik zmian (`changeCount`) - liczba calkowita, ktora rosnie po kazdej kopii.
// Porownujemy ja kilka razy na sekunde (mikrosekundy) oraz zaraz po kazdym ⌘C i ⌘X,
// zeby dwie szybkie kopie nie zlaly sie w jedna.
//
// Niezmienniki:
//   - wpis oznaczony przez program jako poufny (tak robia menedzery hasel) NIE jest
//     zapisywany ani na dysk, ani do pamieci,
//   - na dysk trafia wszystko zaszyfrowane (`SkarbiecSchowka`),
//   - glowny watek tylko CZYTA schowek; zmniejszanie obrazow, szyfrowanie i zapis ida
//     w tle, wiec skopiowanie zrzutu ekranu nie wstrzymuje niczego.

struct WpisSchowka: Identifiable, Equatable {
    let id: UUID
    var czas: Date
    var rodzaj: RodzajWpisu
    /// Tresc. Przy bardzo dlugim tekscie poczatek - calosc lezy wtedy w osobnym pliku.
    var tekst: String
    var zrodlo: String
    var programID: String?
    /// Strona, z ktorej pochodzi tresc (podaja ja przegladarki oparte na Chromium).
    var adresZrodla: String?
    /// Wpis jest w ulubionych: nie wygasa i stoi obok historii.
    var przypiety = false
    var nazwa: String?
    var grupa: String?
    /// Kolejnosc wsrod ulubionych.
    var miejsce: Double?
    var wHistorii = true
    /// Klucz dostepu albo numer karty: zasloniety na liscie i kasowany po godzinie.
    var wrazliwy = false
    /// Obok tekstu zapisane jest formatowanie (RTF, HTML) albo pelna, dluga tresc.
    var maDane = false
    /// Odcisk obrazu - ten sam obraz skopiowany drugi raz nie robi drugiego wpisu.
    var odcisk: String?
    var szerokosc: Int?
    var wysokosc: Int?
    var bajty: Int?
    var sciezki: [String]?
    var tekstZObrazu: String?

    /// Skrocony podglad do listy: bez pustych wierszy na poczatku i zbednych wciec.
    var podglad: String {
        if wrazliwy { return String(tekst.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4)) + "••••••••••••" }
        let poczatek = tekst.prefix(600)
        if rodzaj == .kod { return poczatek.trimmingCharacters(in: .newlines) }
        return poczatek.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var tytul: String {
        if let nazwa, !nazwa.isEmpty { return nazwa }
        switch rodzaj {
        case .obraz:
            if let t = tekstZObrazu { return t.split(whereSeparator: \.isWhitespace).prefix(14).joined(separator: " ") }
            return "Obraz"
        case .pliki:
            let nazwy = (sciezki ?? []).map { ($0 as NSString).lastPathComponent }
            return nazwy.count <= 3 ? nazwy.joined(separator: ", ")
                : "\(nazwy[0]) i jeszcze \(nazwy.count - 1)"
        default:
            return podglad
        }
    }

    /// Wszystko, po czym da sie ten wpis znalezc.
    var doSzukania: String {
        [nazwa, grupa, wrazliwy ? nil : String(tekst.prefix(20_000)), tekstZObrazu, zrodlo, adresZrodla,
         sciezki?.joined(separator: " ")].compactMap { $0 }.joined(separator: "\n")
    }
}

/// Czytanie ze starszych wersji: kazde pole, ktorego kiedys nie bylo, ma wartosc domyslna.
extension WpisSchowka: Codable {
    private enum Pole: String, CodingKey {
        case id, czas, rodzaj, tekst, zrodlo, programID, adresZrodla, przypiety, nazwa, grupa, miejsce, wHistorii
        case wrazliwy, maDane, odcisk, szerokosc, wysokosc, bajty, sciezki, tekstZObrazu
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Pole.self)
        id = try c.decode(UUID.self, forKey: .id)
        czas = try c.decode(Date.self, forKey: .czas)
        rodzaj = try c.decode(RodzajWpisu.self, forKey: .rodzaj)
        tekst = try c.decode(String.self, forKey: .tekst)
        zrodlo = try c.decodeIfPresent(String.self, forKey: .zrodlo) ?? ""
        programID = try c.decodeIfPresent(String.self, forKey: .programID)
        adresZrodla = try c.decodeIfPresent(String.self, forKey: .adresZrodla)
        przypiety = try c.decodeIfPresent(Bool.self, forKey: .przypiety) ?? false
        nazwa = try c.decodeIfPresent(String.self, forKey: .nazwa)
        grupa = try c.decodeIfPresent(String.self, forKey: .grupa)
        miejsce = try c.decodeIfPresent(Double.self, forKey: .miejsce)
        wHistorii = try c.decodeIfPresent(Bool.self, forKey: .wHistorii) ?? true
        wrazliwy = try c.decodeIfPresent(Bool.self, forKey: .wrazliwy) ?? false
        maDane = try c.decodeIfPresent(Bool.self, forKey: .maDane) ?? false
        odcisk = try c.decodeIfPresent(String.self, forKey: .odcisk)
        szerokosc = try c.decodeIfPresent(Int.self, forKey: .szerokosc)
        wysokosc = try c.decodeIfPresent(Int.self, forKey: .wysokosc)
        bajty = try c.decodeIfPresent(Int.self, forKey: .bajty)
        sciezki = try c.decodeIfPresent([String].self, forKey: .sciezki)
        tekstZObrazu = try c.decodeIfPresent(String.self, forKey: .tekstZObrazu)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Pole.self)
        try c.encode(id, forKey: .id)
        try c.encode(czas, forKey: .czas)
        try c.encode(rodzaj, forKey: .rodzaj)
        try c.encode(tekst, forKey: .tekst)
        try c.encode(zrodlo, forKey: .zrodlo)
        try c.encodeIfPresent(programID, forKey: .programID)
        try c.encodeIfPresent(adresZrodla, forKey: .adresZrodla)
        try c.encode(przypiety, forKey: .przypiety)
        try c.encodeIfPresent(nazwa, forKey: .nazwa)
        try c.encodeIfPresent(grupa, forKey: .grupa)
        try c.encodeIfPresent(miejsce, forKey: .miejsce)
        try c.encode(wHistorii, forKey: .wHistorii)
        try c.encode(wrazliwy, forKey: .wrazliwy)
        try c.encode(maDane, forKey: .maDane)
        try c.encodeIfPresent(odcisk, forKey: .odcisk)
        try c.encodeIfPresent(szerokosc, forKey: .szerokosc)
        try c.encodeIfPresent(wysokosc, forKey: .wysokosc)
        try c.encodeIfPresent(bajty, forKey: .bajty)
        try c.encodeIfPresent(sciezki, forKey: .sciezki)
        try c.encodeIfPresent(tekstZObrazu, forKey: .tekstZObrazu)
    }
}

final class HistoriaSchowka: ObservableObject {
    static var shared = HistoriaSchowka(
        schowek: .general,
        katalog: (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("pl.klyo.switcher/schowek", isDirectory: true),
        klucz: SkarbiecSchowka.klucz
    )

    /// Wszystkie wpisy, najnowsze pierwsze. Pol dotyka wylacznie glowny watek.
    @Published private(set) var wpisy: [WpisSchowka] = [] {
        didSet {
            guard !zgloszenie else { return }
            zgloszenie = true
            DispatchQueue.main.async { [weak self] in
                self?.zgloszenie = false
                NotificationCenter.default.post(name: .klyoSchowekZmieniony, object: nil)
            }
        }
    }
    private var zgloszenie = false
    /// macOS nie oddal klucza: historia dziala, ale zniknie po zamknieciu programu.
    @Published private(set) var tylkoWPamieci = false

    private let schowek: NSPasteboard
    private let katalog: URL
    private let dajKlucz: () -> SymmetricKey?
    private var skarbiec: SkarbiecSchowka?
    private var wczytana = false
    private var ostatniLicznik = -1
    private var zegar: Timer?
    private var zapisCzeka = false
    private let kolejka = DispatchQueue(label: "pl.klyo.switcher.schowek", qos: .utility)
    private let miniatury = NSCache<NSUUID, NSImage>()
    /// Tresci, ktorych nie ma jeszcze na dysku (zapis trwa) albo ktore maja zostac w pamieci.
    private var swieze: [UUID: Data] = [:]

    private static let plikSpisu = "spis"
    /// Dluzszy tekst lezy w calosci w osobnym pliku, a spis trzyma poczatek.
    private static let dlugosc = 20_000
    private static let najwiecejObrazow = 400 * 1024 * 1024
    private static let zycieWrazliwych: TimeInterval = 3600

    init(schowek: NSPasteboard, katalog: URL, klucz: @escaping () -> SymmetricKey?) {
        self.schowek = schowek
        self.katalog = katalog
        self.dajKlucz = klucz
        miniatury.countLimit = 120
    }

    /// Historia do pokazania po lewej; ulubione stoja obok, w kolejnosci ulozonej recznie.
    var historia: [WpisSchowka] { wpisy.filter(\.wHistorii) }
    var ulubione: [WpisSchowka] {
        let lista = wpisy.filter(\.przypiety).sorted { ($0.miejsce ?? 0, $0.czas) < ($1.miejsce ?? 0, $1.czas) }
        // Bez grupy ida pierwsze, potem grupy w kolejnosci swoich najwyzszych wpisow. Numery
        // ⌥1…9 licza sie z tej samej listy, ktora widac na ekranie.
        var kolejnosc: [String] = []
        for g in lista.compactMap(\.grupa) where !kolejnosc.contains(g) { kolejnosc.append(g) }
        return lista.filter { $0.grupa == nil } + kolejnosc.flatMap { g in lista.filter { $0.grupa == g } }
    }

    // MARK: - Start i zatrzymanie

    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(ustawieniaZmienione),
                                               name: .klyoSettingsChanged, object: nil)
        otworzSkarbiec()
        ustawieniaZmienione()
    }

    @objc private func ustawieniaZmienione() {
        guard Settings.historiaSchowkaWlaczona else {
            zegar?.invalidate()
            zegar = nil
            return
        }
        guard zegar == nil else { przytnij(); return }
        ostatniLicznik = schowek.changeCount
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.sprawdz() }
        timer.tolerance = 0.15
        RunLoop.main.add(timer, forMode: .common)
        zegar = timer
    }

    /// Nacisnieto ⌘C albo ⌘X. Program potrzebuje chwili, zeby oddac tresc.
    func zarazPoKopiowaniu() {
        guard zegar != nil else { return }
        for za in [0.05, 0.18] {
            DispatchQueue.main.asyncAfter(deadline: .now() + za) { [weak self] in self?.sprawdz() }
        }
    }

    // MARK: - Odczyt zmiany

    /// Zapis zrobiony przez NAS nie jest kopiowaniem czlowieka.
    func pominBiezacy() { ostatniLicznik = schowek.changeCount }

    private static func typ(_ nazwa: String) -> NSPasteboard.PasteboardType { .init(nazwa) }

    /// Tak programy oznaczaja tresc, ktorej nie wolno zapamietywac.
    private static let poufne: Set<NSPasteboard.PasteboardType> = [
        typ("org.nspasteboard.ConcealedType"), typ("org.nspasteboard.TransientType"),
        typ("org.nspasteboard.AutoGeneratedType"), typ("com.agilebits.onepassword"),
        typ("de.petermaurer.TransientPasteboardType"), typ("com.typeit4me.clipping")
    ]
    /// Menedzery hasel, ktorych tresci nie zapisujemy nawet wtedy, gdy zapomna jej oznaczyc.
    private static let sejfy: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "com.dashlane.Dashlane", "in.sinew.Enpass-Desktop"
    ]

    func sprawdz() {
        let licznik = schowek.changeCount
        guard licznik != ostatniLicznik else { return }
        ostatniLicznik = licznik
        let typy = Set(schowek.types ?? [])
        guard !typy.isEmpty, typy.isDisjoint(with: HistoriaSchowka.poufne) else { return }
        let program = NSWorkspace.shared.frontmostApplication
        let programID = program?.bundleIdentifier
        guard !HistoriaSchowka.sejfy.contains(programID ?? ""),
              !Settings.pomijaneWSchowku.contains(programID ?? "") else { return }

        var wpis = WpisSchowka(id: UUID(), czas: Date(), rodzaj: .tekst, tekst: "",
                               zrodlo: program?.localizedName ?? "", programID: programID)
        if typy.contains(HistoriaSchowka.typ("com.apple.is-remote-clipboard")) {
            wpis.zrodlo = "Inne urządzenie"
            wpis.programID = nil
        }
        wpis.adresZrodla = schowek.string(forType: HistoriaSchowka.typ("org.chromium.source-url"))

        // Kolejnosc ma znaczenie. Finder dolacza do plikow ich ikone, a Excel do komorek
        // ich zdjecie - do 1.56 obraz byl sprawdzany pierwszy, wiec skopiowana tabelka
        // zostawala w historii jako fotografia, ktorej nie dalo sie wkleic do arkusza.
        if typy.contains(.fileURL),
           let pliki = schowek.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !pliki.isEmpty {
            wpis.rodzaj = .pliki
            wpis.sciezki = pliki.map(\.path)
            wpis.tekst = pliki.map(\.path).joined(separator: "\n")
            dodaj(wpis)
        } else if let tekst = schowek.string(forType: .string), !tekst.isEmpty {
            przyjmijTekst(tekst, wpis: wpis)
        } else if let obraz = HistoriaSchowka.obrazy.lazy.compactMap({ typ in self.schowek.data(forType: typ).map { (typ, $0) } }).first {
            przyjmijObraz(obraz.1, tiff: obraz.0 == .tiff, wpis: wpis)
        }
    }

    private static let obrazy: [NSPasteboard.PasteboardType] = [.png, typ("public.jpeg"), .tiff]

    private func przyjmijTekst(_ tekst: String, wpis szablon: WpisSchowka) {
        guard tekst.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil,
              tekst.utf8.count < 5 * 1024 * 1024 else { return }
        var wpis = szablon
        wpis.wrazliwy = RozpoznanieTresci.wrazliwa(tekst)
        wpis.rodzaj = RozpoznanieTresci.rodzaj(tekst, program: szablon.programID)
        wpis.tekst = tekst.count > HistoriaSchowka.dlugosc ? String(tekst.prefix(HistoriaSchowka.dlugosc)) : tekst
        var formaty: [String: Data] = [:]
        if wpis.rodzaj != .link, wpis.rodzaj != .kolor {
            for typ in [NSPasteboard.PasteboardType.rtf, .html] {
                if let dane = schowek.data(forType: typ), dane.count < 1024 * 1024 { formaty[typ.rawValue] = dane }
            }
        }
        if tekst.count > HistoriaSchowka.dlugosc { formaty[NSPasteboard.PasteboardType.string.rawValue] = Data(tekst.utf8) }
        var dane: Data?
        if !formaty.isEmpty {
            dane = try? PropertyListSerialization.data(fromPropertyList: formaty, format: .binary, options: 0)
        }
        wpis.maDane = dane != nil
        dodaj(wpis, dane: dane)
    }

    private func przyjmijObraz(_ surowy: Data, tiff: Bool, wpis szablon: WpisSchowka) {
        guard surowy.count < 200 * 1024 * 1024 else { return }
        kolejka.async { [weak self] in
            let odcisk = SHA256.hash(data: surowy).prefix(16).map { String(format: "%02x", $0) }.joined()
            guard let dane = tiff ? RozpoznanieTresci.png(zTiff: surowy) : surowy,
                  let rozmiar = RozpoznanieTresci.rozmiar(dane), rozmiar.0 > 1, rozmiar.1 > 1 else { return }
            let mala = RozpoznanieTresci.miniatura(dane)
            var wpis = szablon
            wpis.rodzaj = .obraz
            wpis.odcisk = odcisk
            (wpis.szerokosc, wpis.wysokosc) = (rozmiar.0, rozmiar.1)
            wpis.bajty = dane.count
            wpis.maDane = true
            DispatchQueue.main.async {
                guard let self else { return }
                if let mala, let obraz = NSImage(data: mala) { self.miniatury.setObject(obraz, forKey: wpis.id as NSUUID) }
                let wpis = self.dodaj(wpis, dane: dane, miniatura: mala)
                if wpis.tekstZObrazu == nil { self.przeczytaj(wpis.id, dane: dane) }
            }
        }
    }

    /// Tekst z obrazu: najpierw szybko, zeby od razu dalo sie go znalezc, a dopiero potem
    /// dokladnie. Po kolei, bo dokladny bywa szybszy i gorszy tekst nadpisalby lepszy.
    private func przeczytaj(_ id: UUID, dane: Data) {
        guard Settings.czytajTekstZObrazow else { return }
        HistoriaSchowka.czytanieSzybkie.async { [weak self] in
            self?.zapamietajTekst(id, RozpoznanieTresci.tekst(zObrazu: dane, dokladnie: false))
            HistoriaSchowka.czytanieDokladne.async {
                self?.zapamietajTekst(id, DokladnyOdczyt.tekst(zObrazu: dane))
            }
        }
    }

    private func zapamietajTekst(_ id: UUID, _ odczyt: String?) {
        guard let tekst = odczyt, !tekst.isEmpty else { return }
        let wrazliwy = RozpoznanieTresci.wrazliwa(tekst)
        DispatchQueue.main.async { [weak self] in
            self?.zmien(id) { $0.tekstZObrazu = wrazliwy ? nil : String(tekst.prefix(HistoriaSchowka.dlugosc)) }
        }
    }

    private static let czytanieSzybkie = DispatchQueue(label: "klyo.schowek.czytanie", qos: .utility)
    private static let czytanieDokladne = DispatchQueue(label: "klyo.schowek.czytanie.dokladne", qos: .utility)

    /// Ta sama tresc skopiowana drugi raz nie robi drugiego wpisu - wedruje na gore,
    /// razem z nazwa i miejscem w ulubionych.
    @discardableResult
    private func dodaj(_ nowy: WpisSchowka, dane: Data? = nil, miniatura: Data? = nil) -> WpisSchowka {
        let znany = wpisy.firstIndex {
            nowy.rodzaj == .obraz ? $0.odcisk == nowy.odcisk && $0.odcisk != nil
                : $0.rodzaj != .obraz && $0.tekst == nowy.tekst
        }
        if let znany {
            var stary = wpisy.remove(at: znany)
            stary.czas = nowy.czas
            stary.zrodlo = nowy.zrodlo
            stary.programID = nowy.programID
            stary.adresZrodla = nowy.adresZrodla ?? stary.adresZrodla
            stary.wHistorii = true
            if nowy.rodzaj != .obraz, let dane {
                stary.maDane = true
                zapiszPlik(dane, HistoriaSchowka.plik(stary.id), id: stary.id)
            }
            wpisy.insert(stary, at: 0)
            zapisz()
            return stary
        }
        if let dane { zapiszPlik(dane, HistoriaSchowka.plik(nowy.id), id: nowy.id) }
        if let miniatura { zapiszPlik(miniatura, HistoriaSchowka.plikMiniatury(nowy.id), id: nil) }
        wpisy.insert(nowy, at: 0)
        if nowy.wrazliwy {
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + HistoriaSchowka.zycieWrazliwych + 5) { [weak self] in
                self?.przytnij()
            }
        }
        przytnij()
        zapisz()
        return nowy
    }

    // MARK: - Ile pamietac

    /// Ulubione zostaja zawsze - czlowiek powiedzial wprost, ze maja zostac.
    private func przytnij() {
        let dni = Settings.dniHistoriiSchowka
        let granica = dni > 0 ? Date().addingTimeInterval(-Double(dni) * 86_400) : .distantPast
        let granicaWrazliwych = Date().addingTimeInterval(-HistoriaSchowka.zycieWrazliwych)
        var ile = 0, bajty = 0
        var zbedne: [WpisSchowka] = []
        for wpis in wpisy where !wpis.przypiety {
            ile += 1
            bajty += wpis.bajty ?? 0
            if wpis.czas < granica || ile > Settings.limitHistoriiSchowka || bajty > HistoriaSchowka.najwiecejObrazow
                || (wpis.wrazliwy && wpis.czas < granicaWrazliwych) {
                zbedne.append(wpis)
            }
        }
        for indeks in wpisy.indices where wpisy[indeks].przypiety && wpisy[indeks].czas < granica {
            wpisy[indeks].wHistorii = false
        }
        guard !zbedne.isEmpty else { return }
        wyrzuc(Set(zbedne.map(\.id)))
        zapisz()
    }

    private func wyrzuc(_ numery: Set<UUID>) {
        wpisy.removeAll { numery.contains($0.id) }
        for id in numery {
            swieze[id] = nil
            miniatury.removeObject(forKey: id as NSUUID)
        }
        kolejka.async { [skarbiec] in
            for id in numery {
                skarbiec?.usun(HistoriaSchowka.plik(id))
                skarbiec?.usun(HistoriaSchowka.plikMiniatury(id))
            }
        }
    }

    // MARK: - Zmiany robione przez czlowieka

    private func zmien(_ id: UUID, _ zmiana: (inout WpisSchowka) -> Void) {
        guard let indeks = wpisy.firstIndex(where: { $0.id == id }) else { return }
        zmiana(&wpisy[indeks])
        zapisz()
    }

    /// Dodaje do ulubionych albo z nich zdejmuje. Nowy ulubiony staje na KONCU, zeby
    /// ⌥1…9 znaczylo jutro to samo, co dzis.
    func przelaczUlubiony(_ id: UUID) {
        guard let wpis = wpisy.first(where: { $0.id == id }) else { return }
        if wpis.przypiety, !wpis.wHistorii { usun(id); return }
        let ostatnie = wpisy.compactMap { $0.przypiety ? $0.miejsce : nil }.max() ?? 0
        zmien(id) {
            $0.przypiety.toggle()
            $0.miejsce = $0.przypiety ? ostatnie + 1 : nil
        }
    }

    func usun(_ id: UUID) {
        wyrzuc([id])
        zapisz()
    }

    /// Usuniecie z historii nie rusza ulubionego - i odwrotnie.
    func usunZHistorii(_ id: UUID) {
        guard let wpis = wpisy.first(where: { $0.id == id }) else { return }
        if wpis.przypiety { zmien(id) { $0.wHistorii = false } } else { usun(id) }
    }

    func wyczysc() {
        wyrzuc(Set(wpisy.filter { !$0.przypiety }.map(\.id)))
        for indeks in wpisy.indices { wpisy[indeks].wHistorii = false }
        zapisz()
    }

    /// Przestawia ulubiony na wskazane miejsce.
    func przestaw(_ id: UUID, przed cel: UUID?) {
        var kolejnosc = ulubione.map(\.id).filter { $0 != id }
        let gdzie = cel.flatMap { kolejnosc.firstIndex(of: $0) } ?? kolejnosc.count
        kolejnosc.insert(id, at: gdzie)
        for (miejsce, numer) in kolejnosc.enumerated() {
            guard let indeks = wpisy.firstIndex(where: { $0.id == numer }) else { continue }
            wpisy[indeks].przypiety = true
            wpisy[indeks].miejsce = Double(miejsce + 1)
        }
        zapisz()
    }

    /// Zmiana ulubionego albo nowy, wpisany recznie (`id == nil`).
    @discardableResult
    func zapiszUlubiony(_ id: UUID?, nazwa: String, tekst: String?, grupa: String) -> UUID {
        let nazwa = nazwa.trimmingCharacters(in: .whitespacesAndNewlines)
        let grupa = grupa.trimmingCharacters(in: .whitespacesAndNewlines)
        let numer = id ?? UUID()
        if id == nil {
            wpisy.insert(WpisSchowka(id: numer, czas: Date(), rodzaj: .tekst, tekst: tekst ?? "",
                                     zrodlo: "", wHistorii: false), at: 0)
        }
        let ostatnie = wpisy.compactMap { $0.przypiety ? $0.miejsce : nil }.max() ?? 0
        zmien(numer) {
            $0.nazwa = nazwa.isEmpty ? nil : nazwa
            $0.grupa = grupa.isEmpty ? nil : grupa
            if !$0.przypiety { $0.przypiety = true; $0.miejsce = ostatnie + 1 }
            if let tekst, id == nil || tekst != $0.tekst {
                // Poprawiona tresc nie ma juz formatowania poprzedniej. Klucz wpisany recznie
                // jest tak samo wrazliwy jak skopiowany: ma byc zasloniety i nie isc na telefon.
                $0.tekst = tekst
                $0.maDane = false
                $0.rodzaj = RozpoznanieTresci.rodzaj(tekst, program: $0.programID)
                $0.wrazliwy = RozpoznanieTresci.wrazliwa(tekst)
            }
        }
        return numer
    }

    // MARK: - Tresc wpisu

    private static func plik(_ id: UUID) -> String { id.uuidString + ".dane" }
    private static func plikMiniatury(_ id: UUID) -> String { id.uuidString + ".mini" }

    private func dane(_ wpis: WpisSchowka) -> Data? {
        guard wpis.maDane else { return nil }
        return swieze[wpis.id] ?? skarbiec?.wczytaj(HistoriaSchowka.plik(wpis.id))
    }

    private func formaty(_ wpis: WpisSchowka) -> [String: Data] {
        guard wpis.rodzaj != .obraz, let dane = dane(wpis) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: dane, format: nil)) as? [String: Data] ?? [:]
    }

    /// Pelny tekst, takze wtedy, gdy spis trzyma tylko jego poczatek.
    func pelnyTekst(_ wpis: WpisSchowka) -> String {
        if wpis.rodzaj == .obraz { return wpis.tekstZObrazu ?? "" }
        guard wpis.tekst.count >= HistoriaSchowka.dlugosc,
              let calosc = formaty(wpis)[NSPasteboard.PasteboardType.string.rawValue] else { return wpis.tekst }
        return String(decoding: calosc, as: UTF8.self)
    }

    func miniatura(_ wpis: WpisSchowka) -> NSImage? {
        if let obraz = miniatury.object(forKey: wpis.id as NSUUID) { return obraz }
        guard wpis.rodzaj == .obraz, let dane = skarbiec?.wczytaj(HistoriaSchowka.plikMiniatury(wpis.id)),
              let obraz = NSImage(data: dane) else { return nil }
        miniatury.setObject(obraz, forKey: wpis.id as NSUUID)
        return obraz
    }

    func pelnyObraz(_ wpis: WpisSchowka) -> NSImage? { dane(wpis).flatMap(NSImage.init(data:)) }

    /// Wklada wpis z powrotem do schowka. `samTekst` pomija formatowanie, a z obrazu
    /// bierze to, co na nim napisane. Zwraca `false`, gdy nie ma czego wlozyc.
    @discardableResult
    func wstawDoSchowka(_ wpis: WpisSchowka, samTekst: Bool = false) -> Bool {
        defer { pominBiezacy() }
        if samTekst || (wpis.rodzaj != .obraz && wpis.rodzaj != .pliki) {
            let tekst = pelnyTekst(wpis)
            guard !tekst.isEmpty else { return false }
            schowek.clearContents()
            schowek.setString(tekst, forType: .string)
            if !samTekst {
                for (typ, dane) in formaty(wpis) where typ != NSPasteboard.PasteboardType.string.rawValue {
                    schowek.setData(dane, forType: NSPasteboard.PasteboardType(typ))
                }
            }
            return true
        }
        if wpis.rodzaj == .pliki {
            let pliki = (wpis.sciezki ?? []).filter { FileManager.default.fileExists(atPath: $0) }
            guard !pliki.isEmpty else { return false }
            schowek.clearContents()
            return schowek.writeObjects(pliki.map { URL(fileURLWithPath: $0) as NSURL })
        }
        guard let dane = dane(wpis) else { return false }
        schowek.clearContents()
        let png = dane.starts(with: [0x89, 0x50, 0x4E, 0x47])
        schowek.setData(dane, forType: png ? .png : HistoriaSchowka.typ("public.jpeg"))
        // Starsze programy pytaja wylacznie o TIFF.
        if let tiff = NSImage(data: dane)?.tiffRepresentation { schowek.setData(tiff, forType: .tiff) }
        return true
    }

    /// Kilka wpisow naraz: teksty jeden pod drugim.
    @discardableResult
    func wstawDoSchowka(razem lista: [WpisSchowka]) -> Bool {
        if lista.count == 1 { return wstawDoSchowka(lista[0]) }
        let calosc = lista.map(pelnyTekst).filter { !$0.isEmpty }.joined(separator: "\n")
        guard !calosc.isEmpty else { return false }
        schowek.clearContents()
        schowek.setString(calosc, forType: .string)
        pominBiezacy()
        return true
    }

    // MARK: - Trwalosc

    private func zapiszPlik(_ dane: Data, _ nazwa: String, id: UUID?) {
        if let id { swieze[id] = dane }
        guard let skarbiec else { return }
        kolejka.async { [weak self] in
            guard (try? skarbiec.zapisz(dane, jako: nazwa)) != nil, let id else { return }
            DispatchQueue.main.async { self?.swieze[id] = nil }
        }
    }

    /// Kilka zmian pod rzad daje jeden zapis.
    private func zapisz() {
        guard wczytana, skarbiec != nil, !zapisCzeka else { return }
        zapisCzeka = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.zapiszSpis(czekaj: false) }
    }

    /// Przed zamknieciem programu: czekajace zapisy musza dojsc do dysku.
    func zapiszTeraz() {
        guard wczytana, skarbiec != nil else { return }
        zapiszSpis(czekaj: true)
    }

    private func zapiszSpis(czekaj: Bool) {
        zapisCzeka = false
        guard let skarbiec, let dane = try? JSONEncoder().encode(wpisy) else { return }
        let praca = { try? skarbiec.zapisz(dane, jako: HistoriaSchowka.plikSpisu) }
        if czekaj { kolejka.sync { _ = praca() } } else { kolejka.async { _ = praca() } }
    }

    /// Klucz i spis wczytuja sie w tle. To, co czlowiek skopiowal w tym czasie, zostaje
    /// na gorze wczytanej listy.
    func otworzSkarbiec() {
        kolejka.async { [weak self] in
            guard let self else { return }
            let miejsce = self.katalog.appendingPathComponent("v2", isDirectory: true)
            guard let klucz = self.dajKlucz() else {
                DispatchQueue.main.async { self.tylkoWPamieci = true }
                return
            }
            let skarbiec = SkarbiecSchowka(katalog: miejsce, klucz: klucz)
            var lista = skarbiec.wczytaj(HistoriaSchowka.plikSpisu)
                .flatMap { try? JSONDecoder().decode([WpisSchowka].self, from: $0) } ?? []
            lista.removeAll { $0.rodzaj == .obraz && !skarbiec.istnieje(HistoriaSchowka.plik($0.id)) }
            lista += PrzeprowadzkaSchowka.wykonaj(z: self.katalog, do: skarbiec, znane: Set(lista.map(\.id)),
                                                  plik: HistoriaSchowka.plik, miniatura: HistoriaSchowka.plikMiniatury)
            DispatchQueue.main.async {
                let wczesniejsze = self.wpisy
                self.skarbiec = skarbiec
                self.tylkoWPamieci = false
                self.wpisy = (wczesniejsze + lista.filter { l in !wczesniejsze.contains { $0.id == l.id } })
                    .sorted { $0.czas > $1.czas }
                self.wczytana = true
                for (id, dane) in self.swieze { self.zapiszPlik(dane, HistoriaSchowka.plik(id), id: id) }
                self.przytnij()
                self.zapisz()
            }
        }
    }
}

// MARK: - Przeprowadzka z wersji 1.56 i starszych

/// Jednorazowe przeniesienie historii z otwartych plikow do zaszyfrowanych. Stare pliki
/// czekaja jeszcze tydzien w katalogu `stare` (na wypadek powrotu do poprzedniej wersji),
/// a potem znikaja - inaczej szyfrowanie nowych nie mialoby sensu.
enum PrzeprowadzkaSchowka {
    private struct Stary: Decodable {
        let id: UUID
        let czas: Date
        let rodzaj: String
        let tekst: String
        let plik: String?
        let zrodlo: String
        let przypiety: Bool
    }

    static func wykonaj(z katalog: URL, do skarbiec: SkarbiecSchowka, znane: Set<UUID>,
                        plik: (UUID) -> String, miniatura: (UUID) -> String) -> [WpisSchowka] {
        let menedzer = FileManager.default
        let stare = katalog.appendingPathComponent("stare", isDirectory: true)
        if let dodane = (try? menedzer.attributesOfItem(atPath: stare.path))?[.modificationDate] as? Date,
           Date().timeIntervalSince(dodane) > 7 * 86_400 {
            try? menedzer.removeItem(at: stare)
        }
        let spis = katalog.appendingPathComponent("historia.json")
        guard let dane = try? Data(contentsOf: spis),
              let lista = try? JSONDecoder().decode([Stary].self, from: dane) else { return [] }

        var wynik: [WpisSchowka] = []
        var miejsce = 0.0
        for s in lista where !znane.contains(s.id) {
            var w = WpisSchowka(id: s.id, czas: s.czas, rodzaj: .tekst, tekst: s.tekst, zrodlo: s.zrodlo)
            if s.przypiety { miejsce += 1; w.przypiety = true; w.miejsce = miejsce }
            if let nazwa = s.plik {
                guard let obraz = try? Data(contentsOf: katalog.appendingPathComponent(nazwa)),
                      let rozmiar = RozpoznanieTresci.rozmiar(obraz),
                      (try? skarbiec.zapisz(obraz, jako: plik(s.id))) != nil else { continue }
                if let mala = RozpoznanieTresci.miniatura(obraz) { try? skarbiec.zapisz(mala, jako: miniatura(s.id)) }
                w.rodzaj = .obraz
                w.tekst = ""
                w.maDane = true
                w.odcisk = SHA256.hash(data: obraz).prefix(16).map { String(format: "%02x", $0) }.joined()
                (w.szerokosc, w.wysokosc, w.bajty) = (rozmiar.0, rozmiar.1, obraz.count)
            } else {
                w.rodzaj = RozpoznanieTresci.rodzaj(s.tekst, program: nil)
                w.wrazliwy = RozpoznanieTresci.wrazliwa(s.tekst)
            }
            wynik.append(w)
        }
        // Dopiero po udanym przepisaniu wszystkiego stare pliki schodza na bok.
        try? menedzer.createDirectory(at: stare, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        for nazwa in ["historia.json"] + lista.compactMap(\.plik) {
            try? menedzer.moveItem(at: katalog.appendingPathComponent(nazwa), to: stare.appendingPathComponent(nazwa))
        }
        return wynik
    }
}

// MARK: - Wklejanie do aktywnego programu

enum Wklejanie {
    /// Zamienia zawartosc schowka na czysty tekst i wkleja. Codzienna zmora przy
    /// przenoszeniu tresci ze strony do dokumentu: bez tego wchodzi razem z czcionka,
    /// kolorem i tlem, ktore potem trzeba recznie czyscic.
    /// Zwraca `false`, gdy w schowku nie ma nic, co da sie zamienic na tekst.
    @discardableResult
    static func wklejBezFormatowania() -> Bool {
        let schowek = NSPasteboard.general
        var czysty = schowek.string(forType: .string)
        if czysty == nil, let rtf = schowek.data(forType: .rtf) {
            czysty = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string
        }
        if czysty == nil, let html = schowek.data(forType: .html) {
            czysty = NSAttributedString(html: html, documentAttributes: nil)?.string
        }
        guard let tekst = czysty, !tekst.isEmpty else { return false }
        HistoriaSchowka.shared.sprawdz()
        schowek.clearContents()
        schowek.setString(tekst, forType: .string)
        HistoriaSchowka.shared.pominBiezacy()
        wklejGdyPuszczone()
        return true
    }

    /// Czeka, az czlowiek pusci klawisze skrotu, i dopiero wtedy wkleja. Program docelowy
    /// widzi ⌘V razem z tym, co jest fizycznie wcisniete: przy trzymanym ⇧ zrobilby
    /// „wklej i dopasuj styl", a przy ⌥ cos jeszcze innego.
    static func wklejGdyPuszczone(proba: Int = 0, potem: (() -> Void)? = nil) {
        guard proba >= 3, HotkeyModifier.wcisniete.isEmpty || proba > 60 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { wklejGdyPuszczone(proba: proba + 1, potem: potem) }
            return
        }
        wyslijSkrotWklejenia()
        if let potem { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: potem) }
    }

    /// Wysyla ⌘V do programu, ktory jest na wierzchu.
    static func wyslijSkrotWklejenia() {
        guard let zrodlo = CGEventSource(stateID: .combinedSessionState) else { return }
        let klawiszV: CGKeyCode = 9
        guard let wcisniecie = CGEvent(keyboardEventSource: zrodlo, virtualKey: klawiszV, keyDown: true),
              let zwolnienie = CGEvent(keyboardEventSource: zrodlo, virtualKey: klawiszV, keyDown: false) else { return }
        wcisniecie.flags = .maskCommand
        zwolnienie.flags = .maskCommand
        // Znak wlasny: to ⌘V wychodzi od nas, wiec podsluch ma je przepuscic
        // bez przerabiania (inaczej wklejenie z historii kreciloby sie w kolko,
        // gdy uzytkownik wlaczy przerabianie tresci pod ⌘V).
        oznacz(wcisniecie)
        oznacz(zwolnienie)
        wcisniecie.post(tap: .cghidEventTap)
        zwolnienie.post(tap: .cghidEventTap)
    }
}
