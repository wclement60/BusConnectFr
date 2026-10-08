import Foundation

@main
private enum GTFSAppConfigTests {
    static func main() {
        let expected = CommandLine.arguments[1] == "nil" ? nil : CommandLine.arguments[1]
        precondition(Config.gtfsServiceURL == expected, "GTFS source build/opt-out guard failed")
        print("GTFS Config build/opt-out guard passed.")
    }
}
