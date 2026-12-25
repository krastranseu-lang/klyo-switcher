import CoreMedia
import Foundation

/// Sklada klatki z sieci w probki, ktore telefon pokazuje sprzetowym dekoderem.
struct SkladaczKlatek {
    private var opis: CMVideoFormatDescription?

    /// `nil`, gdy klatki nie da sie jeszcze pokazac, bo ogladanie zaczyna sie od kluczowej.
    mutating func probka(_ klatka: KlatkaPilota) -> CMSampleBuffer? {
        if !klatka.parametry.isEmpty { opis = SkladaczKlatek.opis(klatka.parametry) }
        guard let opis, !klatka.dane.isEmpty else { return nil }
        var blok: CMBlockBuffer?
        let ile = klatka.dane.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: ile, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: ile,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blok) == noErr,
              let blok, klatka.dane.withUnsafeBytes({
                  CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: blok, offsetIntoDestination: 0, dataLength: ile)
              }) == noErr else { return nil }
        var probka: CMSampleBuffer?, rozmiar = ile
        var czas = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                      decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: blok, formatDescription: opis, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &czas, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &rozmiar, sampleBufferOut: &probka) == noErr, let probka else { return nil }
        // Pokaz od razu: na ekranie na zywo kazda milisekunda czekania to opoznienie.
        if let dodatki = CMSampleBufferGetSampleAttachmentsArray(probka, createIfNecessary: true) as? [NSMutableDictionary] {
            dodatki.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return probka
    }

    private static func opis(_ parametry: [Data]) -> CMVideoFormatDescription? {
        let pamiec = parametry.map { p -> UnsafeMutablePointer<UInt8> in
            let m = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, p.count))
            p.copyBytes(to: m, count: p.count)
            return m
        }
        defer { pamiec.forEach { $0.deallocate() } }
        var nowy: CMVideoFormatDescription?
        let stan = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: nil, parameterSetCount: parametry.count, parameterSetPointers: pamiec.map { UnsafePointer($0) },
            parameterSetSizes: parametry.map(\.count), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &nowy)
        return stan == noErr ? nowy : nil
    }
}
