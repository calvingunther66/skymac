import RecorderCore
import RecorderShared
import SwiftUI

extension SettingsView {
    func tagColorBinding(for tag: Tag) -> Binding<Color> {
        Binding(
            get: {
                tagColorsForSettings[tag.id] ?? TagColorStore.color(for: tag)
            },
            set: { newColor in
                tagColorsForSettings[tag.id] = newColor
                TagColorStore.setColor(newColor, for: tag.id)
            }
        )
    }

    func loadTagsForSettings() async {
        let coordinator = coordinatorWrapper.coordinator
        tagsProblem = nil

        do {
            let allTags = try await coordinator.getAllTags()
            // Filter out the hidden system tag
            let userTags = allTags.filter { !$0.isHidden }
            let validTagIDs = Set(userTags.map { $0.id.value })
            TagColorStore.pruneColors(keeping: validTagIDs)

            // Get segment counts for each tag
            var counts: [TagID: Int] = [:]
            for tag in userTags {
                counts[tag.id] = try await coordinator.getSegmentCountForTag(tagId: tag.id)
            }

            let colors: [TagID: Color] = userTags.reduce(into: [:]) { map, tag in
                map[tag.id] = TagColorStore.color(for: tag)
            }

            await MainActor.run {
                self.tagsForSettings = userTags
                self.tagSegmentCounts = counts
                self.tagColorsForSettings = colors
                self.hasLoadedTags = true
            }
        } catch {
            tagsProblem = "The tags could not be read: \(error.localizedDescription)"
            Log.error("[Settings] Failed to load tags: \(error)", category: .ui)
        }
    }

    func deleteTag(_ tag: Tag) async {
        let coordinator = coordinatorWrapper.coordinator

        do {
            try await coordinator.deleteTag(tagId: tag.id)
            TagColorStore.removeColor(for: tag.id)
            await MainActor.run {
                _ = tagColorsForSettings.removeValue(forKey: tag.id)
            }
            await loadTagsForSettings()
        } catch {
            Log.error("[Settings] Failed to delete tag: \(error)", category: .ui)
        }
    }

    func createTag() async {
        let trimmedName = newTagName.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return }
        let selectedColor = newTagColor

        await MainActor.run {
            isCreatingTag = true
            tagCreationError = nil
        }

        let coordinator = coordinatorWrapper.coordinator

        do {
            // Check if tag already exists
            if try await coordinator.getTag(name: trimmedName) != nil {
                await MainActor.run {
                    tagCreationError = "Tag '\(trimmedName)' already exists"
                    isCreatingTag = false
                }
                return
            }

            // Create the tag
            let createdTag = try await coordinator.createTag(name: trimmedName)
            TagColorStore.setColor(selectedColor, for: createdTag.id)

            await MainActor.run {
                newTagName = ""
                tagColorsForSettings[createdTag.id] = selectedColor
                isCreatingTag = false
            }

            // Reload the tags list
            await loadTagsForSettings()

            // Clear error after success (with delay)
            try? await Task.sleep(for: .nanoseconds(Int64(3_000_000_000)), clock: .continuous)
            await MainActor.run {
                tagCreationError = nil
            }
        } catch {
            await MainActor.run {
                tagCreationError = "Failed to create tag: \(error.localizedDescription)"
                isCreatingTag = false
            }
            Log.error("[Settings] Failed to create tag: \(error)", category: .ui)
        }
    }
}
