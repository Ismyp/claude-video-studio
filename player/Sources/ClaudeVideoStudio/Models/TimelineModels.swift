import Foundation

struct RectSpec: Codable, Sendable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
}

struct KameraBoxSpec: Codable, Sendable, Equatable {
    var ziel: RectSpec
    var radius: Double
    var quelle_ausschnitt: RectSpec
    var gespiegelt: Bool

    static let standard = KameraBoxSpec(
        ziel: RectSpec(x: 1476, y: 740, w: 400, h: 300),
        radius: 24,
        quelle_ausschnitt: RectSpec(x: 960, y: 120, w: 1920, h: 1440),
        gespiegelt: false
    )
}

struct BuehneSpec: Codable, Sendable, Equatable {
    var hg_bild: String?
    var fenster_rect: RectSpec
    var fenster_radius: Double
    var k_szene_ganz: Bool
    var gleiten_s: Double

    static let standard = BuehneSpec(
        hg_bild: nil,
        fenster_rect: RectSpec(x: 86, y: 48, w: 1748, h: 984),
        fenster_radius: 18,
        k_szene_ganz: false,
        gleiten_s: 0.22
    )
}

struct SchnittStueck: Codable, Sendable, Identifiable, Equatable {
    var id: Int
    var dst_a: Double
    var dst_b: Double
    var src_a: Double
    var src_b: Double
    var text: String
    // Ton live aus der Rohaufnahme (Quellzeit in stimme_datei) und optionales Bett (Musik+SFX)
    var ton_a: Double?
    var ton_b: Double?
    var bett_a: Double?
}

struct TimelineSegment: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var t0: Double
    var t1: Double
    var zustand: String              // "voll" | "klein" | "randlos" | "fenster" | "voll_karte"
    var datei: String?
    var art: String                  // "karte" | "film" | "animation" | "bild" | "kamera"
    var src_t0: Double
    var src_rate: Double
    var clip_dauer: Double
    var zeit_punkte: [[Double]]
    var satz_nr: Int
    var kapitel: String
    var hinweis: String
    var locked: Bool
    var kamera_zoom: Double?
    var uebergang: String?           // "licht" | "fokus" | "wisch" | "zoom" | nil
    var uebergang_s: Double?         // Standard 0.38 s
    var kamera_position: String?     // "links" | "rechts" | nil

    var dauer: Double { max(0, t1 - t0) }

    enum CodingKeys: String, CodingKey {
        case id, t0, t1, zustand, datei, art, src_t0, src_rate, clip_dauer
        case zeit_punkte, satz_nr, kapitel, hinweis, locked
        case kamera_zoom, uebergang, uebergang_s, kamera_position
    }

    init(
        id: String,
        t0: Double,
        t1: Double,
        zustand: String = "voll",
        datei: String? = nil,
        art: String = "kamera",
        src_t0: Double = 0,
        src_rate: Double = 1.0,
        clip_dauer: Double = 0,
        zeit_punkte: [[Double]] = [],
        satz_nr: Int = 0,
        kapitel: String = "",
        hinweis: String = "",
        locked: Bool = false,
        kamera_zoom: Double? = nil,
        uebergang: String? = nil,
        uebergang_s: Double? = nil,
        kamera_position: String? = nil
    ) {
        self.id = id
        self.t0 = t0
        self.t1 = t1
        self.zustand = zustand
        self.datei = datei
        self.art = art
        self.src_t0 = src_t0
        self.src_rate = src_rate
        self.clip_dauer = clip_dauer
        self.zeit_punkte = zeit_punkte
        self.satz_nr = satz_nr
        self.kapitel = kapitel
        self.hinweis = hinweis
        self.locked = locked
        self.kamera_zoom = kamera_zoom
        self.uebergang = uebergang
        self.uebergang_s = uebergang_s
        self.kamera_position = kamera_position
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        t0 = try c.decode(Double.self, forKey: .t0)
        t1 = try c.decode(Double.self, forKey: .t1)
        zustand = try c.decodeIfPresent(String.self, forKey: .zustand) ?? "voll"
        datei = try c.decodeIfPresent(String.self, forKey: .datei)
        art = try c.decodeIfPresent(String.self, forKey: .art) ?? "kamera"
        src_t0 = try c.decodeIfPresent(Double.self, forKey: .src_t0) ?? 0.0
        src_rate = try c.decodeIfPresent(Double.self, forKey: .src_rate) ?? 1.0
        clip_dauer = try c.decodeIfPresent(Double.self, forKey: .clip_dauer) ?? 0.0
        zeit_punkte = try c.decodeIfPresent([[Double]].self, forKey: .zeit_punkte) ?? []
        satz_nr = try c.decodeIfPresent(Int.self, forKey: .satz_nr) ?? 0
        kapitel = try c.decodeIfPresent(String.self, forKey: .kapitel) ?? ""
        hinweis = try c.decodeIfPresent(String.self, forKey: .hinweis) ?? ""
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        kamera_zoom = try c.decodeIfPresent(Double.self, forKey: .kamera_zoom)
        uebergang = try c.decodeIfPresent(String.self, forKey: .uebergang)
        uebergang_s = try c.decodeIfPresent(Double.self, forKey: .uebergang_s)
        kamera_position = try c.decodeIfPresent(String.self, forKey: .kamera_position)
    }
}

struct SatzEintrag: Codable, Sendable, Identifiable, Equatable {
    var nr: Int
    var t0: Double
    var t1: Double
    var modus: String
    var kapitel: String
    var text: String
    var id: Int { nr }

    enum CodingKeys: String, CodingKey { case nr, t0, t1, modus, kapitel, text }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nr = try c.decode(Int.self, forKey: .nr)
        t0 = try c.decode(Double.self, forKey: .t0)
        t1 = try c.decode(Double.self, forKey: .t1)
        modus = try c.decodeIfPresent(String.self, forKey: .modus) ?? "GROSS"
        kapitel = try c.decodeIfPresent(String.self, forKey: .kapitel) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

struct KapitelEintrag: Codable, Sendable, Identifiable, Equatable {
    var titel: String
    var t0: Double
    var id: String { "\(t0)_\(titel)" }
}

struct PruefEreignis: Codable, Sendable, Identifiable, Equatable {
    var t: Double
    var schwere: String          // "fail" | "warn" | "ok"
    var typ: String
    var text: String
    var id: String { "\(t)_\(typ)_\(text)" }
}

struct PruefBericht: Codable, Sendable, Equatable {
    var ok: Bool
    var fehler_anzahl: Int
    var warnungen_anzahl: Int
    var gepruefte_segmente: Int
    var ereignisse: [PruefEreignis]
}

struct WortEintrag: Sendable, Equatable, Identifiable {
    let idx: Int
    let t0: Double
    let t1: Double
    let wort: String
    var id: Int { idx }
}

struct StudioTimeline: Codable, Sendable {
    var version: Int
    var projekt: String
    var projekt_pfad: String
    var titel: String
    var fps: Int
    var breite: Int
    var hoehe: Int
    var dauer: Double
    var tempo: Double
    var woerter_quelle: String
    var kamera_datei: String
    var kamera_vorschau: String?     // Schnelle Arbeitskopie für den Player; Export nutzt IMMER kamera_datei
    var audio_datei: String?
    var stimme_datei: String?
    var bett_datei: String?
    var lippensync_offset_s: Double
    var kamera_box: KameraBoxSpec
    var buehne: BuehneSpec
    var schnitt_stuecke: [SchnittStueck]
    var segmente: [TimelineSegment]
    var saetze: [SatzEintrag]
    var kapitel: [KapitelEintrag]
    var woerter: [[AnyCodableValue]]
    var schema_warnungen: [String]?
    var pruefung: PruefBericht?

    enum CodingKeys: String, CodingKey {
        case version, projekt, projekt_pfad, titel, fps, breite, hoehe, dauer, tempo
        case woerter_quelle, kamera_datei, kamera_vorschau, audio_datei, stimme_datei, bett_datei
        case lippensync_offset_s, kamera_box, buehne
        case schnitt_stuecke, segmente, saetze, kapitel, woerter, schema_warnungen, pruefung
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        projekt = try c.decodeIfPresent(String.self, forKey: .projekt) ?? "Projekt"
        projekt_pfad = try c.decodeIfPresent(String.self, forKey: .projekt_pfad) ?? "."
        titel = try c.decodeIfPresent(String.self, forKey: .titel) ?? projekt
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        breite = try c.decodeIfPresent(Int.self, forKey: .breite) ?? 1920
        hoehe = try c.decodeIfPresent(Int.self, forKey: .hoehe) ?? 1080
        dauer = try c.decode(Double.self, forKey: .dauer)
        tempo = try c.decodeIfPresent(Double.self, forKey: .tempo) ?? 1.0
        woerter_quelle = try c.decodeIfPresent(String.self, forKey: .woerter_quelle) ?? "whisper"
        kamera_datei = try c.decode(String.self, forKey: .kamera_datei)
        kamera_vorschau = try c.decodeIfPresent(String.self, forKey: .kamera_vorschau)
        audio_datei = try c.decodeIfPresent(String.self, forKey: .audio_datei)
        stimme_datei = try c.decodeIfPresent(String.self, forKey: .stimme_datei)
        bett_datei = try c.decodeIfPresent(String.self, forKey: .bett_datei)
        lippensync_offset_s = try c.decodeIfPresent(Double.self, forKey: .lippensync_offset_s) ?? 0.0
        kamera_box = try c.decodeIfPresent(KameraBoxSpec.self, forKey: .kamera_box) ?? .standard
        buehne = try c.decodeIfPresent(BuehneSpec.self, forKey: .buehne) ?? .standard
        schnitt_stuecke = try c.decodeIfPresent([SchnittStueck].self, forKey: .schnitt_stuecke) ?? []
        segmente = try c.decodeIfPresent([TimelineSegment].self, forKey: .segmente) ?? []
        saetze = try c.decodeIfPresent([SatzEintrag].self, forKey: .saetze) ?? []
        kapitel = try c.decodeIfPresent([KapitelEintrag].self, forKey: .kapitel) ?? []
        woerter = try c.decodeIfPresent([[AnyCodableValue]].self, forKey: .woerter) ?? []
        schema_warnungen = try c.decodeIfPresent([String].self, forKey: .schema_warnungen)
        pruefung = try c.decodeIfPresent(PruefBericht.self, forKey: .pruefung)
    }

    func geparsteWoerter() -> [WortEintrag] {
        woerter.enumerated().compactMap { idx, row in
            guard row.count >= 3,
                  let t0 = row[0].doubleValue,
                  let t1 = row[1].doubleValue,
                  let w = row[2].stringValue else { return nil }
            return WortEintrag(idx: idx, t0: t0, t1: t1, wort: w)
        }
    }

    /// Löst relative Pfade immer portabel gegen den tatsächlichen Projektordner auf.
    func url(fuerRelativ pfad: String, projektBasis: URL? = nil) -> URL {
        if pfad.hasPrefix("/") {
            return URL(fileURLWithPath: pfad)
        }
        if let basis = projektBasis {
            let candidate = basis.appendingPathComponent(pfad)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let fallback = URL(fileURLWithPath: projekt_pfad).appendingPathComponent(pfad)
        if FileManager.default.fileExists(atPath: fallback.path) {
            return fallback
        }
        return (projektBasis ?? URL(fileURLWithPath: projekt_pfad)).appendingPathComponent(pfad)
    }
}

enum AnyCodableValue: Codable, Sendable, Equatable {
    case double(Double)
    case string(String)
    case int(Int)
    case bool(Bool)
    case null

    var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let s): return s
        default: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .int(let i): try c.encode(i)
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        }
    }
}

struct StudioNotiz: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var zeit: Double
    var satz_nr: Int?
    var satz_text: String
    var wort: String
    var zustand: String
    var segment_id: String
    var datei: String?
    var text: String
    var erledigt: Bool
    var erstellt: String
}

enum TimeFormatter {
    static func mmss(_ seconds: Double) -> String {
        let s = max(0, seconds)
        let mins = Int(s) / 60
        let rem = s - Double(mins * 60)
        return String(format: "%d:%05.2f", mins, rem)
    }
}
