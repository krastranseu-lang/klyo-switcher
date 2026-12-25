import CryptoKit
import Foundation
import Network

// Wspolne dla Maca i iPhone'a: laczenie, szyfrowanie i slownik wiadomosci.
// Ten sam plik kompiluje Klyo Switcher i aplikacja Klyo Pilot (`iphone/`), wiec obie strony
// nie moga sie rozjechac.

enum Pilot {
    static let wersja: UInt8 = 1
    static let usluga = "_klyopilot._tcp"
    static let port: UInt16 = 47_810
    /// Najwieksza wiadomosc, jaka przyjmie ktorakolwiek strona po uzgodnieniu kluczy.
    static let limit = 12 * 1024 * 1024
    /// Przed uzgodnieniem kluczy nikt obcy nie zmusi nas do zajecia wiecej pamieci niz tyle.
    static let limitObcych = 4096
    static let czasUzgodnienia = 6.0

    /// Nazwa w sieci domowej. Skrot klucza, a nie nazwa Maca: sasiad w kawiarni nie ma
    /// powodu wiedziec, czyj to komputer.
    static func nazwaUslugi(_ klucz: Data) -> String {
        "k" + SHA256.hash(data: klucz).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Kod parowania (QR)

struct KodParowania: Codable, Equatable {
    var nazwa: String
    /// Klucz publiczny Maca. Telefon ufa tylko jemu, wiec nikt nie podstawi innego komputera.
    var klucz: Data
    /// Jednorazowy sekret: dziala raz i tylko przez kilka minut.
    var sekret: Data
    var adresy: [String]
    var port: UInt16
    /// Adres przekaznika razem z pokojem, gdy dostep spoza domu jest wlaczony.
    var most: String?

    var url: URL {
        let dane = (try? JSONEncoder().encode(self)) ?? Data()
        return URL(string: "klyopilot://paruj?k=" + dane.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: ""))!
    }

    init(nazwa: String, klucz: Data, sekret: Data, adresy: [String], port: UInt16, most: String?) {
        (self.nazwa, self.klucz, self.sekret) = (nazwa, klucz, sekret)
        (self.adresy, self.port, self.most) = (adresy, port, most)
    }

    init?(url: URL) {
        guard url.scheme == "klyopilot", url.host == "paruj",
              var tekst = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "k" })?.value else { return nil }
        tekst = tekst.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while tekst.count % 4 != 0 { tekst += "=" }
        guard let dane = Data(base64Encoded: tekst), let kod = try? JSONDecoder().decode(KodParowania.self, from: dane),
              kod.klucz.count == 32, kod.sekret.count == 32 else { return nil }
        self = kod
    }
}

// MARK: - Lacze: cale wiadomosci w jedna i druga strone

/// Polaczenie, ktore przenosi cale wiadomosci. W domu to zwykle TCP z dlugoscia na poczatku,
/// poza domem WebSocket przez przekaznik. Dla reszty programu wyglada to tak samo.
final class Lacze {
    let polaczenie: NWConnection
    let przezMost: Bool
    var limit = Pilot.limitObcych
    private var zamkniete = false

    init(_ polaczenie: NWConnection, przezMost: Bool = false) {
        self.polaczenie = polaczenie
        self.przezMost = przezMost
    }

    static func parametryTCP() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 5
        return NWParameters(tls: nil, tcp: tcp)
    }

    static func siec(_ adres: NWEndpoint) -> Lacze { Lacze(NWConnection(to: adres, using: parametryTCP())) }

    static func most(_ url: URL, token: String? = nil) -> Lacze {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let parametry = url.scheme == "ws" ? NWParameters(tls: nil, tcp: tcp) : NWParameters(tls: .init(), tcp: tcp)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = Pilot.limit
        if let token { ws.setAdditionalHeaders([("Authorization", "Bearer " + token)]) }
        parametry.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return Lacze(NWConnection(to: .url(url), using: parametry), przezMost: true)
    }

    func start(na kolejka: DispatchQueue, gotowe: @escaping () -> Void, koniec: @escaping (NWError?) -> Void) {
        var otwarte = false
        polaczenie.stateUpdateHandler = { stan in
            switch stan {
            case .ready: if !otwarte { otwarte = true; gotowe() }
            case .failed(let blad): koniec(blad)
            case .cancelled: koniec(nil)
            default: break
            }
        }
        polaczenie.start(queue: kolejka)
    }

    func wyslij(_ dane: Data, poWyslaniu: (() -> Void)? = nil) {
        guard !zamkniete else { return }
        let gotowe = NWConnection.SendCompletion.contentProcessed { [weak self] blad in
            if blad != nil { self?.zamknij() } else { poWyslaniu?() }
        }
        if przezMost {
            let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
            polaczenie.send(content: dane, contentContext: .init(identifier: "w", metadata: [meta]),
                            isComplete: true, completion: gotowe)
        } else {
            var dlugosc = UInt32(dane.count).bigEndian
            var calosc = Data(bytes: &dlugosc, count: 4)
            calosc.append(dane)
            polaczenie.send(content: calosc, completion: gotowe)
        }
    }

    func odbieraj(_ odbior: @escaping (Data) -> Void) {
        if przezMost {
            polaczenie.receiveMessage { [weak self] dane, kontekst, _, blad in
                guard let self, !self.zamkniete else { return }
                let meta = kontekst?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                guard blad == nil, let dane, meta?.opcode != .close, dane.count <= self.limit else { return self.zamknij() }
                if meta?.opcode == .binary || meta?.opcode == .text { odbior(dane) }
                self.odbieraj(odbior)
            }
        } else {
            polaczenie.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] naglowek, _, _, blad in
                guard let self, !self.zamkniete else { return }
                guard blad == nil, let naglowek, naglowek.count == 4 else { return self.zamknij() }
                let ile = naglowek.reduce(0) { $0 << 8 | Int($1) }
                guard ile > 0, ile <= self.limit else { return self.zamknij() }
                self.polaczenie.receive(minimumIncompleteLength: ile, maximumLength: ile) { [weak self] dane, _, _, blad in
                    guard let self, !self.zamkniete else { return }
                    guard blad == nil, let dane, dane.count == ile else { return self.zamknij() }
                    odbior(dane)
                    self.odbieraj(odbior)
                }
            }
        }
    }

    func zamknij() {
        guard !zamkniete else { return }
        zamkniete = true
        polaczenie.cancel()
    }
}

// MARK: - Szyfrowanie

/// Jeden kierunek rozmowy. Numer wiadomosci jest czescia szyfru, wiec nikt po drodze jej nie
/// podmieni, nie powtorzy ani nie przestawi.
struct SzyfrKierunku {
    private let klucz: SymmetricKey
    private var numer: UInt64 = 0

    init(_ klucz: SymmetricKey) { self.klucz = klucz }

    private mutating func nastepny() throws -> ChaChaPoly.Nonce {
        guard numer < UInt64.max else { throw BladPilota.szyfr }
        var bajty = Data(count: 4)
        withUnsafeBytes(of: numer.littleEndian) { bajty.append(contentsOf: $0) }
        numer += 1
        return try ChaChaPoly.Nonce(data: bajty)
    }

    mutating func zamknij(_ dane: Data) throws -> Data {
        let koperta = try ChaChaPoly.seal(dane, using: klucz, nonce: try nastepny())
        return koperta.ciphertext + koperta.tag
    }

    mutating func otworz(_ dane: Data) throws -> Data {
        guard dane.count >= 16 else { throw BladPilota.szyfr }
        let koperta = try ChaChaPoly.SealedBox(nonce: try nastepny(), ciphertext: dane.dropLast(16), tag: dane.suffix(16))
        return try ChaChaPoly.open(koperta, using: klucz)
    }
}

enum BladPilota: String, Error {
    case szyfr, wersja, nieznany, kodWygasl
}

/// Uzgodnienie kluczy wedlug wzoru Noise IK: telefon zna klucz Maca z kodu QR, a Mac poznaje
/// telefon po jego kluczu. Klucze tej rozmowy powstaja na nowo przy kazdym polaczeniu, wiec
/// podsluchany dzis ruch nie da sie odczytac nawet po wykradzeniu kluczy stalych.
enum Uzgodnienie {
    typealias Prywatny = Curve25519.KeyAgreement.PrivateKey
    typealias Publiczny = Curve25519.KeyAgreement.PublicKey
    private static let sol = Data("klyo-pilot/1".utf8)

    private static func wspolny(_ a: Prywatny, _ b: Publiczny) throws -> Data {
        try a.sharedSecretFromKeyAgreement(with: b).withUnsafeBytes { Data($0) }
    }

    private static func kluczPowitania(_ sekret: Data, _ telefon: Data, _ mac: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: sekret), salt: sol,
                               info: Data("powitanie".utf8) + telefon + mac, outputByteCount: 32)
    }

    private static func klucze(_ material: Data, _ zapis: Data) -> (telefon: SymmetricKey, mac: SymmetricKey) {
        let calosc = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material),
                                            salt: Data(SHA256.hash(data: zapis)),
                                            info: Data("rozmowa".utf8), outputByteCount: 64)
            .withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: calosc.prefix(32)), SymmetricKey(data: calosc.suffix(32)))
    }

    /// Pierwsza wiadomosc telefonu.
    static func powitanie(staly: Prywatny, chwilowy: Prywatny, mac: Data, parowanie: Bool, nazwa: String) throws -> Data {
        let e = chwilowy.publicKey.rawRepresentation
        let naglowek = Data([Pilot.wersja, parowanie ? 1 : 0]) + e
        let klucz = kluczPowitania(try wspolny(chwilowy, try Publiczny(rawRepresentation: mac)), e, mac)
        let koperta = try ChaChaPoly.seal(staly.publicKey.rawRepresentation + Data(nazwa.utf8.prefix(200)),
                                          using: klucz, nonce: ChaChaPoly.Nonce(data: Data(count: 12)),
                                          authenticating: naglowek)
        return naglowek + koperta.ciphertext + koperta.tag
    }

    struct Gosc { let klucz: Data, nazwa: String, parowanie: Bool, chwilowy: Publiczny }

    /// Mac czyta powitanie. Bez klucza Maca nikt nie dowie sie z niego, kto sie laczy.
    static func przeczytaj(_ dane: Data, mac: Prywatny) throws -> Gosc {
        let dane = Data(dane)
        guard dane.count >= 34 + 32 + 16 else { throw BladPilota.szyfr }
        guard dane[0] == Pilot.wersja else { throw BladPilota.wersja }
        let e = Data(dane[2..<34])
        let chwilowy = try Publiczny(rawRepresentation: e)
        let klucz = kluczPowitania(try wspolny(mac, chwilowy), e, mac.publicKey.rawRepresentation)
        let koperta = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: Data(count: 12)),
                                               ciphertext: dane[34..<(dane.count - 16)], tag: dane.suffix(16))
        let tresc = Data(try ChaChaPoly.open(koperta, using: klucz, authenticating: dane.prefix(34)))
        return Gosc(klucz: Data(tresc.prefix(32)), nazwa: String(decoding: tresc.dropFirst(32), as: UTF8.self),
                    parowanie: dane[1] == 1, chwilowy: chwilowy)
    }

    static func kluczeMaca(gosc: Gosc, powitanie: Data, mac: Prywatny, chwilowy: Prywatny,
                           sekret: Data?) throws -> (telefon: SymmetricKey, mac: SymmetricKey) {
        let staly = try Publiczny(rawRepresentation: gosc.klucz)
        let material = try wspolny(chwilowy, gosc.chwilowy) + wspolny(mac, gosc.chwilowy)
            + wspolny(chwilowy, staly) + wspolny(mac, staly) + (sekret ?? Data())
        return klucze(material, powitanie + chwilowy.publicKey.rawRepresentation)
    }

    static func kluczeTelefonu(powitanie: Data, odpowiedz: Data, staly: Prywatny, chwilowy: Prywatny, mac: Data,
                               sekret: Data?) throws -> (telefon: SymmetricKey, mac: SymmetricKey) {
        let kluczMaca = try Publiczny(rawRepresentation: mac), chwilowyMaca = try Publiczny(rawRepresentation: odpowiedz)
        let material = try wspolny(chwilowy, chwilowyMaca) + wspolny(chwilowy, kluczMaca)
            + wspolny(staly, chwilowyMaca) + wspolny(staly, kluczMaca) + (sekret ?? Data())
        return klucze(material, powitanie + odpowiedz)
    }
}

// MARK: - Rozmowa

/// Zaszyfrowana rozmowa po jednym laczu, od powitania do rozlaczenia. Wszystko dzieje sie na
/// jednej kolejce podanej przy tworzeniu.
final class RozmowaPilota {
    enum Rola {
        /// Mac pyta, czy zna ten klucz, a przy parowaniu o jednorazowy sekret.
        case mac(klucz: Uzgodnienie.Prywatny, nazwa: String, zna: (Data) -> Bool, sekret: () -> Data?)
        case telefon(klucz: Uzgodnienie.Prywatny, nazwa: String, mac: Data, sekret: Data?)
    }

    let lacze: Lacze
    private let rola: Rola
    private let kolejka: DispatchQueue
    private let chwilowy = Uzgodnienie.Prywatny()
    private var powitanie = Data()
    private var gosc: Uzgodnienie.Gosc?
    private var wysylanie: SzyfrKierunku?
    private var odbior: SzyfrKierunku?
    private(set) var otwarta = false
    private var skonczona = false

    /// Nazwa i klucz drugiej strony oraz to, czy wlasnie sie sparowala.
    var poOtwarciu: ((_ nazwa: String, _ klucz: Data, _ parowanie: Bool) -> Void)?
    var naWiadomosc: ((Data) -> Void)?
    var poKoncu: ((BladPilota?) -> Void)?

    init(_ lacze: Lacze, rola: Rola, kolejka: DispatchQueue) {
        (self.lacze, self.rola, self.kolejka) = (lacze, rola, kolejka)
    }

    func start() {
        lacze.start(na: kolejka, gotowe: { [weak self] in self?.poPolaczeniu() },
                    koniec: { [weak self] _ in self?.zakoncz(nil) })
        // Kto nie przedstawi sie w kilka sekund, nie zajmuje miejsca.
        kolejka.asyncAfter(deadline: .now() + Pilot.czasUzgodnienia + (lacze.przezMost ? 6 : 0)) { [weak self] in
            if let self, !self.otwarta { self.zakoncz(nil) }
        }
    }

    private func poPolaczeniu() {
        lacze.odbieraj { [weak self] dane in self?.przyjmij(dane) }
        guard case let .telefon(klucz, nazwa, mac, sekret) = rola else { return }
        guard let p = try? Uzgodnienie.powitanie(staly: klucz, chwilowy: chwilowy, mac: mac,
                                                 parowanie: sekret != nil, nazwa: nazwa) else { return zakoncz(.szyfr) }
        powitanie = p
        lacze.wyslij(p)
    }

    private func przyjmij(_ dane: Data) {
        do {
            if otwarta {
                naWiadomosc?(try odbior!.otworz(dane))
                return
            }
            switch rola {
            case .mac: try przyjmijJakoMac(dane)
            case .telefon: try przyjmijJakoTelefon(dane)
            }
        } catch {
            zakoncz(error as? BladPilota ?? .szyfr)
        }
    }

    private func przyjmijJakoMac(_ dane: Data) throws {
        guard case let .mac(klucz, nazwa, zna, sekret) = rola else { return }
        if gosc == nil {
            do {
                let g = try Uzgodnienie.przeczytaj(dane, mac: klucz)
                var kod: Data?
                if g.parowanie {
                    guard let s = sekret() else { throw BladPilota.kodWygasl }
                    kod = s
                } else if !zna(g.klucz) {
                    throw BladPilota.nieznany
                }
                let k = try Uzgodnienie.kluczeMaca(gosc: g, powitanie: dane, mac: klucz, chwilowy: chwilowy, sekret: kod)
                gosc = g
                wysylanie = SzyfrKierunku(k.mac)
                odbior = SzyfrKierunku(k.telefon)
                lacze.wyslij(chwilowy.publicKey.rawRepresentation + (try wysylanie!.zamknij(Data(nazwa.utf8.prefix(200)))))
            } catch let blad as BladPilota where blad == .nieznany || blad == .kodWygasl || blad == .wersja {
                // Telefon ma sie dowiedziec, co zrobic, zamiast laczyc sie w kolko.
                lacze.wyslij(Data([0]) + Data(blad.rawValue.utf8)) { [weak self] in
                    self?.kolejka.async { self?.zakoncz(blad) }
                }
            }
        } else {
            // Dopiero ta wiadomosc dowodzi, ze po drugiej stronie jest wlasciciel klucza,
            // a przy parowaniu ktos, kto widzial kod na ekranie.
            guard try odbior!.otworz(dane) == Data("ok".utf8), let gosc else { throw BladPilota.szyfr }
            otworz(gosc.nazwa, gosc.klucz, gosc.parowanie)
        }
    }

    private func przyjmijJakoTelefon(_ dane: Data) throws {
        guard case let .telefon(klucz, _, mac, sekret) = rola else { return }
        if dane.first == 0, dane.count < 32 {
            throw BladPilota(rawValue: String(decoding: dane.dropFirst(), as: UTF8.self)) ?? .szyfr
        }
        guard dane.count >= 48 else { throw BladPilota.szyfr }
        let k = try Uzgodnienie.kluczeTelefonu(powitanie: powitanie, odpowiedz: Data(dane.prefix(32)), staly: klucz,
                                               chwilowy: chwilowy, mac: mac, sekret: sekret)
        wysylanie = SzyfrKierunku(k.telefon)
        odbior = SzyfrKierunku(k.mac)
        let nazwa = String(decoding: try odbior!.otworz(Data(dane.dropFirst(32))), as: UTF8.self)
        lacze.wyslij(try wysylanie!.zamknij(Data("ok".utf8)))
        otworz(nazwa, mac, sekret != nil)
    }

    private func otworz(_ nazwa: String, _ klucz: Data, _ parowanie: Bool) {
        otwarta = true
        lacze.limit = Pilot.limit
        poOtwarciu?(nazwa, klucz, parowanie)
    }

    /// Wolane z kolejki rozmowy.
    func wyslij(_ dane: Data, poWyslaniu: (() -> Void)? = nil) {
        guard otwarta, !skonczona, let koperta = try? wysylanie!.zamknij(dane) else { return }
        lacze.wyslij(koperta, poWyslaniu: poWyslaniu)
    }

    func zakoncz(_ powod: BladPilota? = nil) {
        guard !skonczona else { return }
        skonczona = true
        lacze.zamknij()
        poKoncu?(powod)
        (poOtwarciu, naWiadomosc, poKoncu) = (nil, nil, nil)
    }
}

// MARK: - Slownik wiadomosci

/// Pierwszy bajt kazdej wiadomosci po uzgodnieniu kluczy.
enum Kanal: UInt8 { case polecenie = 1, klatka = 2, obrazek = 3 }

enum KlawiszPilota: String, Codable, CaseIterable {
    case enter, escape, tab, usun, lewo, prawo, gora, dol, spacja, stronaWGore, stronaWDol, poczatek, koniec
}

enum ModyfikatorPilota: String, Codable { case cmd, shift, alt, ctrl }

enum RuchPilota: String, Codable { case klik, dwuklik, prawy, nacisnij, przesun, pusc }

/// Telefon mowi do Maca.
enum DoMaca: Codable {
    case start(piksele: Int)
    case miniatury([UInt32])
    case ikona(String)
    /// Okno do ogladania. Zero to caly ekran.
    case ogladaj(okno: UInt32, piksele: Int)
    case przestan
    case otrzymano(UInt32)
    case odswiezKlatke
    case dotyk(RuchPilota, x: Double, y: Double)
    case przewin(x: Double, y: Double, dx: Double, dy: Double)
    case tekst(String)
    case klawisz(KlawiszPilota, [ModyfikatorPilota])
    case skrot(String, [ModyfikatorPilota])
    case dopasuj(szerokosc: Int, wysokosc: Int)
    case przywrocRozmiar
    case wklejUlubiony(UUID)
    case ping
}

/// Mac mowi do telefonu.
enum DoTelefonu: Codable {
    case stan(StanMaca)
    case okna([OknoMaca])
    case agenci([AgentMaca])
    case ulubione([UlubionyMaca])
    case oglad(okno: UInt32, szerokosc: Int, wysokosc: Int, dopasowane: Bool)
    case koniecOgladu(String)
    case komunikat(String)
    case pong
}

struct StanMaca: Codable, Equatable {
    var zablokowany = false
    var zgodaEkran = true
    var zgodaSterowanie = true
    /// Na baterii Mac moze zasnac, na kablu nie.
    var naBaterii = false
    /// Okno wybrane na Macu skrotem ⌘P.
    var wyslaneOkno: UInt32?
}

struct OknoMaca: Codable, Equatable, Identifiable {
    var id: UInt32
    var program: String
    var programID: String
    var tytul: String
    var szerokosc: Int
    var wysokosc: Int
    var ukryte: Bool
}

struct AgentMaca: Codable, Equatable, Identifiable {
    var id: String
    var nazwa: String
    var folder: String
    var pracuje: Bool
    var od: Date
    var okno: UInt32?
}

struct UlubionyMaca: Codable, Equatable, Identifiable {
    var id: UUID
    var nazwa: String
    var podglad: String
    var obraz: Bool
}

/// Klatka obrazu: naglowek o stalej dlugosci, a za nim dane kodeka.
struct KlatkaPilota {
    var numer: UInt32
    var okno: UInt32
    var szerokosc: UInt16
    var wysokosc: UInt16
    /// Zestawy parametrow HEVC. Sa tylko w klatce, od ktorej mozna zaczac ogladanie.
    var parametry: [Data]
    var dane: Data

    var zapis: Data {
        var d = Data([Kanal.klatka.rawValue])
        d.dopisz(numer); d.dopisz(okno); d.dopisz(szerokosc); d.dopisz(wysokosc)
        d.append(UInt8(parametry.count))
        for p in parametry { d.dopisz(UInt16(p.count)); d.append(p) }
        d.append(dane)
        return d
    }

    init(numer: UInt32, okno: UInt32, szerokosc: UInt16, wysokosc: UInt16, parametry: [Data], dane: Data) {
        (self.numer, self.okno, self.szerokosc, self.wysokosc) = (numer, okno, szerokosc, wysokosc)
        (self.parametry, self.dane) = (parametry, dane)
    }

    init?(_ zapis: Data) {
        var c = Czytnik(zapis)
        guard c.bajt() == Kanal.klatka.rawValue, let n: UInt32 = c.liczba(), let o: UInt32 = c.liczba(),
              let s: UInt16 = c.liczba(), let w: UInt16 = c.liczba(), let ile = c.bajt(), ile <= 8 else { return nil }
        (numer, okno, szerokosc, wysokosc, parametry) = (n, o, s, w, [])
        for _ in 0..<ile {
            guard let dlugosc: UInt16 = c.liczba(), let p = c.kawalek(Int(dlugosc)) else { return nil }
            parametry.append(p)
        }
        dane = c.reszta()
    }
}

/// Miniatura okna albo ikona programu.
struct ObrazekPilota {
    var okno: UInt32
    var programID: String
    var dane: Data

    var zapis: Data {
        var d = Data([Kanal.obrazek.rawValue])
        d.dopisz(okno)
        let id = Data(programID.utf8.prefix(255))
        d.append(UInt8(id.count)); d.append(id); d.append(dane)
        return d
    }

    init(okno: UInt32 = 0, programID: String = "", dane: Data) {
        (self.okno, self.programID, self.dane) = (okno, programID, dane)
    }

    init?(_ zapis: Data) {
        var c = Czytnik(zapis)
        guard c.bajt() == Kanal.obrazek.rawValue, let o: UInt32 = c.liczba(), let ile = c.bajt(),
              let id = c.kawalek(Int(ile)) else { return nil }
        (okno, programID, dane) = (o, String(decoding: id, as: UTF8.self), c.reszta())
    }
}

extension Encodable {
    /// Polecenie zapisane jako JSON z bajtem kanalu na poczatku.
    var wiadomosc: Data { Data([Kanal.polecenie.rawValue]) + ((try? JSONEncoder().encode(self)) ?? Data()) }
}

extension Data {
    mutating func dopisz<T: FixedWidthInteger>(_ liczba: T) {
        Swift.withUnsafeBytes(of: liczba.bigEndian) { append(contentsOf: $0) }
    }
}

/// Czytanie danych z sieci bez zakladania czegokolwiek o ich dlugosci.
private struct Czytnik {
    private let dane: Data
    private var miejsce = 0

    init(_ dane: Data) { self.dane = Data(dane) }

    mutating func bajt() -> UInt8? {
        guard miejsce < dane.count else { return nil }
        defer { miejsce += 1 }
        return dane[miejsce]
    }

    mutating func kawalek(_ ile: Int) -> Data? {
        guard ile >= 0, miejsce + ile <= dane.count else { return nil }
        defer { miejsce += ile }
        return Data(dane[miejsce..<(miejsce + ile)])
    }

    mutating func liczba<T: FixedWidthInteger>() -> T? {
        kawalek(MemoryLayout<T>.size).map { $0.reduce(T(0)) { $0 << 8 | T($1) } }
    }

    func reszta() -> Data { Data(dane[miejsce...]) }
}
