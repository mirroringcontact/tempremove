import Photos
import PhotosUI

/// What every screen that opens the system Photos picker shares: its configuration and the lookup of picked assets.
enum PhotoPickerSupport {

    /// Asks for Photos access, then builds the picker's configuration for photos and videos.
    static func configuration(selectionLimit: Int) async -> PHPickerConfiguration {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        let hasLibrary = status == .authorized || status == .limited
        // Without a photo library the picker never returns asset identifiers, so Photos
        // can only hand over a representation it is willing to export.
        var configuration = hasLibrary
            ? PHPickerConfiguration(photoLibrary: .shared())
            : PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = selectionLimit
        configuration.preferredAssetRepresentationMode = .current
        return configuration
    }

    /// Finds the assets for `identifiers`, the Hidden album included.
    static func assets(for identifiers: [String]) -> [String: PHAsset] {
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
}
