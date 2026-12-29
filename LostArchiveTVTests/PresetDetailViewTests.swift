import Testing
@testable import LATV

/// The Rename alert keeps the text it opened with, while another device may rename the preset behind it.
@MainActor
struct PresetDetailViewTests {
    @Test
    func savingWithoutTyping_isNoRename_alsoAfterARenameElsewhere() {
        #expect(PresetDetailView.newName(typed: "Ships", opened: "Ships", now: "Ships") == nil)
        #expect(PresetDetailView.newName(typed: "Ships", opened: "Ships", now: "Ships and Boats") == nil)
    }

    @Test
    func aTypedName_isSaved_unlessItIsEmptyOrThePresetIsGone() {
        #expect(PresetDetailView.newName(typed: "Boats", opened: "Ships", now: "Ships") == "Boats")
        #expect(PresetDetailView.newName(typed: "Boats", opened: "Ships", now: "Ships and Boats") == "Boats")
        #expect(PresetDetailView.newName(typed: "", opened: "Ships", now: "Ships") == nil)
        #expect(PresetDetailView.newName(typed: "Boats", opened: "Ships", now: "Boats") == nil)
        #expect(PresetDetailView.newName(typed: "Boats", opened: "Ships", now: nil) == nil)
    }
}
