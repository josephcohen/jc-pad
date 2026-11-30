/// Alert copy, kept in one place so the views and tests agree.
enum AppCopy {
    /// Only when no specific title fits; most failures say what failed ("Couldn't Save Note").
    static let genericErrorTitle = "Couldn't Complete the Action"
    /// Empty Trash, in the Finder's words.
    static let emptyTrashTitle = "Are you sure you want to permanently erase the items in the Trash?"
    static let emptyTrashMessage = "You can't undo this action."
    static let emptyTrashConfirm = "Empty Trash"
    /// A Google Docs or Notion link dropped on the Mac's sidebar or note list that didn't import.
    static let linkImportFailedTitle = "Couldn't Import Link"
}
