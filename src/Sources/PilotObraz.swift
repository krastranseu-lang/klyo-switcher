import AppKit
import ScreenCaptureKit
import VideoToolbox

// Obraz okna dla telefonu: ScreenCaptureKit -> sprzetowy koder HEVC -> klatki.
//
// Ekran prawie zawsze stoi w miejscu, wiec liczy sie co innego niz w filmie: zeby po
// przewinieciu tekst od razu byl ostry i zeby wolne lacze nie robilo opoznienia.
// Dlatego klatka idzie dopiero, gdy telefon potwierdzil poprzednie, a po chwili bezruchu
// ta sama klatka idzie jeszcze raz i koder oddaje wszystko, co ma, na ostrosc.

final class KoderObrazu {
    let szerokosc: Int
    let wysokosc: Int
    private let sesja: VTCompressionSession

    init?(szerokosc: Int, wysokosc: Int) {
        var nowa: VTCompressionSession?
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(szerokosc), height: Int32(wysokosc),
                                         codecType: kCMVideoCodecType_HEVC, encoderSpecification: nil,
                                         imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &nowa) == noErr,
              let sesja = nowa else { return nil }
        (self.szerokosc, self.wysokosc, self.sesja) = (szerokosc, wysokosc, sesja)
        let ustawienia: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
            // Klatki kluczowe robimy sami: na poczatku i gdy telefon o nia poprosi.
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 100_000,
            kVTCompressionPropertyKey_ExpectedFrameRate: 30,
            kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTCompressionPropertyKey_TransferFunction: kCVImageBufferTransferFunction_ITU_R_709_2,
            kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        for (klucz, wartosc) in ustawienia { VTSessionSetProperty(sesja, key: klucz, value: wartosc as CFTypeRef) }
        ustaw(bity: 8_000_000)
        VTCompressionSessionPrepareToEncodeFrames(sesja)
    }

    deinit { VTCompressionSessionInvalidate(sesja) }

    func ustaw(bity: Int) {
        VTSessionSetProperty(sesja, key: kVTCompressionPropertyKey_AverageBitRate, value: bity as CFNumber)
        // Klatka po przewinieciu moze byc kilka razy wieksza od sredniej, byle nie zatkala lacza.
        VTSessionSetProperty(sesja, key: kVTCompressionPropertyKey_DataRateLimits,
                             value: [bity / 8 * 2, 1] as CFArray)
    }

    func zakoduj(_ obraz: CVPixelBuffer, kluczowa: Bool, gotowe: @escaping (_ parametry: [Data], _ dane: Data) -> Void) {
        let czas = CMClockGetTime(CMClockGetHostTimeClock())
        let opcje = kluczowa ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        VTCompressionSessionEncodeFrame(sesja, imageBuffer: obraz, presentationTimeStamp: czas, duration: .invalid,
                                        frameProperties: opcje, infoFlagsOut: nil) { stan, _, probka in
            guard stan == noErr, let probka, let blok = CMSampleBufferGetDataBuffer(probka) else { return gotowe([], Data()) }
            var dane = Data(count: CMBlockBufferGetDataLength(blok))
            let ile = dane.count
            guard ile > 0, dane.withUnsafeMutableBytes({
                CMBlockBufferCopyDataBytes(blok, atOffset: 0, dataLength: ile, destination: $0.baseAddress!)
            }) == noErr else { return gotowe([], Data()) }
            gotowe(KoderObrazu.parametry(probka), dane)
        }
    }

    /// Zestawy VPS, SPS i PPS, ale tylko z klatki kluczowej.
    private static func parametry(_ probka: CMSampleBuffer) -> [Data] {
        let dodatki = CMSampleBufferGetSampleAttachmentsArray(probka, createIfNecessary: false) as? [[CFString: Any]]
        if dodatki?.first?[kCMSampleAttachmentKey_NotSync] as? Bool == true { return [] }
        guard let opis = CMSampleBufferGetFormatDescription(probka) else { return [] }
        var ile = 0
        CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(opis, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                           parameterSetSizeOut: nil, parameterSetCountOut: &ile,
                                                           nalUnitHeaderLengthOut: nil)
        return (0..<ile).compactMap { numer in
            var adres: UnsafePointer<UInt8>?, dlugosc = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                opis, parameterSetIndex: numer, parameterSetPointerOut: &adres, parameterSetSizeOut: &dlugosc,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let adres else { return nil }
            return Data(bytes: adres, count: dlugosc)
        }
    }
}

// MARK: - Tempo

/// Pilnuje, zeby w drodze do telefonu nie bylo wiecej niz kilka klatek. Zalegajace klatki to
/// opoznienie, ktorego potem nie da sie odrobic.
struct TempoObrazu {
    private(set) var bity = 8_000_000
    private var wyslane: [UInt32: Double] = [:]
    private var ostatniaZmiana = 0.0
    private var najkrotsza = 1.0

    var wolno: Bool { wyslane.count < 3 }

    mutating func wyslano(_ numer: UInt32, teraz: Double) { wyslane[numer] = teraz }

    /// Zwraca `true`, gdy zmienila sie docelowa ilosc danych.
    mutating func potwierdzono(_ numer: UInt32, teraz: Double) -> Bool {
        guard let kiedy = wyslane[numer] else { return false }
        wyslane = wyslane.filter { $0.key > numer }
        let droga = teraz - kiedy
        najkrotsza = min(najkrotsza * 1.002, max(0.002, droga))
        guard teraz - ostatniaZmiana > 0.7 else { return false }
        let bylo = bity
        // Klatki czekaja w kolejce dluzej, niz wynosi sama droga: lacze jest pelne.
        if droga > najkrotsza + 0.18 { bity = max(700_000, bity * 6 / 10) }
        else if droga < najkrotsza + 0.05 { bity = min(20_000_000, bity * 12 / 10) }
        guard bity != bylo else { return false }
        ostatniaZmiana = teraz
        return true
    }

    /// Telefon milczy, choc polaczenie trwa. Po dluzszej chwili sprawdzamy go nowa klatka.
    mutating func odblokuj(teraz: Double) { wyslane = wyslane.filter { teraz - $0.value < 4 } }
}

// MARK: - Zrodlo

final class ObrazOkna: NSObject, SCStreamOutput, SCStreamDelegate {
    /// Zero to caly ekran.
    let okno: CGWindowID
    private let najwiecej: Int
    private let kolejka = DispatchQueue(label: "klyo.pilot.obraz", qos: .userInteractive)
    private var strumien: SCStream?
    private var koder: KoderObrazu?
    private var tempo = TempoObrazu()
    private var ostatni: CVPixelBuffer?
    private var zalegla = false
    private var chceKluczowa = true
    private var numer: UInt32 = 0
    private var ostatniaZmiana = 0.0
    private var poprawki = 0
    private var zegar: DispatchSourceTimer?
    private var punkty = CGSize.zero
    private var zatrzymany = false
    private var odSystemu = false

    var naKlatke: ((KlatkaPilota) -> Void)?
    var naRozmiar: ((Int, Int) -> Void)?
    var poKoncu: ((String) -> Void)?

    init(okno: CGWindowID, najwiecej: Int) {
        (self.okno, self.najwiecej) = (okno, min(max(najwiecej, 640), 3840))
    }

    func start() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] tresc, blad in
            self?.kolejka.async { self?.uruchom(tresc) }
        }
        kolejka.async { [self] in uruchomZegar() }
    }

    private func uruchomZegar() {
        let z = DispatchSource.makeTimerSource(queue: kolejka)
        z.schedule(deadline: .now() + 0.1, repeating: 0.1)
        z.setEventHandler { [weak self] in self?.tykniecie() }
        z.resume()
        zegar = z
        ostatniaZmiana = CFAbsoluteTimeGetCurrent()
    }

    /// Obraz podany z zewnatrz zamiast z ekranu: tak sprawdzamy koder i tempo bez zgody systemu.
    func startNaProbe() { kolejka.async { [self] in uruchomZegar() } }
    func naProbe(_ obraz: CVPixelBuffer) { kolejka.async { [self] in nowyObraz(obraz) } }

    func stop() {
        kolejka.async { [self] in
            guard !zatrzymany else { return }
            zatrzymany = true
            zegar?.cancel()
            strumien?.stopCapture { _ in }
            (strumien, koder, ostatni) = (nil, nil, nil)
            (naKlatke, naRozmiar, poKoncu) = (nil, nil, nil)
        }
    }

    private func zakoncz(_ powod: String) {
        guard !zatrzymany else { return }
        let powiedz = poKoncu
        stop()
        powiedz?(powod)
    }

    // MARK: Uruchomienie

    private func uruchom(_ tresc: SCShareableContent?) {
        guard !zatrzymany else { return }
        guard let tresc else { return zakoncz("Mac nie ma zgody na nagrywanie ekranu.") }
        let filtr: SCContentFilter
        if okno == 0 {
            guard let ekran = tresc.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? tresc.displays.first else {
                return zakoncz("Mac nie ma teraz włączonego ekranu.")
            }
            filtr = SCContentFilter(display: ekran, excludingWindows: [])
            punkty = CGSize(width: ekran.width, height: ekran.height)
        } else {
            guard let cel = tresc.windows.first(where: { $0.windowID == okno }) else {
                return zakoncz("To okno jest już zamknięte.")
            }
            filtr = SCContentFilter(desktopIndependentWindow: cel)
            punkty = cel.frame.size
        }
        let nowy = SCStream(filter: filtr, configuration: ustawienia(), delegate: self)
        do { try nowy.addStreamOutput(self, type: .screen, sampleHandlerQueue: kolejka) } catch {
            return zakoncz("Nie udało się uruchomić podglądu.")
        }
        strumien = nowy
        zglosRozmiar()
        nowy.startCapture { [weak self] blad in
            if blad != nil { self?.kolejka.async { self?.zakoncz("Mac nie ma zgody na nagrywanie ekranu.") } }
        }
    }

    /// Rozmiar w pikselach: tyle, ile ma okno na ekranie Retina, ale nie wiecej, niz telefon pokaze.
    private var piksele: (Int, Int) {
        let skala = min(2, CGFloat(najwiecej) / max(punkty.width, punkty.height, 1))
        return (max(64, Int(punkty.width * skala) / 2 * 2), max(64, Int(punkty.height * skala) / 2 * 2))
    }

    private func ustawienia() -> SCStreamConfiguration {
        let u = SCStreamConfiguration()
        (u.width, u.height) = piksele
        u.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        u.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        u.colorSpaceName = CGColorSpace.sRGB
        u.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        u.queueDepth = 5
        u.showsCursor = true
        u.scalesToFit = true
        if #available(macOS 14.0, *) {
            u.captureResolution = .best
            u.ignoreShadowsSingleWindow = true
        }
        if #available(macOS 14.2, *) { u.includeChildWindows = true }
        return u
    }

    private func zglosRozmiar() {
        let (s, w) = piksele
        chceKluczowa = true
        naRozmiar?(s, w)
    }

    // MARK: Klatki

    func stream(_ stream: SCStream, didOutputSampleBuffer probka: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !zatrzymany,
              let opis = (CMSampleBufferGetSampleAttachmentsArray(probka, createIfNecessary: false)
                          as? [[SCStreamFrameInfo: Any]])?.first,
              let stan = opis[.status] as? Int, stan == SCFrameStatus.complete.rawValue,
              let obraz = CMSampleBufferGetImageBuffer(probka) else { return }
        odSystemu = true
        nowyObraz(obraz)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        kolejka.async { [weak self] in
            guard let self, self.strumien === stream else { return }
            let zamkniete = self.okno != 0 && ObrazOkna.ramka(self.okno) == nil
            self.zakoncz(zamkniete ? "To okno jest już zamknięte." : "Mac przerwał podgląd. Wybierz okno jeszcze raz.")
        }
    }

    /// Wejscie wspolne dla systemu, zrzutow zapasowych i proby bez zgody na nagrywanie.
    func nowyObraz(_ obraz: CVPixelBuffer) {
        ostatni = obraz
        ostatniaZmiana = CFAbsoluteTimeGetCurrent()
        poprawki = 0
        if tempo.wolno { zakoduj() } else { zalegla = true }
    }

    private func zakoduj() {
        guard let obraz = ostatni, !zatrzymany else { return }
        let (s, w) = (CVPixelBufferGetWidth(obraz), CVPixelBufferGetHeight(obraz))
        if koder?.szerokosc != s || koder?.wysokosc != w {
            koder = KoderObrazu(szerokosc: s, wysokosc: w)
            koder?.ustaw(bity: tempo.bity)
            chceKluczowa = true
        }
        guard let koder else { return zakoncz("Koder obrazu na Macu nie odpowiada.") }
        zalegla = false
        numer &+= 1
        let ten = numer
        tempo.wyslano(ten, teraz: CFAbsoluteTimeGetCurrent())
        let kluczowa = chceKluczowa
        chceKluczowa = false
        koder.zakoduj(obraz, kluczowa: kluczowa) { [weak self] parametry, dane in
            self?.kolejka.async {
                guard let self, !self.zatrzymany else { return }
                guard !dane.isEmpty else { self.chceKluczowa = true; _ = self.tempo.potwierdzono(ten, teraz: CFAbsoluteTimeGetCurrent()); return }
                self.naKlatke?(KlatkaPilota(numer: ten, okno: self.okno, szerokosc: UInt16(s), wysokosc: UInt16(w),
                                            parametry: parametry, dane: dane))
            }
        }
    }

    func potwierdzono(_ numer: UInt32) {
        kolejka.async { [self] in
            if tempo.potwierdzono(numer, teraz: CFAbsoluteTimeGetCurrent()) { koder?.ustaw(bity: tempo.bity) }
            if zalegla, tempo.wolno { zakoduj() }
        }
    }

    func poprosOKluczowa() { kolejka.async { [self] in chceKluczowa = true; if ostatni != nil { zakoduj() } } }

    // MARK: Co 0,1 s

    private var takt = 0

    private func tykniecie() {
        let teraz = CFAbsoluteTimeGetCurrent(), cisza = teraz - ostatniaZmiana
        tempo.odblokuj(teraz: teraz)
        if zalegla, tempo.wolno { zakoduj() }
        // Obraz stanal: dwie dodatkowe klatki tego samego i tekst jest ostry jak na Macu.
        if !zalegla, ostatni != nil, tempo.wolno, (poprawki == 0 && cisza > 0.2) || (poprawki == 1 && cisza > 0.7) {
            poprawki += 1
            zakoduj()
        }
        takt += 1
        guard okno != 0, takt % 4 == 0 else { return }
        guard let ramka = ObrazOkna.ramka(okno) else { return zakoncz("To okno jest już zamknięte.") }
        if ramka.size != punkty, let strumien {
            punkty = ramka.size
            strumien.updateConfiguration(ustawienia()) { _ in }
            zglosRozmiar()
        }
        // Okno z innego biurka albo zwiniete: system nie nadaje klatek, ale zrzut nadal dziala.
        if !odSystemu, cisza > 1, let zrzut = ObrazOkna.zrzut(okno, piksele) { nowyObraz(zrzut) }
    }

    static func ramka(_ okno: CGWindowID) -> CGRect? {
        guard let opis = (CGWindowListCopyWindowInfo([.optionIncludingWindow], okno) as? [[String: Any]])?.first,
              let ramka = opis[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: ramka)
    }

    private static func zrzut(_ okno: CGWindowID, _ rozmiar: (Int, Int)) -> CVPixelBuffer? {
        guard let obraz = WindowThumbnails.capture(windowID: okno, maxWidth: CGFloat(rozmiar.0))?
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return bufor(rozmiar) { $0.draw(obraz, in: CGRect(x: 0, y: 0, width: rozmiar.0, height: rozmiar.1)) }
    }

    static func bufor(_ rozmiar: (Int, Int), _ rysuj: (CGContext) -> Void) -> CVPixelBuffer? {
        var nowy: CVPixelBuffer?
        let cechy = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(nil, rozmiar.0, rozmiar.1, kCVPixelFormatType_32BGRA, cechy, &nowy) == kCVReturnSuccess,
              let bufor = nowy else { return nil }
        CVPixelBufferLockBaseAddress(bufor, [])
        defer { CVPixelBufferUnlockBaseAddress(bufor, []) }
        guard let plotno = CGContext(data: CVPixelBufferGetBaseAddress(bufor), width: rozmiar.0, height: rozmiar.1,
                                     bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(bufor),
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        rysuj(plotno)
        return bufor
    }
}
