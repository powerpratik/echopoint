import Accelerate

/// Thin wrapper over vDSP's complex DFT. Not thread-safe; give each thread its own instance.
public final class ComplexDFT {
    public let count: Int
    private let setup: vDSP_DFT_Setup

    public init(count: Int, inverse: Bool) {
        guard let s = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(count), inverse ? .INVERSE : .FORWARD) else {
            preconditionFailure("unsupported DFT size \(count)")
        }
        setup = s
        self.count = count
    }

    deinit { vDSP_DFT_DestroySetup(setup) }

    public func transform(real: [Float], imag: [Float]) -> (real: [Float], imag: [Float]) {
        precondition(real.count == count && imag.count == count)
        var outR = [Float](repeating: 0, count: count)
        var outI = [Float](repeating: 0, count: count)
        real.withUnsafeBufferPointer { rp in
            imag.withUnsafeBufferPointer { ip in
                outR.withUnsafeMutableBufferPointer { orp in
                    outI.withUnsafeMutableBufferPointer { oip in
                        vDSP_DFT_Execute(setup, rp.baseAddress!, ip.baseAddress!, orp.baseAddress!, oip.baseAddress!)
                    }
                }
            }
        }
        return (outR, outI)
    }
}
