# JustCamera: iOS-камера с приватной медиатекой (UIKit, Swift 5, iOS 27+)

Приложение снимает видео и фото, хранит их в приватной медиатеке с PIN (профили «владелец» и «гость»),
умеет редактировать фото и видео, импортировать из Фото и выводить картинку на внешний экран (ТВ).

## Стек
- UIKit, storyboard (`Base.lproj/Main.storyboard`), AppDelegate + SceneDelegate.
- AVFoundation (AVCaptureSession, AVAssetWriter), Core Image, PhotoKit.
- Swift 5.0, `SWIFT_STRICT_CONCURRENCY = minimal`. Переход на Swift 6 отложен (шаг 10 миграции).
- Сервисы с одним владельцем потока, собраны в `AppEnvironment` и передаются экранам явно.
  Очереди: `CaptureEngine.sessionQueue`, `RecordingPipeline.writerQueue` / `prewarmQueue`, очередь `AudioSessionService`.
- Сторонних зависимостей нет и не добавлять без спроса.
- Тесты: Swift Testing (`@Test`, `#expect`) в `JustCameraTests/`.
- Цель приложения в Xcode называется `TestCamera` (модуль `TestCamera`, в тестах `@testable import TestCamera`),
  схема — `JustCamera`.

## Структура (всё в `JustCamera/`)
Подробно (модули, зависимости, потоки, хранение) → `Docs/ARCHITECTURE.md`.
- `App/` — `AppDelegate`, `SceneDelegate`, `AppEnvironment` (сборка сервисов), `AppCoordinator` (+`+Presentation`,
  вся навигация и реакция на блокировку), `AppRoute` (машина Locked → Camera → Library → Viewer → Editor),
  `AppOverlay` (алерты), `ButtonHaptics`.
- `Access/` — `AccessSession` (профиль, блокировка, автоблокировка, проверка PIN), `ProfileID`,
  `PINCredential`, `PINAttemptPolicy`, `AccessStorage` + `KeychainAccessStorage`.
- `Audio/` — `AudioSessionService`, единственный владелец `AVAudioSession`.
- `Camera/` — `CaptureEngine` (`AVCaptureSession`), `CaptureState`, `ZoomLevel`, `CameraPositionStore`, `RecordingPipeline` + `RecordingWriter`,
  `RecordingFrameSize`; экран камеры `ViewController` (+`+Capture`, `+Television`); `CameraDisplay.swift` — сцена и вид ТВ.
- `Display/` — `ExternalDisplayService`, `ExternalDisplayContent`, `CameraFrameSink`.
- `Library/` — хранилище: `MediaStore` (протокол) → `FileMediaStore` (+`+Import`, `+Edits`), `MediaChangeBroadcaster`,
  `StagingRecovery`, `LibraryModels` (`SavedMedia`), `MediaImage` (миниатюры).
  Экраны: `VideoLibraryViewController` (+`+Chrome`, `+Selection`, `+Actions`, `+Playback`) и `LibraryGridModel`,
  `VideoCell`, `MediaViewerController` (+`MediaPageController`, `MediaViewerTopBar`, `VideoProgressBar`), `LibraryPasswordController`,
  `LibraryImport` + `ImportPhotoPickerHost`.
- `Editor/` — `EditService` (сохранение правок), `PhotoRenderer`, `VideoEditComposition`, `CropGeometry`, `TrimGeometry`;
  экраны `PhotoEditor`, `VideoEditorViewController`, `CropOverlayView`, `AspectRatioStrip`, `TrimControlView`.

Где искать по задаче:
- камера, разрешения, зум, смена камеры → `Camera/CaptureEngine.swift`
- запись, writer, прогрев → `Camera/RecordingPipeline.swift`, `RecordingWriter.swift`; кнопки → `Camera/ViewController+Capture.swift`
- профили, блокировка, PIN → `Access/AccessSession.swift`; реакция UI на блокировку → `App/AppCoordinator.swift`
- открыть/закрыть экран → `App/AppCoordinator+Presentation.swift` (+ `AppRoute`, если новый маршрут)
- сохранение, удаление, импорт, экспорт файлов → `Library/FileMediaStore*.swift`
- сохранение правок → `Editor/EditService.swift`; звук и Bluetooth → `Audio/AudioSessionService.swift`; ТВ → `Display/`

Куда класть новый код:
- Логика, которой не нужен UIKit-экран, — в сервис нужной папки (или новый сервис там же), экземпляр в `AppEnvironment`,
  в экран — через свойство/конструктор. Не делать новых синглтонов и глобальной статики.
- Новая операция с файлами — метод в `MediaStore` (протокол) и `FileMediaStore`, с параметром `ProfileID`;
  изменения сообщать через `MediaChange`, не через `NotificationCenter`.
- Новый экран — в папку своей фичи; показывать и закрывать через `AppCoordinator`. Если экран держит фоновую работу,
  реализовать `PendingWorkCancelling`, чтобы блокировка её отменяла.
- Чистую логику (геометрия, форматирование, модели состояний) выносить в отдельный тип и покрывать тестом
  в `JustCameraTests/<Тип>Tests.swift`.

## Правила
- Работать на ветке `master`, новые ветки не создавать.
- Не коммитить и не пушить, пока об этом не попросили в текущем сообщении. Не делать force-push.
- Сообщения коммитов всегда писать на русском.
- Не реструктурировать код «заодно»: только то, что нужно для задачи.
- Новые файлы держать до ~300 строк, один основной тип на файл, имя файла = имя типа.
- Всё, что трогает UI, — на главном потоке. Никаких долгих `queue.sync` с главного потока.
- AVCaptureSession меняется только на `sessionQueue`, состояние writer — только на `writerQueue`.
- Любая операция с файлами медиатеки должна знать свой профиль (см. баг 1 в PROGRESS.md).
- Не писать PIN-коды и другие секреты в документы, логи и сообщения коммитов.
- Отладочный вывод только под `#if DEBUG`.

## Не читать (запрещено в `.claude/settings.json`)
`DerivedData/`, `build/`, `*.xcassets`, `xcuserdata/`, `.cursor/` (правила для Cursor, важное уже перенесено сюда),
`.git/`. `project.pbxproj` читать только при изменении настроек сборки, и точечно через grep.

## Сборка и тесты
Сырой вывод `xcodebuild` огромный. Всегда фильтровать.
Сборка + юнит-тесты одной командой: `scripts/check.sh`. Сборка, установка и запуск на iPhone: `scripts/install.sh`.

Схема `JustCamera`, цели `TestCamera` (приложение), `JustCameraTests`, `JustCameraUITests`.
Вывод всегда через `xcbeautify --quiet` (установлен): показывает только ошибки, предупреждения и итог.

Сборка (~10 с с кешем):
```sh
xcodebuild -project JustCamera.xcodeproj -scheme JustCamera \
  -destination 'generic/platform=iOS Simulator' build 2>&1 | xcbeautify --quiet
```

Юнит-тесты (~1 мин; имя симулятора — из `xcrun simctl list devices available | grep iPhone`):
```sh
xcodebuild -project JustCamera.xcodeproj -scheme JustCamera \
  -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:JustCameraTests \
  test 2>&1 | xcbeautify --quiet
```

Если нужно поставить на iPhone: одна сборка сразу под устройство (`-destination 'id=<UDID>'`), без предварительной
сборки под симулятор. UDID iPhone брать из `xcrun devicectl list devices`, сборку для проверки кода не дублировать.

Если `xcbeautify` вдруг нет, хвост: `2>&1 | grep -E "error:|warning:|failed|\*\* (BUILD|TEST)" | head -50`.

Камеру, запись, Bluetooth, ТВ и Keychain на устройстве в симуляторе не проверить: такие изменения проверяет
человек на iPhone (список «проверить на iPhone» — в `PROGRESS.md`).

## Решения владельца (не менять без его просьбы)
- Кнопка наушников под замком не запускает запись, а только останавливает идущую.
- Медиатека остаётся в iCloud-бэкапе: `isExcludedFromBackup = false` в `FileMediaStore.protect`.

## Чтение вывода
Хук обрезает вывод Bash больше ~4 КБ, команду приходится гонять заново. Если ждёшь большой вывод
(grep по проекту, несколько `sed` в одной команде, `git diff`), сразу бери `ctx_execute` или `Read` с `limit`.
Для маленьких команд (`git status`, один `sed`, сборка через `xcbeautify`) обычный Bash лучше.

## Состояние проекта
Что сделано, что в работе, решения и известные баги → `PROGRESS.md`.
В начале сессии: прочитать `PROGRESS.md`. В конце: обновить его (коротко).
