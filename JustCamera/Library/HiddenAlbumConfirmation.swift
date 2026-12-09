import UIKit

/// Asks before saving to the Photos Hidden album, with a picture of that album.
@MainActor
enum HiddenAlbumConfirmation {
    static func make(fileCount: Int, isVideo: Bool, onSave: @escaping () -> Void) -> AppAlertController {
        let subject: String
        if fileCount == 1 {
            subject = isVideo ? "это видео" : "это фото"
        } else {
            subject = "выбранные файлы (\(fileCount))"
        }
        let alert = AppAlertController(title: nil, message: "Хотите сохранить \(subject) в альбом «Скрытые»?")
        alert.accessoryView = HiddenAlbumRowView()
        alert.addAction(AppAlertAction(title: "Сохранить", style: .default) { _ in
            ButtonHaptics.shared.play()
            onSave()
        })
        alert.addAction(AppAlertAction(title: "Отмена", style: .cancel) { _ in
            ButtonHaptics.shared.play()
        })
        return alert
    }
}
