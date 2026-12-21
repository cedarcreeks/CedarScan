import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// The resolutions Epson Scan offered above the optical one: for the V100, 6400, 9600 and 12800 ppi in Epson's
/// specifications. When a unit is selected Epson's ICA driver lists up to 4800; when scanning it accepts every resolution
/// up to 9600 (its finer steps), so 6400 and 9600 go to the driver, and what is beyond it (12800) CedarScan makes by
/// scanning at the base resolution and enlarging the file ×2, ×3 or ×4 (Lanczos, vImage). More pixels, not more detail.
public enum Upsampling {
    public static let resolutions = [6400, 9600, 12800]

    /// What CedarScan scans at before enlarging: the model's optical resolution when it is known and the driver offers it
    /// (3200 on the V100), else the driver's highest.
    public static func base(supported: [Int], optical: Int?) -> Int? {
        if let o = optical, supported.contains(o) { return o }
        return supported.max()
    }

    /// The enlargement for `resolution`: 2, 3 or 4 when it is above everything the driver offers and a whole multiple of
    /// the base; nil otherwise (a 6400 ppi scanner gets 12800 as ×2, not 9600 as ×1.5; a 1200 ppi one gets none).
    public static func factor(resolution: Int, supported: [Int], optical: Int?) -> Int? {
        guard resolutions.contains(resolution), !supported.contains(resolution), let top = supported.max(), resolution > top,
              let b = base(supported: supported, optical: optical), resolution % b == 0 else { return nil }
        let f = resolution / b
        return (2...4).contains(f) ? f : nil
    }

    /// Enlarges the image file in place by `factor`, keeping its format, bit depth, channels and colour profile, and
    /// records `ppi` as its resolution. 8 and 16 bits per channel; not 1-bit black & white.
    public static func enlarge(_ url: URL, factor: Int, ppi: Int) throws {
        guard factor > 1 else { return }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(src),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let data = img.dataProvider?.data as Data? else {
            throw ScanError.invalid("cannot read \(url.lastPathComponent) to enlarge it")
        }
        let bpc = img.bitsPerComponent
        guard bpc == 8 || bpc == 16, img.bitsPerPixel % bpc == 0 else {
            throw ScanError.invalid("\(bpc)-bit images are not enlarged")
        }
        let ch = img.bitsPerPixel / bpc, w = img.width, h = img.height, W = w * factor, H = h * factor
        let bytes = bpc / 8
        // 16-bit samples as the file has them: big-endian unless the image says little
        let little = img.bitmapInfo.contains(.byteOrder16Little)
        var out = Data(count: W * H * ch * bytes)
        try data.withUnsafeBytes { (srcRaw: UnsafeRawBufferPointer) in
            try out.withUnsafeMutableBytes { (dstRaw: UnsafeMutableRawBufferPointer) in
                for c in 0..<ch {
                    // one channel, deinterleaved into a host-order plane
                    var plane = [UInt8](repeating: 0, count: w * h * bytes)
                    plane.withUnsafeMutableBytes { p in
                        for y in 0..<h {
                            let row = y * img.bytesPerRow
                            for x in 0..<w {
                                let o = row + (x * ch + c) * bytes
                                if bytes == 1 { p[y * w + x] = srcRaw[o] } else {
                                    let raw = srcRaw.loadUnaligned(fromByteOffset: o, as: UInt16.self)
                                    p.storeBytes(of: little ? UInt16(littleEndian: raw) : UInt16(bigEndian: raw),
                                                 toByteOffset: (y * w + x) * 2, as: UInt16.self)
                                }
                            }
                        }
                    }
                    var big = [UInt8](repeating: 0, count: W * H * bytes)
                    let err: vImage_Error = plane.withUnsafeMutableBytes { sp in
                        big.withUnsafeMutableBytes { dp in
                            var s = vImage_Buffer(data: sp.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w),
                                                  rowBytes: w * bytes)
                            var d = vImage_Buffer(data: dp.baseAddress, height: vImagePixelCount(H), width: vImagePixelCount(W),
                                                  rowBytes: W * bytes)
                            let flags = vImage_Flags(kvImageHighQualityResampling | kvImageEdgeExtend)
                            return bytes == 1 ? vImageScale_Planar8(&s, &d, nil, flags) : vImageScale_Planar16U(&s, &d, nil, flags)
                        }
                    }
                    guard err == kvImageNoError else { throw ScanError.invalid("could not enlarge \(url.lastPathComponent) (vImage \(err))") }
                    // back into the interleaved image, in the file's byte order
                    big.withUnsafeBytes { p in
                        for i in 0..<(W * H) {
                            let o = (i * ch + c) * bytes
                            if bytes == 1 { dstRaw[o] = p[i] } else {
                                let v = p.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)
                                dstRaw.storeBytes(of: little ? v.littleEndian : v.bigEndian, toByteOffset: o, as: UInt16.self)
                            }
                        }
                    }
                }
            }
        }
        guard let provider = CGDataProvider(data: out as CFData), let space = img.colorSpace,
              let enlarged = CGImage(width: W, height: H, bitsPerComponent: bpc, bitsPerPixel: img.bitsPerPixel,
                                     bytesPerRow: W * ch * bytes, space: space, bitmapInfo: img.bitmapInfo, provider: provider,
                                     decode: nil, shouldInterpolate: false, intent: img.renderingIntent) else {
            throw ScanError.invalid("could not build the enlarged \(url.lastPathComponent)")
        }
        var props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        props[kCGImagePropertyDPIWidth] = ppi
        props[kCGImagePropertyDPIHeight] = ppi
        props[kCGImagePropertyPixelWidth] = nil
        props[kCGImagePropertyPixelHeight] = nil
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFXResolution] = ppi
            tiff[kCGImagePropertyTIFFYResolution] = ppi
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).enlarging")
        guard let dst = CGImageDestinationCreateWithURL(tmp as CFURL, type, 1, nil) else {
            throw ScanError.invalid("cannot write \(tmp.lastPathComponent)")
        }
        CGImageDestinationAddImage(dst, enlarged, props as CFDictionary)
        guard CGImageDestinationFinalize(dst) else {
            try? FileManager.default.removeItem(at: tmp)
            throw ScanError.invalid("cannot write the enlarged \(url.lastPathComponent)")
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }
}
