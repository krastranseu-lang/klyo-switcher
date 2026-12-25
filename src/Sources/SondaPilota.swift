import AppKit

// MARK: - Sonda telefonu: czy Mac naprawde oddaje zywy obraz okien
//
// Zgoda na nagrywanie ekranu nalezy do tego podpisanego programu, wiec zaden test z zewnatrz
// nie powie, czy telefon cokolwiek zobaczy. Sonda pyta o to samego programu.
//
//     open -n -a "Klyo Switcher" --args --sonda-pilota /tmp/wynik.txt [numer okna]
//
// Bez numeru sprawdza do szesciu okien, takze z innych biurek. Do pliku trafiaja same liczby:
// obraz nigdzie nie jest zapisywany.

enum SondaPilota {
    static let argument = "--sonda-pilota"
    private static let naOkno = 2.5

    static func wykonaj() -> Never {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: argument), a.indices.contains(i + 1) else { exit(2) }
        let wybrane = a.indices.contains(i + 2) ? CGWindowID(a[i + 2]) : nil
        let widoczne = Set(okna(.optionOnScreenOnly).map(\.numer))
        var cele = okna(.optionAll).filter { wybrane == nil || $0.numer == wybrane }
        // Po rowno z biezacego biurka i z innych: telefon ma pokazywac jedne i drugie.
        if wybrane == nil { cele = Array(cele.filter { widoczne.contains($0.numer) }.prefix(3) + cele.filter { !widoczne.contains($0.numer) }.prefix(3)) }

        var wynik = ["okien do sprawdzenia: \(cele.count)"]
        for cel in cele { wynik.append(sprawdz(cel, naEkranie: widoczne.contains(cel.numer))) }
        try? wynik.joined(separator: "\n").appending("\nKONIEC\n").write(toFile: a[i + 1], atomically: true, encoding: .utf8)
        exit(0)
    }

    private struct Okno { let numer: CGWindowID, program: String }

    private static func okna(_ opcje: CGWindowListOption) -> [Okno] {
        let spis = CGWindowListCopyWindowInfo([opcje, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return spis.compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, (w[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let r = w[kCGWindowBounds as String] as? [String: Double], (r["Width"] ?? 0) > 400, (r["Height"] ?? 0) > 300,
                  let numer = w[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return Okno(numer: numer, program: w[kCGWindowOwnerName as String] as? String ?? "?")
        }
    }

    private static func sprawdz(_ cel: Okno, naEkranie: Bool) -> String {
        let start = CFAbsoluteTimeGetCurrent()
        var klatek = 0, bajtow = 0, pierwsza = -1, najwieksza = 0
        var rozmiar = "brak", koniec: String?
        let obraz = ObrazOkna(okno: cel.numer, najwiecej: 1600)
        obraz.naKlatke = { [weak obraz] k in
            DispatchQueue.main.async {
                if pierwsza < 0 { pierwsza = Int((CFAbsoluteTimeGetCurrent() - start) * 1000) }
                klatek += 1
                bajtow += k.dane.count
                najwieksza = max(najwieksza, k.dane.count)
            }
            obraz?.potwierdzono(k.numer)
        }
        obraz.naRozmiar = { s, w in DispatchQueue.main.async { rozmiar = "\(s)x\(w)" } }
        obraz.poKoncu = { powod in DispatchQueue.main.async { koniec = powod } }
        obraz.start()
        RunLoop.main.run(until: Date().addingTimeInterval(naOkno))
        obraz.stop()
        return "\(cel.program) | \(naEkranie ? "to biurko" : "inne biurko lub zwiniete") | \(rozmiar) | pierwsza klatka po \(pierwsza) ms"
            + " | klatek \(klatek) | najwieksza \(najwieksza / 1024) KB, razem \(bajtow / 1024) KB | \(koniec ?? "bez przerwania")"
    }
}
