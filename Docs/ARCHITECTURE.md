# JustCamera: архитектура

Описывает код после миграции (шаги 1–9, коммиты 0f694f9..8f8f824 в master).
Читать при рефакторинге и при добавлении нового сервиса или экрана.

## Принцип
Экраны показывают состояние и отдают команды. Логика живёт в сервисах, у каждого один владелец
потока. Сервисы собраны в `AppEnvironment` и передаются экранам явно: синглтонов почти нет
(исключения — `AudioSessionService.shared`, потому что `AVAudioSession` общий на процесс, и `ButtonHaptics.shared`),
`AppDelegate.cameraController` и `enum VideoLibrary` удалены.

## Модули
Сервисы лежат в локальном пакете `Modules/` (один пакет, продукт `Modules`), модули `Logging`, `Access`, `Audio`, `MediaStorage`,
`Editing`, `Capture`: границы проверяет компилятор. Экраны, `AppEnvironment` и `ExternalDisplayService` — в цели приложения
(`JustCamera/`): экраны и координатор ссылаются друг на друга, поэтому в пакет не вынесены.

| Модуль или папка / тип | Отвечает за | Поток |
|---|---|---|
| `App/AppEnvironment` | собирает сервисы один раз (`AppDelegate.environment` = `AppEnvironment.live()`) | main |
| `App/AppCoordinator` (+`+Presentation`) | навигация: оверлеи, медиатека, плеер, экран PIN; реакция на блокировку; чёрная шторка | main |
| `App/AppRoute` | чистая машина маршрутов, покрыта тестами | — |
| `Access/AccessSession` | состояние `locked` / `unlocked(ProfileID)`, проверка PIN, лимит попыток, автоблокировка через 5 с в фоне | main (хеширование в `Task.detached`) |
| `Access/KeychainAccessStorage` | хеши PIN и счётчик ошибок в Keychain (за протоколом `AccessStorage`) | вызывающий |
| `Access/PINCredential`, `PINAttemptPolicy` | PBKDF2-SHA256 с солью; задержки после ошибок | — |
| `MediaStorage/MediaStore` → `FileMediaStore` (+`+Import`, `+Edits`, `+Order`), `CoverStore`, `ThumbnailCache` | папки профилей, список и свой порядок, обложки видео, миниатюры, удаление, staging, импорт из Фото, экспорт в скрытый альбом, правки, поток `MediaChange` | потокобезопасен (`NSLock`), файловая работа на потоке вызывающего — звать не с главного |
| `Audio/AudioSessionService` | единственный, кто настраивает `AVAudioSession`: режимы `recording` / `playbackWhileRecording` / `playback`, выбор Bluetooth-входа, хаптика во время записи | своя очередь `audio.session.queue` |
| `Capture/CaptureEngine` | `AVCaptureSession`: разрешения, входы/выходы, качество, зум, смена камеры с откатом, прерывания, `mediaServicesWereReset`, пауза под просмотр; наружу `AsyncStream<CaptureState>` | `sessionQueue` |
| `Capture/RecordingPipeline` (+`RecordingWriter`) | запись как значение `Recording(url, profile)`; writer, рендер кадра, фоновый прогрев, остановка при нехватке места (< 500 МБ) | `writerQueue`, `prewarmQueue`, `spaceQueue`; флаги под `NSLock` |
| `Capture/SkinSmoother` + `FaceTracker` | фильтр кожи на кадрах камеры (превью, ТВ, запись); маска лица через Vision | очередь кадров; поиск лица — `camera.face.queue` |
| `Display/ExternalDisplayService` (+`TVPictureInPicture`) | модель `ExternalDisplayContent` для ТВ (камера / фото / видео + вьюпорт + поворот), включение сцены ТВ | main |
| `Capture/CameraFrameSink` | кадры камеры на ТВ без `sync` с главного | `NSLock` |
| `Editing/EditService` (+`PhotoRenderer`, `VideoEditComposition`) | сохранение правок: фото в полном разрешении через ImageIO с метаданными, отменяемый экспорт видео | `Task.detached`, отмена через отмену задачи |
| `Camera/ViewController` (+`+Capture`, `+Television`, `+SkinFilter`) | экран камеры: превью, кнопки, приём кадров (`videoOutputQueue`, `audioOutputQueue`) и раздача их в `RecordingPipeline` и `CameraFrameSink` | main + очереди вывода |
| `Library/VideoLibraryViewController` (+`+Chrome`, `+Selection`, `+Actions`, `+Playback`) | сетка медиатеки; список и выбор в `LibraryGridModel` (чистая модель с тестами) | main |
| `Library/MediaViewerController` (+`+Dismiss`, `+Replace`, `MediaPageController`, `MediaViewerTopBar`, `MediaViewerBottomBar`, `VideoProgressBar`) | единый просмотр фото и видео, листание по URL файла, панели неподвижны | main |
| `Library/LibraryPasswordController` | экран PIN (обёртка над SwiftUI `PINEntryView`, состояние в `PINEntryModel`), проверку делает `AccessSession.submit` | main |
| `Editor/PhotoEditor`, `VideoEditorViewController` | редакторы; профиль берут из папки файла (`media.profile(owning:)`) | main |

## Зависимости
Сверху вниз, без обратных ссылок:

```
SceneDelegate ─▶ AppCoordinator ─▶ экраны (камера, медиатека, просмотр, редакторы, PIN)
                       │                        │
                       └──────▶ AppEnvironment ◀┘
                                     │
   AccessSession ─▶ AccessStorage (Keychain)
   CaptureEngine ─▶ AudioSessionService
   RecordingPipeline ─▶ MediaStore ◀─ EditService
   ExternalDisplayService ─▶ CameraFrameSink
```

Между модулями (`Modules/Package.swift`): `Audio → Logging`; `MediaStorage → Access`; `Editing → Access, MediaStorage`;
`Capture → Access, Audio, Logging, MediaStorage`.

- Сервисы не знают про экраны и координатор. UIKit в сервисах: `ExternalDisplayService` работает со сценой
  и `CameraDisplayView`; `MediaStore` принимает `NSItemProvider` / `PHAsset`.
- Экраны не ищут друг друга: открытие и закрытие идёт через `AppCoordinator`.
  `showAppOverlay` / `closeAppOverlay` находят координатор через сцену окна.

## Правила потоков
- UI, `AppCoordinator`, `AccessSession`, `ExternalDisplayService`, `AppEnvironment` — `@MainActor`.
- `AVCaptureSession` меняется только на `CaptureEngine.sessionQueue`.
- Состояние writer — только на `RecordingPipeline.writerQueue`. Главный поток читает лишь
  `isRecording` (флаг под `NSLock`); `queue.sync` с главного потока нет нигде.
- `AVAudioSession` настраивает только `AudioSessionService` на своей очереди; `activate` ненадолго
  блокирует вызывающую очередь — звать не с главного.
- `FileMediaStore` и `EditService` — `Sendable`-классы, не actor: тяжёлую работу запускать в `Task.detached`.
- Completion-колбэки сервисов приходят на main (`@MainActor` в сигнатуре).
- Swift 6; `@unchecked Sendable` и `nonisolated(unsafe)` держатся на очередях и замках выше.

## Поток данных: запись
1. Кнопка (или кнопка наушников) → `ViewController.startRecording`.
2. Профиль берётся один раз: `access.currentProfile`; под замком он `nil` → запись не стартует.
3. `RecordingPipeline.start(profile:)` → `media.recordingURL(for:)` даёт файл
   `RecordingStaging/rec-<profile>-<UUID>.mp4`; создаётся `Recording(url, profile)`.
4. Кадры с `videoOutputQueue` / `audioOutputQueue` → `appendVideo` / `appendAudio`; writer пишет
   mp4 одним куском (без фрагментов): при падении во время записи файл теряется.
5. Writer не запустился, упал или кончается место → один раз `onWriterFailure`, экран останавливает запись;
   записанное сохраняется с итогом `savedUntilFailure`.
6. `stop` → `media.saveRecording(url, to: recording.profile)` — в профиль, с которым запись началась,
   даже если приложение успело заблокироваться. Уход в фон останавливает и сохраняет запись.
7. `MediaStore` публикует `MediaChange(profile:)`; сетка слушает `changes()` и реагирует только на свой профиль.

## Поток данных: импорт
1. Координатор открывает медиатеку с `profile: ProfileID` из `access.currentProfile`.
2. `LibraryImport.importPickerResults` фиксирует `profile` в начале импорта.
3. По файлу: `media.importAsset(_:into: profile)` (PhotoKit) или `importProvider(_:into: profile)`;
   после каждого файла — `MediaChange`, сетка обновляется.
4. Блокировка отменяет задачу импорта между файлами; уже импортированные файлы остаются.

## Правки
Редактор берёт профиль из папки файла (`media.profile(owning:)`) и вызывает `EditService.savePhoto` / `saveVideo`.
Результат рендерится в scratch-файл (`media.editingURL`), затем `addEdited` (новый файл) или `replaceOriginal`
(замена с сохранением дат; при смене формата файл переименовывается). `MediaChange.replaced` сообщает
старый → новый URL: ячейка, открытый просмотр и плеер перечитывают файл. Отмена не оставляет файлов.

## Навигация
`AppRoute`: `Locked → Camera → Library → Viewer → Editor` и обратно по одному шагу; `lock` разрешён из любого
состояния и ведёт в `Locked`. Алерты и пикеры лежат поверх маршрута и его не меняют.
Все экраны — дочерние контроллеры камеры поверх превью (камера держит свой слой, ТВ — свою сцену).

Блокировка (`AccessSession` → `locked`, в том числе автоблокировка после 5 с в фоне): экран PIN встаёт поверх
того, что открыто; медиатека, просмотрщики и редакторы остаются под ним (модальные листы и пикеры закрываются).
Вход тем же профилем просто убирает экран PIN. Вход другим профилем закрывает всё до камеры и вызывает
`cancelPendingWork()` у экранов с `PendingWorkCancelling` (загрузка, действия, импорт, экспорт/сохранение).
На `sceneWillResignActive` окно закрывает чёрная шторка, снимается на `sceneDidBecomeActive`.
Кнопка наушников под замком только останавливает идущую запись.

## Хранение
- `Application Support/Accounts/<owner|guest>/` — файлы профилей (`ProfileID.storageName`, имена не менять).
- `Application Support/RecordingStaging/` — идущие записи и scratch-файлы правок и импорта.
  При запуске `recoverStaging` (из `SceneDelegate`, в фоне): `rec-<profile>-*.mp4`, который воспроизводится,
  переносится в свой профиль, остальное удаляется (`StagingRecovery`).
- `Application Support/Covers/<owner|guest>/<файл>.jpg` — выбранные обложки видео (`CoverStore`);
  `.order.json` в папке профиля — свой порядок файлов.
- `Caches/Thumbnails/<owner|guest>/<файл>.jpg` — миниатюры сетки (`ThumbnailCache`): при импорте создаются до
  `MediaChange`, для остальных файлов — при первом показе; удаляются вместе с файлом, правкой или сменой обложки.
- Защита файлов `completeUnlessOpen`; папки остаются в бэкапе (`isExcludedFromBackup = false`).
- PIN: только хеши PBKDF2-SHA256 (100 000 итераций, соль) в Keychain,
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Первый запуск засевает хеши прежних кодов; после входа
  хеш пересчитывается с новой солью. Ошибки: 4 попытки свободно, затем 30 с, 1, 5, 15, 60 мин.

## Внешний экран (ТВ)
Камера регистрирует аксессуарную сцену (`registerSceneAccessory(.externalNonInteractive)`, делегат
`CameraDisplayDelegate`), которая подключает `CameraDisplayView` к `ExternalDisplayService`.
Экраны меняют только модель (`showCamera` / `showPhoto` / `showVideo`, вьюпорт, поворот), сцена перерисовывается
из неё. Включена ли сцена — считается из модели и того, открыта ли медиатека.
Видео из медиатеки идёт в окне поверх камеры или на весь экран (`TVVideoLayout`: `mini` → `half` → `full`, место окна
считает `TVPictureInPicture`). Пока ТВ показывает камеру, она не выключается на время просмотра
(`suspendForPlayback(keepCamera:)`, звук `playbackWhileRecording`). `CameraFrameSink` на паузе, только когда камеры
на ТВ не видно: фото или видео на весь экран.

## Тесты
Swift Testing в `JustCameraTests/`: геометрия, `AccessSession` и PIN, `FileMediaStore` на временной папке, `ThumbnailCache`,
`AppRoute`, `LibraryGridModel`, `RecordingPipeline` (кадры → воспроизводимый файл), `EditService`, `PhotoRenderer`,
`ExternalDisplayService`. Камеру, Bluetooth, ТВ и Keychain на устройстве проверяет человек.
