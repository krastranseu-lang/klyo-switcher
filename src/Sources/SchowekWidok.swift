import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Wyglad okna schowka

struct WidokSchowka: View {
    @ObservedObject var model: ModelSchowka
    @ObservedObject var magazyn = HistoriaSchowka.shared
    let dzialania: SchowekOknoController

    var body: some View {
        VStack(spacing: 0) {
            PasekSzukania(model: model, dzialania: dzialania)
            Kreska()
            Ostrzezenie(magazyn: magazyn)
            ZStack {
                HStack(spacing: 0) {
                    KolumnaHistorii(model: model, dzialania: dzialania)
                    Kreska(pionowa: true)
                    KolumnaUlubionych(model: model, dzialania: dzialania)
                        .frame(width: 348)
                }
                if model.podglad, let wpis = model.wybrany {
                    PodgladWpisu(model: model, wpis: wpis, dzialania: dzialania)
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                }
            }
            .animation(.easeOut(duration: 0.14), value: model.podglad)
            Kreska()
            StopkaSchowka(model: model, dzialania: dzialania)
        }
        // Edycja zajmuje cale okno: szukanie i skroty listy nic by wtedy nie znaczyly.
        .overlay {
            if model.edycja != nil {
                EdycjaUlubionego(model: model)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(.easeOut(duration: 0.14), value: model.edycja == nil)
        .background(VisualEffectBackground())
        .ignoresSafeArea()
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Barwy.obramowanieDelikatne, lineWidth: 1.5)
                .allowsHitTesting(false)
                .ignoresSafeArea()
        )
    }
}

private struct Kreska: View {
    var pionowa = false
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.09))
            .frame(width: pionowa ? 1 : nil, height: pionowa ? nil : 1)
    }
}

// MARK: - Gora: szukanie i filtry

private struct PasekSzukania: View {
    @ObservedObject var model: ModelSchowka
    let dzialania: SchowekOknoController
    @FocusState private var pisanie: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Szukaj w schowku", text: $model.fraza)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .regular))
                .focused($pisanie)
            if !model.fraza.isEmpty {
                PrzyciskIkona(symbol: "xmark.circle.fill", pomoc: "Wyczyść (esc)") { model.fraza = "" }
            }
            HStack(spacing: 5) {
                ForEach(model.filtry, id: \.self) { f in
                    Pigulka(tekst: f.nazwa, wybrana: model.filtr == f) { model.filtr = f }
                }
            }
            .fixedSize()
            PrzyciskIkona(symbol: model.zostaje ? "pin.fill" : "pin",
                          pomoc: model.zostaje ? "Zamykaj po wklejeniu" : "Zostaw okno otwarte po wklejeniu",
                          wlaczony: model.zostaje) { model.zostaje.toggle() }
            PrzyciskIkona(symbol: "gearshape", pomoc: "Ustawienia schowka (⌘,)") { dzialania.ustawienia() }
        }
        .padding(.horizontal, 20)
        .frame(height: 62)
        .onAppear { pisanie = true }
        .onChange(of: model.edycja == nil) { bezEdycji in if bezEdycji { pisanie = true } }
    }
}

private struct Pigulka: View {
    let tekst: String
    let wybrana: Bool
    let akcja: () -> Void
    @State private var najazd = false

    var body: some View {
        Button(action: akcja) {
            Text(tekst)
                .font(.system(size: 12, weight: wybrana ? .semibold : .medium))
                .foregroundStyle(wybrana ? Color.white : Color.primary.opacity(0.75))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Capsule().fill(wybrana ? Color.accentColor : Color.primary.opacity(najazd ? 0.13 : 0.07)))
        }
        .buttonStyle(.plain)
        .onHover { najazd = $0 }
    }
}

private struct PrzyciskIkona: View {
    let symbol: String
    let pomoc: String
    var wlaczony = false
    let akcja: () -> Void
    @State private var najazd = false

    var body: some View {
        Button(action: akcja) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(wlaczony ? Color.accentColor : Color.primary.opacity(najazd ? 0.9 : 0.55))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(najazd ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { najazd = $0 }
        .help(pomoc)
    }
}

/// Cos stoi na drodze - jedno zdanie i przycisk, ktory to naprawia.
private struct Ostrzezenie: View {
    @ObservedObject var magazyn: HistoriaSchowka

    var body: some View {
        if magazyn.tylkoWPamieci {
            pasek("macOS nie oddał klucza do historii. Wpisy znikną po zamknięciu programu.", "Spróbuj ponownie") {
                magazyn.otworzSkarbiec()
            }
        } else if DostepDoSchowka.zablokowany {
            pasek("macOS nie pozwala programowi czytać schowka, więc nic się tu nie zapisze.", "Otwórz ustawienia") {
                DostepDoSchowka.otworzUstawienia()
            }
        }
    }

    private func pasek(_ tekst: String, _ przycisk: String, _ akcja: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(tekst).font(.system(size: 12.5))
            Spacer(minLength: 8)
            Pigulka(tekst: przycisk, wybrana: true, akcja: akcja)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.12))
    }
}

/// Od macOS 15.4 o czytanie schowka mozna zapytac czlowieka i mozna tego zabronic.
enum DostepDoSchowka {
    static var zablokowany: Bool {
        #if compiler(>=6.1)
        if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .alwaysDeny }
        #endif
        return false
    }

    static func otworzUstawienia() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard") else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Lewa kolumna: historia

private struct KolumnaHistorii: View {
    @ObservedObject var model: ModelSchowka
    let dzialania: SchowekOknoController

    var body: some View {
        if model.historia.isEmpty {
            Pusto(symbol: model.fraza.isEmpty ? "doc.on.clipboard" : "magnifyingglass",
                  tytul: model.fraza.isEmpty ? "Skopiuj cokolwiek" : "Nic nie pasuje do „\(model.fraza)”",
                  opis: model.fraza.isEmpty ? "Wszystko, co skopiujesz, czeka tutaj na wklejenie." : "")
        } else {
            ScrollViewReader { przewijanie in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(model.historia.enumerated()), id: \.element.id) { numer, wpis in
                            if let dzien = naglowek(numer) {
                                Text(dzien)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 12)
                                    .padding(.top, numer == 0 ? 4 : 14)
                                    .padding(.bottom, 2)
                            }
                            WierszHistorii(model: model, wpis: wpis, numer: numer < 9 ? numer + 1 : nil, dzialania: dzialania)
                                .id(wpis.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .onChange(of: model.wHistorii) { id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.10)) { przewijanie.scrollTo(id) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Naglowek dnia stoi nad pierwszym wpisem tego dnia.
    private func naglowek(_ numer: Int) -> String? {
        let czas = model.historia[numer].czas
        if numer > 0, Calendar.current.isDate(czas, inSameDayAs: model.historia[numer - 1].czas) { return nil }
        return Czas.dzien(czas)
    }
}

enum Czas {
    private static let godziny: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let dni: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pl_PL")
        f.dateFormat = "EEEE, d MMMM"
        return f
    }()

    static func godzina(_ d: Date) -> String { godziny.string(from: d) }

    static func dzien(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "Dzisiaj" }
        if Calendar.current.isDateInYesterday(d) { return "Wczoraj" }
        let opis = dni.string(from: d)
        return opis.prefix(1).uppercased() + opis.dropFirst()
    }
}

private struct WierszHistorii: View {
    @ObservedObject var model: ModelSchowka
    let wpis: WpisSchowka
    let numer: Int?
    let dzialania: SchowekOknoController
    @State private var najazd = false

    var body: some View {
        let wybrany = model.kolumna == .historia && model.wHistorii == wpis.id
        let razem = model.kolumna == .historia && model.dodatkowe.contains(wpis.id)
        HStack(alignment: .top, spacing: 12) {
            IkonaProgramu(id: wpis.programID)
                .frame(width: 26, height: 26)
                .padding(.top, 1)
                .help(wpis.zrodlo)
            VStack(alignment: .leading, spacing: 4) {
                TrescWpisu(wpis: wpis, wiersze: 2)
                if let podpis {
                    Text(podpis).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(minHeight: 28, alignment: .center)
            Spacer(minLength: 8)
            ZStack(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if wpis.przypiety {
                        Image(systemName: "star.fill").font(.system(size: 9.5)).foregroundStyle(Color.yellow)
                    }
                    Text(Czas.godzina(wpis.czas))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Klawisz(numer.map { "⌘\($0)" } ?? "").opacity(numer == nil ? 0 : 1)
                }
                .frame(height: 28)
                .opacity(najazd ? 0 : 1)
                HStack(spacing: 2) {
                    PrzyciskIkona(symbol: wpis.przypiety ? "star.fill" : "star",
                                  pomoc: wpis.przypiety ? "Usuń z ulubionych (⌘D)" : "Do ulubionych (⌘D)") {
                        model.wybierz(wpis.id, w: .historia); model.przelaczUlubiony()
                    }
                    PrzyciskIkona(symbol: "eye", pomoc: "Podgląd (spacja)") {
                        model.wybierz(wpis.id, w: .historia); model.podglad = true
                    }
                    PrzyciskIkona(symbol: "trash", pomoc: "Usuń z historii (⌘⌫)") {
                        model.dodatkowe = []; model.wybierz(wpis.id, w: .historia); model.usun()
                    }
                }
                .opacity(najazd ? 1 : 0)
            }
            .fixedSize()
        }
        .modifier(TloWiersza(wybrany: wybrany, razem: razem, najazd: najazd))
        .onHover { najazd = $0 }
        .modifier(KlikniecieWpisu(model: model, wpis: wpis, kolumna: .historia, dzialania: dzialania))
    }

    /// Skad jest wpis, mowi ikona. Nazwa wraca tylko wtedy, gdy programu juz nie ma na Macu.
    private var podpis: String? {
        let nazwa = IkonaProgramu.znana(wpis.programID) || wpis.zrodlo.isEmpty ? nil : wpis.zrodlo
        let czesci = [nazwa, szczegol].compactMap { $0 }
        return czesci.isEmpty ? nil : czesci.joined(separator: " · ")
    }

    private var szczegol: String? {
        if wpis.wrazliwy {
            return wpis.przypiety ? "zasłonięte" : "zniknie o \(Czas.godzina(wpis.czas.addingTimeInterval(3600)))"
        }
        switch wpis.rodzaj {
        case .obraz: return "\(wpis.szerokosc ?? 0) × \(wpis.wysokosc ?? 0)"
        case .pliki: return (wpis.sciezki ?? []).count > 1 ? "\(wpis.sciezki!.count) pliki" : nil
        case .link: return nil
        default: return wpis.adresZrodla.flatMap { URL(string: $0)?.host }
        }
    }
}

// MARK: - Prawa kolumna: ulubione

private struct KolumnaUlubionych: View {
    @ObservedObject var model: ModelSchowka
    let dzialania: SchowekOknoController
    @State private var cel: UUID?
    @State private var nadKolumna = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "star.fill").font(.system(size: 11)).foregroundStyle(Color.yellow)
                Text("Ulubione").font(.system(size: 13, weight: .semibold))
                Spacer()
                PrzyciskIkona(symbol: "plus", pomoc: "Napisz nowy (⌘N)") { model.edytuj(nil) }
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            if model.ulubione.isEmpty {
                Pusto(symbol: "star",
                      tytul: model.fraza.isEmpty ? "To, co wklejasz codziennie" : "Brak w ulubionych",
                      opis: model.fraza.isEmpty ? "Przeciągnij tu wpis z historii\nalbo wybierz go i naciśnij ⌘D." : "")
            } else {
                lista
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(nadKolumna ? 0.07 : 0.03))
        .onDrop(of: Przeciaganie.typy, delegate: UpuszczenieUlubionego(przed: nil, cel: $cel, nad: $nadKolumna, model: model))
    }

    private var lista: some View {
        ScrollViewReader { przewijanie in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(model.ulubione.enumerated()), id: \.element.id) { numer, wpis in
                        if let grupa = naglowek(numer) {
                            Text(grupa)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 8)
                                .padding(.top, numer == 0 ? 2 : 10)
                        }
                        WierszUlubionego(model: model, wpis: wpis, numer: numer < 9 ? numer + 1 : nil, dzialania: dzialania)
                            .overlay(alignment: .top) {
                                Capsule().fill(Color.accentColor).frame(height: 2.5).offset(y: -4)
                                    .opacity(cel == wpis.id ? 1 : 0)
                            }
                            .onDrop(of: Przeciaganie.typy,
                                    delegate: UpuszczenieUlubionego(przed: wpis.id, cel: $cel, nad: $nadKolumna, model: model))
                            .id(wpis.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .onChange(of: model.wUlubionych) { id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.10)) { przewijanie.scrollTo(id) }
            }
        }
    }

    private func naglowek(_ numer: Int) -> String? {
        let grupa = model.ulubione[numer].grupa
        guard numer == 0 || model.ulubione[numer - 1].grupa != grupa else { return nil }
        return grupa
    }
}

private struct WierszUlubionego: View {
    @ObservedObject var model: ModelSchowka
    let wpis: WpisSchowka
    let numer: Int?
    let dzialania: SchowekOknoController
    @State private var najazd = false

    var body: some View {
        let wybrany = model.kolumna == .ulubione && model.wUlubionych == wpis.id
        let razem = model.kolumna == .ulubione && model.dodatkowe.contains(wpis.id)
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let nazwa = wpis.nazwa {
                    Text(nazwa).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                TrescWpisu(wpis: wpis, wiersze: wpis.nazwa == nil ? 2 : 1, cichy: wpis.nazwa != nil)
            }
            Spacer(minLength: 6)
            ZStack(alignment: .trailing) {
                Klawisz(numer.map { "⌥\($0)" } ?? "").opacity(najazd || numer == nil ? 0 : 1)
                HStack(spacing: 0) {
                    PrzyciskIkona(symbol: "pencil", pomoc: "Nazwij i popraw (⌘E)") { model.edytuj(wpis) }
                    PrzyciskIkona(symbol: "star.slash", pomoc: "Usuń z ulubionych (⌘D)") {
                        model.wybierz(wpis.id, w: .ulubione); model.przelaczUlubiony()
                    }
                }
                .opacity(najazd ? 1 : 0)
            }
            .fixedSize()
        }
        .modifier(TloWiersza(wybrany: wybrany, razem: razem, najazd: najazd, stale: true))
        .onHover { najazd = $0 }
        .modifier(KlikniecieWpisu(model: model, wpis: wpis, kolumna: .ulubione, dzialania: dzialania))
    }
}

// MARK: - Czesci wspolne wierszy

/// Tresc pokazana tym, czym jest: obraz obrazem, kolor kolorem, plik swoja ikona.
private struct TrescWpisu: View {
    let wpis: WpisSchowka
    let wiersze: Int
    var cichy = false

    var body: some View {
        switch wpis.rodzaj {
        case .obraz: obraz
        case .kolor: kolor
        case .link: link
        case .pliki: pliki
        case .kod:
            Text(wpis.podglad)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(cichy ? 1 : wiersze + 2)
                .foregroundStyle(barwa)
        case .tekst:
            Text(wpis.podglad)
                .font(.system(size: cichy ? 12 : 13))
                .lineLimit(wiersze)
                .foregroundStyle(barwa)
        }
    }

    private var barwa: Color { cichy ? Color.secondary : Color.primary }

    @ViewBuilder private var obraz: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let miniatura = HistoriaSchowka.shared.miniatura(wpis) {
                let pole = TrescWpisu.wPolu(miniatura.size, CGSize(width: 260, height: cichy ? 64 : 116))
                Image(nsImage: miniatura)
                    .resizable()
                    .frame(width: pole.width, height: pole.height)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            }
            if let tekst = wpis.tekstZObrazu {
                Text(tekst.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private static func wPolu(_ obraz: CGSize, _ pole: CGSize) -> CGSize {
        guard obraz.width > 0, obraz.height > 0 else { return pole }
        let skala = min(pole.width / obraz.width, pole.height / obraz.height, 1)
        return CGSize(width: max(18, obraz.width * skala), height: max(18, obraz.height * skala))
    }

    private var kolor: some View {
        let znacznik = wpis.tekst.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: RozpoznanieTresci.kolor(znacznik) ?? .clear))
                .frame(width: 34, height: 22)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            Text(znacznik).font(.system(size: 13, design: .monospaced)).foregroundStyle(barwa)
        }
    }

    private var link: some View {
        let url = RozpoznanieTresci.adres(wpis.tekst.trimmingCharacters(in: .whitespacesAndNewlines))
        let host = (url?.host ?? "").replacingOccurrences(of: "www.", with: "")
        var reszta = url?.path ?? ""
        if reszta == "/" { reszta = "" }
        if let q = url?.query { reszta += "?" + q }
        return VStack(alignment: .leading, spacing: 1) {
            Text(host.isEmpty ? wpis.podglad : host).font(.system(size: 13, weight: cichy ? .regular : .semibold)).lineLimit(1)
            if !reszta.isEmpty, !cichy {
                Text(reszta).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .foregroundStyle(barwa)
    }

    private var pliki: some View {
        HStack(spacing: 9) {
            if let pierwszy = wpis.sciezki?.first {
                Image(nsImage: NSWorkspace.shared.icon(forFile: pierwszy)).resizable().frame(width: 26, height: 26)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(((wpis.sciezki ?? []).map { ($0 as NSString).lastPathComponent }).joined(separator: ", "))
                    .font(.system(size: 13, weight: cichy ? .regular : .medium)).lineLimit(1).truncationMode(.middle)
                if !cichy, let pierwszy = wpis.sciezki?.first {
                    Text(((pierwszy as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .foregroundStyle(barwa)
    }
}

private struct IkonaProgramu: View {
    let id: String?
    private static var pamiec: [String: NSImage] = [:]

    var body: some View {
        if let ikona = IkonaProgramu.ikona(id) {
            Image(nsImage: ikona).resizable()
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08))
                .overlay(Image(systemName: "doc.on.clipboard").font(.system(size: 11)).foregroundStyle(.secondary))
        }
    }

    static func znana(_ id: String?) -> Bool { ikona(id) != nil }

    private static func ikona(_ id: String?) -> NSImage? {
        guard let id else { return nil }
        if let gotowa = pamiec[id] { return gotowa }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let ikona = NSWorkspace.shared.icon(forFile: url.path)
        pamiec[id] = ikona
        return ikona
    }
}

private struct Klawisz: View {
    let znaki: String
    init(_ znaki: String) { self.znaki = znaki }

    var body: some View {
        Text(znaki)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

private struct TloWiersza: ViewModifier {
    let wybrany: Bool
    let razem: Bool
    let najazd: Bool
    /// Ulubione maja wlasne plytki takze bez kursora - to sa rzeczy, a nie wiersze dziennika.
    var stale = false

    func body(content: Content) -> some View {
        let tlo: Color = wybrany || razem ? Color.accentColor.opacity(wybrany ? 0.26 : 0.16)
            : Color.primary.opacity(najazd ? 0.08 : (stale ? 0.05 : 0))
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tlo))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(wybrany ? 0.75 : 0), lineWidth: 1.2))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Klikniecie wkleja, ⌘klik zaznacza razem, przeciagniecie zabiera wpis do innego programu.
private struct KlikniecieWpisu: ViewModifier {
    @ObservedObject var model: ModelSchowka
    let wpis: WpisSchowka
    let kolumna: ModelSchowka.Kolumna
    let dzialania: SchowekOknoController

    func body(content: Content) -> some View {
        content
            .onTapGesture {
                if HotkeyModifier.wcisniete.contains(.maskCommand) {
                    let poprzedni = model.kolumna == kolumna ? model.wybranyID : nil
                    model.wybierz(wpis.id, w: kolumna)
                    if model.dodatkowe.contains(wpis.id) { model.dodatkowe.remove(wpis.id) }
                    else { model.dodatkowe.formUnion([wpis.id, poprzedni].compactMap { $0 }) }
                } else {
                    model.dodatkowe = []
                    model.wybierz(wpis.id, w: kolumna)
                    dzialania.wklej([wpis])
                }
            }
            .onDrag { Przeciaganie.nosnik(wpis) }
            .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button("Wklej") { dzialania.wklej([wpis]) }
        if wpis.rodzaj == .obraz {
            if wpis.tekstZObrazu != nil { Button("Wklej tekst z obrazu") { dzialania.wklej([wpis], samTekst: true) } }
        } else if wpis.maDane {
            Button("Wklej bez formatowania") { dzialania.wklej([wpis], samTekst: true) }
        }
        Button("Skopiuj") { model.dodatkowe = []; model.wybierz(wpis.id, w: kolumna); dzialania.skopiuj() }
        if wpis.rodzaj == .link || wpis.rodzaj == .pliki || wpis.adresZrodla != nil {
            Button(wpis.rodzaj == .link ? "Otwórz link" : wpis.rodzaj == .pliki ? "Pokaż w Finderze" : "Otwórz stronę, z której pochodzi") {
                model.wybierz(wpis.id, w: kolumna); dzialania.otworz()
            }
        }
        Divider()
        Button(wpis.przypiety ? "Usuń z ulubionych" : "Do ulubionych") {
            HistoriaSchowka.shared.przelaczUlubiony(wpis.id); model.przelicz()
        }
        if wpis.przypiety { Button("Nazwij i popraw…") { model.edytuj(wpis) } }
        Divider()
        if let id = wpis.programID, !wpis.zrodlo.isEmpty {
            Button("Nie zapisuj z programu \(wpis.zrodlo)") {
                if !Settings.pomijaneWSchowku.contains(id) { Settings.pomijaneWSchowku.append(id) }
                ToastPresenter.shared.show("\(wpis.zrodlo): od teraz nic nie zapisuję", symbol: "hand.raised.fill")
            }
        }
        if kolumna == .historia {
            Button("Usuń z historii") { model.dodatkowe = []; model.wybierz(wpis.id, w: kolumna); model.usun() }
        }
    }
}

private struct Pusto: View {
    let symbol: String
    let tytul: String
    let opis: String

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
            Text(tytul).font(.system(size: 14, weight: .semibold)).multilineTextAlignment(.center)
            if !opis.isEmpty {
                Text(opis).font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

// MARK: - Przeciaganie

private enum Przeciaganie {
    static let wlasny = "pl.klyo.wpis-schowka"
    static let typy: [UTType] = [UTType(importedAs: wlasny), .plainText, .fileURL]

    /// Dla nas numer wpisu, dla innych programow sama tresc.
    static func nosnik(_ wpis: WpisSchowka) -> NSItemProvider {
        let nosnik: NSItemProvider
        if let plik = wpis.sciezki?.first {
            nosnik = NSItemProvider(object: URL(fileURLWithPath: plik) as NSURL)
        } else if wpis.rodzaj == .obraz {
            nosnik = HistoriaSchowka.shared.pelnyObraz(wpis).map { NSItemProvider(object: $0) } ?? NSItemProvider()
        } else {
            nosnik = NSItemProvider(object: HistoriaSchowka.shared.pelnyTekst(wpis) as NSString)
        }
        let numer = Data(wpis.id.uuidString.utf8)
        nosnik.registerDataRepresentation(forTypeIdentifier: wlasny, visibility: .ownProcess) { oddaj in
            oddaj(numer, nil)
            return nil
        }
        return nosnik
    }
}

private struct UpuszczenieUlubionego: DropDelegate {
    let przed: UUID?
    @Binding var cel: UUID?
    @Binding var nad: Bool
    let model: ModelSchowka

    func dropEntered(info: DropInfo) { cel = przed; nad = true }
    func dropExited(info: DropInfo) { if cel == przed { cel = nil }; nad = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        cel = nil
        nad = false
        let nosniki = info.itemProviders(for: Przeciaganie.typy)
        guard let nosnik = nosniki.first else { return false }
        if nosnik.hasItemConformingToTypeIdentifier(Przeciaganie.wlasny) {
            _ = nosnik.loadDataRepresentation(forTypeIdentifier: Przeciaganie.wlasny) { dane, _ in
                guard let dane, let id = UUID(uuidString: String(decoding: dane, as: UTF8.self)) else { return }
                DispatchQueue.main.async {
                    HistoriaSchowka.shared.przestaw(id, przed: przed)
                    model.przelicz()
                }
            }
            return true
        }
        // Tekst przeciagniety prosto z innego programu tez moze zostac ulubionym.
        _ = nosnik.loadObject(ofClass: NSString.self) { tekst, _ in
            guard let tekst = tekst as? String, !tekst.isEmpty else { return }
            DispatchQueue.main.async {
                let id = HistoriaSchowka.shared.zapiszUlubiony(nil, nazwa: "", tekst: tekst, grupa: "")
                if let przed { HistoriaSchowka.shared.przestaw(id, przed: przed) }
                model.przelicz()
            }
        }
        return true
    }
}

// MARK: - Podglad i edycja

private struct Nakladka<Tresc: View>: View {
    @ViewBuilder let tresc: Tresc

    var body: some View {
        tresc
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(VisualEffectBackground())
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct PodgladWpisu: View {
    @ObservedObject var model: ModelSchowka
    let wpis: WpisSchowka
    let dzialania: SchowekOknoController

    var body: some View {
        Nakladka {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    IkonaProgramu(id: wpis.programID).frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(wpis.nazwa ?? (wpis.zrodlo.isEmpty ? "Wpisane ręcznie" : wpis.zrodlo))
                            .font(.system(size: 13, weight: .semibold))
                        Text(opis).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if wpis.wrazliwy {
                        Pigulka(tekst: model.odslonie ? "Zasłoń" : "Pokaż", wybrana: false) { model.odslonie.toggle() }
                    }
                    if wpis.rodzaj == .link { Pigulka(tekst: "Otwórz link", wybrana: false) { dzialania.otworz() } }
                    if wpis.rodzaj == .pliki { Pigulka(tekst: "Pokaż w Finderze", wybrana: false) { dzialania.otworz() } }
                    if wpis.tekstZObrazu != nil {
                        Pigulka(tekst: "Wklej tekst z obrazu", wybrana: false) { dzialania.wklej([wpis], samTekst: true) }
                    }
                    PrzyciskIkona(symbol: "xmark", pomoc: "Wróć do listy (esc)") { model.podglad = false }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                Kreska()
                calosc
            }
        }
    }

    private var opis: String {
        var czesci = [Czas.dzien(wpis.czas) + ", " + Czas.godzina(wpis.czas)]
        switch wpis.rodzaj {
        case .obraz:
            czesci.append("\(wpis.szerokosc ?? 0) × \(wpis.wysokosc ?? 0)")
            if let b = wpis.bajty { czesci.append(ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)) }
        case .pliki: break
        default: czesci.append("\(HistoriaSchowka.shared.pelnyTekst(wpis).count) znaków")
        }
        return czesci.joined(separator: " · ")
    }

    @ViewBuilder private var calosc: some View {
        if wpis.rodzaj == .obraz {
            if let obraz = HistoriaSchowka.shared.pelnyObraz(wpis) {
                Image(nsImage: obraz).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(18)
            } else {
                Pusto(symbol: "photo", tytul: "Tego obrazu nie ma już na dysku", opis: "")
            }
        } else {
            ScrollView {
                Text(wpis.wrazliwy && !model.odslonie ? wpis.podglad
                     : String(HistoriaSchowka.shared.pelnyTekst(wpis).prefix(60_000)))
                    .font(wpis.rodzaj == .kod ? .system(size: 12.5, design: .monospaced) : .system(size: 14))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        }
    }
}

private struct EdycjaUlubionego: View {
    @ObservedObject var model: ModelSchowka
    @FocusState private var pole: Int?

    var body: some View {
        Nakladka {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.edycja?.id == nil ? "Nowy ulubiony" : "Popraw ulubiony").font(.system(size: 17, weight: .bold))
                HStack(spacing: 12) {
                    wiersz("Nazwa, na przykład „Numer konta”", wartosc(\.nazwa)).focused($pole, equals: 0)
                    wiersz("Grupa (jeśli chcesz)", wartosc(\.grupa)).frame(width: 220).focused($pole, equals: 2)
                }
                if !grupy.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(grupy, id: \.self) { g in
                            Pigulka(tekst: g, wybrana: false) { model.edycja?.grupa = g }
                        }
                    }
                }
                if model.edycja?.zTrescia == true {
                    TextEditor(text: wartosc(\.tekst))
                        .font(.system(size: 14))
                        .scrollContentBackground(.hidden)
                        .focused($pole, equals: 1)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
                } else {
                    Spacer()
                }
                HStack(spacing: 10) {
                    Spacer()
                    Pigulka(tekst: "Anuluj  esc", wybrana: false) { model.edycja = nil }
                    Pigulka(tekst: "Zapisz  ⌘⏎", wybrana: true) { model.zapiszEdycje() }
                }
            }
            .padding(24)
        }
        .onAppear { DispatchQueue.main.async { pole = model.edycja?.id == nil && model.edycja?.zTrescia == true ? 1 : 0 } }
    }

    private var grupy: [String] {
        Array(Set(HistoriaSchowka.shared.ulubione.compactMap(\.grupa))).filter { $0 != model.edycja?.grupa }.sorted().prefix(6).map { $0 }
    }

    private func wartosc(_ pole: WritableKeyPath<ModelSchowka.Edycja, String>) -> Binding<String> {
        Binding(get: { model.edycja?[keyPath: pole] ?? "" }, set: { model.edycja?[keyPath: pole] = $0 })
    }

    private func wiersz(_ podpowiedz: String, _ tekst: Binding<String>) -> some View {
        TextField(podpowiedz, text: tekst)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - Dol: co mozna zrobic z wybranym

private struct StopkaSchowka: View {
    @ObservedObject var model: ModelSchowka
    let dzialania: SchowekOknoController

    var body: some View {
        let akcje = lista
        HStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                wiersz(akcje)
                wiersz(Array(akcje.prefix(5)))
                wiersz(Array(akcje.prefix(3)))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private struct Akcja: Identifiable {
        let klawisze: String
        let nazwa: String
        let wykonaj: () -> Void
        var id: String { klawisze }
    }

    private var lista: [Akcja] {
        guard model.edycja == nil, let w = model.wybrany else { return [] }
        let ile = model.doWklejenia.count
        if ile > 1 {
            return [Akcja(klawisze: "⏎", nazwa: "Wklej razem (\(ile))") { dzialania.wklej() },
                    Akcja(klawisze: "⌘C", nazwa: "Skopiuj razem") { dzialania.skopiuj() },
                    Akcja(klawisze: "⌘⌫", nazwa: "Usuń") { model.usun() }]
        }
        var wynik = [Akcja(klawisze: "⏎", nazwa: "Wklej") { dzialania.wklej() }]
        if w.rodzaj == .obraz {
            if w.tekstZObrazu != nil {
                wynik.append(Akcja(klawisze: "⇧⏎", nazwa: "Tekst z obrazu") { dzialania.wklej(samTekst: true) })
            }
        } else if w.maDane {
            wynik.append(Akcja(klawisze: "⇧⏎", nazwa: "Bez formatowania") { dzialania.wklej(samTekst: true) })
        }
        wynik.append(Akcja(klawisze: "⌘D", nazwa: w.przypiety ? "Z ulubionych" : "Do ulubionych") { model.przelaczUlubiony() })
        wynik.append(Akcja(klawisze: "spacja", nazwa: model.podglad ? "Wróć" : "Podgląd") { model.podglad.toggle() })
        if w.przypiety { wynik.append(Akcja(klawisze: "⌘E", nazwa: "Nazwij") { model.edytuj(w) }) }
        if w.rodzaj == .link { wynik.append(Akcja(klawisze: "⌘O", nazwa: "Otwórz") { dzialania.otworz() }) }
        wynik.append(Akcja(klawisze: "⇥", nazwa: model.kolumna == .historia ? "Ulubione" : "Historia") { model.zmienKolumne() })
        if model.kolumna == .historia { wynik.append(Akcja(klawisze: "⌘⌫", nazwa: "Usuń") { model.usun() }) }
        return wynik
    }

    private func wiersz(_ akcje: [Akcja]) -> some View {
        HStack(spacing: 4) {
            ForEach(akcje) { akcja in PrzyciskAkcji(klawisze: akcja.klawisze, nazwa: akcja.nazwa, wykonaj: akcja.wykonaj) }
        }
        .fixedSize()
    }
}

private struct PrzyciskAkcji: View {
    let klawisze: String
    let nazwa: String
    let wykonaj: () -> Void
    @State private var najazd = false

    var body: some View {
        Button(action: wykonaj) {
            HStack(spacing: 6) {
                Klawisz(klawisze)
                Text(nazwa).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.primary.opacity(0.8))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(najazd ? 0.09 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { najazd = $0 }
    }
}
