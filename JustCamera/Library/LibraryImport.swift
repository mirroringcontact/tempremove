import AVFoundation
import AVKit
import Photos
import PhotosUI
import UIKit

extension VideoLibraryViewController {

    func presentPhotoPicker(selectionLimit: Int) {
        Task { [weak self] in
            let configuration = await PhotoPickerSupport.configuration(selectionLimit: selectionLimit)
            guard let self else { return }
            let host = ImportPhotoPickerHost(configuration: configuration, delegate: self)
            (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(true)
            self.present(host, animated: true)
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(false)
        dismiss(animated: true)
        guard !results.isEmpty else { return }
        importPickerResults(results)
    }

    func assetsByIdentifier(_ identifiers: [String]) -> [String: PHAsset] {
        PhotoPickerSupport.assets(for: identifiers)
    }

    func importPickerResults(_ results: [PHPickerResult]) {
        guard !isImporting else { return }
        isImporting = true
        beginImportProgress(total: results.count)
        updateSelectionControls()
        let assets = assetsByIdentifier(results.compactMap(\.assetIdentifier))
        let profile = profile
        let media = media
        let total = results.count
        importTask = Task { [weak self] in
            var failures = 0
            var firstError: String?
            for (index, result) in results.enumerated() {
                // Stops between files once the app locks; files already imported stay.
                if Task.isCancelled { break }
                let file = index + 1
                self?.importProgressObservation = nil
                self?.importFileIndex = file
                self?.showImportProgress(file: file, total: total)
                let report: @Sendable (Progress) -> Void = { [weak self] progress in
                    DispatchQueue.main.async {
                        guard let self, self.isImporting, self.importFileIndex == file else { return }
                        self.importProgressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                            DispatchQueue.main.async {
                                self?.showImportProgress(file: file, total: total, progress: progress)
                            }
                        }
                    }
                }
                do {
                    if let identifier = result.assetIdentifier, let asset = assets[identifier] {
                        try await media.importAsset(asset, into: profile, reportProgress: report)
                    } else {
                        nonisolated(unsafe) let provider = result.itemProvider
                        try await media.importProvider(provider, into: profile, reportProgress: report)
                    }
                } catch {
                    failures += 1
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            guard let self else { return }
            isImporting = false
            importProgressObservation = nil
            shownImportKey = ""
            updateSelectionControls()
            if failures > 0 {
                showResult("Не удалось импортировать файлы (\(failures)).\n" + (firstError ?? ""))
            }
            importTask = nil
        }
    }

    func showImportProgress(file: Int, total: Int, progress: Progress? = nil) {
        guard isImporting, file == importFileIndex else { return }
        let reportedFraction = progress?.fractionCompleted ?? 0
        let hasProgress = reportedFraction.isFinite && reportedFraction > 0
        let fraction = hasProgress ? min(1, reportedFraction) : 0
        let percent = Int(fraction * 100)
        let key = "\(file)-\(percent)"
        guard key != shownImportKey else { return }
        shownImportKey = key
        subtitleLabel.text = "Импорт \(file)/\(total)" + (hasProgress ? " · \(percent)%" : " · Ожидание…")
    }

    func beginImportProgress(total: Int) {
        importFileIndex = 1
        shownImportKey = ""
        showImportProgress(file: 1, total: total)
        view.setNeedsLayout()
    }

}
