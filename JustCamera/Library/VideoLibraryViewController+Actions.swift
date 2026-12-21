import UIKit

/// Import, export to Photos, deletion and their results.
extension VideoLibraryViewController {
    @objc func importMedia() {
        guard !isImporting, !isPerformingAction else { return }
        ButtonHaptics.shared.play()
        presentPhotoPicker(selectionLimit: 0)
    }

    @objc func saveSelection() {
        guard !isPerformingAction, !model.selection.isEmpty else { return }
        ButtonHaptics.shared.play()
        let urls = model.selectedURLs
        let isVideo = urls.count == 1 && videos.first { $0.url == urls[0] }?.isVideo == true
        showAppOverlay(HiddenAlbumConfirmation.make(fileCount: urls.count, isVideo: isVideo, source: saveButton) { [weak self] in
            self?.saveToHiddenAlbum(urls)
        })
    }

    func saveToHiddenAlbum(_ urls: [URL]) {
        guard !isPerformingAction else { return }
        isPerformingAction = true
        actionStatus = "Сохранение…"
        updateSelectionControls()
        actionTask = Task { [weak self, media] in
            do {
                try await media.exportToHiddenPhotos(urls)
                guard let self else { return }
                isPerformingAction = false
                actionStatus = nil
                toggleSelection()
                showResult("Сохранено в скрытый альбом Фото: \(urls.count)")
            } catch {
                guard let self else { return }
                isPerformingAction = false
                actionStatus = nil
                updateSelectionControls()
                showResult(error.localizedDescription)
            }
            self?.actionTask = nil
        }
    }

    /// The system share sheet with the selected files, in grid order.
    @objc func shareSelection() {
        guard !isPerformingAction, !model.selection.isEmpty, presentedViewController == nil else { return }
        ButtonHaptics.shared.play()
        let share = UIActivityViewController(activityItems: model.selectedURLs, applicationActivities: nil)
        share.popoverPresentationController?.sourceView = shareButton
        share.popoverPresentationController?.sourceRect = shareButton.bounds
        present(share, animated: true)
    }

    @objc func confirmDeletion() {
        guard !isPerformingAction, !model.selection.isEmpty else { return }
        ButtonHaptics.shared.play()
        let urls = model.selectedURLs
        let alert = AppAlertController(title: nil,
            message: "Выбранные файлы (\(urls.count)) будут удалены из приложения без возможности восстановления.")
        alert.sourceView = deleteButton
        alert.addAction(AppAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        alert.addAction(AppAlertAction(title: "Удалить файлы (\(urls.count))", style: .destructive) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.deleteSelection(urls)
        })
        showAppOverlay(alert)
    }

    func deleteSelection(_ urls: [URL]) {
        isPerformingAction = true
        actionStatus = "Удаление…"
        updateSelectionControls()
        let media = media
        let profile = profile
        actionTask = Task { [weak self] in
            let failures = await Task.detached {
                media.delete(urls, from: profile)
            }.value
            guard let self else { return }
            isPerformingAction = false
            actionStatus = nil
            if failures.isEmpty {
                toggleSelection()
            } else {
                model.setSelection(Set(failures.keys))
                updateSelectionControls()
                showResult("Не удалось удалить файлы (\(failures.count)).\n" +
                           (failures.values.first ?? ""))
            }
            actionTask = nil
        }
    }

    func showResult(_ text: String) {
        guard viewIfLoaded?.window != nil else { return }
        let alert = AppAlertController(title: nil, message: text)
        alert.addAction(AppAlertAction(title: "OK", style: .default) { _ in
            ButtonHaptics.shared.play()
        })
        showAppOverlay(alert)
    }
}
