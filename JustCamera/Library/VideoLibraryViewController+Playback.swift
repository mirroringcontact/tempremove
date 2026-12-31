import MediaStorage
import UIKit

/// Opening files from the grid in the media viewer.
extension VideoLibraryViewController {
    func presentViewer(_ item: SavedMedia) {
        guard mediaViewer == nil else { return }
        let viewer = MediaViewerController(item: item, profile: profile, media: media, display: display,
                                           edits: edits, coordinator: appCoordinator) { [weak self] in
            self?.videos ?? []
        }
        viewer.sourceFrame = { [weak self] url in
            guard let self, let index = videos.firstIndex(where: { $0.url == url }),
                  let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)) else { return nil }
            return cell.convert(cell.bounds, to: nil)
        }
        mediaViewer = viewer
        showAppOverlay(viewer)
    }

    /// An edit replaced these originals. The viewer reloads the ones it shows,
    /// and their grid cells reload with the next list.
    func handleReplacedFiles(_ replaced: [URL: URL]) {
        pendingRefresh.formUnion(replaced.values)
        mediaViewer?.handleReplacedFiles(replaced)
    }

    /// Called when the app locks: the library is about to be removed, so nothing it started may keep running.
    func cancelPendingWork() {
        loadingTask?.cancel()
        actionTask?.cancel()
        importTask?.cancel()
        changesTask?.cancel()
        if presentedViewController is ImportPhotoPickerHost {
            (UIApplication.shared.delegate as? AppDelegate)?.setPortraitAllowed(false)
        }
    }
}
