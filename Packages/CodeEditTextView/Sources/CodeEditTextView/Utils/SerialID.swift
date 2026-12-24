//
//  SerialID.swift
//  CodeEditTextView
//

import Synchronization

/// Tells lines and fragments apart. A large file has hundreds of thousands of lines, and a random `UUID` for each took
/// longer than finding them.
public struct SerialID: Hashable, Sendable {
    private static let last = Atomic<Int>(0)
    private let number = Self.last.add(1, ordering: .relaxed).newValue

    init() { }
}
