import AVFoundation
import AVKit
import Photos
import PhotosUI
import UIKit

extension VideoLibraryViewController {

    func presentPhotoPicker(selectionLimit: Int) {
        Task { [weak self] in
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard let self else { return }
            let hasLibrary = status == .authorized || status == .limited
            // Without a photo library the picker never returns asset identifiers, so Photos
            // can only hand over a representation it is willing to export.
            var configuration = hasLibrary
                ? PHPickerConfiguration(photoLibrary: .shared())
                : PHPickerConfiguration()
            configuration.filter = .any(of: [.images, .videos])
            configuration.selectionLimit = selectionLimit
            configuration.preferredAssetRepresentationMode = .current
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
        guard !identifiers.isEmpty else { return [:] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var byIdentifier: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: options).enumerateObjects { asset, _, _ in
            byIdentifier[asset.localIdentifier] = asset
        }
        let missing = Set(identifiers.filter { byIdentifier[$0] == nil })
        guard !missing.isEmpty else { return byIdentifier }
        PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumAllHidden, options: nil)
            .enumerateObjects { collection, _, stop in
                PHAsset.fetchAssets(in: collection, options: options).enumerateObjects { asset, _, _ in
                    if missing.contains(asset.localIdentifier) {
                        byIdentifier[asset.localIdentifier] = asset
                    }
                }
                if missing.allSatisfy({ byIdentifier[$0] != nil }) { stop.pointee = true }
            }
        return byIdentifier
    }

    func importPickerResults(_ results: [PHPickerResult]) {
        guard !isImporting else { return }
        isImporting = true
        beginImportProgress(total: results.count)
        updateSelectionControls()
        let assets = assetsByIdentifier(results.compactMap(\.assetIdentifier))
        let profile = profile
        importTask = Task { [weak self] in
            var failures = 0
            var firstError: String?
            for (index, result) in results.enumerated() {
                let file = index + 1
                self?.importProgressObservation = nil
                self?.importFileIndex = file
                self?.showImportProgress(file: file, total: results.count)
                let report: @Sendable (Progress) -> Void = { [weak self] progress in
                    DispatchQueue.main.async {
                        guard let self, self.isImporting, self.importFileIndex == file else { return }
                        self.importProgressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                            DispatchQueue.main.async {
                                self?.showImportProgress(file: file, total: results.count, progress: progress)
                            }
                        }
                    }
                }
                do {
                    if let identifier = result.assetIdentifier, let asset = assets[identifier] {
                        try await VideoLibrary.importItem(from: asset, into: profile, reportProgress: report)
                    } else {
                        try await VideoLibrary.importProvider(result.itemProvider, into: profile, reportProgress: report)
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
            if failures < results.count {
                NotificationCenter.default.post(name: VideoLibrary.didChange, object: nil)
            }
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
