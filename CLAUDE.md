# JustCamera: iOS-камера с приватной медиатекой (UIKit, Swift 6, iOS 27+)

Приложение снимает видео и фото, хранит их в приватной медиатеке с PIN (профили «владелец» и «гость»),
умеет редактировать фото и видео, импортировать из Фото и выводить картинку на внешний экран (ТВ).

## Стек
- UIKit, storyboard (`Base.lproj/Main.storyboard`), AppDelegate + SceneDelegate.
- AVFoundation (AVCaptureSession, AVAssetWriter), Core Image, PhotoKit.
- Swift 6 (`SWIFT_VERSION = 6.0`): гонки данных — ошибка сборки.
- Сервисы с одним владельцем потока, собраны в `AppEnvironment` и передаются экранам явно.
  Очереди: `CaptureEngine.sessionQueue`, `RecordingPipeline.writerQueue` / `prewarmQueue`, очередь `AudioSessionService`.
- Сторонних зависимостей нет и не добавлять без спроса.
- Тесты: Swift Testing (`@Test`, `#expect`) в `JustCameraTests/`.
- Цель приложения в Xcode называется `TestCamera` (модуль `TestCamera`, в тестах `@testable import TestCamera`),
  схема — `JustCamera`.

## Структура
Сервисы — модули локального пакета `Modules/` (`Modules/Sources/<Модуль>/`), экраны и сборка приложения — в `JustCamera/`.
Подробно (модули, зависимости, потоки, хранение) → `Docs/ARCHITECTURE.md`.
`Docs/REBUILD.md`, `Docs/REBUILD2.md` (локальные, не в git) — не читать. 
- `App/` — `AppDelegate`, `SceneDelegate`, `AppEnvironment` (сборка сервисов), `AppCoordinator` (+`+Presentation`,
  вся навигация и реакция на блокировку), `AppRoute` (машина Locked → Camera → Library → Viewer → Editor),
  `AppOverlay` (алерты), `ButtonHaptics`.
- `Modules/…/Logging` — `Logger` (весь отладочный вывод).
- `Modules/…/Access` — `AccessSession` (профиль, блокировка, автоблокировка, проверка PIN), `ProfileID`,
  `PINCredential`, `PINAttemptPolicy`, `AccessStorage` + `KeychainAccessStorage`.
- `Modules/…/Audio` — `AudioSessionService`, единственный владелец `AVAudioSession`.
- `Modules/…/Capture` — `CaptureEngine` (`AVCaptureSession`), `CaptureState`, `CaptureQuality`, `ZoomLevel`, `CameraPositionStore`; запись: `RecordingPipeline`
  + `RecordingWriter`, `RecordingFrameSize`, `RecordingAudioFormat`; фильтр кожи: `SkinSmoother` + `FaceTracker` (маска лица);
  `CameraFrameSink` (кадры на ТВ).
- `Camera/` — экран камеры `ViewController` (+`+Capture`, `+Television`, `+SkinFilter`); `CameraDisplay.swift` — сцена и вид ТВ.
- `Display/` — `ExternalDisplayService`, `ExternalDisplayContent`, `TVPictureInPicture` (окно видео на ТВ, `TVVideoLayout`).
- `Modules/…/MediaStorage` — хранилище медиатеки: `MediaStore` (протокол) → `FileMediaStore` (+`+Import`, `+Edits`, `+Order` — свой порядок файлов),
  `MediaChangeBroadcaster`, `StagingRecovery`, `LibraryModels` (`SavedMedia`), `MediaImage` (чтение и поворот картинки),
  `ThumbnailCache` (миниатюры в памяти и на диске), `CoverStore` (обложки видео).
- `Library/` — экраны медиатеки:
  - сетка: `VideoLibraryViewController` (+`+Chrome`, `+Selection`, `+Actions`, `+Playback`), `LibraryGridModel`, `VideoCell`,
    `LibraryEdgeSwipe` (свайп назад), `VideoCoverPickerController` (выбор обложки);
  - просмотр: `MediaViewerController` (+`+Dismiss`, `+Replace`), `MediaPageController`, `MediaViewerTopBar`, `MediaViewerBottomBar`,
    `VideoProgressBar`, `MediaFileInfo` (данные для «Инфо»);
  - PIN: `LibraryPasswordController` — обёртка над SwiftUI `PINEntryView`, `PINKeypad`, `PINEntryModel`, `PINEntryPrompt`;
  - импорт и экспорт: `LibraryImport` + `ImportPhotoPickerHost`, `PhotoPickerSupport`, `HiddenAlbumConfirmation`, `UIButton+HiddenAlbumBadge`.
- `Modules/…/Editing` — `EditService` (сохранение правок), `PhotoRenderer`, `VideoEditComposition`, `CropGeometry`, `TrimGeometry`.
- `Editor/` — экраны `PhotoEditor`, `VideoEditorViewController`, `CropOverlayView`, `AspectRatioStrip`, `TrimControlView`.

Где искать по задаче:
- камера, разрешения, зум, смена камеры → `Capture/CaptureEngine.swift`
- запись, writer, прогрев → `Capture/RecordingPipeline.swift`, `RecordingWriter.swift`; кнопки → `Camera/ViewController+Capture.swift`
- профили, блокировка, проверка PIN → `Access/AccessSession.swift`; вид экрана PIN → `Library/PINEntryView.swift`; реакция UI на блокировку → `App/AppCoordinator.swift`
- открыть/закрыть экран → `App/AppCoordinator+Presentation.swift` (+ `AppRoute`, если новый маршрут)
- сохранение, удаление, импорт, экспорт файлов → `MediaStorage/FileMediaStore*.swift`
- сохранение правок → `Editing/EditService.swift`; звук и Bluetooth → `Audio/AudioSessionService.swift`; ТВ → `Display/`, вид ТВ — `Camera/CameraDisplay.swift`

Куда класть новый код:
- Логика, которой не нужен UIKit-экран, — в сервис нужного модуля `Modules/` (или новый сервис там же), экземпляр в `AppEnvironment`,
  в экран — через свойство/конструктор. Не делать новых синглтонов и глобальной статики.
- Новая операция с файлами — метод в `MediaStore` (протокол) и `FileMediaStore`, с параметром `ProfileID`;
  изменения сообщать через `MediaChange`, не через `NotificationCenter`.
- В модулях `public` — только то, что нужно приложению; `public`-структуре нужен явный `public init`, а `Sendable` писать явно.
  Модули не зависят от экранов; новую зависимость между ними добавлять в `Modules/Package.swift`.
- Новый экран — в папку своей фичи; показывать и закрывать через `AppCoordinator`. Если экран держит фоновую работу,
  реализовать `PendingWorkCancelling`, чтобы блокировка её отменяла.
- Чистую логику (геометрия, форматирование, модели состояний) выносить в отдельный тип и покрывать тестом
  в `JustCameraTests/<Тип>Tests.swift` (`@testable import` нужного модуля).

## Правила
- Работать на ветке `master`, по коммиту на шаг; новые ветки не создавать.
- Не коммитить и не пушить, пока об этом не попросили в текущем сообщении. Не делать force-push.
- Сообщения коммитов всегда писать на русском.
- Попросили закоммитить → сразу запустить скилл `commit` (он же `/commit`), в аргументах: что и зачем сделано.
  Самому в чате не коммитить и дифф не читать. Скилл только коммитит: тесты и `PROGRESS.md` — до него, в конце задачи.
  После скилла команд не запускать: передать его отчёт; что-то странное в коммите — назвать и спросить, а не разбираться самому.
- Не реструктурировать код «заодно»: только то, что нужно для задачи.
- Новые файлы держать до ~300 строк, один основной тип на файл, имя файла = имя типа.
- Всё, что трогает UI, — на главном потоке. Никаких долгих `queue.sync` с главного потока.
- Замыкание из `@MainActor`-кода, которое система может вызвать не с главного потока, помечать `@Sendable` и уходить внутри на main:
  без пометки Swift 6 соберёт его молча, но приложение упадёт при вызове (`CHHapticEngine.resetHandler`, `requestGeometryUpdate`).
- AVCaptureSession меняется только на `sessionQueue`, состояние writer — только на `writerQueue`.
- Любая операция с файлами медиатеки должна знать свой профиль (`ProfileID`).
- Не писать PIN-коды и другие секреты в документы, логи и сообщения коммитов.
- Отладочный вывод — всегда через `Logger.log(...)` (модуль `Logging`). `print`, `NSLog` и `os.Logger` в коде не писать,
  `#if DEBUG` вокруг вызова не ставить: проверка уже внутри `Logger`.

## Не читать (запрещено в `.claude/settings.json`)
`DerivedData/`, `build/`, `*.xcassets`, `xcuserdata/`, `.cursor/` (правила для Cursor, важное уже перенесено сюда),
`.git/`. `project.pbxproj` читать только при изменении настроек сборки, и точечно через grep.

## Сборка и тесты
- Сборка + юнит-тесты (~1 мин): `scripts/check.sh`. Другой симулятор: `SIMULATOR="iPhone 17 Pro" scripts/check.sh`.
- Сборка, установка и запуск на iPhone: `scripts/install.sh [UDID]`, без предварительной сборки под симулятор.
- Схема `JustCamera`, цели `TestCamera` (приложение) и `JustCameraTests`.
- Если нужен сам `xcodebuild` — только с `2>&1 | xcbeautify --quiet`: сырой вывод огромный.

Камеру, запись, Bluetooth, ТВ и Keychain на устройстве в симуляторе не проверить: такие изменения проверяет
человек на iPhone (список «проверить на iPhone» — в `PROGRESS.md`).

## Решения владельца (не менять без его просьбы)
- Кнопка наушников под замком не запускает запись, а только останавливает идущую.
- Медиатека остаётся в iCloud-бэкапе: `isExcludedFromBackup = false` в `FileMediaStore.protect`.

## Состояние проекта
Перед работой с кодом прочитать начало `PROGRESS.md` (`limit: 20`): что в работе и известные баги.
Остальное там (сделанное, проверки на iPhone) — только по задаче. После работы обновить его (коротко).
