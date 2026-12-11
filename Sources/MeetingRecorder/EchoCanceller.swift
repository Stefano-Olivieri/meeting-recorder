import Accelerate
import Foundation

/// FFT complessa in-place con buffer separati.
private final class FFT {
    let n: Int
    private let fwd: vDSP_DFT_Setup
    private let inv: vDSP_DFT_Setup
    private let zeros: [Float]
    private var scratch: [Float]

    init(_ n: Int) {
        self.n = n
        fwd = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
        inv = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE)!
        zeros = [Float](repeating: 0, count: n)
        scratch = zeros
    }
    deinit { vDSP_DFT_DestroySetup(fwd); vDSP_DFT_DestroySetup(inv) }

    func forward(_ x: [Float], _ re: inout [Float], _ im: inout [Float]) {
        vDSP_DFT_Execute(fwd, x, zeros, &re, &im)
    }
    /// Parte reale dell'inversa, normalizzata.
    func inverse(_ re: [Float], _ im: [Float], _ out: inout [Float]) {
        vDSP_DFT_Execute(inv, re, im, &out, &scratch)
        var s = 1 / Float(n)
        vDSP_vsmul(out, 1, &s, &out, 1, vDSP_Length(n))
    }
}

/// Toglie dal microfono le voci degli altri uscite dalle casse, usando la traccia
/// di Teams come riferimento: filtro adattivo di Kalman in frequenza, a blocchi,
/// seguito da un'attenuazione del residuo.
enum EchoCanceller {
    static let rate = 16_000
    static var verbose = false
    private static let hop = 512
    private static let partitions = 10  // 320 ms di riverbero

    static func process(mic: [Float], reference: [Float]) -> [Float] {
        guard mic.count > rate, reference.contains(where: { abs($0) > 1e-4 }) else { return mic }
        guard let delay = estimateDelay(mic: mic, reference: reference) else { return mic }  // nessun eco (cuffie)
        return cancel(mic: mic, reference: reference, delay: delay - 160)
    }

    /// Ritardo dell'eco in campioni, o nil se le due tracce non sono correlate.
    static func estimateDelay(mic: [Float], reference: [Float]) -> Int? {
        let n = 32_768, span = 16_384
        let fft = FFT(n)
        var sumR = [Float](repeating: 0, count: n), sumI = sumR
        var xr = sumR, xi = sumR, dr = sumR, di = sumR
        var used = 0
        let total = min(mic.count, reference.count)
        // Fino a 200 finestre sparse su tutta la call.
        let step = max(span, (total - span) / 200)
        var pos = 0
        while pos + span <= total {
            defer { pos += step }
            let r = reference[pos..<pos + span], m = mic[pos..<pos + span]
            guard vDSP.rootMeanSquare(r) > 0.003, vDSP.rootMeanSquare(m) > 1e-5 else { continue }
            let pad = [Float](repeating: 0, count: n - span)
            fft.forward(Array(r) + pad, &xr, &xi)
            fft.forward(Array(m) + pad, &dr, &di)
            for k in 0..<n {
                let a = dr[k] * xr[k] + di[k] * xi[k]
                let b = di[k] * xr[k] - dr[k] * xi[k]
                let mag = sqrt(a * a + b * b) + 1e-12
                sumR[k] += a / mag
                sumI[k] += b / mag
            }
            used += 1
        }
        guard used > 0 else { return nil }
        var corr = [Float](repeating: 0, count: n)
        fft.inverse(sumR, sumI, &corr)
        // Cerco fra -50 ms e +600 ms (casse Bluetooth).
        var best = 0, bestV: Float = 0, energy: Float = 0, count: Float = 0
        for lag in -800...9600 {
            let v = abs(corr[(lag + n) % n])
            energy += v * v
            count += 1
            if v > bestV { bestV = v; best = lag }
        }
        let noise = sqrt(energy / count) + 1e-12
        if verbose { print("picco/rumore:", bestV / noise, "finestre:", used) }
        return bestV / noise > 22 ? best : nil
    }

    private static func cancel(mic: [Float], reference: [Float], delay: Int) -> [Float] {
        let n = hop * 2, fft = FFT(n)
        let zero = [Float](repeating: 0, count: n)
        var Xr = [[Float]](repeating: zero, count: partitions), Xi = Xr
        var Wr = Xr, Wi = Xr
        var P = [[Float]](repeating: [Float](repeating: 1, count: n), count: partitions)
        var noise = [Float](repeating: 1e-3, count: n)
        var out = [Float](repeating: 0, count: mic.count)
        var xBlock = zero, yr = zero, yi = zero, y = zero, er = zero, ei = zero
        var gr = zero, gi = zero, g = zero
        let a: Float = 0.9995
        var head = 0
        var tail = [Float](repeating: 0, count: hop)

        // Attenuazione del residuo: finestra di Hann con sovrapposizione del 50%.
        let window = (0..<n).map { sin(Float.pi * (Float($0) + 0.5) / Float(n)) }
        var prevE = [Float](repeating: 0, count: hop), prevY = prevE
        var sE = zero, sY = zero, leak = [Float](repeating: 0.1, count: n)
        var lr = zero, li = zero, fr = zero, fi = zero

        func ref(_ i: Int) -> Float {
            let j = i - delay
            return j >= 0 && j < reference.count ? reference[j] : 0
        }

        // Primo giro di rodaggio sui primi 40 s: così il filtro è già adattato dalla prima parola.
        var warmingUp = true
        let warmUpEnd = min(mic.count, rate * 40)
        var pos = 0
        while pos < mic.count {
            if warmingUp, pos + hop >= warmUpEnd {
                warmingUp = false
                pos = 0
                for i in 0..<n { xBlock[i] = 0 }
                for p in 0..<partitions { Xr[p] = zero; Xi[p] = zero }
                for i in 0..<hop { tail[i] = 0; prevE[i] = 0; prevY[i] = 0 }
            }
            let len = min(hop, mic.count - pos)
            for i in 0..<hop { xBlock[i] = xBlock[i + hop]; xBlock[i + hop] = ref(pos + i) }
            head = (head + partitions - 1) % partitions
            fft.forward(xBlock, &Xr[head], &Xi[head])

            var d = [Float](repeating: 0, count: hop)
            var silent = true
            for i in 0..<len { d[i] = mic[pos + i]; if d[i] != 0 { silent = false } }

            for k in 0..<n { yr[k] = 0; yi[k] = 0 }
            for p in 0..<partitions {
                let q = (head + p) % partitions
                for k in 0..<n {
                    yr[k] += Wr[p][k] * Xr[q][k] - Wi[p][k] * Xi[q][k]
                    yi[k] += Wr[p][k] * Xi[q][k] + Wi[p][k] * Xr[q][k]
                }
            }
            fft.inverse(yr, yi, &y)
            var e = [Float](repeating: 0, count: hop), yt = e
            for i in 0..<hop { yt[i] = y[i + hop]; e[i] = d[i] - yt[i] }

            if silent {
                // Microfono spento: non c'è nulla da pulire e il filtro non deve "imparare" il silenzio.
                for i in 0..<hop { e[i] = 0; yt[i] = 0 }
            } else {
                var eBlock = zero
                for i in 0..<hop { eBlock[i + hop] = e[i] }
                fft.forward(eBlock, &er, &ei)
                var den = [Float](repeating: 0, count: n)
                for p in 0..<partitions {
                    let q = (head + p) % partitions
                    for k in 0..<n { den[k] += P[p][k] * (Xr[q][k] * Xr[q][k] + Xi[q][k] * Xi[q][k]) }
                }
                for k in 0..<n {
                    noise[k] = 0.8 * noise[k] + 0.2 * (er[k] * er[k] + ei[k] * ei[k])
                    den[k] = den[k] + 2 * noise[k] + 1e-6
                }
                for p in 0..<partitions {
                    let q = (head + p) % partitions
                    for k in 0..<n {
                        let mu = P[p][k] / den[k]
                        gr[k] = mu * (Xr[q][k] * er[k] + Xi[q][k] * ei[k])
                        gi[k] = mu * (Xr[q][k] * ei[k] - Xi[q][k] * er[k])
                        let x2 = Xr[q][k] * Xr[q][k] + Xi[q][k] * Xi[q][k]
                        P[p][k] = a * a * max(0, 1 - 0.5 * mu * x2) * P[p][k]
                    }
                    fft.inverse(gr, gi, &g)
                    for i in hop..<n { g[i] = 0 }
                    fft.forward(g, &gr, &gi)
                    for k in 0..<n {
                        Wr[p][k] = a * (Wr[p][k] + gr[k])
                        Wi[p][k] = a * (Wi[p][k] + gi[k])
                        P[p][k] += (1 - a * a) * (Wr[p][k] * Wr[p][k] + Wi[p][k] * Wi[p][k]) + 1e-9
                    }
                }
            }

            // Residuo
            var eb = zero, yb = zero
            for i in 0..<hop {
                eb[i] = prevE[i] * window[i]; eb[i + hop] = e[i] * window[i + hop]
                yb[i] = prevY[i] * window[i]; yb[i + hop] = yt[i] * window[i + hop]
            }
            fft.forward(eb, &lr, &li)
            fft.forward(yb, &fr, &fi)
            for k in 0..<n {
                let pe = lr[k] * lr[k] + li[k] * li[k], py = fr[k] * fr[k] + fi[k] * fi[k]
                sE[k] = 0.6 * sE[k] + 0.4 * pe
                sY[k] = 0.6 * sY[k] + 0.4 * py
                // Quota di eco che sfugge al filtro: segue in fretta verso il basso, piano verso l'alto.
                if sY[k] > 1e-5 {
                    let ratio = min(1, sE[k] / sY[k])
                    leak[k] += (ratio < leak[k] ? 0.1 : 0.002) * (ratio - leak[k])
                }
                let gain = max(0.03, 1 - 3 * leak[k] * sY[k] / (sE[k] + 1e-9))
                lr[k] *= gain
                li[k] *= gain
            }
            fft.inverse(lr, li, &g)
            // L'uscita è in ritardo di un blocco rispetto all'ingresso.
            if pos >= hop { for i in 0..<hop { out[pos - hop + i] = tail[i] + g[i] * window[i] } }
            for i in 0..<hop { tail[i] = g[i + hop] * window[i + hop] }
            prevE = e
            prevY = yt
            pos += hop
        }
        return out
    }
}
