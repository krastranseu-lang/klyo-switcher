import CryptoKit
import Foundation
import Security

// MARK: - Historia kopiowania na dysku, zaszyfrowana
//
// Do 1.56 historia lezala na dysku otwartym tekstem: kazdy program uruchomiony na tym
// koncie (takze skrypt z cudzej paczki) mogl przeczytac wszystko, co czlowiek skopiowal
// w ostatnim tygodniu. Teraz pliki sa zaszyfrowane kluczem, ktory lezy w Peku kluczy -
// a do niego obcy program nie wejdzie bez pytania wlasciciela o zgode.
//
// Nazwa pliku jest czescia podpisu, wiec podmiana jednego pliku na inny tez wychodzi
// na jaw: taki plik po prostu sie nie otwiera.

final class SkarbiecSchowka {
    let katalog: URL
    private let klucz: SymmetricKey

    init(katalog: URL, klucz: SymmetricKey) {
        self.katalog = katalog
        self.klucz = klucz
        try? FileManager.default.createDirectory(at: katalog, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    func zapisz(_ dane: Data, jako nazwa: String) throws {
        guard let zamkniete = try AES.GCM.seal(dane, using: klucz, authenticating: Data(nazwa.utf8)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        let plik = katalog.appendingPathComponent(nazwa)
        try zamkniete.write(to: plik, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plik.path)
    }

    func wczytaj(_ nazwa: String) -> Data? {
        guard let zamkniete = try? Data(contentsOf: katalog.appendingPathComponent(nazwa)),
              let pudelko = try? AES.GCM.SealedBox(combined: zamkniete) else { return nil }
        return try? AES.GCM.open(pudelko, using: klucz, authenticating: Data(nazwa.utf8))
    }

    func usun(_ nazwa: String) {
        try? FileManager.default.removeItem(at: katalog.appendingPathComponent(nazwa))
    }

    func istnieje(_ nazwa: String) -> Bool {
        FileManager.default.fileExists(atPath: katalog.appendingPathComponent(nazwa).path)
    }

    // MARK: Klucz

    private static let usluga = "pl.klyo.switcher.schowek"
    private static let konto = "klucz-historii"

    /// Klucz z Peku kluczy, a przy pierwszym uzyciu - nowy, losowy. `nil`, gdy macOS go
    /// nie oddal: historia dziala wtedy tylko w pamieci, a na dysk nie trafia nic.
    static func klucz() -> SymmetricKey? {
        let pytanie: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: usluga,
            kSecAttrAccount as String: konto,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var wynik: CFTypeRef?
        let stan = SecItemCopyMatching(pytanie as CFDictionary, &wynik)
        if stan == errSecSuccess, let dane = wynik as? Data, dane.count == 32 {
            return SymmetricKey(data: dane)
        }
        // Odmowa albo zamkniety pek to NIE jest brak klucza. Nowy klucz w tym miejscu
        // na zawsze zamknalby historie zapisana poprzednim.
        guard stan == errSecItemNotFound else { return nil }
        let nowy = SymmetricKey(size: .bits256)
        let wpis: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: usluga,
            kSecAttrAccount as String: konto,
            kSecAttrLabel as String: "Klyo Switcher: historia kopiowania",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: nowy.withUnsafeBytes { Data($0) }
        ]
        return SecItemAdd(wpis as CFDictionary, nil) == errSecSuccess ? nowy : nil
    }
}
