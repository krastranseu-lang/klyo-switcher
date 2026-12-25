import AppKit
import CryptoKit
import IOKit.ps
import IOKit.pwr_mgt
import Network
import os

// Maca strona telefonu: kto moze sie polaczyc, co widzi i co wolno mu zrobic.
//
// Zasady:
//  - dopoki nie ma sparowanego telefonu ani otwartego kodu QR, nic nie nasluchuje,
//  - polaczyc sie moze tylko telefon, ktory zeskanowal kod z ekranu tego Maca,
//  - klucze leza w Peku kluczy, a rozmowa jest zaszyfrowana takze w domowej sieci.

struct TelefonPilota: Codable, Equatable, Identifiable {
    var klucz: Data
    var nazwa: String
    var ostatnio: Date
    var id: Data { klucz }
}

/// Gdzie leza klucze. Proba podstawia tu pamiec zamiast Peku kluczy.
struct SchowanieKluczy {
    var wczytaj: () -> Data?
    var zapisz: (Data) -> Bool

    static let pek = SchowanieKluczy(wczytaj: {
        var wynik: CFTypeRef?
        let pytanie = wpis.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        return SecItemCopyMatching(pytanie as CFDictionary, &wynik) == errSecSuccess ? wynik as? Data : nil
    }, zapisz: { dane in
        let zmiana = [kSecValueData as String: dane]
        let stan = SecItemUpdate(wpis as CFDictionary, zmiana as CFDictionary)
        guard stan == errSecItemNotFound else { return stan == errSecSuccess }
        let nowy = wpis.merging([kSecValueData as String: dane, kSecAttrLabel as String: "Klyo Switcher: telefony",
                                 kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        return SecItemAdd(nowy as CFDictionary, nil) == errSecSuccess
    })

    private static let wpis: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "pl.klyo.switcher.telefon",
        kSecAttrAccount as String: "klucze"
    ]
}

final class PilotMac: ObservableObject {
    static var shared = PilotMac(klucze: .pek)

    private struct Sejf: Codable {
        var klucz: Data
        /// Wlasnosc pokoju w przekazniku. Nie otwiera niczego na Macu.
        var token: String
        var telefony: [TelefonPilota]
    }

    static let adresMostu = "wss://pilot.klyo.pl"

    @Published private(set) var telefony: [TelefonPilota] = []
    @Published private(set) var polaczone: Set<Data> = []
    @Published private(set) var kod: KodParowania?
    @Published private(set) var blad: String?
    /// Przekaznik nie odpowiada, wiec poza domem telefon sie teraz nie polaczy.
    @Published private(set) var serwerMilczy = false

    private let klucze: SchowanieKluczy
    private let most: String?
    private let kolejka = DispatchQueue(label: "klyo.pilot", qos: .userInteractive)
    private var sejf: Sejf?
    private var sluchacz: NWListener?
    private var portSluchacza: UInt16 = 0
    private var mostek: MostMaca?
    private var koniecKodu: DispatchWorkItem?
    private var goscie: [ObjectIdentifier: GoscPilota] = [:]
    /// Rozmowy przed uzgodnieniem kluczy. Ograniczone, zeby nikt nie zapchal Maca samymi probami.
    private var oczekujace: [ObjectIdentifier: RozmowaPilota] = [:]
    private var zegar: Timer?
    private var sen: [IOPMAssertionID] = []
    private(set) var wyslaneOkno: UInt32?
    let spis = SpisPilota()

    private let znane = OSAllocatedUnfairLock<Set<Data>>(initialState: [])
    private let sekret = OSAllocatedUnfairLock<Data?>(initialState: nil)

    /// Proba dziala tylko w obrebie tego komputera: bez ogloszenia w sieci i bez budzenia ekranu.
    private let naProbe: Bool

    init(klucze: SchowanieKluczy, most: String? = PilotMac.adresMostu, naProbe: Bool = false) {
        (self.klucze, self.most, self.naProbe) = (klucze, most, naProbe)
    }

    // MARK: Start

    func start() {
        guard let dane = klucze.wczytaj(), let s = try? JSONDecoder().decode(Sejf.self, from: dane) else { return }
        przyjmij(s)
        odswiez()
    }

    private func przyjmij(_ s: Sejf) {
        sejf = s
        telefony = s.telefony
        znane.withLock { $0 = Set(s.telefony.map(\.klucz)) }
    }

    @discardableResult private func zapisz(_ s: Sejf) -> Bool {
        guard let dane = try? JSONEncoder().encode(s), klucze.zapisz(dane) else {
            blad = "macOS nie pozwolił zapisać klucza w Pęku kluczy."
            return false
        }
        blad = nil
        przyjmij(s)
        return true
    }

    /// Wlacza albo wylacza nasluch, zaleznie od tego, czy jest po co.
    func odswiez() {
        let potrzebny = !telefony.isEmpty || kod != nil
        if potrzebny, sluchacz == nil { nasluchuj(Pilot.port) }
        if !potrzebny { sluchacz?.cancel(); sluchacz = nil; portSluchacza = 0 }
        if potrzebny, Settings.pilotSpozaDomu, let sejf, let most, let url = URL(string: most) {
            if mostek == nil {
                let m = MostMaca(adres: url, token: sejf.token, kolejka: kolejka) { [weak self] lacze in self?.nowe(lacze) }
                m.naStan = { [weak self, weak m] dziala in
                    DispatchQueue.main.async { if let self, let m, self.mostek === m, self.serwerMilczy == dziala { self.serwerMilczy = !dziala } }
                }
                mostek = m
                m.start()
            }
        } else {
            mostek?.stop()
            mostek = nil
            if serwerMilczy { serwerMilczy = false }
        }
        pilnujSnu()
    }

    private func nasluchuj(_ port: UInt16) {
        let parametry = Lacze.parametryTCP()
        if naProbe { parametry.requiredInterfaceType = .loopback }
        guard let sejf, let klucz = try? Uzgodnienie.Prywatny(rawRepresentation: sejf.klucz),
              let nowy = try? NWListener(using: parametry, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!) else {
            if port != 0 { nasluchuj(0) }
            return
        }
        if !naProbe { nowy.service = NWListener.Service(name: Pilot.nazwaUslugi(klucz.publicKey.rawRepresentation), type: Pilot.usluga) }
        nowy.newConnectionHandler = { [weak self] p in self?.nowe(Lacze(p)) }
        nowy.stateUpdateHandler = { [weak self, weak nowy] stan in
            DispatchQueue.main.async {
                guard let self, let nowy, self.sluchacz === nowy else { return }
                switch stan {
                case .ready:
                    self.portSluchacza = nowy.port?.rawValue ?? 0
                    if self.kod != nil { self.kod?.port = self.portSluchacza }
                case .failed:
                    // Port zajety albo siec zniknela: drugi raz z dowolnym portem.
                    nowy.cancel()
                    self.sluchacz = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.sluchacz == nil, !self.telefony.isEmpty || self.kod != nil { self.nasluchuj(0) } }
                default: break
                }
            }
        }
        sluchacz = nowy
        nowy.start(queue: kolejka)
    }

    // MARK: Parowanie

    /// Nowy kod QR: jednorazowy i wazny 5 minut.
    func nowyKod() {
        if sejf == nil {
            if let dane = klucze.wczytaj(), let s = try? JSONDecoder().decode(Sejf.self, from: dane) {
                przyjmij(s)
            } else {
                let token = PilotMac.losowe(32).map { String(format: "%02x", $0) }.joined()
                guard zapisz(Sejf(klucz: Uzgodnienie.Prywatny().rawRepresentation, token: token, telefony: [])) else { return }
            }
        }
        guard let sejf, let klucz = try? Uzgodnienie.Prywatny(rawRepresentation: sejf.klucz) else { return }
        let nowy = PilotMac.losowe(32)
        sekret.withLock { $0 = nowy }
        let pokoj = Settings.pilotSpozaDomu ? most.map { $0 + "/t/" + MostMaca.pokoj(sejf.token) } : nil
        kod = KodParowania(nazwa: PilotMac.nazwaMaca, klucz: klucz.publicKey.rawRepresentation, sekret: nowy,
                           adresy: PilotMac.adresy(), port: portSluchacza == 0 ? Pilot.port : portSluchacza, most: pokoj)
        odswiez()
        koniecKodu?.cancel()
        let koniec = DispatchWorkItem { [weak self] in self?.nowyKod() }
        koniecKodu = koniec
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: koniec)
    }

    func zamknijKod() {
        koniecKodu?.cancel()
        koniecKodu = nil
        sekret.withLock { $0 = nil }
        guard kod != nil else { return }
        kod = nil
        odswiez()
    }

    func usun(_ telefon: TelefonPilota) {
        guard var s = sejf else { return }
        s.telefony.removeAll { $0.klucz == telefon.klucz }
        zapisz(s)
        for g in goscie.values where g.klucz == telefon.klucz { kolejka.async { g.rozmowa.zakoncz() } }
        odswiez()
    }

    static func losowe(_ ile: Int) -> Data { SymmetricKey(size: .init(bitCount: ile * 8)).withUnsafeBytes { Data($0) } }

    static var nazwaMaca: String { Host.current().localizedName ?? "Mac" }

    /// Adresy w sieci domowej i w Tailscale, jesli jest. Reszta (wirtualne maszyny, tunele) tylko
    /// wydluzalaby kod.
    static func adresy() -> [String] {
        var lista: UnsafeMutablePointer<ifaddrs>?, wynik: [String] = []
        guard getifaddrs(&lista) == 0 else { return [] }
        defer { freeifaddrs(lista) }
        var wpis = lista
        while let w = wpis {
            defer { wpis = w.pointee.ifa_next }
            guard let adres = w.pointee.ifa_addr, adres.pointee.sa_family == UInt8(AF_INET),
                  w.pointee.ifa_flags & UInt32(IFF_UP) != 0, w.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var bufor = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(adres, socklen_t(adres.pointee.sa_len), &bufor, socklen_t(bufor.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: bufor), siec = String(cString: w.pointee.ifa_name)
            let tailscale = ip.hasPrefix("100.") && (64...127).contains(Int(ip.split(separator: ".")[1]) ?? 0)
            if siec.hasPrefix("en") && !ip.hasPrefix("169.254.") || tailscale { wynik.append(ip) }
        }
        return Array(wynik.prefix(4))
    }

    // MARK: Polaczenia

    /// Wolane z kolejki sieci.
    private func nowe(_ lacze: Lacze) { DispatchQueue.main.async { self.przywitaj(lacze) } }

    private func przywitaj(_ lacze: Lacze) {
        guard oczekujace.count < 8, goscie.count < 6,
              let klucz = sejf.flatMap({ try? Uzgodnienie.Prywatny(rawRepresentation: $0.klucz) }) else {
            return kolejka.async { lacze.zamknij() }
        }
        let rozmowa = RozmowaPilota(lacze, rola: .mac(
            klucz: klucz, nazwa: PilotMac.nazwaMaca,
            zna: { [znane] k in znane.withLock { $0.contains(k) } },
            sekret: { [sekret] in sekret.withLock { $0 } }), kolejka: kolejka)
        let id = ObjectIdentifier(rozmowa)
        rozmowa.poOtwarciu = { [weak self, weak rozmowa] nazwa, klucz, parowanie in
            guard let self, let rozmowa else { return }
            // Kod dziala raz: drugi telefon, ktory zdazyl go zeskanowac, juz nie wejdzie.
            if parowanie { self.sekret.withLock { $0 = nil } }
            let gosc = GoscPilota(rozmowa: rozmowa, klucz: klucz, kolejka: self.kolejka, mac: self)
            rozmowa.naWiadomosc = { dane in gosc.przyjmij(dane) }
            DispatchQueue.main.async { self.wszedl(id, gosc, nazwa, parowanie) }
        }
        rozmowa.poKoncu = { [weak self] _ in DispatchQueue.main.async { self?.wyszedl(id) } }
        oczekujace[id] = rozmowa
        kolejka.async { rozmowa.start() }
    }

    private func wszedl(_ id: ObjectIdentifier, _ gosc: GoscPilota, _ nazwa: String, _ parowanie: Bool) {
        oczekujace[id] = nil
        guard var s = sejf else { return }
        if let i = s.telefony.firstIndex(where: { $0.klucz == gosc.klucz }) {
            s.telefony[i].ostatnio = Date()
            s.telefony[i].nazwa = nazwa
        } else if parowanie {
            s.telefony.append(TelefonPilota(klucz: gosc.klucz, nazwa: nazwa, ostatnio: Date()))
            koniecKodu?.cancel()
            kod = nil
            ToastPresenter.shared.show("\(nazwa) jest połączony z tym Makiem", symbol: "iphone.radiowaves.left.and.right")
        } else {
            // Telefon usuniety w ulamku sekundy miedzy uzgodnieniem a tym miejscem.
            return kolejka.async { gosc.rozmowa.zakoncz() }
        }
        guard zapisz(s) else { return kolejka.async { gosc.rozmowa.zakoncz() } }
        // Ten sam telefon wrocil inna droga, zanim padlo stare polaczenie.
        for (stary, g) in goscie where g.klucz == gosc.klucz { goscie[stary] = nil; gosc.przejmij(g); kolejka.async { g.rozmowa.zakoncz() } }
        goscie[id] = gosc
        polaczone.insert(gosc.klucz)
        // Ekran uspiony: podglad pokazalby czern.
        var budzenie: IOPMAssertionID = 0
        if !naProbe { IOPMAssertionDeclareUserActivity("Klyo Pilot: podgląd na telefonie" as CFString, kIOPMUserActiveLocal, &budzenie) }
        if zegar == nil {
            let z = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.takt() }
            RunLoop.main.add(z, forMode: .common)
            zegar = z
        }
        odswiez()
        takt()
    }

    private func wyszedl(_ id: ObjectIdentifier) {
        oczekujace[id] = nil
        guard let gosc = goscie.removeValue(forKey: id) else { return }
        gosc.sprzatnij()
        if !goscie.values.contains(where: { $0.klucz == gosc.klucz }) { polaczone.remove(gosc.klucz) }
        if goscie.isEmpty { zegar?.invalidate(); zegar = nil }
        pilnujSnu()
    }

    // MARK: Co sekunde, gdy ktos patrzy

    private func takt() {
        guard !goscie.isEmpty else { return }
        spis.odswiez { [weak self] in
            guard let self else { return }
            var stan = StanMaca()
            stan.zablokowany = SpisPilota.zablokowany
            stan.zgodaEkran = Permissions.screenRecordingGranted
            stan.zgodaSterowanie = Permissions.accessibilityGranted
            stan.naBaterii = SpisPilota.naBaterii
            stan.wyslaneOkno = self.wyslaneOkno
            self.goscie.values.forEach { $0.pokaz(stan, okna: self.spis.okna, agenci: self.spis.agenci, ulubione: self.spis.ulubione) }
        }
    }

    /// ⌘P na liscie okien: to okno ma sie otworzyc na telefonie.
    func wyslij(okno: CGWindowID, nazwa: String) {
        wyslaneOkno = okno
        guard !telefony.isEmpty else {
            SettingsWindowController.shared.show(tab: .telefon)
            return
        }
        ToastPresenter.shared.show(polaczone.isEmpty ? "\(nazwa) otworzy się na telefonie, gdy włączysz Klyo Pilot"
                                   : "\(nazwa) jest na telefonie", symbol: "iphone")
        takt()
    }

    func otwarto(_ okno: UInt32) { if wyslaneOkno == okno { wyslaneOkno = nil } }

    // MARK: Sen

    /// Podlaczony telefon nie pozwala zgasnac ekranowi, bo zgaszony ekran zamyka Maca na klucz.
    /// Sam sparowany telefon pilnuje tylko, zeby Mac na zasilaniu nie zasnal.
    private func pilnujSnu() {
        for s in sen { IOPMAssertionRelease(s) }
        sen = []
        func trzymaj(_ typ: String, _ opis: String) {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(typ as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), opis as CFString, &id) == kIOReturnSuccess { sen.append(id) }
        }
        if !goscie.isEmpty { trzymaj(kIOPMAssertPreventUserIdleDisplaySleep, "Klyo Pilot: telefon ogląda ekran") }
        // Ten rodzaj blokady dziala tylko na zasilaniu. Na baterii Mac zasypia jak zwykle.
        if !telefony.isEmpty, Settings.pilotNieUsypiaj { trzymaj(kIOPMAssertionTypePreventSystemSleep, "Klyo Pilot: stały dostęp z telefonu") }
    }
}

// MARK: - Jeden polaczony telefon

final class GoscPilota {
    let rozmowa: RozmowaPilota
    let klucz: Data
    private let kolejka: DispatchQueue
    private weak var mac: PilotMac?

    // Glowny watek.
    private var obraz: ObrazOkna?
    private var sterowanie: SterowaniePilota?
    private var okno: UInt32?
    private var stan: StanMaca?
    private var okna: [OknoMaca]?
    private var agenci: [AgentMaca]?
    private var ulubione: [UlubionyMaca]?
    private var rozmiar = (0, 0)
    private static let miniatury = DispatchQueue(label: "klyo.pilot.miniatury", qos: .utility)

    init(rozmowa: RozmowaPilota, klucz: Data, kolejka: DispatchQueue, mac: PilotMac) {
        (self.rozmowa, self.klucz, self.kolejka, self.mac) = (rozmowa, klucz, kolejka, mac)
    }

    private func wyslij(_ co: DoTelefonu) {
        let dane = co.wiadomosc
        kolejka.async { [rozmowa] in rozmowa.wyslij(dane) }
    }

    func pokaz(_ stan: StanMaca, okna: [OknoMaca], agenci: [AgentMaca], ulubione: [UlubionyMaca]) {
        if stan != self.stan { self.stan = stan; wyslij(.stan(stan)) }
        if okna != self.okna { self.okna = okna; wyslij(.okna(okna)) }
        if agenci != self.agenci { self.agenci = agenci; wyslij(.agenci(agenci)) }
        if ulubione != self.ulubione { self.ulubione = ulubione; wyslij(.ulubione(ulubione)) }
    }

    /// Wolane z kolejki sieci. Potwierdzenia ida prosto do kodera, reszta na glowny watek.
    func przyjmij(_ dane: Data) {
        guard dane.first == Kanal.polecenie.rawValue,
              let co = try? JSONDecoder().decode(DoMaca.self, from: dane.dropFirst()) else { return }
        DispatchQueue.main.async { [weak self] in self?.wykonaj(co) }
    }

    private func wykonaj(_ co: DoMaca) {
        switch co {
        case .start: break
        case .ping: wyslij(.pong)
        case .miniatury(let lista): miniatury(Array(lista.prefix(24)))
        case .ikona(let id): ikona(id)
        case .ogladaj(let okno, let piksele): ogladaj(okno, piksele)
        case .przestan: przestan()
        case .otrzymano(let numer): obraz?.potwierdzono(numer)
        case .odswiezKlatke: obraz?.poprosOKluczowa()
        case .dotyk(let ruch, let x, let y): sterowanie?.dotyk(ruch, x: x, y: y)
        case .przewin(let x, let y, let dx, let dy): sterowanie?.przewin(x: x, y: y, dx: dx, dy: dy)
        case .tekst(let t): sterowanie?.tekst(t)
        case .klawisz(let k, let m): sterowanie?.klawisz(k, m)
        case .skrot(let z, let m): sterowanie?.skrot(z, m)
        case .wklejUlubiony(let id): sterowanie?.wklejUlubiony(id)
        case .dopasuj(let s, let w):
            if sterowanie?.dopasuj(szerokosc: s, wysokosc: w) != true { wyslij(.komunikat("Tego okna nie da się zmniejszyć.")) }
            zglosRozmiar()
        case .przywrocRozmiar:
            sterowanie?.przywrocRozmiar()
            zglosRozmiar()
        }
    }

    // MARK: Ogladanie

    private func ogladaj(_ nowe: UInt32, _ piksele: Int) {
        // Numer okna przychodzi z zewnatrz: ogladac wolno tylko to, co Mac sam pokazal na liscie.
        guard nowe == 0 || mac?.spis.pidOkna[nowe] != nil else { return wyslij(.koniecOgladu("To okno jest już zamknięte.")) }
        obraz?.stop()
        // Powrot po chwili przerwy: okno nadal jest dopasowane i pamieta swoj dawny rozmiar.
        if let czekalo = GoscPilota.odlozone.removeValue(forKey: klucz) {
            if czekalo.okno == nowe, sterowanie == nil { (sterowanie, okno) = (czekalo, nowe) } else { czekalo.przywrocRozmiar() }
        }
        if okno != nowe {
            sterowanie?.przywrocRozmiar()
            sterowanie = SterowaniePilota(okno: nowe, pid: mac?.spis.pidOkna[nowe] ?? 0)
        }
        okno = nowe
        mac?.otwarto(nowe)
        let z = ObrazOkna(okno: nowe, najwiecej: piksele)
        z.naKlatke = { [kolejka, rozmowa] klatka in kolejka.async { rozmowa.wyslij(klatka.zapis) } }
        z.naRozmiar = { [weak self] s, w in DispatchQueue.main.async { self?.rozmiar = (s, w); self?.zglosRozmiar() } }
        z.poKoncu = { [weak self, weak z] powod in
            DispatchQueue.main.async {
                guard let self, let z, self.obraz === z else { return }
                self.obraz = nil
                self.wyslij(.koniecOgladu(powod))
            }
        }
        obraz = z
        z.start()
    }

    private func zglosRozmiar() {
        guard let okno, rozmiar.0 > 0 else { return }
        wyslij(.oglad(okno: okno, szerokosc: rozmiar.0, wysokosc: rozmiar.1, dopasowane: sterowanie?.dopasowane ?? false))
    }

    private func przestan() {
        obraz?.stop()
        sterowanie?.przywrocRozmiar()
        (obraz, sterowanie, okno, rozmiar) = (nil, nil, nil, (0, 0))
    }

    /// Telefon wrocil nowym polaczeniem: przejmuje okno razem z jego dawnym rozmiarem.
    func przejmij(_ stary: GoscPilota) {
        (okno, sterowanie) = (stary.okno, stary.sterowanie)
        stary.sterowanie = nil
        stary.sprzatnij()
    }

    /// Polaczenie padlo. Okno wraca do swojego rozmiaru po chwili, bo telefon zwykle zaraz wraca.
    func sprzatnij() {
        obraz?.stop()
        obraz = nil
        guard let s = sterowanie, s.dopasowane else { return }
        sterowanie = nil
        GoscPilota.odlozone[klucz] = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [klucz] in
            guard GoscPilota.odlozone[klucz] === s else { return }
            GoscPilota.odlozone[klucz] = nil
            s.przywrocRozmiar()
        }
    }

    private static var odlozone: [Data: SterowaniePilota] = [:]

    // MARK: Obrazki

    private func miniatury(_ lista: [UInt32]) {
        let znane = lista.filter { mac?.spis.pidOkna[$0] != nil }
        GoscPilota.miniatury.async { [weak self] in
            for okno in znane {
                guard let self, let obraz = WindowThumbnails.capture(windowID: okno, maxWidth: 560),
                      let cg = obraz.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else { continue }
                self.kolejka.async { self.rozmowa.wyslij(ObrazekPilota(okno: okno, dane: jpeg).zapis) }
            }
        }
    }

    private func ikona(_ id: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        let ikona = NSWorkspace.shared.icon(forFile: url.path), bok = 128
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: bok, pixelsHigh: bok, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        ikona.draw(in: NSRect(x: 0, y: 0, width: bok, height: bok))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = r.representation(using: .png, properties: [:]) else { return }
        kolejka.async { [rozmowa] in rozmowa.wyslij(ObrazekPilota(programID: id, dane: png).zapis) }
    }
}

// MARK: - Co telefon widzi

final class SpisPilota {
    private(set) var okna: [OknoMaca] = []
    private(set) var agenci: [AgentMaca] = []
    private(set) var ulubione: [UlubionyMaca] = []
    private(set) var pidOkna: [UInt32: pid_t] = [:]
    private let enumerator = WindowEnumerator()
    private let kolejka = DispatchQueue(label: "klyo.pilot.spis", qos: .utility)
    private var trwa = false
    private var przeczytane: [String: (zmiana: Date, wpis: ZapisAgenta)] = [:]
    var katalogAgentow = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")

    static var zablokowany: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static var naBaterii: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) == kIOPSBatteryPowerValue
    }

    /// Glowny watek. Pliki agentow czyta w tle.
    func odswiez(_ gotowe: @escaping () -> Void) {
        policzOkna()
        ulubione = HistoriaSchowka.shared.ulubione.filter { !$0.wrazliwy && $0.rodzaj != .pliki }.prefix(40).map {
            UlubionyMaca(id: $0.id, nazwa: $0.nazwa ?? "", podglad: String($0.podglad.prefix(120)), obraz: $0.rodzaj == .obraz)
        }
        guard !trwa else { return gotowe() }
        trwa = true
        let (okna, pidy) = (okna, pidOkna)
        kolejka.async { [self] in
            let nowi = czytajAgentow(okna, pidy)
            DispatchQueue.main.async { self.trwa = false; self.agenci = nowi; gotowe() }
        }
    }

    private func policzOkna() {
        let rekordy = enumerator.systemWindows(spaces: Spaces.map(), mode: .allDesktops)
        let tytuly = Permissions.screenRecordingGranted
        var wynik: [(Double, OknoMaca)] = [], pidy: [UInt32: pid_t] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let znane = SpisAX.shared.okna[app.processIdentifier] ?? [:]
            for r in rekordy[app.processIdentifier] ?? [] {
                let ax = znane[r.windowID]
                if ax?.pomocnicze == true || (r.bezBiurka && ax?.zminimalizowane != true) { continue }
                let tytul = r.title.isEmpty ? ax?.tytul ?? "" : r.title
                if tytul.isEmpty, tytuly { continue }
                pidy[r.windowID] = app.processIdentifier
                wynik.append((r.rank, OknoMaca(id: r.windowID, program: app.localizedName ?? "Program",
                                               programID: app.bundleIdentifier ?? "", tytul: tytul,
                                               szerokosc: Int(r.rozmiar.width), wysokosc: Int(r.rozmiar.height),
                                               ukryte: ax?.zminimalizowane == true)))
            }
        }
        okna = wynik.sorted { $0.0 < $1.0 }.map(\.1)
        pidOkna = pidy
    }

    // MARK: Agenci

    /// Tylko te pola. Reszta zapisu Claude Code nas nie dotyczy i nie opuszcza Maca.
    struct ZapisAgenta: Decodable {
        let pid: Int32
        let sessionId: String
        let cwd: String
        let name: String?
        let status: String?
        let statusUpdatedAt: Double?
    }

    private func czytajAgentow(_ okna: [OknoMaca], _ pidy: [UInt32: pid_t]) -> [AgentMaca] {
        let pliki = (try? FileManager.default.contentsOfDirectory(at: katalogAgentow, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var nowe: [String: (Date, ZapisAgenta)] = [:]
        for plik in pliki where plik.pathExtension == "json" {
            let zmiana = (try? plik.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if let stary = przeczytane[plik.path], stary.zmiana == zmiana { nowe[plik.path] = stary; continue }
            guard let dane = try? Data(contentsOf: plik), let w = try? JSONDecoder().decode(ZapisAgenta.self, from: dane) else {
                // Plik wlasnie sie zapisuje: zostaje to, co wiemy.
                if let stary = przeczytane[plik.path] { nowe[plik.path] = stary }
                continue
            }
            nowe[plik.path] = (zmiana, w)
        }
        przeczytane = nowe.mapValues { (zmiana: $0.0, wpis: $0.1) }
        let teraz = Date()
        return nowe.values.compactMap { _, w -> AgentMaca? in
            guard kill(w.pid, 0) == 0 || errno == EPERM else { return nil }
            let od = Date(timeIntervalSince1970: (w.statusUpdatedAt ?? 0) / 1000), pracuje = w.status == "busy"
            guard pracuje || teraz.timeIntervalSince(od) < 86_400 else { return nil }
            let folder = (w.cwd as NSString).lastPathComponent
            return AgentMaca(id: w.sessionId, nazwa: w.name ?? folder, folder: folder, pracuje: pracuje, od: od,
                             okno: SpisPilota.okno(agenta: w.pid, folder: folder, okna, pidy))
        }.sorted { ($0.pracuje ? 0 : 1, -$0.od.timeIntervalSince1970) < ($1.pracuje ? 0 : 1, -$1.od.timeIntervalSince1970) }
        .prefix(30).map { $0 }
    }

    /// Agent dziala w srodku programu: idziemy po procesach nadrzednych az do tego, ktory ma okna.
    private static func okno(agenta: pid_t, folder: String, _ okna: [OknoMaca], _ pidy: [UInt32: pid_t]) -> UInt32? {
        let zOknami = Set(pidy.values)
        var pid = agenta, krok = 0
        while pid > 1, krok < 12 {
            if zOknami.contains(pid) {
                let jego = okna.filter { pidy[$0.id] == pid }
                return (jego.first { $0.tytul.localizedCaseInsensitiveContains(folder) } ?? jego.first)?.id
            }
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return nil }
            pid = pid_t(info.pbi_ppid)
            krok += 1
        }
        return nil
    }
}

// MARK: - Dostep spoza domu

/// Mac sam wychodzi do przekaznika i czeka na telefon. Zaden port w domu nie jest otwarty.
final class MostMaca {
    private let adres: URL
    private let token: String
    private let kolejka: DispatchQueue
    private let nowy: (Lacze) -> Void
    private var czeka: Lacze?
    private var przerwa = 1.0
    private var zatrzymany = false
    private var ponowienie: DispatchWorkItem?
    private let siec = NWPathMonitor()
    var naStan: ((Bool) -> Void)?

    static func pokoj(_ token: String) -> String {
        SHA256.hash(data: Data(("pokoj" + token).utf8)).prefix(20).map { String(format: "%02x", $0) }.joined()
    }

    init(adres: URL, token: String, kolejka: DispatchQueue, nowy: @escaping (Lacze) -> Void) {
        (self.adres, self.token, self.kolejka, self.nowy) = (adres, token, kolejka, nowy)
    }

    func start() {
        // Inna siec albo powrot z trybu samolotowego: od razu, bez czekania na kolejna probe.
        var pierwszy = true
        siec.pathUpdateHandler = { [weak self] stan in
            defer { pierwszy = false }
            guard let self, !pierwszy, stan.status == .satisfied else { return }
            self.przerwa = 1
            self.polacz()
        }
        siec.start(queue: kolejka)
        kolejka.async { self.polacz() }
    }

    func stop() {
        siec.cancel()
        kolejka.async { [self] in
            zatrzymany = true
            ponowienie?.cancel()
            czeka?.zamknij()
            czeka = nil
        }
    }

    private var url: URL { adres.appendingPathComponent("m").appendingPathComponent(MostMaca.pokoj(token)) }

    private func polacz() {
        guard !zatrzymany else { return }
        ponowienie?.cancel()
        czeka?.zamknij()
        let lacze = Lacze.most(url, token: token)
        czeka = lacze
        lacze.start(na: kolejka, gotowe: { [weak self, weak lacze] in
            self?.przerwa = 1
            self?.naStan?(true)
            lacze?.odbieraj { dane in self?.zapowiedz(dane) }
        }, koniec: { [weak self, weak lacze] _ in
            guard let self, let lacze, self.czeka === lacze else { return }
            self.zaChwile()
        })
        // Bez odpowiedzi po 15 s probujemy od nowa zamiast wisiec.
        kolejka.asyncAfter(deadline: .now() + 15) { [weak self, weak lacze] in
            guard let self, let lacze, self.czeka === lacze, lacze.polaczenie.state != .ready else { return }
            lacze.zamknij()
            self.zaChwile()
        }
    }

    private func zaChwile() {
        czeka = nil
        guard !zatrzymany else { return }
        naStan?(false)
        let proba = DispatchWorkItem { [weak self] in self?.polacz() }
        ponowienie = proba
        kolejka.asyncAfter(deadline: .now() + przerwa * Double.random(in: 0.8...1.2), execute: proba)
        przerwa = min(przerwa * 2, 120)
    }

    private struct Zapowiedz: Decodable { let nowy: String }

    private func zapowiedz(_ dane: Data) {
        guard let z = try? JSONDecoder().decode(Zapowiedz.self, from: dane),
              z.nowy.count == 24, z.nowy.allSatisfy(\.isHexDigit) else { return }
        nowy(Lacze.most(url.appendingPathComponent(z.nowy), token: token))
    }
}
