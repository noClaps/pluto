//
//  TextView+Move.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 9/10/23.
//

import Foundation

extension TextView {
    fileprivate func updateAfterMove() {
        unmarkTextIfNeeded()
        scrollSelectionToVisible()
    }

    /// Moves the cursors up one character.
    open override func moveUp(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .character)
        updateAfterMove()
    }

    /// Moves the cursors up one character extending the current selection.
    open override func moveUpAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .character, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors down one character.
    open override func moveDown(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .character)
        updateAfterMove()
    }

    /// Moves the cursors down one character extending the current selection.
    open override func moveDownAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .character, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors left one character.
    open override func moveLeft(_ sender: Any?) {
        selectionManager.moveSelections(direction: .backward, destination: .character)
        updateAfterMove()
    }

    /// Moves the cursors left one character extending the current selection.
    open override func moveLeftAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .backward, destination: .character, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors right one character.
    open override func moveRight(_ sender: Any?) {
        selectionManager.moveSelections(direction: .forward, destination: .character)
        updateAfterMove()
    }

    /// Moves the cursors right one character extending the current selection.
    open override func moveRightAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .forward, destination: .character, modifySelection: true)
        updateAfterMove()
    }

    /// Control-F, which goes the same way as the right arrow.
    open override func moveForward(_ sender: Any?) { moveRight(sender) }

    open override func moveForwardAndModifySelection(_ sender: Any?) { moveRightAndModifySelection(sender) }

    /// Control-B, which goes the same way as the left arrow.
    open override func moveBackward(_ sender: Any?) { moveLeft(sender) }

    open override func moveBackwardAndModifySelection(_ sender: Any?) { moveLeftAndModifySelection(sender) }

    /// Moves the cursors left one word.
    open override func moveWordLeft(_ sender: Any?) {
        selectionManager.moveSelections(direction: .backward, destination: .word)
        updateAfterMove()
    }

    /// Moves the cursors left one word extending the current selection.
    open override func moveWordLeftAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .backward, destination: .word, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors right one word.
    open override func moveWordRight(_ sender: Any?) {
        selectionManager.moveSelections(direction: .forward, destination: .word)
        updateAfterMove()
    }

    /// Moves the cursors right one word extending the current selection.
    open override func moveWordRightAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .forward, destination: .word, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors left to the end of the line.
    open override func moveToLeftEndOfLine(_ sender: Any?) {
        selectionManager.moveSelections(direction: .backward, destination: .visualLine)
        updateAfterMove()
    }

    /// Moves the cursors left to the end of the line extending the current selection.
    open override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .backward, destination: .visualLine, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors right to the end of the line.
    open override func moveToRightEndOfLine(_ sender: Any?) {
        selectionManager.moveSelections(direction: .forward, destination: .visualLine)
        updateAfterMove()
    }

    /// Moves the cursors right to the end of the line extending the current selection.
    open override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .forward, destination: .visualLine, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors to the beginning of the line, if pressed again selects the next line up.
    open override func moveToBeginningOfParagraph(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .line)
        updateAfterMove()
    }

    /// Moves the cursors to the beginning of the line, if pressed again selects the next line up extending the current
    /// selection.
    open override func moveToBeginningOfParagraphAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .line, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors to the end of the line, if pressed again selects the next line up.
    open override func moveToEndOfParagraph(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .line)
        updateAfterMove()
    }

    /// Moves the cursors to the end of the line, if pressed again selects the next line up extending the current
    /// selection.
    open override func moveToEndOfParagraphAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .line, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors to the beginning of the document.
    open override func moveToBeginningOfDocument(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .document)
        updateAfterMove()
    }

    /// Moves the cursors to the beginning of the document extending the current selection.
    open override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .document, modifySelection: true)
        updateAfterMove()
    }

    /// Moves the cursors to the end of the document.
    open override func moveToEndOfDocument(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .document)
        updateAfterMove()
    }

    /// Moves the cursors to the end of the document extending the current selection.
    open override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .document, modifySelection: true)
        updateAfterMove()
    }

    open override func pageUp(_ sender: Any?) {
        enclosingScrollView?.pageUp(sender)
    }

    open override func pageUpAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .up, destination: .page, modifySelection: true)
        updateAfterMove()
    }

    open override func pageDown(_ sender: Any?) {
        enclosingScrollView?.pageDown(sender)
    }

    open override func pageDownAndModifySelection(_ sender: Any?) {
        selectionManager.moveSelections(direction: .down, destination: .page, modifySelection: true)
        updateAfterMove()
    }
}
