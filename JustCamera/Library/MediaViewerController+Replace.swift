import MediaStorage
import Photos
import PhotosUI
import UIKit

/// Replacing the shown file with one picked in Photos: the new file takes the old one's place, the old one is deleted.
extension MediaViewerController: PHPickerViewControllerDelegate {

    func replaceFromPhotos() {
        guard actionTask == nil, presentedViewController == nil, currentPage != nil else { return }
        ButtonHaptics.shared.play()
        currentPage?.player?.pause()
        Task { [weak self] in
            let configuration = await PhotoPickerSupport.configuration(selectionLimit: 1)
            guard let self, presentedViewController == nil else { return }
            let host = ImportPhotoPickerHost(configuration: configuration, delegate: self)
            (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(true)
            present(host, animated: true)
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(false)
        let original = currentPage?.url
        // The confirmation goes on screen only after the picker is gone: an overlay added while it
        // is still dismissing stays hidden behind it.
        dismiss(animated: true) { [weak self] in
            guard let self, let result = results.first, let original = original ?? currentPage?.url else { return }
            confirmReplacement(of: original, with: result)
        }
    }

    private func confirmReplacement(of original: URL, with result: PHPickerResult) {
        let alert = AppAlertController(title: "Заменить файл?",
                                       message: "Выбранный файл займёт место текущего, а текущий будет удалён из приложения без возможности восстановления.")
        alert.addAction(AppAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        alert.addAction(AppAlertAction(title: "Заменить", style: .destructive) { [weak self] _ in
            ButtonHaptics.shared.play()
            self?.replace(original, with: result)
        })
        showAppOverlay(alert)
    }

    private func replace(_ original: URL, with result: PHPickerResult) {
        guard actionTask == nil else { return }
        let media = media
        let profile = profile
        let asset = result.assetIdentifier.flatMap { PhotoPickerSupport.assets(for: [$0])[$0] }
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .white
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        spinner.startAnimating()
        topBar.moreButton.isEnabled = false
        actionTask = Task { [weak self] in
            var failure: String?
            var replacement: SavedMedia?
            do {
                let report: @Sendable (Progress) -> Void = { _ in }
                let imported: URL
                if let asset {
                    imported = try await media.importAsset(asset, into: profile, reportProgress: report)
                } else {
                    nonisolated(unsafe) let provider = result.itemProvider
                    imported = try await media.importProvider(provider, into: profile, reportProgress: report)
                }
                if !Task.isCancelled {
                    try media.swap(original, for: imported, profile: profile)
                    replacement = try media.items(in: profile).first { $0.url == imported }
                }
            } catch {
                failure = error.localizedDescription
            }
            spinner.removeFromSuperview()
            guard let self else { return }
            topBar.moreButton.isEnabled = true
            actionTask = nil
            if let failure {
                showResult("Не удалось заменить файл.\n" + failure)
            } else if let replacement {
                showReplacement(replacement, for: original)
            }
        }
    }

    private func showReplacement(_ item: SavedMedia, for original: URL) {
        removed.insert(original)
        guard currentPage?.url == original else { return }
        currentPage?.deactivate()
        let page = makePage(for: item)
        pager.setViewControllers([page], direction: .forward, animated: false)
        activate(page)
    }
}
