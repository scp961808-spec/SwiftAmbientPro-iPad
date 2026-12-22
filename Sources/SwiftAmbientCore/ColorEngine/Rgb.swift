import Foundation

public struct Rgb: Codable, Equatable, Hashable {
    public let r: Int
    public let g: Int
    public let b: Int

    public init(_ r: Int, _ g: Int, _ b: Int) {
        self.r = r
        self.g = g
        self.b = b
    }

    public func clamped() -> Rgb {
        Rgb(
            max(0, min(255, r)),
            max(0, min(255, g)),
            max(0, min(255, b))
        )
    }

    public func scaled(_ level: Double) -> Rgb {
        let factor = level.isFinite ? max(0.0, min(1.0, level)) : 0.0
        let c = clamped()
        return Rgb(
            max(0, min(255, Int((Double(c.r) * factor).rounded()))),
            max(0, min(255, Int((Double(c.g) * factor).rounded()))),
            max(0, min(255, Int((Double(c.b) * factor).rounded())))
        )
    }

    public var hexString: String {
        let c = clamped()
        return String(format: "#%02X%02X%02X", c.r, c.g, c.b)
    }
}

public struct Oklab: Equatable {
    public let l: Double
    public let a: Double
    public let b: Double

    public init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }
}

public enum ColorMath {
    public static func srgbToLinear(_ v: Int) -> Double {
        let s = Double(max(0, min(255, v))) / 255.0
        return s <= 0.04045 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
    }

    public static func linearToSrgb(_ v: Double) -> Int {
        let x = v.isFinite ? max(0.0, min(1.0, v)) : 0.0
        let s = x <= 0.0031308 ? (12.92 * x) : (1.055 * pow(x, 1.0 / 2.4) - 0.055)
        return max(0, min(255, Int((s * 255.0).rounded())))
    }

    public static func rgbToOklab(_ rgb: Rgb) -> Oklab {
        let r = srgbToLinear(rgb.r)
        let g = srgbToLinear(rgb.g)
        let b = srgbToLinear(rgb.b)

        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let l_ = pow(max(0.0, l), 1.0 / 3.0)
        let m_ = pow(max(0.0, m), 1.0 / 3.0)
        let s_ = pow(max(0.0, s), 1.0 / 3.0)

        return Oklab(
            l: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    public static func oklabToRgb(_ lab: Oklab) -> Rgb {
        let l_ = lab.l + 0.3963377774 * lab.a + 0.2158037573 * lab.b
        let m_ = lab.l - 0.1055613458 * lab.a - 0.0638541728 * lab.b
        let s_ = lab.l - 0.0894841775 * lab.a - 1.2914855480 * lab.b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        return Rgb(linearToSrgb(r), linearToSrgb(g), linearToSrgb(b))
    }

    /// Oklch hue-preserving interpolation avoiding muddy gray midpoints.
    public static func lerpOklab(_ a: Rgb, _ b: Rgb, t: Double) -> Rgb {
        let u = t.isFinite ? max(0.0, min(1.0, t)) : 0.0
        let la = rgbToOklab(a)
        let lb = rgbToOklab(b)
        let ca = sqrt(la.a * la.a + la.b * la.b)
        let cb = sqrt(lb.a * lb.a + lb.b * lb.b)
        let l = la.l + (lb.l - la.l) * u
        let c = ca + (cb - ca) * u
        if ca < 0.002 || cb < 0.002 {
            return oklabToRgb(
                Oklab(
                    l: l,
                    a: la.a + (lb.a - la.a) * u,
                    b: la.b + (lb.b - la.b) * u
                )
            )
        }
        let ha = atan2(la.b, la.a)
        let hb = atan2(lb.b, lb.a)
        var dh = hb - ha
        while dh > .pi { dh -= 2.0 * .pi }
        while dh < -.pi { dh += 2.0 * .pi }
        let h = ha + dh * u
        return oklabToRgb(Oklab(l: l, a: c * cos(h), b: c * sin(h)))
    }

    public static func hsvToRgb(hueDeg: Double, sat: Double, value: Double) -> Rgb {
        let h = ((hueDeg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let s = max(0.0, min(1.0, sat))
        let v = max(0.0, min(1.0, value))
        let c = v * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let r1: Double
        let g1: Double
        let b1: Double
        if h < 60 {
            (r1, g1, b1) = (c, x, 0.0)
        } else if h < 120 {
            (r1, g1, b1) = (x, c, 0.0)
        } else if h < 180 {
            (r1, g1, b1) = (0.0, c, x)
        } else if h < 240 {
            (r1, g1, b1) = (0.0, x, c)
        } else if h < 300 {
            (r1, g1, b1) = (x, 0.0, c)
        } else {
            (r1, g1, b1) = (c, 0.0, x)
        }
        return Rgb(
            max(0, min(255, Int(((r1 + m) * 255.0).rounded()))),
            max(0, min(255, Int(((g1 + m) * 255.0).rounded()))),
            max(0, min(255, Int(((b1 + m) * 255.0).rounded())))
        )
    }

    public static func rgbToHsv(_ rgb: Rgb) -> (h: Double, s: Double, v: Double) {
        let c = rgb.clamped()
        let r = Double(c.r) / 255.0
        let g = Double(c.g) / 255.0
        let b = Double(c.b) / 255.0
        let hi = max(r, max(g, b))
        let lo = min(r, min(g, b))
        let delta = hi - lo
        var hue = 0.0
        if delta >= 1e-6 {
            if hi == r {
                hue = 60.0 * ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if hi == g {
                hue = 60.0 * ((b - r) / delta + 2.0)
            } else {
                hue = 60.0 * ((r - g) / delta + 4.0)
            }
        }
        hue = (hue + 360.0).truncatingRemainder(dividingBy: 360.0)
        return (hue, hi > 0 ? delta / hi : 0.0, hi)
    }

    public static func smoothstep(_ t: Double) -> Double {
        let x = max(0.0, min(1.0, t))
        return x * x * (3.0 - 2.0 * x)
    }

    public static func cubicBezier1D(_ t: Double, p1: Double, p2: Double) -> Double {
        let u = max(0.0, min(1.0, t))
        let inv = 1.0 - u
        return 3.0 * inv * inv * u * p1 + 3.0 * inv * u * u * p2 + u * u * u
    }

    public static func wrapPhase(_ p: Double) -> Double {
        guard p.isFinite else { return 0.0 }
        return p - floor(p)
    }
}

public enum WavePalette {
    public static func at(_ colors: [Rgb], phase: Double) -> Rgb {
        guard colors.count >= 3 else {
            return colors.first ?? Rgb(0, 0, 0)
        }
        let p = ColorMath.wrapPhase(phase)
        let pos = p * Double(colors.count)
        let i = min(Int(floor(pos)), colors.count - 1)
        let t = pos - Double(i)
        let u = ColorMath.smoothstep(t)
        return ColorMath.lerpOklab(colors[i], colors[(i + 1) % colors.count], t: u)
    }
}
