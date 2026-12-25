//
//  TextAttachment.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 4/24/25.
//

import AppKit

public enum TextAttachmentAction {
    /// Perform no action.
    case none
    /// Replace the attachment range with the given string.
    case replace(text: String)
    /// Discard the attachment and perform no other action, this is the default action.
    case discard
}

/// Represents an attachment type. Attachments take up some set width, and draw their contents in a receiver view.
public protocol TextAttachment: AnyObject {
    var width: CGFloat { get }
    /// The height the attachment needs, or `nil` to fit the line it is on.
    var height: CGFloat? { get }
    /// How much of the height is below the baseline of the text beside it, or `nil` to fill the line.
    var descent: CGFloat? { get }
    var isSelected: Bool { get set }
    /// Whether the cursor steps over the attachment as one thing, instead of through the text beneath it.
    var isAtomic: Bool { get }
    /// Whether what follows starts on a new fragment.
    var endsLine: Bool { get }

    func draw(in context: CGContext, rect: NSRect)

    /// The action that should be performed when this attachment is invoked (double-click, enter pressed).
    /// This method is optional, by default the attachment is discarded.
    func attachmentAction() -> TextAttachmentAction
}

public extension TextAttachment {
    var height: CGFloat? { nil }
    var descent: CGFloat? { nil }
    var isAtomic: Bool { true }
    var endsLine: Bool { false }
    func attachmentAction() -> TextAttachmentAction { .discard }
}

/// Type-erasing type for ``TextAttachment`` that also contains range information about the attachment.
///
/// This type cannot be initialized outside of `CodeEditTextView`, but will be received when interrogating
/// the ``TextAttachmentManager``.
public struct AnyTextAttachment: Equatable {
    package(set) public var range: NSRange
    public let attachment: any TextAttachment

    var width: CGFloat {
        attachment.width
    }

    public static func == (_ lhs: AnyTextAttachment, _ rhs: AnyTextAttachment) -> Bool {
        lhs.range == rhs.range && lhs.attachment === rhs.attachment
    }
}
