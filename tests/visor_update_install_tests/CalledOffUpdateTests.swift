import Foundation
import Testing
import VisorUpdateInstall

@Suite struct CalledOffUpdateTests {
    private let calledOff = CalledOffUpdate(version: "0.90.1", build: "12", offeredAt: Date(timeIntervalSince1970: 1_790_000_000))

    private func offered(_ version: String, _ build: String?, after seconds: Double) -> CalledOffUpdate {
        CalledOffUpdate(version: version, build: build, offeredAt: calledOff.offeredAt.addingTimeInterval(seconds))
    }

    @Test func theSameBuildOfferedAnewIsTheUpdateComeBack() {
        #expect(calledOff.isRepeated(by: offered("0.90.1", "12", after: 60)))
    }

    @Test func aPersonsInstallAsksWithTheOfferThereWas() {
        #expect(!calledOff.isRepeated(by: offered("0.90.1", "12", after: 0)))
        #expect(!calledOff.isRepeated(by: offered("0.90.1", "12", after: 0.000_001)))
    }

    @Test func anotherBuildIsAnotherUpdate() {
        #expect(!calledOff.isRepeated(by: offered("0.90.1", "13", after: 60)))
        #expect(!calledOff.isRepeated(by: offered("0.90.2", "12", after: 60)))
        #expect(!calledOff.isRepeated(by: offered("0.90.1", nil, after: 60)))
    }

    @Test func itIsKeptWhole() throws {
        #expect(try JSONDecoder().decode(CalledOffUpdate.self, from: JSONEncoder().encode(calledOff)) == calledOff)
    }
}
