import Foundation
import Observation

/// Holds an editable draft of one profile so changes can be reviewed before saving.
@MainActor
@Observable
public final class ProfileEditorModel {
    public private(set) var original: AutomationProfile
    public var draft: AutomationProfile

    public init(profile: AutomationProfile) {
        original = profile
        draft = profile
    }

    public var isDirty: Bool { draft != original }
    public var issues: [String] { draft.validationIssues }
    public var canSave: Bool { isDirty && issues.isEmpty }

    public func revert() {
        draft = original
    }

    /// Saves through the app model. Returns true on success.
    @discardableResult
    public func save(using model: AppModel) -> Bool {
        guard let stored = model.saveProfile(draft) else { return false }
        original = stored
        draft = stored
        return true
    }

    /// Replaces the draft when another profile is selected or the stored copy changes.
    public func load(_ profile: AutomationProfile) {
        original = profile
        draft = profile
    }
}
