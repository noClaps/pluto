import AppKit

// From TextStory (Copyright (c) 2020, Chime) and Rearrange (Copyright (c) 2019, Chime Systems Inc.), with only what is
// used here. Both are BSD 3-Clause, see LICENSE-TextStory-Rearrange.

/// Replaces a range of a text.
public struct TextMutation: Hashable, Sendable {
    public let string: String
    public let range: NSRange
    /// How long the text is before it.
    public let limit: Int

    public init(string: String, range: NSRange, limit: Int) {
        self.string = string
        self.range = range
        self.limit = limit
    }

    public var delta: Int { string.utf16.count - range.length }

    /// The range this mutation represents in the target after it has been applied
    public var postApplyRange: NSRange { NSRange(location: range.location, length: string.utf16.count) }
}

extension NSTextStorage {
    public func substring(from range: NSRange) -> String? {
        if range.location < 0 || range.location == NSNotFound || range.upperBound > length { return nil }
        return (string as NSString).substring(with: range)
    }

    func inverseMutation(for mutation: TextMutation) -> TextMutation {
        guard let original = substring(from: mutation.range) else { fatalError("Range invalid for string") }
        return TextMutation(string: original, range: mutation.postApplyRange, limit: length + mutation.delta)
    }

    func findPrecedingOccurrenceOfCharacter(in set: CharacterSet, from location: Int) -> Int? {
        var checkLoc = min(location - 1, length - 1)

        while true {
            if checkLoc < 0 {
                return 0
            }

            let range = NSRange(location: checkLoc, length: 1)

            guard let value = substring(from: range) else {
                fatalError()
            }

            if value.unicodeScalars.allSatisfy({ set.contains($0) }) {
                return checkLoc + 1
            }

            checkLoc -= 1
        }
    }

    func findNextOccurrenceOfCharacter(in set: CharacterSet, from location: Int) -> Int? {
        var checkLoc = location

        while checkLoc < length {
            let range = NSRange(location: checkLoc, length: 1)

            guard let value = substring(from: range) else {
                fatalError()
            }

            if value.unicodeScalars.allSatisfy({ set.contains($0) }) {
                return checkLoc
            }

            checkLoc += 1
        }

        return nil
    }
}

extension NSRange {
    public static let zero = NSRange(location: 0, length: 0)
    public static let notFound = NSRange(location: NSNotFound, length: 0)

    public var max: Int { NSMaxRange(self) }

    /// Returns an NSRange offset by a delta
    ///
    /// This function returns a new NSRange, with the location offset
    /// by delta. Conceptually, this is like sliding the receiver.
    ///
    /// If the location + delta would result in a negative number,
    /// this returns nil.
    public func shifted(by delta: Int) -> NSRange? {
        if location == NSNotFound {
            return nil
        }

        let newLocation = location + delta

        if newLocation < 0 {
            return nil
        }

        return NSRange(location: newLocation, length: length)
    }

    /// Returns an NSRange that will not exceed a limit
    ///
    /// This functions ensures that the resulting range
    /// does not exceed the supplied limit. The result
    /// will have a location <= the limit, and may
    /// have zero length.
    public func clamped(to limit: Int) -> NSRange {
        if location == NSNotFound {
            return self
        }

        let start = Swift.min(location, limit)
        let end = Swift.min(max, limit)

        return NSRange(start..<end)
    }
}

extension IndexSet {
    init(ranges: [NSRange]) {
        self.init()
        for range in ranges { insert(range: range) }
    }

    mutating func insert(range: NSRange) { insert(integersIn: Range<IndexSet.Element>(range)!) }

    /// Returns true if entire range is contained
    func contains(integersIn range: NSRange) -> Bool {
        guard let r = Range<IndexSet.Element>(range) else { return false }
        return contains(integersIn: r)
    }
}
