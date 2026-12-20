import Foundation
import M0Bench

@main
struct M0Spikes {
    static func main() {
        print("chidori M0 measurement workspace")
        print(EnvironmentInfo.current)
        let (_, timing) = Bench.measure("noop") {}
        print(String(format: "Clock probe: %.6f ms", timing.milliseconds))
    }
}
