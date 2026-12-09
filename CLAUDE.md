# JustCamera: iOS-камера с приватной медиатекой (UIKit, Swift 5, iOS 27+)

Приложение снимает видео и фото, хранит их в приватной медиатеке с PIN (профили «владелец» и «гость»),
умеет редактировать фото и видео, импортировать из Фото и выводить картинку на внешний экран (ТВ).

## Стек
- UIKit, storyboard (`Base.lproj/Main.storyboard`), AppDelegate + SceneDelegate.
- AVFoundation (AVCaptureSession, AVAssetWriter), Core Image, PhotoKit.
- Swift 5.0, без строгой проверки конкурентности. GCD-очереди: `sessionQueue`, `writerQueue`, `prewarmQueue`.
- Сторонних зависимостей нет и не добавлять без спроса.
- Тесты: Swift Testing (`@Test`, `#expect`) в `JustCameraTests/`, их пока очень мало.

## Структура (всё в `JustCamera/`)
- `App/` — AppDelegate, SceneDelegate, `AppOverlay` (алерты), `ButtonHaptics`.
- `Camera/` — `ViewController` (главный экран, ~600 строк) и расширения:
  - `ViewController+Capture.swift` — сессия захвата, запись, writer, прогрев.
  - `ViewController+Television.swift` — внешний экран; `CameraDisplay.swift` — рендер для ТВ.
- `Library/` — медиатека:
  - `VideoLibrary.swift` — хранилище файлов по профилям (enum со статикой).
  - `VideoLibraryViewController.swift` — сетка (~730 строк), `LibraryPaging.swift` — листание.
  - `LibraryPlayerViewController`, `PhotoViewController` — просмотр.
  - `LibraryPasswordController` — экран PIN; `LibraryImport` + `ImportPhotoPickerHost` — импорт из Фото.
- `Editor/` — `PhotoEditor`, `VideoEditorViewController`, `CropOverlayView`, `TrimControlView`.
- `Docs/ARCHITECTURE.md` — целевая архитектура и план миграции. Читать только для рефакторинга.

Где искать по задаче:
- запись/камера → `Camera/ViewController+Capture.swift`
- профили, блокировка, PIN → `Camera/ViewController.swift` (`isAppLocked`) + `Library/VideoLibrary.swift`
- сохранение/удаление файлов → `Library/VideoLibrary.swift`

## Правила
- Работать на ветке `master`, новые ветки не создавать.
- Не коммитить и не пушить, пока об этом не попросили в текущем сообщении. Не делать force-push.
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

Сборка:
```sh
xcodebuild -project JustCamera.xcodeproj -scheme JustCamera \
  -destination 'generic/platform=iOS Simulator' build 2>&1 | xcbeautify --quiet
```

Тесты (имя симулятора взять из `xcrun simctl list devices available | grep iPhone`):
```sh
xcodebuild -project JustCamera.xcodeproj -scheme JustCamera \
  -destination 'platform=iOS Simulator,name=iPhone 17' test 2>&1 | xcbeautify --quiet
```

Если `xcbeautify` не установлен (`brew install xcbeautify`), заменить хвост на:
`2>&1 | grep -E "error:|warning:|\*\* (BUILD|TEST)" | head -50`

Камеру и запись в симуляторе не проверить: такие изменения проверяет человек на устройстве.

## Состояние проекта
Что сделано, что в работе, решения и известные баги → `PROGRESS.md`.
В начале сессии: прочитать `PROGRESS.md`. В конце: обновить его (коротко).
