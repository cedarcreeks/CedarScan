import CedarScanKit
import Foundation

public enum Language: String, CaseIterable, Sendable {
    case en, es
    public var name: String { self == .en ? "English" : "Español" }
}

/// The app's words in English and Spanish. English unless the person chooses Spanish in the window (the choice is kept
/// in the defaults, under `languageKey`), whatever the Mac's language; an app that hosts the window can register its own
/// default for that key.
public enum Tx {
    /// The defaults key with the chosen language.
    public static let languageKey = "CedarScanLanguage"

    public static func language(in d: UserDefaults = .standard) -> Language {
        Language(rawValue: d.string(forKey: languageKey) ?? "") ?? .en
    }

    public static func t(_ key: String) -> String { t(key, in: .standard) }

    /// How the resolution picker names a step: for film, with the megapixels of a 35 mm frame (what people compare with
    /// a camera), and whether the pixels are interpolated (no more detail than the scanner's optics give).
    public static func resolutionLabel(_ r: Int, film: Bool, interpolated: Bool, in d: UserDefaults = .standard) -> String {
        var s = "\(r) \(t("ppi", in: d))"
        if film {
            let mp = ScanSettings.megapixels35mm(r)
            let f = NumberFormatter()
            f.locale = Locale(identifier: language(in: d) == .es ? "es_ES" : "en_US")
            f.minimumFractionDigits = mp < 10 ? 1 : 0
            f.maximumFractionDigits = mp < 10 ? 1 : 0
            f.usesGroupingSeparator = false
            s += " — \(f.string(from: NSNumber(value: mp)) ?? "") MP (35 mm)"
        }
        if interpolated { s += ", \(t("interpolated", in: d))" }
        return s
    }

    public static func t(_ key: String, in d: UserDefaults) -> String {
        let table = language(in: d) == .es ? es : en
        return table[key] ?? en[key] ?? key
    }

    /// «A», «A or B», «A, B or C»; in Spanish «o», and «u» before a word that sounds with o («Vista Previa u otro»).
    public static func orList(_ xs: [String], in d: UserDefaults = .standard) -> String {
        guard let last = xs.last else { return "" }
        if xs.count == 1 { return last }
        var conj = " or "
        if language(in: d) == .es {
            let l = last.lowercased()
            conj = l.hasPrefix("o") || l.hasPrefix("ho") ? " u " : " o "
        }
        return xs.dropLast().joined(separator: ", ") + conj + last
    }

    public static let en: [String: String] = [
        "searching": "Looking for the scanner…",
        "ready": "Ready",
        "noDriver": "Your Epson scanner is connected, but Epson's ICA driver is not installed.",
        "busy": "The scanner is busy: another program has it open, or it is finishing a scan that was stopped (it goes on to the end of its pass). Close the other program, or wait a few minutes, and press Try again. If it goes on, switch the scanner off and on.",
        "heldBy": "The scanner is open in %@. Close it there, or let it finish, and press Try again.",
        "holder.com.apple.Image_Capture": "Image Capture",
        "holder.com.apple.Preview": "Preview",
        "holder.com.cedarcreeks.CedarLabs": "CedarLabs",
        "holder.io.github.cedarcreeks.CedarScan": "another CedarScan",
        "hidden": "Your %@ is connected and its driver is installed, but macOS does not offer it: another program may have it open. Close it, or switch the scanner off and on, and press Try again.",
        "epsonScanner": "Epson scanner",
        "busyWait": "Wait: a preview or a scan is under way.",
        "notReady": "The scanner is not ready: press Try again.",
        "getDriver": "Get Epson's driver",
        "notConnected": "No scanner. Connect it by USB and switch it on.",
        "lost": "The scanner was switched off or unplugged. Switch it on and this window will find it again.",
        "retry": "Try again",
        "original": "Original",
        "source": "Document",
        "src.flatbed": "Flatbed (prints, documents)",
        "src.positiveFilm": "Positive film (slides)",
        "src.colorNegative": "Colour negative film",
        "src.bwNegative": "B&W negative film",
        "driver": "Driver",
        "driver.epson": "Epson",
        "driver.own": "CedarScan (experimental)",
        "own.inversion": "CedarScan's driver does not invert negatives: scan the film raw, or use Epson's driver.",
        "own.blackAndWhite": "CedarScan's driver has no black & white: choose greyscale, or use Epson's driver.",
        "own.corrections": "The adjustments are Epson's: turn them off, or use Epson's driver.",
        "own.tooWide": "At this resolution CedarScan's driver does not take the whole width of the glass: choose a lower one, draw a narrower area, or use Epson's driver.",
        "src.rawFilm": "Film, not inverted (raw)",
        "destination": "Destination",
        "imageType": "Image type",
        "it.color48": "48-bit colour",
        "it.color24": "24-bit colour",
        "it.gray16": "16-bit greyscale",
        "it.gray8": "8-bit greyscale",
        "it.blackAndWhite": "Black & white",
        "resolution": "Resolution",
        "interpolated": "interpolated",
        "about": "About",
        "language": "Language",
        "about.by": "by CedarLabs",
        "about.what": "For Epson scanners, through Epson's ICA driver; made with the Perfection V100 Photo. Not made by or affiliated with Epson.",
        "ppi": "ppi",
        "adjustments": "Adjustments (Epson)",
        "unsharp": "Unsharp mask",
        "descreen": "Descreening",
        "backlight": "Backlight correction",
        "dust": "Dust removal",
        "colorRestoration": "Colour restoration",
        "lvl.0": "None", "lvl.1": "Low", "lvl.2": "Medium", "lvl.3": "High",
        "ds.0": "None", "ds.1": "General", "ds.2": "Newspaper (85 lpi)", "ds.3": "Magazine (133 lpi)", "ds.4": "Fine print (175 lpi)",
        "file": "File",
        "folder": "Folder",
        "choose": "Choose…",
        "prefix": "Name",
        "start": "Start number",
        "format": "Format",
        "rotate": "Rotate",
        "rot.none": "No", "rot.left": "90° left", "rot.right": "90° right", "rot.upsideDown": "180°",
        "frames": "Frames",
        "margin": "Margin (mm)",
        "crop": "Frame crop",
        "frameOf": "Frame %d of %d",
        "include": "Include in the scan",
        "look.colourPositive": "Positive",
        "look.grayPositive": "B&W",
        "look.asScanned": "As scanned",
        "detail.hint": "Click a frame on the strip to see it here, large and positive. Its box puts it in or out of the scan.",
        "detail.note": "Quick positive for choosing: the scan converts the colours properly.",
        "prev": "Previous frame",
        "next": "Next frame",
        "crop.bordered": "Whole frame, with border",
        "crop.tight": "36 × 24 mm",
        "crop.help": "With border, each frame takes the film from gap to gap, so nothing of the picture is cut: crop it afterwards. 36 × 24 mm is the nominal frame; cameras expose a little more.",
        "all": "All",
        "none": "None",
        "preview": "Preview",
        "scan": "Scan",
        "cancel": "Cancel",
        "showInFinder": "Show in Finder",
        "remove": "Remove",
        "hint.film": "Preview, then click frames to choose them. Drag to add your own area.",
        "hint.flatbed": "Preview, then drag an area. Without one, the whole glass is scanned.",
        "previewing": "Previewing…",
        "scanning": "Scanning %d of %d…",
        "scanned": "Scanned: %d, in %@",
        "noFrames": "Choose at least one frame.",
        "framesFound": "%d frames found",
        "jpeg16": "JPEG holds 8 bits per channel: choose TIFF or PNG.",
    ]

    public static let es: [String: String] = [
        "searching": "Buscando el escáner…",
        "ready": "Listo",
        "noDriver": "Tu escáner Epson está conectado, pero falta el driver ICA de Epson.",
        "busy": "El escáner está ocupado: lo tiene abierto otro programa, o está terminando un escaneo que se paró (sigue hasta el final de su pasada). Cierra el otro programa, o espera unos minutos, y pulsa Reintentar. Si sigue, apaga y enciende el escáner.",
        "heldBy": "El escáner está abierto en %@. Ciérralo allí, o deja que termine, y pulsa Reintentar.",
        "holder.com.apple.Image_Capture": "Captura de Imagen",
        "holder.com.apple.Preview": "Vista Previa",
        "holder.com.cedarcreeks.CedarLabs": "CedarLabs",
        "holder.io.github.cedarcreeks.CedarScan": "otro CedarScan",
        "hidden": "Tu %@ está conectado y su driver instalado, pero macOS no lo ofrece: puede que lo tenga abierto otro programa. Ciérralo, o apaga y enciende el escáner, y pulsa Reintentar.",
        "epsonScanner": "escáner Epson",
        "busyWait": "Espera: hay una vista previa o un escaneo en curso.",
        "notReady": "El escáner no está listo: pulsa Reintentar.",
        "getDriver": "Descargar el driver de Epson",
        "notConnected": "No hay escáner. Conéctalo por USB y enciéndelo.",
        "lost": "El escáner se ha apagado o desconectado. Enciéndelo y esta ventana volverá a encontrarlo.",
        "retry": "Reintentar",
        "original": "Original",
        "source": "Documento",
        "src.flatbed": "Cristal (fotos, documentos)",
        "src.positiveFilm": "Película positiva (diapositivas)",
        "src.colorNegative": "Negativo color",
        "src.bwNegative": "Negativo blanco y negro",
        "driver": "Driver",
        "driver.epson": "Epson",
        "driver.own": "CedarScan (experimental)",
        "own.inversion": "El driver de CedarScan no invierte negativos: escanea la película en bruto, o usa el de Epson.",
        "own.blackAndWhite": "El driver de CedarScan no tiene blanco y negro puro: elige escala de grises, o usa el de Epson.",
        "own.corrections": "Los ajustes son de Epson: quítalos, o usa su driver.",
        "own.tooWide": "A esta resolución el driver de CedarScan no abarca todo el ancho del cristal: elige una menor, dibuja una zona más estrecha, o usa el de Epson.",
        "src.rawFilm": "Película sin invertir (en bruto)",
        "destination": "Destino",
        "imageType": "Tipo de imagen",
        "it.color48": "Color 48 bits",
        "it.color24": "Color 24 bits",
        "it.gray16": "Grises 16 bits",
        "it.gray8": "Grises 8 bits",
        "it.blackAndWhite": "Blanco y negro",
        "resolution": "Resolución",
        "interpolated": "interpolada",
        "about": "Acerca de",
        "language": "Idioma",
        "about.by": "de CedarLabs",
        "about.what": "Para escáneres Epson, con el driver ICA de Epson; hecha con el Perfection V100 Photo. No es de Epson ni está afiliada a Epson.",
        "ppi": "ppp",
        "adjustments": "Ajustes (Epson)",
        "unsharp": "Máscara de enfoque",
        "descreen": "Destramado",
        "backlight": "Corrección de contraluz",
        "dust": "Eliminación de polvo",
        "colorRestoration": "Restauración del color",
        "lvl.0": "Ninguna", "lvl.1": "Baja", "lvl.2": "Media", "lvl.3": "Alta",
        "ds.0": "Ninguno", "ds.1": "General", "ds.2": "Periódico (85 lpi)", "ds.3": "Revista (133 lpi)", "ds.4": "Impresión fina (175 lpi)",
        "file": "Archivo",
        "folder": "Carpeta",
        "choose": "Elegir…",
        "prefix": "Nombre",
        "start": "Número inicial",
        "format": "Formato",
        "rotate": "Girar",
        "rot.none": "No", "rot.left": "90° a la izquierda", "rot.right": "90° a la derecha", "rot.upsideDown": "180°",
        "frames": "Fotogramas",
        "margin": "Margen (mm)",
        "crop": "Recorte",
        "frameOf": "Fotograma %d de %d",
        "include": "Incluir en el escaneo",
        "look.colourPositive": "Positivo",
        "look.grayPositive": "B/N",
        "look.asScanned": "Tal cual",
        "detail.hint": "Haz clic en un fotograma de la tira para verlo aquí, grande y en positivo. Su casilla lo mete o lo saca del escaneo.",
        "detail.note": "Positivo rápido para elegir: el escaneo convierte bien los colores.",
        "prev": "Fotograma anterior",
        "next": "Fotograma siguiente",
        "crop.bordered": "Fotograma entero, con borde",
        "crop.tight": "36 × 24 mm",
        "crop.help": "Con borde, cada fotograma va de hueco a hueco de la película y no se corta nada de la imagen: recórtala después. 36 × 24 mm es el fotograma nominal; las cámaras exponen algo más.",
        "all": "Todos",
        "none": "Ninguno",
        "preview": "Vista previa",
        "scan": "Escanear",
        "cancel": "Cancelar",
        "showInFinder": "Mostrar en Finder",
        "remove": "Quitar",
        "hint.film": "Haz la vista previa y pulsa los fotogramas para elegirlos. Arrastra para añadir un área.",
        "hint.flatbed": "Haz la vista previa y arrastra un área. Sin área, se escanea todo el cristal.",
        "previewing": "Vista previa…",
        "scanning": "Escaneando %d de %d…",
        "scanned": "Escaneados: %d, en %@",
        "noFrames": "Elige al menos un fotograma.",
        "framesFound": "%d fotogramas encontrados",
        "jpeg16": "JPEG guarda 8 bits por canal: elige TIFF o PNG.",
    ]
}
