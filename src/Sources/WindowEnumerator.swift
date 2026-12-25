import AppKit
import ApplicationServices

// MARK: - Element listy przelacznika

enum SwitcherTarget {
    case window(AXUIElement)
    case browserTab(BrowserTab)
    /// Okno widoczne w spisie systemowym, ale nieoddane przez Accessibility - zdarza sie
    /// dla okien na innym pulpicie, zanim system je tam "obudzi".
    case processWindow(CGWindowID)
}

struct SwitcherItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: NSImage?
    let pid: pid_t
    let windowID: CGWindowID
    let isMinimized: Bool
    /// Gdzie okno stoi wzgledem biurka, na ktore patrzy uzytkownik.
    let place: WindowPlace
    let target: SwitcherTarget
    var thumbnail: NSImage?
    /// Identyfikator programu — po nim rozpoznajemy, do czego wracasz najczęściej.
    /// Domyślnie pusty, żeby dodanie pola nie wymagało zmiany wszystkich miejsc,
    /// które tworzą element listy.
    var bundleID: String = ""
}

// MARK: - Spis okien systemowych

/// Laczy trzy zrodla prawdy o oknach:
///   1. `CGWindowList` z opcja `.optionAll` - widzi okna ze WSZYSTKICH biurek i zna ich
///      kolejnosc od wierzchu, ale nie pozwala ich podniesc,
///   2. Accessibility (`SpisAX`) - pozwala podniesc konkretne okno i zna stan
///      zminimalizowania,
///   3. SkyLight (`Spaces`) - mowi, na ktorym biurku stoi okno spoza ekranu.
///
/// Spis powstaje NATYCHMIAST: pierwsze i trzecie zrodlo odpowiada w milisekundy, a drugie
/// czytamy z pamieci zebranej w tle. Do 1.56 pytal tu programy na biezaco i czekal na
/// najwolniejszy - zwykle 111 ms, a co dziesiaty raz ponad 230 ms przy kazdym ⌘⇥.
final class WindowEnumerator {
    private let ownProcessID = getpid()
    private var iconCache: [String: NSImage] = [:]

    struct WindowRecord {
        let windowID: CGWindowID
        let rank: Double
        let title: String
        let place: WindowPlace
        let onScreen: Bool
        /// System nie przypisuje oknu zadnego biurka: jest zminimalizowane albo schowane
        /// przez sam program (zamkniete okna ustawien, okna techniczne przegladarek).
        let bezBiurka: Bool
        let rozmiar: CGSize
    }

    /// Ikony aplikacji sa przeskalowane raz i trzymane w cache - inaczej kazde
    /// otwarcie przelacznika kazaloby systemowi renderowac je od nowa.
    private func cachedIcon(for app: NSRunningApplication) -> NSImage? {
        let key = app.bundleIdentifier ?? "pid:\(app.processIdentifier)"
        if let cached = iconCache[key] { return cached }
        guard let source = app.icon, let scaled = source.copy() as? NSImage else { return nil }
        scaled.size = NSSize(width: 64, height: 64)
        iconCache[key] = scaled
        return scaled
    }

    /// Okno, ktore znamy z historii uzycia, zawsze wyprzedza okno widziane pierwszy raz -
    /// stad dwa rozlaczne zakresy wartosci.
    private func rank(usage: UInt64?, fallback: Double) -> Double {
        guard let usage else { return 1_000_000.0 + fallback }
        return -Double(usage)
    }

    /// Tytul, ktory czlowiek moze przeczytac - albo nic.
    ///
    /// Niektore programy (edytory z wbudowana przegladarka) podaja jako tytul okna
    /// wewnetrzny adres: `blob:file:///30903694-ab85-4034-...`. Na liscie wygladalo
    /// to jak cztery identyczne karty z ciagiem znakow zamiast nazwy - gorzej niz
    /// sama nazwa programu, bo nie da sie ich od siebie odroznic.
    private func czytelnyTytul(_ tytul: String) -> String {
        let przyciety = tytul.trimmingCharacters(in: .whitespacesAndNewlines)
        for przedrostek in ["blob:", "data:", "about:blank", "chrome-extension://", "devtools://"] {
            if przyciety.hasPrefix(przedrostek) { return "" }
        }
        return przyciety
    }

    /// `tylko` zaweza spis do okien jednego programu (⌘`).
    func snapshot(browsers: BrowserTabIndex, usage: WindowUsageTracker, tylko: pid_t? = nil) -> [SwitcherItem] {
        let spaces = Spaces.map()
        let records = systemWindows(spaces: spaces, mode: Settings.spacesMode)
        let mode = Settings.browserMode
        // Gdy zgoda na nagrywanie ekranu jest nadana, spis systemowy podaje tytuly okien.
        // Pusty tytul znaczy wtedy naprawde "okno bez tytulu", czyli zwykle okno pomocnicze,
        // ktorego nie ma sensu pokazywac.
        let titlesAvailable = Permissions.screenRecordingGranted
        var ranked: [(rank: Double, item: SwitcherItem)] = []
        var appCounter = 0

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular else { continue }
            let pid = app.processIdentifier
            guard pid != ownProcessID, tylko == nil || tylko == pid else { continue }

            appCounter += 1
            let appName = app.localizedName ?? "Aplikacja"
            let icon = cachedIcon(for: app)
            let bundleID = app.bundleIdentifier ?? ""
            let appRecords = records[pid] ?? []
            let fallbackRank = 50_000.0 + Double(appCounter) * 10.0

            // Tryb "okna i karty" zamienia przegladarke na liste kart. Przy ⌘` chodzi
            // o okna, wiec tam zostaja okna.
            if tylko == nil, mode.usesTabs, BrowserSupport.isSupported(bundleID) {
                let tabs = browsers.tabsForDisplay(bundleID: bundleID)
                if !tabs.isEmpty {
                    let appRank = rank(usage: usage.appOrder(for: pid),
                                       fallback: appRecords.map(\.rank).min() ?? fallbackRank)
                    for tab in tabs {
                        let host = BrowserSupport.host(of: tab.url)
                        let title = tab.title.isEmpty ? (host.isEmpty ? appName : host) : tab.title
                        let item = SwitcherItem(
                            id: "tab:\(tab.key)", title: title,
                            subtitle: host.isEmpty ? appName : "\(appName) · \(host)",
                            icon: icon, pid: pid, windowID: 0, isMinimized: false,
                            place: .here, target: .browserTab(tab), thumbnail: nil, bundleID: bundleID
                        )
                        let tabRank = appRank + Double(tab.windowIndex) * 0.01 + Double(tab.tabIndex) * 0.0001
                        ranked.append((tabRank, item))
                    }
                    continue
                }
            }

            let znane = SpisAX.shared.okna[pid] ?? [:]
            var used = Set<CGWindowID>()
            // Te same okna potrafia przyjsc dwiema droga: ze spisu systemowego
            // i z Accessibility. Tytul jest jedynym wspolnym mianownikiem, gdy
            // identyfikatory sie nie zgadzaja - bez tego lista ma podwojne pozycje.
            var seenTitles = Set<String>()
            for record in appRecords {
                used.insert(record.windowID)
                let znaneOkno = znane[record.windowID]
                if let znaneOkno, znaneOkno.pomocnicze { continue }
                let minimized = !record.onScreen && (znaneOkno?.zminimalizowane ?? false)
                // Okno bez biurka, ktore nie jest zminimalizowane, zostalo zamkniete albo
                // schowane przez sam program. Wybranie go nie mialoby czego pokazac.
                if record.bezBiurka, !minimized, !app.isHidden { continue }
                // Tytul ze spisu systemowego jest zawsze swiezy, ten z pamieci bywa sprzed chwili.
                let rawTitle = czytelnyTytul(record.title.isEmpty ? (znaneOkno?.tytul ?? "") : record.title)
                if rawTitle.isEmpty, znaneOkno == nil, titlesAvailable { continue }
                if !rawTitle.isEmpty { seenTitles.insert(rawTitle) }
                // Okno zminimalizowane albo programu schowanego przez ⌘H nie stoi na zadnym
                // biurku - pokaze sie na tym, na ktorym czlowiek wlasnie jest.
                let place: WindowPlace = record.bezBiurka || (minimized && !spaces.isAvailable) ? .here : record.place
                ranked.append((
                    rank(usage: usage.order(for: record.windowID), fallback: record.rank),
                    SwitcherItem(
                        id: "win:\(record.windowID)",
                        title: rawTitle.isEmpty ? appName : rawTitle,
                        subtitle: appName, icon: icon, pid: pid,
                        windowID: record.windowID, isMinimized: minimized, place: place,
                        target: znaneOkno.map { .window($0.uchwyt) } ?? .processWindow(record.windowID),
                        thumbnail: nil, bundleID: bundleID
                    )
                ))
            }

            // Okna znane tylko Accessibility. Spis systemowy z opcja `.optionAll` widzi
            // praktycznie wszystko, wiec te pozycje dokladamy ostroznie: tylko gdy maja
            // wlasny tytul, ktorego jeszcze nie ma na liscie, albo gdy spis systemowy
            // nie zwrocil dla tej aplikacji zupelnie nic. W trybie „tylko to biurko" nie
            // dokladamy nic: brak w spisie znaczy tam, ze okno stoi gdzie indziej.
            guard Settings.spacesMode != .currentDesktop || !spaces.isAvailable else { continue }
            for (identifier, okno) in znane where !used.contains(identifier) && !okno.pomocnicze {
                guard appRecords.isEmpty || (!okno.tytul.isEmpty && !seenTitles.contains(okno.tytul)) else { continue }
                if !okno.tytul.isEmpty { seenTitles.insert(okno.tytul) }
                ranked.append((
                    rank(usage: usage.order(for: identifier),
                         fallback: fallbackRank + Double(identifier % 1000) * 0.001),
                    SwitcherItem(
                        id: "win:\(identifier)",
                        title: okno.tytul.isEmpty ? appName : okno.tytul,
                        subtitle: appName, icon: icon, pid: pid,
                        windowID: identifier, isMinimized: okno.zminimalizowane,
                        place: spaces.place(of: spaces.isAvailable ? Spaces.space(of: identifier) : nil, onScreen: false),
                        target: .window(okno.uchwyt), thumbnail: nil, bundleID: bundleID
                    )
                ))
            }

            var looseCounter = 0
            for okno in SpisAX.shared.bezNumeru[pid] ?? [] where !okno.pomocnicze {
                guard appRecords.isEmpty || (!okno.tytul.isEmpty && !seenTitles.contains(okno.tytul)) else { continue }
                if !okno.tytul.isEmpty { seenTitles.insert(okno.tytul) }
                looseCounter += 1
                ranked.append((
                    fallbackRank + Double(looseCounter),
                    SwitcherItem(
                        id: "ax:\(pid):\(looseCounter)",
                        title: okno.tytul.isEmpty ? appName : okno.tytul,
                        subtitle: appName, icon: icon, pid: pid,
                        windowID: 0, isMinimized: okno.zminimalizowane,
                        // Okno bez numeru nie ma jak zdradzic biurka. Zakladamy biezace -
                        // to jedyne uczciwe zalozenie przy braku danych.
                        place: .here, target: .window(okno.uchwyt), thumbnail: nil, bundleID: bundleID
                    )
                ))
            }
        }

        ranked.sort { $0.rank < $1.rank }
        return ranked.map { $0.item }
    }

    /// `.optionAll` obejmuje okna ze wszystkich biurek; `.optionOnScreenOnly` mowi,
    /// ktore z nich sa na tym, na ktorym uzytkownik jest teraz. Dla pozostalych pytamy
    /// SkyLight o konkretne biurko - tylko dla nich, zeby nie placic za okna widoczne.
    func systemWindows(spaces: SpaceMap, mode: SpacesMode) -> [pid_t: [WindowRecord]] {
        var onScreen = Set<CGWindowID>()
        if let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for entry in visible {
                if let number = entry[kCGWindowNumber as String] as? CGWindowID { onScreen.insert(number) }
            }
        }

        var result: [pid_t: [WindowRecord]] = [:]
        guard let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return result
        }
        var position = 0.0
        for entry in all {
            guard Wierzch.zwykleOkno(entry),
                  let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  let owner = entry[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let visible = onScreen.contains(number)
            let biurko = visible || !spaces.isAvailable ? nil : Spaces.space(of: number)
            let place: WindowPlace = visible ? .here : spaces.place(of: biurko, onScreen: false)
            // Tryb "tylko biezace biurko" odfiltrowuje tu, u zrodla - tylko gdy naprawde
            // wiemy, gdzie okno stoi; bez tej wiedzy lepiej pokazac za duzo niz zgubic.
            if mode == .currentDesktop, biurko != nil, !place.isHere { continue }
            position += 1
            result[owner, default: []].append(
                WindowRecord(windowID: number, rank: position,
                             title: entry[kCGWindowName as String] as? String ?? "",
                             place: place, onScreen: visible,
                             bezBiurka: !visible && spaces.isAvailable && biurko == nil,
                             rozmiar: (entry[kCGWindowBounds as String] as? NSDictionary)
                                .flatMap { CGRect(dictionaryRepresentation: $0)?.size } ?? .zero)
            )
        }
        return result
    }
}

// MARK: - Przelaczanie fokusu

enum WindowActivator {
    static func activate(_ item: SwitcherItem, browsers: BrowserTabIndex) {
        switch item.target {
        case .browserTab(let tab):
            Wierzch.porzuc()
            browsers.focus(tab)
        case .window(let window):
            Wierzch.przelacz(okno: item.windowID, pid: item.pid, uchwyt: window, zminimalizowane: item.isMinimized)
        case .processWindow(let identifier):
            Wierzch.przelacz(okno: identifier, pid: item.pid, uchwyt: nil, zminimalizowane: item.isMinimized)
        }
    }

    /// Wystawienie PROGRAMU na wierzch, droga opisana przez Apple.
    static func activateApp(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if app.isHidden { app.unhide() }
        if #available(macOS 14.0, *) {
            // Wspolpracujaca aktywacja: najpierw USTEPUJEMY („explicitly allows another
            // app to make itself active"), dopiero potem prosimy tamten program, zeby
            // sie wystawil. Bez ustapienia system ma prawo prosbe odrzucic.
            NSApp.yieldActivation(to: app)
            _ = app.activate()
        } else {
            _ = app.activate(options: [.activateIgnoringOtherApps])
        }
    }
}

// MARK: - Miniatury okien

enum WindowThumbnails {
    /// Zrzut okna po jego `CGWindowID`. Wymaga zgody "Nagrywanie ekranu";
    /// bez niej system zwraca pusty obraz i uzywamy ikony aplikacji.
    ///
    /// Obraz jest NAPRAWDE zmniejszany do `maxWidth`. Do 1.56 zmieniala sie tylko
    /// liczba w opisie, a kazda karta trzymala caly zrzut okna - przy dwudziestu
    /// oknach ponad sto megabajtow, ktore SwiftUI skalowal przy kazdym rysowaniu.
    static func capture(windowID: CGWindowID, maxWidth: CGFloat) -> NSImage? {
        guard windowID != 0, let create = cgWindowListCreateImageFunction,
              let obraz = create(.null, [.optionIncludingWindow], windowID,
                                 [.boundsIgnoreFraming, .nominalResolution])?.takeRetainedValue(),
              obraz.width > 8, obraz.height > 8 else { return nil }
        let skala = min(1.0, maxWidth / CGFloat(obraz.width))
        let szerokosc = Int(CGFloat(obraz.width) * skala), wysokosc = Int(CGFloat(obraz.height) * skala)
        guard skala < 1, let plotno = CGContext(
            data: nil, width: szerokosc, height: wysokosc, bitsPerComponent: 8, bytesPerRow: 0,
            space: obraz.colorSpace?.model == .rgb ? obraz.colorSpace! : CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return NSImage(cgImage: obraz, size: NSSize(width: obraz.width, height: obraz.height))
        }
        plotno.interpolationQuality = .high
        plotno.draw(obraz, in: CGRect(x: 0, y: 0, width: szerokosc, height: wysokosc))
        return plotno.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: szerokosc, height: wysokosc)) }
    }
}

/// Ostatnie miniatury zostaja w pamieci, wiec lista otwiera sie od razu z obrazami,
/// a swieze zrzuty podmieniaja je chwile pozniej. Pol dotyka wylacznie glowny watek.
final class Miniatury {
    static let shared = Miniatury()

    /// Karta ma 168 pt, czyli 336 px na ekranie Retina - wiecej nie da sie zobaczyc.
    static let szerokosc: CGFloat = 400
    private var pamiec: [CGWindowID: (obraz: NSImage, czas: CFAbsoluteTime)] = [:]
    private let robotnicy: OperationQueue = {
        let kolejka = OperationQueue()
        kolejka.name = "pl.klyo.switcher.miniatury"
        kolejka.qualityOfService = .userInitiated
        kolejka.maxConcurrentOperationCount = 4
        return kolejka
    }()

    func obraz(_ okno: CGWindowID) -> NSImage? { pamiec[okno]?.obraz }

    /// Zrzuty w kolejnosci listy. Gotowe przychodza paczkami co klatke, zeby lista nie
    /// przerysowywala sie osobno dla kazdego okna.
    func zrob(_ okna: [CGWindowID], token: CancelToken, gotowe: @escaping ([CGWindowID: NSImage]) -> Void) {
        var paczka: [CGWindowID: NSImage] = [:]
        for okno in okna {
            robotnicy.addOperation {
                guard !token.isCancelled,
                      let obraz = WindowThumbnails.capture(windowID: okno, maxWidth: Miniatury.szerokosc) else { return }
                DispatchQueue.main.async {
                    self.pamiec[okno] = (obraz, CFAbsoluteTimeGetCurrent())
                    guard !token.isCancelled else { return }
                    if paczka.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) {
                            let oddane = paczka
                            paczka = [:]
                            if !token.isCancelled { gotowe(oddane) }
                        }
                    }
                    paczka[okno] = obraz
                }
            }
        }
    }

    /// Zostaja miniatury z ostatnich dziesieciu minut, najwyzej trzydziesci.
    func przytnij() {
        let granica = CFAbsoluteTimeGetCurrent() - 600
        let swieze = pamiec.filter { $0.value.czas > granica }.sorted { $0.value.czas > $1.value.czas }.prefix(30)
        pamiec = Dictionary(uniqueKeysWithValues: swieze.map { ($0.key, $0.value) })
    }
}
