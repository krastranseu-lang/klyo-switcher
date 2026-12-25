import AppKit

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let switcher = SwitcherController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !terminateIfDuplicate() else { return }
        // Kolejnosc jest istotna: najpierw sprowadzamy sie na jedyna dozwolona
        // sciezke, dopiero potem cokolwiek robimy. Program uruchomiony jako
        // „Klyo Switcher 5.app" nie ma prawa dzialac - zgody systemowe naleza
        // do innej kopii i nic tego nie zmieni poza przeniesieniem sie tam.
        guard !znormalizujSciezke() else { return }
        guard !przeniesSieDoProgramow() else { return }

        buildStatusItem()
        switcher.start()
        HistoriaSchowka.shared.start()
        PilotMac.shared.start()
        wireExtraShortcuts()
        nasluchujProsbyOPrzeniesienie()
        Updater.shared.startAutomaticChecks()

        if !Settings.didBootstrapLoginItem {
            Settings.didBootstrapLoginItem = true
            if Settings.launchAtLogin {
                LoginItem.setEnabled(true)
            }
        }

        sprzatnijStareKopie()

        // Wrocilismy po wlasnym restarcie z okna zgod - pokazujemy je od razu,
        // zeby czlowiek zobaczyl, czy zgoda zaczela dzialac. Inaczej program
        // wraca w milczeniu i trzeba szukac okna w menu.
        if Permissions.wrocDoOknaZgod {
            Permissions.wrocDoOknaZgod = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                OknoUprawnienController.shared.pokaz()
            }
        }

        if Permissions.accessibilityGranted {
            // Zapamietujemy, ze zgoda dziala. Gdy kiedys przestanie, bedziemy
            // wiedziec, ze to zerwane powiazanie, a nie brak zgody.
            Permissions.zgodaKiedysDzialala = true
        } else {
            let martwa = Permissions.zgodaMartwa
            if !martwa { Permissions.requestAccessibility() }
            // Okno pokazuje stan KAZDEJ zgody i mowi, co dokladnie kliknac -
            // zamiast alertu, ktory tylko odsyla do Ustawien.
            OknoUprawnienController.shared.pokaz(zgodaMartwa: martwa)
        }
    }

    /// Przeniesienie na żądanie — gdy człowiek zgodzi się na nie w oknie
    /// aktualizacji. Aktualizacja i przeniesienie to ta sama sprawa: bez
    /// właściwego miejsca na dysku aktualizacja nie ma dokąd zapisać.
    private func nasluchujProsbyOPrzeniesienie() {
        NotificationCenter.default.addObserver(
            forName: .klyoPrzeniesDoProgramow, object: nil, queue: .main
        ) { [weak self] _ in
            _ = self?.przeniesNaKanonicznaSciezke(pytaj: false)
        }
    }

    /// Pytanie o przeniesienie do katalogu Aplikacje.
    ///
    /// macOS uruchamia program pobrany z internetu z losowego katalogu tymczasowego
    /// („AppTranslocation"), dopoki czlowiek nie przeniesie go do Programow. Sciezka
    /// jest wtedy INNA przy kazdym uruchomieniu, wiec zgody systemowe nie maja sie
    /// czego uchwycic: przelacznik Nagrywania ekranu wraca do wylaczonego, a czlowiek
    /// jest przekonany, ze program jest zepsuty. Nie da sie tego obejsc od srodka -
    /// mozna tylko stanac we wlasciwym miejscu.
    private func zapytajOPrzeniesienie(wTranslokacji: Bool, zObrazu: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Przenieść \(AppInfo.name) do katalogu Aplikacje?"
        alert.informativeText = zObrazu
            ? """
              Uruchomiłeś program prosto z pobranego obrazu. Obraz zniknie po odłączeniu, a razem z nim program, dlatego zanim zaczniemy, przeniosę go do katalogu Aplikacje.

              Zajmie to sekundę: program uruchomi się ponownie z właściwego miejsca, a Ty nie musisz nic przeciągać. Zgody systemowe będą się wtedy trzymać na stałe.
              """
            : wTranslokacji
            ? """
              macOS uruchomił ten program z katalogu tymczasowego, bo został pobrany z internetu i nie stoi jeszcze w Aplikacjach. Ten katalog ma inną nazwę przy każdym uruchomieniu, więc zgody systemowe (w tym Nagrywanie ekranu) nie mają się czego trzymać i wracają do wyłączonych.

              Po przeniesieniu program uruchomi się ponownie z właściwego miejsca i zgody zaczną działać na stałe.
              """
            : """
              Ten program działa jako dodatkowa kopia. macOS przypisuje zgody konkretnej kopii, więc zgoda włączona dla jednej nie działa dla drugiej. Stąd „wszystko włączone, a nic nie działa".

              Po przeniesieniu zostanie jedna kopia we właściwym miejscu i jeden komplet zgód.
              """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Przenieś i uruchom ponownie")
        alert.addButton(withTitle: "Nie teraz")
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Program ma DOKLADNIE JEDNO miejsce, w ktorym wolno mu istniec:
    /// `/Applications/Klyo Switcher.app` (albo ten sam katalog w folderze domowym,
    /// gdy konto nie ma prawa zapisu do systemowego).
    ///
    /// Dlaczego to jest twarda zasada, a nie porzadki: macOS przypisuje zgody
    /// (Dostepnosc, Nagrywanie ekranu) KONKRETNEJ kopii programu - jej sciezce
    /// i podpisowi. Kazda dodatkowa kopia to dla systemu osobny program z wlasnym
    /// wpisem. Uzytkownik wlacza wtedy zgode jednej kopii, a uruchamia sie druga
    /// i nic nie dziala, mimo ptaszka w Ustawieniach. Tak powstaje „Klyo Switcher 5":
    /// piata kopia, piaty wpis, jedna wlaczona zgoda i zero dzialania.
    ///
    /// Kopie z numerem biora sie z rozpakowania paczki tam, gdzie program juz lezy -
    /// system nie nadpisuje, tylko dokleja numer. Dlatego nie wystarczy sprzatac
    /// cudzych kopii: gdy to MY jestesmy ta z numerem, musimy przeniesc sie na
    /// wlasciwe miejsce i uruchomic stamtad.
    ///
    /// Zwraca `true`, gdy uruchomiono wlasciwa kopie i ta ma zakonczyc prace.
    private func znormalizujSciezke() -> Bool {
        let menedzer = FileManager.default
        let moja = Bundle.main.bundlePath
        let nazwaPliku = (moja as NSString).lastPathComponent
        let bezRozszerzenia = (nazwaPliku as NSString).deletingPathExtension
        let dom = NSHomeDirectory()

        // Czy jestesmy kopia z numerem? („Klyo Switcher 5")
        let numerowana: Bool = {
            guard bezRozszerzenia.hasPrefix(AppInfo.name + " ") else { return false }
            let reszta = bezRozszerzenia.dropFirst(AppInfo.name.count + 1)
            return !reszta.isEmpty && reszta.allSatisfy { $0.isNumber }
        }()

        // Program pobrany z internetu i uruchomiony BEZ przeniesienia do Programow
        // macOS uruchamia z losowego katalogu tymczasowego („AppTranslocation").
        // To zabezpieczenie Gatekeepera, ale dla nas oznacza katastrofe: sciezka
        // jest INNA przy kazdym uruchomieniu, wiec zgody systemowe nie maja sie
        // czego uchwycic. Zgoda Nagrywania ekranu w ogole sie wtedy nie utrwala -
        // czlowiek przesuwa przelacznik, a ten wraca do wylaczonego. Dostepnosc
        // czasem dziala, bo przyczepia sie do podpisu, i to najgorszy mozliwy
        // stan posredni: czesc dziala, czesc nie, a przyczyny nie widac.
        let wTranslokacji = moja.contains("/AppTranslocation/")

        // Program uruchomiony PROSTO Z OBRAZU (okno, w którym jest ikona i folder
        // „Programy"). To najczęstsza droga: człowiek pobiera obraz, otwiera go
        // i klika ikonę — bo po to ona tam jest. Przeciąganie zakłada, że wie,
        // że musi je wykonać; kliknięcie ikony jest naturalniejsze i to my mamy
        // sobie z nim poradzić, a nie liczyć, że ktoś przeczyta instrukcję.
        //
        // Obraz jest tylko do odczytu i zniknie po odmontowaniu, więc program
        // uruchomiony stamtąd nie ma przyszłości: zgody nie mają się czego
        // trzymać, autostart wskazuje na znikający wolumin, aktualizacja nie ma
        // gdzie zapisać. Dlatego pytamy od razu.
        let zObrazu = moja.hasPrefix("/Volumes/")

        guard numerowana || wTranslokacji || zObrazu else { return false }

        // Pytamy, zamiast przenosic po cichu. Tak robi kazdy porzadny program na
        // Macu i tak trzeba: to jest ruch cudzego pliku po dysku uzytkownika,
        // a nie nasza wewnetrzna sprawa. Okno musi tez powiedziec DLACZEGO -
        // inaczej brzmi jak kaprys programu, a jest warunkiem dzialania zgod.
        guard zapytajOPrzeniesienie(wTranslokacji: wTranslokacji, zObrazu: zObrazu) else { return false }
        return przeniesNaKanonicznaSciezke(pytaj: false)
    }

    /// Samo przeniesienie, bez pytania — pytanie zadaje ten, kto je wywołuje.
    @discardableResult
    private func przeniesNaKanonicznaSciezke(pytaj: Bool) -> Bool {
        let menedzer = FileManager.default
        let moja = Bundle.main.bundlePath
        let dom = NSHomeDirectory()
        let wTranslokacji = moja.contains("/AppTranslocation/")

        var katalog = "/Applications"
        if !menedzer.isWritableFile(atPath: katalog) {
            katalog = "\(dom)/Applications"
            try? menedzer.createDirectory(atPath: katalog, withIntermediateDirectories: true)
        }
        let cel = "\(katalog)/\(AppInfo.name).app"
        guard cel != moja else { return false }
        // Z translokacji zawsze wychodzimy pod kanoniczna nazwa - katalog
        // tymczasowy trzyma kopie o wlasciwej nazwie, wiec przenosimy ja tam,
        // gdzie ma stac na stale.

        // Podmiana przez przestawienie nazw: nowa kopia wchodzi na miejsce starej
        // jednym ruchem. Gdyby cokolwiek zawiodlo, stara wraca i dalej dziala.
        let ustepujaca = "\(katalog)/.\(AppInfo.name)-poprzednia-\(getpid()).app"
        let przygotowana = "\(katalog)/.\(AppInfo.name)-nowa-\(getpid()).app"
        try? menedzer.removeItem(atPath: ustepujaca)
        try? menedzer.removeItem(atPath: przygotowana)
        do { try menedzer.copyItem(atPath: moja, toPath: przygotowana) } catch { return false }

        let bylaStara = menedzer.fileExists(atPath: cel)
        if bylaStara {
            do { try menedzer.moveItem(atPath: cel, toPath: ustepujaca) } catch {
                try? menedzer.removeItem(atPath: przygotowana)
                return false
            }
        }
        do { try menedzer.moveItem(atPath: przygotowana, toPath: cel) } catch {
            if bylaStara { try? menedzer.moveItem(atPath: ustepujaca, toPath: cel) }
            try? menedzer.removeItem(atPath: przygotowana)
            return false
        }
        try? menedzer.removeItem(atPath: ustepujaca)

        // ZDJĘCIE ZNACZNIKA POBRANIA — bez tego cała reszta nic nie daje.
        //
        // macOS izoluje w losowym katalogu tymczasowym każdy program, który nosi
        // znacznik `com.apple.quarantine` i jest otwierany przez system
        // (dokumentacja: „app translocation" wymaga tego znacznika; po jego
        // usunięciu nie zachodzi). Znacznik wędruje razem z kopiowanym plikiem,
        // więc kopia w Aplikacjach też go miała — i przy uruchomieniu lądowała
        // w katalogu tymczasowym dokładnie tak samo jak oryginał. Człowiek widział
        // wtedy to samo pytanie o przeniesienie w kółko, choć program za każdym
        // razem uczciwie się kopiował.
        //
        // Znacznik zdejmuje też Finder przy ręcznym przeciągnięciu — i tylko
        // dlatego przeciąganie działało, a nasze kopiowanie nie. Robimy to samo.
        // Zdejmujemy go WYŁĄCZNIE z własnej kopii, nigdy z cudzych plików,
        // i dopiero po tym, jak system sprawdził nasz podpis przy pierwszym starcie.
        let odznacz = Process()
        odznacz.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        odznacz.arguments = ["-dr", "com.apple.quarantine", cel]
        odznacz.standardOutput = FileHandle.nullDevice
        odznacz.standardError = FileHandle.nullDevice
        try? odznacz.run()
        odznacz.waitUntilExit()

        // Rejestr programow trzyma opis poprzedniej kopii - bez odswiezenia
        // polecenie otwarcia potrafi trafic w nieaktualny wpis i nie zrobic nic.
        let rejestr = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if menedzer.isExecutableFile(atPath: rejestr) {
            let odswiez = Process()
            odswiez.executableURL = URL(fileURLWithPath: rejestr)
            odswiez.arguments = ["-f", cel]
            odswiez.standardOutput = FileHandle.nullDevice
            odswiez.standardError = FileHandle.nullDevice
            try? odswiez.run()
            odswiez.waitUntilExit()
        }

        // Obraz, z którego przyszliśmy, odłączamy sami — inaczej zostaje na
        // pulpicie, a ikona w nim kusi, żeby uruchomić program stamtąd jeszcze raz.
        // Odłączamy DOPIERO po skopiowaniu, żeby nie wyrwać sobie plików spod nóg.
        if moja.hasPrefix("/Volumes/") {
            let czesci = moja.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            if czesci.count >= 2 {
                let wolumin = "/Volumes/\(czesci[1])"
                let odlacz = Process()
                odlacz.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                odlacz.arguments = ["detach", wolumin, "-quiet"]
                odlacz.standardOutput = FileHandle.nullDevice
                odlacz.standardError = FileHandle.nullDevice
                // Bez oczekiwania: gdyby wolumin był zajęty, nie ma to wstrzymywać startu.
                try? odlacz.run()
            }
        }

        let konfiguracja = NSWorkspace.OpenConfiguration()
        konfiguracja.createsNewApplicationInstance = true
        let grupa = DispatchGroup()
        grupa.enter()
        var wystartowala = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: cel), configuration: konfiguracja) { program, _ in
            wystartowala = program != nil
            grupa.leave()
        }
        _ = grupa.wait(timeout: .now() + 12)
        guard wystartowala else { return false }

        // Kopia z numerem zrobila swoje - wyrzucamy ja, zeby nie zostawic kolejnej.
        // NIE ruszamy kopii w katalogu tymczasowym ani na zamontowanym obrazie:
        // naleza do systemu, sa tylko do odczytu i znikaja same.
        if !wTranslokacji && !moja.hasPrefix("/Volumes/") {
            let doUsuniecia = moja
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                try? FileManager.default.trashItem(at: URL(fileURLWithPath: doUsuniecia), resultingItemURL: nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }
        return true
    }

    /// Kopie z numerem w nazwie („Klyo Switcher 2.app") powstaja, gdy nowa wersja
    /// trafia OBOK starej - przy rozpakowaniu paczki do katalogu, w ktorym program
    /// juz lezy. Dla systemu kazda taka kopia to osobny program z osobna zgoda,
    /// wiec czlowiek wlacza zgode jednej, a uruchamia sie druga i nic nie dziala.
    /// Zostawiamy wylacznie te kopie, ktora wlasnie dziala.
    private func sprzatnijStareKopie() {
        let menedzer = FileManager.default
        let moja = Bundle.main.bundlePath
        let nazwa = ((moja as NSString).lastPathComponent as NSString).deletingPathExtension
        let dom = NSHomeDirectory()
        let katalogi = ["/Applications", "\(dom)/Applications", "\(dom)/Downloads", "\(dom)/Desktop"]

        for katalog in katalogi {
            guard let pliki = try? menedzer.contentsOfDirectory(atPath: katalog) else { continue }
            for plik in pliki where plik.hasSuffix(".app") {
                let sciezka = "\(katalog)/\(plik)"
                guard sciezka != moja else { continue }
                let bez = (plik as NSString).deletingPathExtension
                // Tylko „nazwa + spacja + numer". Nic innego nie ruszamy.
                guard bez.hasPrefix(nazwa + " ") else { continue }
                let reszta = bez.dropFirst(nazwa.count + 1)
                guard !reszta.isEmpty, reszta.allSatisfy({ $0.isNumber }) else { continue }
                guard Bundle(path: sciezka)?.bundleIdentifier == Bundle.main.bundleIdentifier else { continue }
                try? menedzer.trashItem(at: URL(fileURLWithPath: sciezka), resultingItemURL: nil)
            }
        }
    }

    /// Program pobrany z internetu laduje w katalogu Pobrane. Zostawiony tam dziala,
    /// ale znika przy sprzataniu katalogu, nie widzi go Launchpad, a autostart po
    /// zalogowaniu wskazuje na sciezke, ktorej moze juz nie byc. Dlatego przenosimy
    /// sie sami do katalogu Aplikacje - uzytkownik ma o jeden krok mniej.
    ///
    /// Robimy to WYLACZNIE z Pobranych i z biurka, czyli z miejsc, gdzie plik ladue
    /// po pobraniu. Program uruchomiony swiadomie z innego katalogu zostawiamy w spokoju.
    /// Zwraca `true`, gdy kopia zostala uruchomiona i ta kopia ma zakonczyc prace.
    private func przeniesSieDoProgramow() -> Bool {
        let mojaSciezka = Bundle.main.bundlePath
        let dom = NSHomeDirectory()
        let zPobranych = mojaSciezka.hasPrefix("\(dom)/Downloads/")
        let zBiurka = mojaSciezka.hasPrefix("\(dom)/Desktop/")
        guard zPobranych || zBiurka else { return false }

        let nazwa = (mojaSciezka as NSString).lastPathComponent
        let menedzer = FileManager.default
        // Najpierw katalog systemowy; gdy nie ma do niego prawa zapisu (konto bez
        // uprawnien administratora), wlasny katalog uzytkownika dziala tak samo dobrze.
        var katalog = "/Applications"
        if !menedzer.isWritableFile(atPath: katalog) {
            katalog = "\(dom)/Applications"
            try? menedzer.createDirectory(atPath: katalog, withIntermediateDirectories: true)
        }
        let cel = "\(katalog)/\(nazwa)"
        guard cel != mojaSciezka else { return false }

        if menedzer.fileExists(atPath: cel) {
            // W Programach stoi juz starsza kopia - podmieniamy ja na te, ktora
            // wlasnie uruchomil uzytkownik.
            try? menedzer.removeItem(atPath: cel)
        }
        do {
            try menedzer.copyItem(atPath: mojaSciezka, toPath: cel)
        } catch {
            return false
        }

        // Znacznik pochodzenia z internetu zdjety z KOPII: uzytkownik wlasnie
        // potwierdzil uruchomienie, wiec system nie musi pytac drugi raz.
        let czyszczenie = Process()
        czyszczenie.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        czyszczenie.arguments = ["-dr", "com.apple.quarantine", cel]
        try? czyszczenie.run()
        czyszczenie.waitUntilExit()

        let konfiguracja = NSWorkspace.OpenConfiguration()
        konfiguracja.activates = true
        konfiguracja.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: cel), configuration: konfiguracja) { program, blad in
            DispatchQueue.main.async {
                guard program != nil, blad == nil else { return }
                NSApp.terminate(nil)
            }
        }
        // Zamykamy sie DOPIERO wtedy, gdy nowa kopia naprawde dziala. Bezwarunkowe
        // zamkniecie po czasie zostawialo uzytkownika bez programu, gdy system
        // nie zdazyl uruchomic kopii w Aplikacjach.
        potwierdzUruchomienie(cel: cel, prob: 6)
        return true
    }

    /// Sprawdza, czy kopia w Aplikacjach naprawde ruszyla. Dopiero wtedy TA kopia
    /// konczy prace. Gdy po kilku probach nic nie dziala, zostajemy uruchomieni -
    /// dzialajacy program w Pobranych jest lepszy niz zaden.
    private func potwierdzUruchomienie(cel: String, prob: Int) {
        guard prob > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            let dziala = NSWorkspace.shared.runningApplications.contains { program in
                program.processIdentifier != getpid() && program.bundleURL?.path == cel
            }
            if dziala {
                NSApp.terminate(nil)
            } else {
                self?.potwierdzUruchomienie(cel: cel, prob: prob - 1)
            }
        }
    }

    /// Dwie kopie tego samego programu nie moga chodzic naraz - obie walczylyby
    /// o ten sam skrot. Ale to STARSZA ma ustapic, nie nowo uruchomiona: uzytkownik
    /// wlasnie kliknal w ikone i oczekuje, ze cos sie stanie. Wczesniej konczyla
    /// prace nowa kopia i wygladalo to jak program, ktory sie nie uruchamia.
    private func terminateIfDuplicate() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let inne = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() }
        guard !inne.isEmpty else { return false }
        for stara in inne {
            stara.terminate()
        }
        // Stara kopia potrzebuje chwili na zwolnienie podsluchu klawiatury.
        Thread.sleep(forTimeInterval: 0.6)
        for stara in inne where !stara.isTerminated {
            stara.forceTerminate()
        }
        return false
    }

    private func wireExtraShortcuts() {
        switcher.hotkey.onScreenshot = { [weak self] in self?.takeScreenshot() }
        switcher.hotkey.onHistoriaSchowka = { SchowekOknoController.shared.przelacz() }
        switcher.hotkey.onKopiowanie = { HistoriaSchowka.shared.zarazPoKopiowaniu() }
        switcher.hotkey.onMikser = { MikserController.shared.przelacz() }
        switcher.hotkey.onZgodaNieDziala = {
            OknoUprawnienController.shared.pokaz(zgodaMartwa: true)
        }
        switcher.hotkey.onCzystyTekst = {
            if !Wklejanie.wklejBezFormatowania() {
                ToastPresenter.shared.show("W schowku nie ma tekstu do wklejenia.", symbol: "text.badge.xmark")
            }
        }
        switcher.hotkey.onWklejenie = { [weak self] in
            guard let self else { return }
            Wklejanie.wykonaj { [weak self] pomijaj in
                self?.switcher.hotkey.pomijamWklejenie = pomijaj
            }
        }
        switcher.hotkey.onAppShortcut = { shortcut in AppLauncher.trigger(shortcut) }
        HotkeySuspension.setter = { [weak router = self.switcher.hotkey] suspended in
            router?.isSuspended = suspended
        }
    }

    // MARK: - Ikona w pasku menu

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = MenuBarIcon.make()
            button.imagePosition = .imageOnly
            button.toolTip = "\(AppInfo.name) \(AppInfo.version)"
        }
        odswiezZnacznikZgod()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        rebuildMenu(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "\(AppInfo.name) \(AppInfo.version)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let ready = Permissions.accessibilityGranted && switcher.hotkey.isInstalled
        let statusTitle = ready
            ? "Aktywny: \(Settings.modifier.symbol) + Tab"
            : "Czeka na zgodę „Dostępność”"
        let status = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        // Pole hasla w innym programie zabiera klawiature wszystkim. Bez tej linijki wygladaloby
        // to na nasza usterke; klikniecie prowadzi do programu, ktory trzeba odblokowac.
        if let kto = BezpieczneWpisywanie.ktoTrzyma {
            let blokada = NSMenuItem(title: "Skróty wstrzymuje \(kto.nazwa): ma otwarte pole hasła",
                                     action: #selector(pokazBlokujacy(_:)), keyEquivalent: "")
            blokada.target = self
            blokada.representedObject = kto.pid
            menu.addItem(blokada)
        }

        menu.addItem(NSMenuItem.separator())

        // Najczesciej zmieniane ustawienie trzymamy pod reka, reszta jest w oknie ustawien.
        let browserItem = NSMenuItem(title: "Przeglądarki", action: nil, keyEquivalent: "")
        let browserMenu = NSMenu()
        for mode in BrowserMode.allCases {
            let entry = NSMenuItem(title: mode.label, action: #selector(selectBrowserMode(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = mode.rawValue
            entry.state = Settings.browserMode == mode ? .on : .off
            browserMenu.addItem(entry)
        }
        browserItem.submenu = browserMenu
        menu.addItem(browserItem)

        let spacesItem = NSMenuItem(title: "Biurka", action: nil, keyEquivalent: "")
        let spacesMenu = NSMenu()
        for mode in SpacesMode.allCases {
            let entry = NSMenuItem(title: mode.label, action: #selector(selectSpacesMode(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = mode.rawValue
            entry.state = Settings.spacesMode == mode ? .on : .off
            spacesMenu.addItem(entry)
        }
        spacesItem.submenu = spacesMenu
        menu.addItem(spacesItem)

        if Settings.szybkieAkcjeWlaczone {
            let akcje = NSMenuItem(
                title: "Szybkie akcje  (przytrzymaj \(Settings.szybkieAkcjeModyfikator.symbol))",
                action: #selector(pokazSzybkieAkcje),
                keyEquivalent: ""
            )
            akcje.target = self
            menu.addItem(akcje)
        }

        // Dzwiek: to, o co pytal wlasciciel - „pokazac tutaj, gdzie co gra".
        // Sekcja pojawia sie TYLKO wtedy, gdy cos naprawde gra albo jest wyciszone;
        // martwa pozycja „nic nie gra" w kazdym otwarciu menu byla by szumem.
        if Settings.mikserWlaczony {
            dopiszDzwiek(do: menu)
        }

        if Settings.historiaSchowkaWlaczona {
            let historia = NSMenuItem(
                title: "Schowek i ulubione  (\(Settings.skrotHistoriiSchowka.display))",
                action: #selector(pokazHistorieSchowka),
                keyEquivalent: ""
            )
            historia.target = self
            menu.addItem(historia)
        }

        if Settings.telefonWidoczny {
            let telefon = NSMenuItem(title: PilotMac.shared.polaczone.isEmpty ? "Telefon…" : "Telefon: połączony",
                                     action: #selector(pokazTelefon), keyEquivalent: "")
            telefon.target = self
            menu.addItem(telefon)
        }

        if Settings.screenshotEnabled {
            let shot = NSMenuItem(
                title: "Zrzut ekranu z kompresją  (\(Settings.screenshotCombo.display))",
                action: #selector(takeScreenshotFromMenu),
                keyEquivalent: ""
            )
            shot.target = self
            menu.addItem(shot)
        }

        menu.addItem(NSMenuItem.separator())

        let settings = NSMenuItem(title: "Ustawienia…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let update = NSMenuItem(title: "Sprawdź aktualizacje…", action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        menu.addItem(update)

        let zgody = NSMenuItem(
            title: ready ? "Zgody systemowe…" : "Brakuje zgody: pokaż, co zrobić…",
            action: #selector(pokazZgody),
            keyEquivalent: ""
        )
        zgody.target = self
        menu.addItem(zgody)

        menu.addItem(NSMenuItem.separator())

        let quit = NSMenuItem(title: "Zakończ \(AppInfo.name)", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Dzwiek w menu paska

    /// Lista programow, ktore graja, plus wejscie do miksera.
    ///
    /// Kliknieie w program wycisza go albo przywraca - jedno klikniecie, bez
    /// wchodzenia w zadne okno. Mikser jest dla tych, ktorzy chca przy okazji
    /// ruszyc glosnosc calego systemu.
    private func dopiszDzwiek(do menu: NSMenu) {
        Dzwiek.odswiez()
        GlosnoscAplikacji.posprzatajPoZamknietych()
        let grajace = Dzwiek.grajace()
        let wyciszone = GlosnoscAplikacji.wyciszone

        var programy: [(pid: pid_t, nazwa: String, gra: Bool, wyciszony: Bool)] = []
        for program in NSWorkspace.shared.runningApplications where program.activationPolicy == .regular {
            let pid = program.processIdentifier
            let gra = grajace.contains(pid)
            let wyciszony = wyciszone.contains(pid)
            guard gra || wyciszony else { continue }
            programy.append((pid, program.localizedName ?? "pid \(pid)", gra, wyciszony))
        }

        let mikser = NSMenuItem(
            title: "Mikser dźwięku  (\(Settings.skrotMiksera.display))",
            action: #selector(pokazMikser),
            keyEquivalent: ""
        )
        mikser.target = self
        menu.addItem(mikser)

        guard !programy.isEmpty else { return }

        let naglowek = NSMenuItem(title: "Teraz gra", action: nil, keyEquivalent: "")
        naglowek.isEnabled = false
        menu.addItem(naglowek)

        for wpis in programy.sorted(by: { $0.nazwa.localizedCaseInsensitiveCompare($1.nazwa) == .orderedAscending }) {
            let pozycja = NSMenuItem(
                title: "   \(wpis.nazwa)\(wpis.wyciszony ? " (wyciszony)" : "")",
                action: #selector(przelaczWyciszenieZMenu(_:)),
                keyEquivalent: ""
            )
            pozycja.target = self
            pozycja.representedObject = NSNumber(value: wpis.pid)
            pozycja.state = wpis.wyciszony ? .on : .off
            pozycja.image = NSRunningApplication(processIdentifier: wpis.pid)?.icon.map { ikona in
                let mala = NSImage(size: NSSize(width: 16, height: 16))
                mala.lockFocus()
                ikona.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
                mala.unlockFocus()
                return mala
            }
            pozycja.isEnabled = GlosnoscAplikacji.dostepne
            pozycja.toolTip = GlosnoscAplikacji.dostepne
                ? "Kliknij, żeby wyciszyć albo przywrócić dźwięk"
                : "Wyciszanie pojedynczego programu wymaga macOS 14.2"
            menu.addItem(pozycja)
        }
    }

    @objc private func pokazMikser() {
        MikserController.shared.przelacz()
    }

    @objc private func przelaczWyciszenieZMenu(_ sender: NSMenuItem) {
        guard let numer = sender.representedObject as? NSNumber else { return }
        GlosnoscAplikacji.przelaczWyciszenie(pid: pid_t(numer.int32Value))
    }

    // MARK: - Akcje menu

    @objc private func selectBrowserMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = BrowserMode(rawValue: raw) else { return }
        Settings.browserMode = mode
        SettingsBus.announce()
    }

    @objc private func selectSpacesMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = SpacesMode(rawValue: raw) else { return }
        Settings.spacesMode = mode
        SettingsBus.announce()
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func checkForUpdates() {
        Updater.shared.check(manual: true)
    }

    @objc private func pokazZgody() {
        OknoUprawnienController.shared.pokaz()
    }

    /// Kropka przy ikonie w pasku, gdy cos czeka na zgode.
    ///
    /// Program bez zgod wyglada na dzialajacy - ikona jest, menu sie otwiera -
    /// a polowa funkcji milczy. Kropka jest jedynym miejscem, ktore czlowiek
    /// widzi bez otwierania czegokolwiek.
    func odswiezZnacznikZgod() {
        guard let przycisk = statusItem?.button else { return }
        let ile = StanZgod.ile
        przycisk.image = MenuBarIcon.make(zZnacznikiem: ile > 0)
        przycisk.toolTip = ile > 0
            ? "\(AppInfo.name): \(ile) do załatwienia"
            : "\(AppInfo.name) \(AppInfo.version)"
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Zadne wyciszenie nie ma prawa przezyc programu - inaczej czyjs dzwiek
        // zostalby wyciszony na zawsze, a czlowiek nie mialby jak tego odkrecic.
        GlosnoscAplikacji.przywrocWszystkie()
        HistoriaSchowka.shared.zapiszTeraz()
    }

    @objc private func pokazSzybkieAkcje() {
        SzybkieAkcjeController.shared.zbierzOkna = { [weak self] in
            guard let self else { return [] }
            return self.switcher.spisOkienDlaAkcji()
        }
        SzybkieAkcjeController.shared.przegladarki = switcher.browsers
        SzybkieAkcjeController.shared.pokaz()
    }

    @objc private func pokazTelefon() { SettingsWindowController.shared.show(tab: .telefon) }

    @objc private func pokazBlokujacy(_ pozycja: NSMenuItem) {
        guard let pid = pozycja.representedObject as? pid_t else { return }
        WindowActivator.activateApp(pid: pid)
    }

    @objc private func pokazHistorieSchowka() {
        SchowekOknoController.shared.pokaz()
    }

    @objc private func takeScreenshotFromMenu() {
        takeScreenshot()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Zrzut ekranu

    private func takeScreenshot() {
        ScreenshotService.captureSelection { result, error in
            if let error {
                ToastPresenter.shared.show(error, symbol: "exclamationmark.triangle.fill")
                return
            }
            guard let result else { return }  // uzytkownik anulowal zaznaczenie
            ToastPresenter.shared.show(ScreenshotService.describe(result), symbol: "camera.viewfinder")
        }
    }

}
