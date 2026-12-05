import AppKit
import Sparkle

@MainActor final class Probe: NSObject, SPUUpdaterDelegate {
    var beta: Bool
    var candidate: String?
    var error: (any Error)?
    var done = false

    init(beta: Bool) { self.beta = beta }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { beta ? ["beta"] : [] }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        candidate = item.versionString
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        self.error = error
        done = true
    }

    func check(_ updater: SPUUpdater, expecting expected: String) {
        done = false
        candidate = nil
        error = nil
        updater.checkForUpdateInformation()
        let limit = Date().addingTimeInterval(20)
        while !done && candidate == nil && limit > Date() { RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
        let code = (error as NSError?)?.code ?? 0
        let actual = candidate ?? (code == Int(SUError.noUpdateError.rawValue) ? "none" : error == nil ? "unavailable" : "error")
        guard (done || candidate != nil) && actual == expected else {
            fputs("Sparkle probe expected \(expected), got \(actual) (\(String(describing: error))).\n", stderr)
            exit(1)
        }
    }
}

@main struct SparkleChannels {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let host = Bundle.main
        let delegate = Probe(beta: args[1] == "beta")
        let driver = SPUStandardUserDriver(hostBundle: host, delegate: nil)
        let updater = SPUUpdater(hostBundle: host, applicationBundle: host, userDriver: driver, delegate: delegate)
        try updater.start()
        delegate.check(updater, expecting: args[2])
        if args.count == 4 {
            let limit = Date().addingTimeInterval(20)
            while updater.sessionInProgress && limit > Date() { RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
            guard !updater.sessionInProgress else { exit(1) }
            delegate.beta.toggle()
            updater.resetUpdateCycle()
            delegate.check(updater, expecting: args[3])
        }
    }
}
