import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Karta „Telefon": kod do zeskanowania, lista telefonow i dwie decyzje o stalym dostepie.
struct UstawieniaTelefonu: View {
    @ObservedObject private var pilot = PilotMac.shared
    @State private var spozaDomu = Settings.pilotSpozaDomu
    @State private var nieUsypiaj = Settings.pilotNieUsypiaj

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let blad = pilot.blad {
                Label(blad, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.orange)
            }
            if !Permissions.screenRecordingGranted {
                karta {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.dashed.badge.record").font(.system(size: 20)).foregroundStyle(Color.orange)
                        Text("Bez zgody na nagrywanie ekranu telefon zobaczy listę okien, ale nie ich obraz.")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Włącz zgodę") {
                            if !Permissions.requestScreenRecording() { Permissions.openScreenRecordingSettings() }
                        }
                    }
                }
            }
            if let kod = pilot.kod { karta { parowanie(kod) } }
            if !pilot.telefony.isEmpty { karta { telefony } }
            karta {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle("Łącz się też poza domem", isOn: $spozaDomu)
                        .onChange(of: spozaDomu) { nowe in Settings.pilotSpozaDomu = nowe; pilot.odswiez() }
                    if spozaDomu, pilot.serwerMilczy {
                        Text("Serwer Klyo teraz nie odpowiada, więc telefon połączy się tylko w domowej sieci. Klyo Switcher próbuje dalej sam.")
                            .font(.caption).foregroundStyle(Color.orange).fixedSize(horizontal: false, vertical: true)
                    } else {
                        drobne("Obraz i klawisze są zaszyfrowane od telefonu do Maca. Serwer po drodze przekazuje dane, których nie umie odczytać.")
                    }
                    Toggle("Nie usypiaj Maca, gdy jest podłączony do zasilania", isOn: $nieUsypiaj)
                        .onChange(of: nieUsypiaj) { nowe in Settings.pilotNieUsypiaj = nowe; pilot.odswiez() }
                }
            }
        }
        .onAppear { if pilot.telefony.isEmpty { pilot.nowyKod() } }
        .onDisappear { pilot.zamknijKod() }
    }

    private func parowanie(_ kod: KodParowania) -> some View {
        HStack(alignment: .center, spacing: 22) {
            Image(nsImage: UstawieniaTelefonu.qr(kod.url.absoluteString))
                .interpolation(.none).resizable().frame(width: 196, height: 196).padding(12)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white))
            VStack(alignment: .leading, spacing: 10) {
                Text("Zeskanuj telefonem").font(.system(size: 16, weight: .bold))
                Text("Otwórz Klyo Pilot na iPhonie i skieruj aparat na ten kod.")
                    .fixedSize(horizontal: false, vertical: true)
                drobne("Kod działa raz. Co 5 minut zastępuje go nowy.")
                if !pilot.telefony.isEmpty { Button("Anuluj") { pilot.zamknijKod() } }
            }
            Spacer(minLength: 0)
        }
    }

    private var telefony: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(pilot.telefony) { telefon in
                let teraz = pilot.polaczone.contains(telefon.klucz)
                HStack(spacing: 11) {
                    Image(systemName: "iphone").font(.system(size: 19)).frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(telefon.nazwa).font(.system(size: 13, weight: .semibold))
                        Text(teraz ? "Połączony" : "Ostatnio: \(telefon.ostatnio.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(teraz ? Color.green : Color.secondary)
                    }
                    Spacer()
                    Button("Odłącz na stałe") { pilot.usun(telefon) }
                }
            }
            if pilot.kod == nil { Button("Dodaj telefon") { pilot.nowyKod() } }
        }
    }

    private func drobne(_ tekst: String) -> some View {
        Text(tekst).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func karta<T: View>(@ViewBuilder _ tresc: () -> T) -> some View {
        tresc().frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    static func qr(_ tekst: String) -> NSImage {
        let filtr = CIFilter.qrCodeGenerator()
        filtr.message = Data(tekst.utf8)
        filtr.correctionLevel = "M"
        guard let maly = filtr.outputImage else { return NSImage() }
        let duzy = maly.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = CIContext().createCGImage(duzy, from: duzy.extent) else { return NSImage() }
        return NSImage(cgImage: cg, size: duzy.extent.size)
    }
}
