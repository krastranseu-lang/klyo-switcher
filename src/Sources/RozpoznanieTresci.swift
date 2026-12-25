import AppKit
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: - Co wlasciwie zostalo skopiowane

enum RodzajWpisu: String, Codable, CaseIterable {
    case tekst, link, kod, kolor, obraz, pliki

    var symbol: String {
        switch self {
        case .tekst: return "text.alignleft"
        case .link: return "link"
        case .kod: return "chevron.left.forwardslash.chevron.right"
        case .kolor: return "paintpalette"
        case .obraz: return "photo"
        case .pliki: return "doc"
        }
    }
}

enum RozpoznanieTresci {
    /// Programy, w ktorych skopiowany kawalek jest prawie zawsze kodem.
    private static let edytory: Set<String> = [
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92", "pl.klyo.studio",
        "com.apple.Terminal", "com.googlecode.iterm2", "com.sublimetext.4", "com.jetbrains.intellij",
        "dev.zed.Zed", "com.mitchellh.ghostty", "dev.warp.Warp-Stable"
    ]

    static func rodzaj(_ tekst: String, program: String?) -> RodzajWpisu {
        let t = tekst.trimmingCharacters(in: .whitespacesAndNewlines)
        if adres(t) != nil { return .link }
        if kolor(t) != nil { return .kolor }
        return wygladaNaKod(t, program: program) ? .kod : .tekst
    }

    /// Caly wpis jest jednym adresem (a nie zdaniem z adresem w srodku).
    static func adres(_ tekst: String) -> URL? {
        guard tekst.count < 4096, tekst.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let male = tekst.lowercased()
        guard ["http://", "https://", "mailto:"].contains(where: male.hasPrefix), let url = URL(string: tekst),
              url.scheme == "mailto" || url.host?.isEmpty == false else { return nil }
        return url
    }

    /// `#1e90ff`, `#abc`, `rgb(30, 144, 255)`.
    static func kolor(_ tekst: String) -> NSColor? {
        if tekst.hasPrefix("#") {
            var cyfry = String(tekst.dropFirst())
            guard cyfry.allSatisfy(\.isHexDigit), [3, 6, 8].contains(cyfry.count) else { return nil }
            if cyfry.count == 3 { cyfry = cyfry.map { "\($0)\($0)" }.joined() }
            guard let liczba = UInt64(cyfry, radix: 16) else { return nil }
            let zAlfa = cyfry.count == 8
            func skladowa(_ przesuniecie: UInt64) -> CGFloat { CGFloat((liczba >> przesuniecie) & 0xFF) / 255 }
            return NSColor(srgbRed: skladowa(zAlfa ? 24 : 16), green: skladowa(zAlfa ? 16 : 8),
                           blue: skladowa(zAlfa ? 8 : 0), alpha: zAlfa ? skladowa(0) : 1)
        }
        guard tekst.count < 40, tekst.hasPrefix("rgb"), tekst.hasSuffix(")"),
              let nawias = tekst.firstIndex(of: "(") else { return nil }
        let liczby = tekst[tekst.index(after: nawias)...].dropLast()
            .split(whereSeparator: { ", /".contains($0) }).compactMap { Double($0) }
        guard liczby.count >= 3, liczby.prefix(3).allSatisfy({ (0...255).contains($0) }) else { return nil }
        return NSColor(srgbRed: liczby[0] / 255, green: liczby[1] / 255, blue: liczby[2] / 255,
                       alpha: liczby.count > 3 ? min(1, max(0, liczby[3])) : 1)
    }

    private static func wygladaNaKod(_ t: String, program: String?) -> Bool {
        let wiersze = t.split(separator: "\n", omittingEmptySubsequences: true).prefix(60)
        guard !wiersze.isEmpty else { return false }
        let zakonczenia: Set<Character> = ["{", "}", ";", "(", ")", ">", "[", "]"]
        let poczatki = ["import ", "func ", "const ", "let ", "var ", "def ", "class ", "return ", "if (", "<div",
                        "#!/", "$ ", "npm ", "git ", "cd ", "ssh ", "curl ", "SELECT ", "export ", "//", "/*"]
        var punkty = 0
        for wiersz in wiersze {
            let w = wiersz.trimmingCharacters(in: .whitespaces)
            if let ostatni = w.last, zakonczenia.contains(ostatni) { punkty += 1 }
            if poczatki.contains(where: w.hasPrefix) { punkty += 2 }
        }
        let prog = program.map(edytory.contains) == true ? 1 : max(3, wiersze.count / 2)
        return punkty >= prog
    }

    // MARK: Tresci, ktorych lepiej nie trzymac

    /// Klucze dostepu, hasla do serwerow i numery kart. Menedzery hasel oznaczaja swoje
    /// wpisy same; klucz skopiowany ze strony albo z terminala nie ma zadnego oznaczenia.
    private static let wzorce: [NSRegularExpression] = [
        "\\bsk-[A-Za-z0-9_-]{20,}", "\\bgh[pousr]_[A-Za-z0-9]{30,}", "\\bgithub_pat_[A-Za-z0-9_]{40,}",
        "\\bAKIA[0-9A-Z]{16}\\b", "\\bxox[abprs]-[A-Za-z0-9-]{10,}", "\\bAIza[0-9A-Za-z_-]{35}",
        "\\b[sr]k_(live|test)_[A-Za-z0-9]{20,}", "\\beyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{5,}",
        "-----BEGIN [A-Z ]*PRIVATE KEY-----", "\\bnpm_[A-Za-z0-9]{36}", "\\bglpat-[A-Za-z0-9_-]{20,}",
        "(?i)\\b(password|passwd|haslo|hasło|secret|api[_-]?key|token)\\b\\s*[:=]\\s*['\"]?[^\\s'\"]{8,}"
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static func wrazliwa(_ tekst: String) -> Bool {
        let fragment = String(tekst.prefix(20_000))
        let zakres = NSRange(fragment.startIndex..., in: fragment)
        if wzorce.contains(where: { $0.firstMatch(in: fragment, range: zakres) != nil }) { return true }
        let t = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        let cyfry = t.filter(\.isNumber)
        return t.count <= 24 && (13...19).contains(cyfry.count)
            && t.allSatisfy { $0.isNumber || $0 == " " || $0 == "-" } && zgadzaSieLuhn(cyfry)
    }

    private static func zgadzaSieLuhn(_ cyfry: String) -> Bool {
        var suma = 0
        for (i, znak) in cyfry.reversed().enumerated() {
            guard var n = znak.wholeNumberValue else { return false }
            if i % 2 == 1 { n *= 2; if n > 9 { n -= 9 } }
            suma += n
        }
        return suma % 10 == 0
    }

    // MARK: Obrazy

    /// Pomniejszony obraz do listy. Zrzut ekranu ma kilka megabajtow, wiersz listy
    /// potrzebuje kilkudziesieciu kilobajtow.
    static func miniatura(_ dane: Data, najwyzej bok: Int = 560) -> Data? {
        guard let zrodlo = CGImageSourceCreateWithData(dane as CFData, nil),
              let maly = CGImageSourceCreateThumbnailAtIndex(zrodlo, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: bok
              ] as CFDictionary) else { return nil }
        let przezroczysty = ![.none, .noneSkipFirst, .noneSkipLast].contains(maly.alphaInfo)
        let wynik = NSMutableData()
        guard let cel = CGImageDestinationCreateWithData(
            wynik, (przezroczysty ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(cel, maly, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(cel) ? wynik as Data : nil
    }

    static func rozmiar(_ dane: Data) -> (Int, Int)? {
        guard let zrodlo = CGImageSourceCreateWithData(dane as CFData, nil),
              let cechy = CGImageSourceCopyPropertiesAtIndex(zrodlo, 0, nil) as? [CFString: Any],
              let w = cechy[kCGImagePropertyPixelWidth] as? Int,
              let h = cechy[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    static func png(zTiff dane: Data) -> Data? {
        guard let zrodlo = CGImageSourceCreateWithData(dane as CFData, nil),
              let obraz = CGImageSourceCreateImageAtIndex(zrodlo, 0, nil) else { return nil }
        let wynik = NSMutableData()
        guard let cel = CGImageDestinationCreateWithData(wynik, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(cel, obraz, nil)
        return CGImageDestinationFinalize(cel) ? wynik as Data : nil
    }

    /// Tekst widoczny na obrazie, odczytany na tym komputerze. Dzieki niemu zrzut ekranu
    /// da sie znalezc po slowie, ktore na nim widac, i wkleic jako tekst.
    ///
    /// Szybki trwa cwierc sekundy, gubi polskie znaki, ale do szukania wystarcza. Dokladny
    /// idzie przez `DokladnyOdczyt`, bo potrafi zatrzymac proces na kilka minut.
    static func tekst(zObrazu dane: Data, dokladnie: Bool) -> String? {
        let prosba = VNRecognizeTextRequest()
        prosba.recognitionLevel = dokladnie ? .accurate : .fast
        prosba.usesLanguageCorrection = dokladnie
        if dokladnie {
            prosba.automaticallyDetectsLanguage = true
            prosba.recognitionLanguages = ["pl-PL", "en-US", "uk-UA", "ru-RU"]
        }
        guard (try? VNImageRequestHandler(data: dane).perform([prosba])) != nil else { return nil }
        let wiersze = (prosba.results ?? []).compactMap { $0.topCandidates(1).first }
            .filter { dokladnie || $0.confidence >= 0.3 }.map(\.string)
        return wiersze.isEmpty ? nil : wiersze.joined(separator: "\n")
    }
}

/// Dokladny odczyt w osobnym procesie, ktory mozna przerwac.
///
/// Zmierzone 25.12.2026 na macOS 27.0.1: przy pierwszym uzyciu system przygotowuje model, trwa
/// to ponad 4 minuty, konczy sie bledem 13, a w tym czasie stoi takze szybki odczyt w tym samym
/// procesie. Dlatego: osobny proces, limit czasu, a po niepowodzeniu przerwa zamiast proby
/// przy kazdym skopiowanym obrazie.
enum DokladnyOdczyt {
    static let argument = "--czytaj-obraz"
    private static let klucz = "dokladnyOdczyt"

    /// Drugie zycie tego samego programu: obraz na wejsciu, tekst na wyjsciu, koniec.
    static func pomocnik() -> Never {
        let dane = FileHandle.standardInput.readDataToEndOfFile()
        guard let tekst = RozpoznanieTresci.tekst(zObrazu: dane, dokladnie: true) else { exit(1) }
        FileHandle.standardOutput.write(Data(tekst.utf8))
        exit(0)
    }

    static func tekst(zObrazu dane: Data) -> String? {
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let zapisane = UserDefaults.standard.dictionary(forKey: klucz) ?? [:]
        let stan = zapisane["system"] as? String == system ? zapisane : [:]
        let dziala = stan["dziala"] as? Bool ?? false
        if let kiedy = stan["nieudane"] as? Date, Date().timeIntervalSince(kiedy) < 3 * 86_400 { return nil }
        guard let program = Bundle.main.executableURL else { return nil }

        let proces = Process(), wejscie = Pipe(), wyjscie = Pipe(), koniec = DispatchSemaphore(value: 0)
        proces.executableURL = program
        proces.arguments = [argument]
        proces.qualityOfService = .utility
        proces.standardInput = wejscie
        proces.standardOutput = wyjscie
        proces.standardError = FileHandle.nullDevice
        proces.terminationHandler = { _ in koniec.signal() }
        // Pomocnik moze zniknac w trakcie pisania. Bez tego system zabilby caly program.
        _ = fcntl(wejscie.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? proces.run()) != nil else { return nil }
        DispatchQueue.global(qos: .utility).async {
            try? wejscie.fileHandleForWriting.write(contentsOf: dane)
            try? wejscie.fileHandleForWriting.close()
        }
        let zdazyl = koniec.wait(timeout: .now() + (dziala ? 20 : 180)) == .success
        if !zdazyl { proces.terminate() }
        let udane = zdazyl && proces.terminationStatus == 0
        UserDefaults.standard.set(udane ? ["system": system, "dziala": true] : ["system": system, "nieudane": Date()],
                                  forKey: klucz)
        guard udane else { return nil }
        return String(data: wyjscie.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
