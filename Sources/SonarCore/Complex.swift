import Foundation

public struct Complex: Sendable, Equatable {
    public var re: Double
    public var im: Double
    public init(_ re: Double, _ im: Double) { self.re = re; self.im = im }
    public static let zero = Complex(0, 0)
    public static func polar(_ r: Double, _ theta: Double) -> Complex { Complex(r * cos(theta), r * sin(theta)) }
    public var magnitudeSquared: Double { re * re + im * im }
    public var magnitude: Double { magnitudeSquared.squareRoot() }
    public var phase: Double { atan2(im, re) }
    public var conjugate: Complex { Complex(re, -im) }
    public static func + (a: Complex, b: Complex) -> Complex { Complex(a.re + b.re, a.im + b.im) }
    public static func - (a: Complex, b: Complex) -> Complex { Complex(a.re - b.re, a.im - b.im) }
    public static func * (a: Complex, b: Complex) -> Complex { Complex(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re) }
    public static func * (a: Complex, s: Double) -> Complex { Complex(a.re * s, a.im * s) }
    public static func / (a: Complex, b: Complex) -> Complex {
        let d = b.magnitudeSquared
        return Complex((a.re * b.re + a.im * b.im) / d, (a.im * b.re - a.re * b.im) / d)
    }
}
