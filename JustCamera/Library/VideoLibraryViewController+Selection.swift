import UIKit

/// Selection mode: tap and drag selection, toolbar state.
extension VideoLibraryViewController {
    @objc func selectionButtonClicked() {
        ButtonHaptics.shared.play()
        toggleSelection()
    }

    @objc func toggleSelection() {
        guard !isPerformingAction else { return }
        finishDrag()
        model.setSelecting(!model.isSelecting)
        for index in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: index, animated: false)
        }
        for case let cell as VideoCell in collectionView.visibleCells {
            cell.setSelectionMode(model.isSelecting)
        }
        updateSelectionControls()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pagePan, let host = pagePan?.view {
            guard !isPaging, isReadyToPage(host) else { return false }
            let velocity = pagePan?.velocity(in: host.superview) ?? .zero
            guard abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            if host === videoViewer?.view {
                let transportTop = host.bounds.height - host.safeAreaInsets.bottom - 72
                if (pagePan?.location(in: host).y ?? 0) >= transportTop { return false }
            }
            return true
        }
        guard gestureRecognizer === selectionPan else { return true }
        let velocity = selectionPan.velocity(in: collectionView)
        return model.isSelecting && !isPerformingAction
            && abs(velocity.x) > abs(velocity.y)
            && collectionView.indexPathForItem(at: selectionPan.location(in: collectionView)) != nil
    }

    /// Long press on a cell: turns selection mode on and selects the cell, or toggles it
    /// when selection mode is already on. Never opens the viewer.
    @objc func longPressCell(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, !isPerformingAction,
              let indexPath = collectionView.indexPathForItem(at: gesture.location(in: collectionView)),
              videos.indices.contains(indexPath.item) else { return }
        ButtonHaptics.shared.play()
        if !model.isSelecting {
            toggleSelection()
        }
        let url = videos[indexPath.item].url
        if model.selection.contains(url) {
            model.deselect(url)
            collectionView.deselectItem(at: indexPath, animated: false)
        } else {
            model.select(url)
            collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
        updateSelectionControls()
    }

    @objc func dragSelection(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let index = collectionView.indexPathForItem(at: gesture.location(in: collectionView))?.item else { return }
            ButtonHaptics.shared.play()
            dragAnchor = index
            selectionBeforeDrag = model.selection
            dragSelectsVideos = !model.selection.contains(videos[index].url)
            updateDragSelection()
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                self?.autoScrollSelection()
            }
            autoScrollTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .changed:
            updateDragSelection()
        case .ended:
            updateDragSelection()
            finishDrag()
        case .cancelled, .failed:
            if dragAnchor != nil {
                model.setSelection(selectionBeforeDrag)
                restoreSelection()
                updateSelectionControls()
            }
            finishDrag()
        default:
            break
        }
    }

    func updateDragSelection() {
        guard let anchor = dragAnchor, videos.indices.contains(anchor) else { return }
        let point = selectionPan.location(in: collectionView)
        let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: collectionView.bounds)?
            .filter { $0.representedElementCategory == .cell }
        let closest = attributes?.min {
            hypot($0.center.x - point.x, $0.center.y - point.y)
                < hypot($1.center.x - point.x, $1.center.y - point.y)
        }
        guard let index = collectionView.indexPathForItem(at: point)?.item ?? closest?.indexPath.item,
              videos.indices.contains(index) else { return }
        let next = model.dragSelection(base: selectionBeforeDrag, anchor: anchor, current: index,
                                       adding: dragSelectsVideos)
        guard next != model.selection else { return }
        let previous = model.selection
        model.setSelection(next)
        for (item, video) in videos.enumerated() where previous.contains(video.url) != next.contains(video.url) {
            let path = IndexPath(item: item, section: 0)
            if next.contains(video.url) {
                collectionView.selectItem(at: path, animated: false, scrollPosition: [])
            } else {
                collectionView.deselectItem(at: path, animated: false)
            }
        }
        updateSelectionControls()
    }

    func autoScrollSelection() {
        guard dragAnchor != nil else { return }
        let point = selectionPan.location(in: collectionView)
        let visible = collectionView.bounds.inset(by: collectionView.safeAreaInsets)
        let edge: CGFloat = min(60, visible.height / 3)
        guard edge > 0 else { return }
        var step: CGFloat = 0
        if point.y < visible.minY + edge {
            step = -min(1, max(0, (visible.minY + edge - point.y) / edge)) * 10
        } else if point.y > visible.maxY - edge {
            step = min(1, max(0, (point.y - visible.maxY + edge) / edge)) * 10
        }
        let minimum = -collectionView.adjustedContentInset.top
        let maximum = max(minimum, collectionView.contentSize.height - collectionView.bounds.height
                          + collectionView.adjustedContentInset.bottom)
        let offset = min(maximum, max(minimum, collectionView.contentOffset.y + step))
        guard offset != collectionView.contentOffset.y else { return }
        collectionView.contentOffset.y = offset
        updateDragSelection()
    }

    func finishDrag() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        dragAnchor = nil
        selectionBeforeDrag.removeAll()
    }

    func restoreSelection() {
        for index in collectionView.indexPathsForSelectedItems ?? [] {
            collectionView.deselectItem(at: index, animated: false)
        }
        for (index, video) in videos.enumerated() where model.selection.contains(video.url) {
            collectionView.selectItem(at: IndexPath(item: index, section: 0), animated: false, scrollPosition: [])
        }
    }

    func refreshSubtitle() {
        if let actionStatus {
            subtitleLabel.text = actionStatus
            return
        }
        if isImporting {
            if subtitleLabel.text?.hasPrefix("Импорт") != true {
                subtitleLabel.text = "Импорт…"
            }
            return
        }
        subtitleLabel.text = model.summary
    }

    func updateSelectionControls() {
        if !isPerformingAction {
            titleLabel.text = model.title
        }
        refreshSubtitle()
        closeButton.isEnabled = !isPerformingAction
        selectButton.configuration?.title = model.isSelecting ? "Готово" : "Выбрать"
        selectButton.isEnabled = !isPerformingAction
        importButton.isHidden = model.isSelecting
        importButton.isEnabled = !isImporting && !isPerformingAction
        saveButton.isEnabled = !model.selection.isEmpty && !isPerformingAction
        deleteButton.isEnabled = !model.selection.isEmpty && !isPerformingAction
        shareButton.isEnabled = !isPerformingAction
        footer.isHidden = !model.isSelecting
        shareButton.isHidden = !model.isSelecting || model.selection.isEmpty
        view.setNeedsLayout()
    }
}
