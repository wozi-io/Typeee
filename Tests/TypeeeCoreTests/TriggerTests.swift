import Testing
import TypeeeCore

private func fires(_ samples: [(DoubleTap.Input, UInt64)]) -> [Int] {
    var recognizer = DoubleTap()
    return samples.enumerated().compactMap {
        recognizer.receive($0.element.0, at: $0.element.1 * 1_000_000) ? $0.offset : nil
    }
}

@Test func firesOnSecondReleaseOnly() {
    #expect(fires([(.down, 1), (.up, 251), (.down, 551), (.up, 801)]) == [3])
    #expect(fires([(.down, 0), (.up, 10), (.down, 15), (.up, 25), (.down, 30), (.up, 40)]) == [3])
    #expect(fires([(.down, 0), (.up, 10), (.down, 15)]).isEmpty)
}

@Test func awaitsSecondTapOnlyAfterOneCleanTap() {
    func waits(_ samples: [(DoubleTap.Input, UInt64)]) -> [Bool] {
        var recognizer = DoubleTap()
        return samples.map {
            _ = recognizer.receive($0.0, at: $0.1 * 1_000_000)
            return recognizer.awaitsSecondTap
        }
    }
    #expect(waits([(.down, 0), (.up, 80), (.down, 200), (.up, 280)]) == [false, true, false, false])
    // A capital letter or a held key is not a tap.
    #expect(waits([(.down, 0), (.interrupt, 40), (.up, 80)]) == [false, false, false])
    #expect(waits([(.down, 0), (.up, 251)]) == [false, false])
    #expect(waits([(.down, 0), (.up, 80), (.interrupt, 90)]) == [false, true, false])
}

@Test func rejectsLongPressAndLateSecondTap() {
    #expect(fires([(.down, 0), (.up, 251), (.down, 290), (.up, 320)]).isEmpty)
    #expect(fires([(.down, 0), (.up, 20), (.down, 321), (.up, 350)]).isEmpty)
    #expect(fires([(.down, 0), (.up, 20), (.down, 60), (.up, 311)]).isEmpty)
}

@Test func rejectsClicksTypingAndChordsAnywhereInSequence() {
    let taps: [DoubleTap.Input] = [.down, .up, .down, .up]
    for index in 1...3 {
        var events = taps
        events.insert(.interrupt, at: index)
        #expect(fires(events.enumerated().map { ($0.element, UInt64($0.offset) * 30) }).isEmpty)
    }
    #expect(fires([(.down, 0), (.interrupt, 1), (.up, 3), (.down, 10), (.interrupt, 11), (.up, 13)]).isEmpty)
}

