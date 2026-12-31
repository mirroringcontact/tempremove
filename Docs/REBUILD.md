# JustCamera: описание для сборки с нуля

Файл для ИИ-модели (или разработчика), у которой нет исходников. Состоит из двух независимых частей:

- **Часть A. Приложение** — что построить: проект Xcode, поведение, экраны, тексты, числа, тесты, порядок работ.
- **Часть B. Настройка Claude Code** — как работать: правила, скиллы, MCP, права, скрипты. Для самого приложения не нужна.

Как читать: точные числа и тексты в «кавычках» — требования, а не примеры. Имена типов и файлов желательно сохранить: на них ссылаются
часть B и тесты. Блоки «Известный баг оригинала» описывают, чего повторять **не** надо.

Чего здесь нет намеренно (спросить у владельца): два PIN-кода, команда подписи Apple, картинки иконки приложения.

---

# Часть A. Приложение

## 1. Что это
Личная камера для iPhone с приватной медиатекой. Экран съёмки почти пустой: превью во весь экран, кнопки невидимые, отклик — вибрацией.
Приложение всегда открывается экраном PIN. Кодов два, каждый открывает свой профиль: **владелец** (`owner`) или **гость** (`guest`), у каждого своя
медиатека. Экран не подсказывает, что профилей два.

Что умеет:
1. Снимать видео 4K или 1920 строго 16:9 со звуком (в том числе с AirPods), менять камеру и зум 1×/2×/4×, сглаживать кожу лица. Фото приложение **не** снимает: они приходят импортом.
2. Хранить видео и фото внутри приложения, импортировать оригиналы из Фото, экспортировать в альбом «Скрытые» или через «Поделиться».
3. Смотреть, листать, поворачивать, задавать свой порядок и обложки, заменять файл другим.
4. Править: видео — обрезка по времени, кадр, поворот, звук; фото — кадр и поворот.
5. Выводить камеру, фото и видео на ТВ (AirPlay или кабель) отдельной картинкой, без интерфейса.
6. Блокироваться через 5 с в фоне и прятать содержимое в переключателе приложений.

Интерфейс на русском, тексты системных запросов доступа — на английском. Аналитики, сети, аккаунтов и сторонних библиотек нет.

## 2. Проект Xcode
- Xcode 27.3, iOS 27.0+, только iPhone (`TARGETED_DEVICE_FAMILY = 1`; у тестов `1,2`), `iphoneos iphonesimulator`; Catalyst, «Designed for iPhone» на Mac и visionOS выключены.
- UIKit + storyboard, SwiftUI только для экрана PIN. Swift 5.0, `SWIFT_STRICT_CONCURRENCY = minimal`. Зависимостей нет.
  Фреймворки: AVFoundation, AVKit, Core Image, Vision, Photos/PhotosUI, ImageIO, UniformTypeIdentifiers, Core Haptics, Security, CommonCrypto.
- `JustCamera.xcodeproj` с синхронизируемыми папками (файл, созданный на диске, сам попадает в цель; `Info.plist` из цели исключён).
  Цели: **`TestCamera`** (приложение; модуль `TestCamera`, папка `JustCamera/`), `JustCameraTests` (Swift Testing, `TEST_HOST` = TestCamera.app), `JustCameraUITests` (шаблон Xcode).
  Общая (shared) схема `JustCamera`. Имя цели историческое; если менять, то и `@testable import`, и `scripts/install.sh`.
- Bundle id оригинала `com.2020apps.camerasample.JustCamera4`. Тот же id = обновление поверх с сохранением медиатеки и PIN; для отдельной копии взять другой. Версия 1.0 (1), подпись Automatic.
- `GENERATE_INFOPLIST_FILE = YES` плюс `JustCamera/Info.plist`, где только `UIApplicationSceneManifest`: без нескольких сцен, конфигурация `Default Configuration`,
  делегат `$(PRODUCT_MODULE_NAME).SceneDelegate`, storyboard `Main`.
- Ключи Info.plist из настроек сборки: `UILaunchStoryboardName = LaunchScreen` (просто чёрный view), `UIMainStoryboardFile = Main`, `UIApplicationSupportsIndirectInputEvents = YES`,
  ориентации LandscapeLeft, LandscapeRight, Portrait (без upside down).
  - `NSCameraUsageDescription`: `JustCamera uses the camera to record videos.`
  - `NSMicrophoneUsageDescription`: `JustCamera uses the microphone to record sound with your videos.`
  - `NSPhotoLibraryAddUsageDescription`: `Save recorded videos to the photo library.`
  - `NSPhotoLibraryUsageDescription`: `Select photos and videos to import into your private library.`
- Ассеты: `AppIcon` (светлая, тёмная, тонированная), `AccentColor`. Entitlements и фоновых режимов нет: запись в фоне не продолжается, а останавливается и сохраняется.
- `.gitignore`: `.DS_Store`, `xcuserdata/`, `build/`, `DerivedData/`, `.build/`, `.swiftpm/`, `.claude/settings.local.json`.

## 3. Архитектура
Экраны показывают состояние и отдают команды, логика живёт в сервисах. У каждого сервиса один владелец потока. Сервисы создаёт `AppEnvironment`, экраны получают их явно.
Синглтонов два: `AudioSessionService.shared` (аудиосессия одна на процесс) и `ButtonHaptics.shared`.

```
JustCamera/
  App/      AppDelegate, SceneDelegate, AppEnvironment, AppCoordinator(+Presentation), AppRoute, AppOverlay, ButtonHaptics
  Access/   AccessSession, ProfileID, PINCredential, PINAttemptPolicy, AccessStorage, KeychainAccessStorage
  Audio/    AudioSessionService
  Camera/   CaptureEngine, CaptureState, ZoomLevel, CameraPositionStore, RecordingPipeline, RecordingWriter, RecordingFrameSize,
            RecordingAudioFormat, SkinSmoother, FaceTracker, ViewController(+Capture, +Television, +SkinFilter), CameraDisplay
  Display/  ExternalDisplayService, ExternalDisplayContent, CameraFrameSink, TVPictureInPicture
  Library/  MediaStore, FileMediaStore(+Import, +Edits, +Order), MediaChangeBroadcaster, StagingRecovery, LibraryModels, MediaImage, CoverStore,
            VideoLibraryViewController(+Chrome, +Selection, +Actions, +Playback), LibraryGridModel, VideoCell, LibraryEdgeSwipe,
            MediaViewerController(+Dismiss, +Replace), MediaPageController, MediaViewerTopBar, MediaViewerBottomBar, VideoProgressBar, MediaFileInfo,
            VideoCoverPickerController, LibraryPasswordController, PINEntryView, PINKeypad, PINEntryModel, PINEntryPrompt,
            LibraryImport, ImportPhotoPickerHost, PhotoPickerSupport, HiddenAlbumConfirmation, UIButton+HiddenAlbumBadge
  Editor/   EditService, PhotoRenderer, VideoEditComposition, CropGeometry, TrimGeometry, PhotoEditor, VideoEditorViewController,
            CropOverlayView, AspectRatioStrip, TrimControlView
```

Зависимости идут только вниз; сервисы не знают про экраны и координатор:

```
SceneDelegate → AppCoordinator → экраны → AppEnvironment
AccessSession → AccessStorage (Keychain)        CaptureEngine → AudioSessionService
RecordingPipeline → MediaStore ← EditService    ExternalDisplayService → CameraFrameSink
```

**Правила потоков**
- UI, `AppCoordinator`, `AccessSession`, `ExternalDisplayService`, `AppEnvironment` — `@MainActor`.
- `AVCaptureSession` меняется только на `sessionQueue`, состояние writer — только на `writerQueue`, `AVAudioSession` — только в `AudioSessionService`.
- Никаких `queue.sync` с главного потока: ему доступны лишь флаги под `NSLock`.
- `FileMediaStore` и `EditService` — потокобезопасные классы; их файловая работа блокирует поток, поэтому из UI — через `Task.detached`.
- Колбэки сервисов приходят на главный поток. Отладочный вывод — только под `#if DEBUG`.

## 4. Запуск, навигация, блокировка (`App/`, `Access/`)

### 4.1 `AppDelegate`
- `@main`, `lazy var environment = AppEnvironment.live()`. На старте `isIdleTimerDisabled = true`.
- `supportedInterfaceOrientationsFor`: `.landscape`; `.allButUpsideDown`, если `allowsPortrait` или корневой `ViewController.allowsPortraitScreens == true`.
- `setPortraitAllowed(_:)` — временно разрешает portrait (нужно системному Face ID альбома «Скрытые» в пикере фото).
  При запрете, если хост сам не держит portrait, вызывает `requestGeometryUpdate` с маской `landscapeMaskAfterPortrait`
  и у всех окон `setNeedsUpdateOfSupportedInterfaceOrientations()`.
- Свободная функция `landscapeMaskAfterPortrait(device:interface:)`: device `.landscapeLeft` → interface `.landscapeRight` и наоборот;
  иначе — текущая landscape-сторона интерфейса, по умолчанию `.landscapeRight`.

### 4.2 `AppEnvironment` (`@MainActor final class`)
Создаёт сервисы один раз: `access`, `media` (протокол `MediaStore`), `audio` (по умолчанию `.shared`), `capture = CaptureEngine(audio:)`,
`recorder = RecordingPipeline(media:)`, `edits = EditService(media:)`, `display = ExternalDisplayService()`, `skinSmoother = SkinSmoother()`.
`live()`: `KeychainAccessStorage()` и `FileMediaStore(root: Application Support)`.

### 4.3 `SceneDelegate`
`willConnectTo`: в `Task.detached(.utility)` — `media.prepare()`, затем `await media.recoverStaging()`. Фон окна чёрный.
Корневой `ViewController` из storyboard получает `environment` и `coordinator`, затем `loadViewIfNeeded()` и сразу
`coordinator.presentLockIfNeeded()` — экран PIN должен встать до первого кадра. Не подгонять окно под `screen.bounds`:
PIN раскладывался в неверной ориентации. Остальные методы сцены просто передаются координатору.

### 4.4 `AppRoute` — чистая машина состояний
Маршруты `locked, camera, library, viewer, editor`; события `unlocked, lock, open/close Library, Viewer, Editor`.
`static next(from:on:) -> AppRoute?`: `lock` из любого → `locked`; `locked+unlocked → camera`; `camera ⇄ library ⇄ viewer ⇄ editor`
по одному шагу; всё остальное — `nil` (событие игнорируется). `showsLibraryContent` = library/viewer/editor.
Здесь же протокол `@MainActor PendingWorkCancelling { func cancelPendingWork() }`.

### 4.5 `AppCoordinator` (`@MainActor`) — вся навигация
Все экраны — дочерние контроллеры камеры (`host: ViewController`), их view лежит поверх превью. Камера держит свой слой, ТВ — свою сцену.
Состояние: `route`, стек `overlays`, `closingOverlays`, `libraryController`, `edgeSwipe`, `weak lockController`, `isTransitioning`,
чёрная шторка `curtain`, `lastProfile`, `profileUnderLock`. `static of(_:)` находит координатор через `SceneDelegate` сцены окна,
иначе — по цепочке `parent` до `ViewController`.

**Жизненный цикл**
- `sceneWillResignActive` → чёрная шторка на всё окно (снимок в переключателе приложений не должен показать контент).
- `sceneDidBecomeActive` → показать замок, если нужен, затем снять шторку.
- `sceneWillEnterForeground` → `access.noteWillEnterForeground()`, показать замок, если нужен.
- `sceneDidEnterBackground` → `host.stopRecordingForBackground()` (запись сохраняется), `access.noteEnteredBackground()`.

**Блокировка** (`presentLockIfNeeded`): только если заблокировано, замка ещё нет и view хоста в окне. Из `camera` → событие `lock`.
Если открыт контент медиатеки: запомнить `profileUnderLock = lastProfile`, закрыть системные модальные окна над медиатекой и оверлеями.
`display.setLocked(true)`, показать `LibraryPasswordController` без анимации (`allowsCancel = false`, `closesOnGrant = false`).
- **Вход тем же профилем** поверх медиатеки: снять замок, экраны остаются как были.
- **Вход другим профилем**: `tearDownForLock()` — закрыть все оверлеи сверху вниз и медиатеку без анимации, вызвать `cancelPendingWork()`,
  вернуть захват камеры; затем `unlocked`.
- **Вход в камеру**: `endLibraryPlayback`, `resumeCaptureSession`, `becomeFirstResponder`, закрыть замок под чёрной шторкой с поворотом
  в landscape (`turnToLandscapeCovered`); если поворот не нужен — обычное закрытие. В течение 2–3 с после входа повороты мгновенные (`instantTurnsUntil`).

> Известный баг оригинала, повторять не нужно: если приложение заблокировалось при открытом алерте над медиатекой, системный алерт
> закрывается, а его пустой прозрачный `AppAlertController` остаётся в `overlays`, и медиатека не реагирует на касания.
> При блокировке такие оверлеи надо удалять из стека.

**Медиатека**: `presentLibrary` — только из `camera`, без оверлеев и переходов, профиль из `access.currentProfile`.
Появление 0,3 с easeOut: alpha 0→1 и сдвиг 36 pt вверх (без сдвига при Reduce Motion). `closeLibrary` — только при пустом `overlays`:
если интерфейс в portrait — через `turnToLandscapeCovered`, иначе 0,25 с easeIn: alpha → 0 и сдвиг 36 pt вниз. После закрытия:
`display.setLibraryOpen(false)`, `endLibraryPlayback`, `resumeCaptureSession`, `becomeFirstResponder`, `refreshInterfaceOrientation`.

**Свайп назад от левого края** (`LibraryEdgeSwipe`): только на маршруте `library` без оверлеев. Медиатека едет за пальцем, тень слева
(радиус 14, смещение −4, прозрачность 0,5), на время свайпа `setRecordingDimSuppressed(true)`. Закрыть, если сдвиг > 40 % ширины
или скорость > 600 pt/с; длительность `max(0,12; 0,28·(1−сдвиг/ширина))`. Иначе пружина назад 0,3 с, damping 0,9.

**Оверлеи**: `showOverlay` / `closeOverlay` — fade 0,2 с; закрыть можно только верхний и не дважды. Просмотрщик и редакторы меняют `route`,
остальные — нет. У каждого экрана `accessibilityViewIsModal = true`, у хоста `accessibilityElements = [верхний view]`.
Обычный оверлей занимает `window.screen.bounds`, экран PIN прикреплён ограничениями к хосту с выносом 24 pt во все стороны
(превью рисуется на 1 % шире view, при повороте иначе видна полоска камеры). Вызывать `begin/endAppearanceTransition` вручную.

### 4.6 `AppOverlay` — алерты
`UIViewController.showAppOverlay(_:)` / `closeAppOverlay(completion:)` — обёртки над координатором.
`AppAlertController(title:message:)` + `AppAlertAction(title, style: default|cancel|destructive, handler)`.
- **Медиатека открыта** → прозрачный оверлей, который на следующем такте показывает системный `UIAlertController`: есть видимая `sourceView` →
  `.actionSheet` с `popoverPresentationController.sourceItem`, иначе `.alert`. У action sheet без cancel добавить «Отмена»
  (иначе после тапа мимо останется пустой оверлей). Обработчик сначала закрывает оверлей без анимации, затем вызывает действие.
- **Над камерой** → своя карточка: фон чёрный 0,5, `systemMaterialDark`, радиус 24, ширина 340 (не шире safe area − 32), отступы 20,
  интервал 16, кнопки `.glass()` высотой ≥ 44, destructive — красный текст. Системный алерт здесь нельзя: экран камеры
  переворачивается на 180° через `view.transform`, и алерт оказался бы вверх ногами.

### 4.7 `ButtonHaptics` (`@MainActor`, `shared`)
`play()`: `audio.allowHapticsDuringRecording`, затем `CHHapticEngine(audioSession:)` (`playsHapticsOnly`, `isAutoShutdownEnabled`), один
`hapticTransient`: intensity 1, sharpness 0,7. При ошибке или сбросе движок создаётся заново. Обычный `UIImpactFeedbackGenerator`
во время записи с микрофона молчит, поэтому нужен Core Haptics на той же аудиосессии.

### 4.8 Доступ и PIN (`Access/`)
- `ProfileID: String` — `owner`, `guest`; `storageName = rawValue` (имена папок, не менять никогда).
- `AccessSession` (`@MainActor`): `state` = `locked | unlocked(ProfileID)`, `currentProfile`, `isLocked`, `observe(_:) -> AccessObservation`
  (отписка при освобождении токена). `autoLockDelay = 5` с; часы (`now`) и хранилище передаются в init ради тестов.
- `submit(pin:) async -> granted(ProfileID) | rejected | throttled(until:)`: профиль определяется самим кодом — PIN сверяется с обоими
  профилями в `Task.detached`. Повторный вызов во время проверки → `rejected`. Успех обнуляет счётчик ошибок.
- `noteEnteredBackground` запоминает время, `noteWillEnterForeground` блокирует, если прошло больше 5 с.
- `PINCredential`: PBKDF2-HMAC-SHA256 (CommonCrypto), 100 000 итераций, соль 16 байт, хеш 32 байта, сравнение за постоянное время.
- `PINAttemptPolicy`: 4 ошибки свободно, дальше 30 с, 1, 5, 15, 60 мин. Часы переведены назад → полная задержка заново.
- `AccessStorage` (протокол) → `KeychainAccessStorage(service: "JustCamera.access")`: generic password, JSON, аккаунты `pin.owner`,
  `pin.guest`, `attempts`; доступ `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. В тестах — хранилище в памяти.
- **Откуда берутся коды.** В оригинале при первом запуске в Keychain кладутся готовые хеши («seeds») кодов владельца и гостя, а после первого
  входа хеш пересчитывается с новой солью. Ни кодов, ни хешей в этом файле нет намеренно. Для новой сборки спросите у владельца
  два разных 4-значных кода, посчитайте хеши отдельной утилитой и вставьте только соль, хеш и число итераций. Сами коды не должны попасть
  в исходники, документы, логи и коммиты. Экрана смены PIN в приложении нет.

> Известный баг оригинала: `submit` в конце сбрасывает `backgroundedAt`, поэтому уход в фон во время проверки верного PIN отменяет
> автоблокировку. Отметку, сделанную во время проверки, терять нельзя.

## 5. Звук (`Audio/AudioSessionService`)

Единственный код, который настраивает `AVAudioSession`; синглтон `shared`, все изменения на своей последовательной очереди.
- `activate(_ mode)` (блокирует вызывающую очередь, с главного потока не звать):
  - `.recording`, `.playbackWhileRecording` → `.playAndRecord`, mode `.videoRecording`, опции `allowBluetoothHFP, allowBluetoothA2DP, allowAirPlay`;
    для `.recording` ещё `setAllowHapticsAndSystemSoundsDuringRecording(true)` и выбор Bluetooth-микрофона;
  - `.playback` → `.playback`, mode `.moviePlayback`.
  - затем `setActive(true)`.
- Bluetooth-вход предпочитается, если имя порта содержит «AirPods» или тип `bluetoothA2DP/HFP/LE`. Повторять при `routeChange` и
  `availableInputsChange`, но только в режиме `.recording`.
- `endPlaybackWhileRecording()` — только вернуть режим в `.recording`. `allowHapticsDuringRecording(completion:)` — перед каждым откликом кнопки.
- `automaticallyConfiguresApplicationAudioSession = false` у capture session обязательно: иначе смена камеры меняет формат звука и роняет writer.

## 6. Камера (`Camera/`)

### 6.1 `CaptureEngine`
Владеет `AVCaptureSession`, всё на `sessionQueue` (`camera.session.queue`). События — `AsyncStream<CaptureState>` (буфер: 8 новейших).
`CaptureState`: `idle, configured(CaptureQuality), running, interrupted(reason:, inBackground:), failed(message:), permissionDenied(camera:, microphone:)`.
- `videoOutput`: `420YpCbCr8BiPlanarFullRange`, `alwaysDiscardsLateVideoFrames = true`. Очереди вывода: `camera.video.output.queue`, `camera.audio.output.queue`.
- `start(...)`: запросить доступ к камере и микрофону (семафор на `sessionQueue`), нет доступа → `permissionDenied`; `audio.activate(.recording)`;
  `configure()`; `.configured`; `startRunning()`; `.running` или `.failed`.
- Камера — `builtInWideAngleCamera`. Последняя позиция хранится в `UserDefaults` (`CameraPositionStore`, ключ `camera.lastPosition`); если фронтальная недоступна — задняя.
  Фронтальная: `videoOrientation = .landscapeRight` и зеркалирование.
- Качество: 4K (`hd4K3840x2160`) по умолчанию, иначе `hd1920x1080`; `setQuality` сообщает, что применилось на самом деле.
- `switchCamera`: старый вход снимается, новый не подошёл → старый возвращается. Во время записи пресет не менять. Зум возвращается к 1×
  (выставить и `videoZoomFactor` нового устройства).
- Зум `ZoomLevel`: 1× → 2× → 4× → 1×, ограничен `activeFormat.videoMaxZoomFactor`.
- Воспроизведение из медиатеки: `suspendForPlayback(keepCamera:)` — запись идёт или подключён ТВ → камера работает, звук `.playbackWhileRecording`;
  иначе `stopRunning()` и `.playback`. `resumeAfterPlayback()` всё возвращает.
- `resume()` — на `interruptionEnded` и `didBecomeActive`. `mediaServicesWereReset` → перезапуск, при неудаче пересборка входов и выходов.
  Прочие runtime-ошибки → `.failed`.
- Тексты: «Камера не найдена.», «Не удалось подключить камеру.», «Микрофон не найден.», «Не удалось подключить микрофон.»,
  «Не удалось запустить камеру. Проверьте разрешения камеры и микрофона в настройках iPhone.»

### 6.2 Запись: `RecordingPipeline`, `RecordingWriter`, `RecordingFrameSize`, `RecordingAudioFormat`
- `Recording { url, profile }` — запись всегда сохраняется в профиль, в котором начата, даже если приложение уже заблокировалось.
- Состояние writer — только на `writerQueue` (`camera.writer.queue`); значения для главного потока и очереди кадров — под `NSLock`.
- `start(profile:)` берёт URL у `media.recordingURL(for:)`. Writer создаётся лениво, на первом кадре, вне `writerQueue`; если запись за это время
  остановили, writer отменяется, а файл удаляется.
- Файл: `.mp4`, H.264 High Auto Level, 36 Мбит/с; звук AAC 44,1 кГц, 2 канала, 128 кбит/с; оба входа `expectsMediaDataInRealTime`. Буферы адаптора 32BGRA с IOSurface.
- Кадр поворачивается и режется через Core Image: перенос в центр, `scale`, `rotated(by: radians)`, где `radians = −degrees·π/180`.
  В файл попадает только центральная рамка 16:9, которую пользователь видит поверх превью.
- `RecordingFrameSize`: доля `visibleFraction = min(1, picture/view, view/picture)` от повёрнутого кадра; стороны чётные, ≥ 2. Телефон держат вертикально
  (`levelBand`) → ширина `min(w, h·16/9)`, высота `ширина·9/16`. Размер файла фиксируется на старте; если телефон повернули во время записи, новая область
  масштабируется в тот же размер.
- Кадр или аудиобуфер, чьё время не больше предыдущего, пропускается (бывает после смены камеры и роняет writer). Аудио другого формата, чем первый буфер, тоже.
- `append` выполнять под `writerQueue`: `stop` вызывает там `markAsFinished`, а append после него бросает исключение.
- `stop(save:)`: `markAsFinished` обоим входам, `endSession(atSourceTime: последний видеокадр)` (иначе в конце чёрная секунда), `finishWriting`,
  затем `media.saveRecording`. Итоги: `saved`, `discarded`, `savedUntilFailure(details:)`.
- Сбой writer во время записи → один раз `onWriterFailure` на главном потоке; экран останавливает запись. Файл сохраняется, только если он воспроизводится, иначе
  удаляется и показывается «Не удалось записать видео. Попробуйте ещё раз.» с доменом и кодом ошибки.
- **Прогрев.** На первом кадре камеры тот же путь (тот же `CIContext`, те же настройки) один раз прогоняется на `prewarmQueue` (`camera.prewarm.queue`):
  10 кадров во временный файл. Без него первые секунды первой записи — застывший кадр.
- `stop` из экрана идёт внутри `beginBackgroundTask("FinishRecording")`: иначе в фоне файл останется без `moov`.

### 6.3 Экран камеры (`ViewController`, `Main.storyboard`)
Чёрный экран с превью во весь view (`resizeAspectFill`). Видимых иконок нет: кнопки прозрачные, чтобы не мешать съёмке.

| Элемент | Где (в координатах storyboard) | Размер | Действие |
|---|---|---|---|
| `videoView` | во весь экран | — | превью |
| `recordButton` в `leftBottomView` (alpha 0,5) | левый нижний угол | 168×168 | тап — старт/стоп записи |
| `libraryButton` в `rightTopView` (alpha 0,5) | **левый верхний** угол (имя outlet историческое) | 168×168 | удержание 1 с — медиатека |
| `qualityButton` в контейнере (alpha 0,5) | сверху по центру | 168×168 | тап — 4K ⇄ 1920, не во время записи |
| `flipButton` | правый нижний угол | 128×128 | удержание 1 с — сменить камеру |
| кнопка зума (без outlet, action `toogleZoomClicked:`) | центр | 100×100 | тап — зум |
| `dimToggleButton` (кодом) | правый верхний угол | 168×168 | удержание 1 с — показать/скрыть затемнение |
| `darkView` | во весь экран, чёрный, alpha 0 | — | служебный |

Все привязки — к краям view, не к safe area. Двойной тап по экрану — фильтр кожи. Каждое касание этих кнопок даёт `ButtonHaptics.play()`
(у удержаний — в момент касания).
- Старт записи: `leftBottomView` вспыхивает зелёным, сохранение — красным, гаснет за 0,5 с. Другой индикации записи нет.
- Смена качества: надпись «4K» или «1920» (22 pt semibold, белая): появление 0,15 с, через 1 с исчезает за 0,25 с. Фильтр кожи: так же, сверху по центру
  (safe area + 16), «Улучшение кожи: вкл» / «Улучшение кожи: выкл».
- **Затемнение** вне рамки 16:9: `CAShapeLayer`, even-odd, чёрный 0,5. Скрытие помнится в `UserDefaults` (`cameraDimHidden`), на запись и ТВ не влияет.
  Телефон вертикально → рамка `uprightFrame` (узкая полоса вдоль экрана). Без неявных анимаций.
- Порядок слоёв в `videoView`: превью, `skinFilterLayer`, затемнение. Пока приложение заблокировано, слой превью в окно не добавляется.
- Кнопка наушников (remote control play/pause/toggle) = старт/стоп записи. Под замком она только останавливает идущую запись (решение владельца).
- Тексты про доступ: «Нет доступа к камере и микрофону. Разрешите их в Настройках, чтобы снимать видео.», «Нет доступа к камере. Разрешите его в Настройках, чтобы снимать видео.»,
  «Нет доступа к микрофону. Разрешите его в Настройках, чтобы записывать звук.»
- Алерты: «Нужен доступ» («Открыть Настройки» / «OK»), «Ошибка записи» («OK»). Прерывание камеры в фоне не показывать; в остальных случаях показать
  «Камера временно недоступна.» с **понятной** причиной.

> Известный баг оригинала: в текст прерывания подставляется сырое значение enum. Причины надо перевести на русский.

### 6.4 Ориентация — самое хрупкое место
- Экран PIN — portrait; медиатека, просмотр, редакторы и алерты над ними — любая, кроме upside down; камера — только landscape.
- Камера держит одну сторону landscape. Телефон перевернули на другую → весь `view` мгновенно поворачивается на 180° через `transform` (`updateCameraFlip`),
  без системной анимации. Угол превью учитывает этот переворот.
- Возврат из portrait — `turnToLandscapeCovered`: чёрная шторка 0,15 с → `whileCovered` → `requestGeometryUpdate` без анимации → шторка уходит 0,25 с (задержка 0,05).
  Страховка: шторка снимается через 1 с, даже если система не ответила. Пока шторка не встала, экран остаётся portrait.
- `viewWillTransition`: повороты под шторкой, под замком и до `instantTurnsUntil` — с `UIView.setAnimationsEnabled(false)`, после завершения включить обратно.
- На время поворота после PIN статус-бар скрыт (`hidesStatusBarForTurn`).
- Углы берутся у `AVCaptureDevice.RotationCoordinator` (наблюдать `videoRotationAngleForHorizonLevelPreview` и `…Capture`). Относительный угол
  `capture − landscapeRight`: <45° или >315° → `landscapeRight`; 135…225° → `landscapeLeft`; между ними телефон вертикально (`isPhoneUpright`), сторона не меняется.
- Поворот файла: разница между нужным углом и `videoOutput.connection.videoRotationAngle`, при зеркалировании — с обратным знаком. ТВ и файл «вертикального» телефона
  получают уровень горизонта, округлённый до 90°.

### 6.5 Фильтр кожи: `SkinSmoother` + `FaceTracker`
Один обработанный кадр идёт в превью, на ТВ и в запись. Фильтр выключен, лица нет или рендер не удался → исходный кадр.
- `FaceTracker` на своей очереди (`camera.face.queue`), кадры пропускает, пока занят. Кадр поворачивается вертикально и уменьшается до 512 px по длинной стороне,
  `VNDetectFaceLandmarksRequest`. Маска: белый контур челюсти, сверху полуэллипс лба (высота 0,55 лица, 16 шагов); чёрным вырезаны глаза (×1,5),
  брови (линия 0,07 высоты лица), губы (×1,25). Размытие края 0,012 ширины. Маска живёт 0,5 с после последнего лица.
- `SkinSmoother`: размытие кадра с sigma `max(высота·0,0015; 1,5)`. Вес считается на 1/4 размера: маска × цвет кожи × «нет краёв» × 0,85.
  Цвет кожи — куб 32³ в sRGB по YCbCr BT.601: Cb 77…127, Cr 133…173, спад 10. Края: размытие 1,5, `CIEdges`, усиление 6 (среднее по каналам), clamp, инверсия.
  Затем `CIBlendWithMask`. Новый `CMSampleBuffer` (32BGRA из пула) с временем исходного.
- Копия превью — `AVSampleBufferDisplayLayer` поверх обычного, повёрнутый на угол записи (+180° при перевороте экрана).

## 7. Внешний экран (`Display/`, `Camera/CameraDisplay.swift`)

- Сцена ТВ: `registerSceneAccessory(.externalNonInteractive(sceneConfiguration:))` с делегатом `CameraDisplayDelegate`, регистрируется после `.configured`.
  Подключён ли ТВ — `registration.isAvailable`. Корневой view — `CameraDisplayView`.
- `ExternalDisplayService` (`@MainActor`) — модель `ExternalDisplayContent { media: camera|photo|video, viewport (0…1), quarterTurns }`; сцена перерисовывается из неё.
  Сцена включена, если приложение заблокировано, показывается медиа или медиатека закрыта.
- Кадры камеры — `CameraFrameSink` (под `NSLock`) → `AVSampleBufferVideoRenderer`; при `requiresFlushToResumeDecoding` — `flush`. На паузе, когда камеры на ТВ не видно.
- **Блокировка**: ТВ показывает камеру, модель медиа сохраняется и возвращается после входа.
- Камера на ТВ: та же область 16:9, что в файле: масштаб `1,02 / visibleFraction`; телефон вертикально — картинка с ровным горизонтом во весь экран.
- Фото и видео во весь экран: сцена — наибольший 16:9 по центру. Шире 16:9 → обрезать бока; уже → вписать по высоте. Зум и сдвиг с телефона повторяются через `viewport`,
  поворот видео — через `quarterTurns`. Overscan на это время `.insetBounds`, потом вернуть прежний.
- Видео на ТВ: `TVVideoLayout` по кругу `mini → half → full → mini`, начальный `mini`, помнится между видео. Окно справа внизу поверх живой камеры:
  ≤ 30 % ширины и ≤ 45 % высоты ТВ (`half` — вдвое больше), отступ 4 % меньшей стороны, радиус 12, белая рамка 3. Пока размер видео неизвестен, окно скрыто.
- С подключённым ТВ камера при просмотре видео не останавливается: она видна за окном.

## 8. Медиатека (`Library/`)

### 8.1 Хранилище: `MediaStore` (протокол) → `FileMediaStore`
Потокобезопасный класс, работает на потоке вызывающего: звать не с главного. Каждая операция принимает `ProfileID` и проверяет, что файл лежит в папке этого профиля.

```
<Application Support>/
  Accounts/<owner|guest>/            файлы медиатеки: <UUID>.<ext>, rec-<profile>-<UUID>.mp4
  Accounts/<owner|guest>/.order.json порядок пользователя: JSON-массив имён файлов
  Covers/<owner|guest>/<имя видео>.jpg обложки (JPEG 0,85)
  RecordingStaging/                  незаконченное: rec-<profile>-<UUID>.mp4, .editing-<UUID>.<ext>, импорт <UUID>.<ext>
```
- Защита: папки и файлы `completeUnlessOpen`; `isExcludedFromBackup = false` (медиатека остаётся в iCloud-бэкапе — решение владельца).
- `items(in:)`: только обычные файлы типов movie/image; дата = `contentModificationDate` (иначе creation); новые первыми, при равенстве — по имени по убыванию.
  Затем порядок пользователя: файлы, которых нет в `.order.json`, идут первыми, остальные — в сохранённом порядке.
- `addToLibrary` даёт новое имя `<UUID>.<ext>` и ставит обе даты «сейчас». `saveRecording` переносит файл под его же именем.
- `delete` возвращает `[URL: причина]`, заодно удаляет обложку и миниатюру из кэша. Чужой файл → «Файл не принадлежит этой медиатеке.»
- `replaceOriginal` (правка вместо оригинала): даты сохраняются; другое расширение → файл переименовывается, место в порядке остаётся; обложка удаляется.
- `swap(original, for: imported)`: импортированный файл получает даты и место старого, старый удаляется.
- `setCover`: картинка до 720 px, `CoverStore`, сброс миниатюры, `MediaChange(replaced: [video: video])`.
- Изменения — `changes() -> AsyncStream<MediaChange>` (`profile`, `replaced: [старый URL: новый URL]`), рассылает `MediaChangeBroadcaster`. Экран слушает только свой профиль.
- `recoverStaging()` один раз на старте: `rec-<profile>-….mp4`, который воспроизводится и длиннее 0,1 с, переносится в свой профиль, остальное удаляется.
  Список файлов снять в начале: созданное позже принадлежит уже новой работе.

> Известная слабость оригинала: если `replaceOriginal` заменил файл, но не смог выставить даты, метод бросает ошибку, хотя замена прошла. Ошибку дат не считать провалом.

### 8.2 Импорт и экспорт
- Пикер — `PHPickerViewController` внутри `ImportPhotoPickerHost` (наследовать пикер нельзя, Photos падает на assert), `.fullScreen`; на время показа
  `AppDelegate.setPortraitAllowed(true)` — иначе Face ID альбома «Скрытые» не повернётся. Сначала запрос `.readWrite`; доступ есть → `PHPickerConfiguration(photoLibrary: .shared())`
  (иначе не будет `assetIdentifier`). Фильтр — фото и видео, `preferredAssetRepresentationMode = .current`.
- Ассеты искать с `includeHiddenAssets`, ненайденные — в `smartAlbumAllHidden`.
- `importAsset`: копировать **исходный** ресурс через `PHAssetResourceManager`: видео `.video` → `.fullSizeVideo` → `.fullSizePairedVideo` → `.pairedVideo`, фото `.photo` → `.fullSizePhoto`;
  сеть разрешена. Не использовать `requestAVAsset`: он отдаёт перекодированную копию.
- `importProvider` (нет ассета): брать точный тип — heic, heif, raw, tiff, png, jpeg, gif, затем quickTimeMovie, mpeg4Movie; общие типы (`public.movie`, `public.image`, `public.data`…) отбросить: по ним Photos перекодирует.
- Импорт нескольких файлов — по очереди, отмена между файлами (при блокировке), уже импортированное остаётся. Подзаголовок: «Импорт 2/5 · 40%» или «Импорт 2/5 · Ожидание…».
  Ошибки — одним алертом: «Не удалось импортировать файлы (N).» и первая причина.
- Экспорт — в альбом «Скрытые»: доступ `.addOnly`, `PHAssetCreationRequest` с `isHidden = true`. Перед ним подтверждение «Хотите сохранить это видео / это фото / выбранные файлы (N) в альбом «Скрытые»?» («Сохранить» / «Отмена»).

### 8.3 Сетка: `VideoLibraryViewController` + `LibraryGridModel` + `VideoCell`
Тёмная тема, чёрный фон, контент под панелями.
- 5 квадратных колонок, зазор 2, сторона `floor((ширина − 8)/5)`; миниатюры запрашивать не меньше 512 px и вдвое больше ячейки. `alwaysBounceVertical`.
- Сверху: «Назад» (chevron, 44), заголовок «Медиатека» (17 semibold) и подзаголовок «12 файлов, 340мб» (13), справа «Выбрать»/«Готово». Снизу слева «+» (импорт). Все кнопки — `UIButton.Configuration.glass()`,
  capsule, 44 pt. Сверху градиент чёрного 0,9 → 0; его alpha 0,35…1 на первых 60 pt прокрутки. `topEdgeEffect.style = .soft`.
- Размер: ≥ 1 ГБ → «Nгб», иначе «Nмб» (десятичные). Склонение: файл / файла / файлов.
- Пусто: «Сохранённых фото и видео пока нет». Ошибка: «Не удалось открыть библиотеку.» и причина.
- Ячейка: миниатюра aspect fill; у видео обложка или кадр в 0 с, внизу градиент (42 % высоты, чёрный 0,72) и длительность `м:сс` (11 semibold). В режиме выбора справа сверху кружок/галочка 26.
  VoiceOver: «Видео, <дата>, <длительность>», «Выбрано» / «Не выбрано».
- `LibraryGridModel` — чистая структура, файлы определяются по URL, а не по индексу. `applying(_:refreshed:)` считает удаления, вставки и перезагрузки; выбор исчезнувших файлов снимается.
  Обновления, пришедшие во время анимации или перетаскивания, откладываются (`pendingItems`).
- **Выбор**: тап; горизонтальное ведение пальцем выделяет диапазон от первой ячейки (или снимает, если начали с выбранной), у краёв автопрокрутка (зона 60 pt, до 10 pt за тик 1/60 с); долгое нажатие переключает ячейку.
  Нижняя панель: сохранить в «Скрытые» (значок с перечёркнутым глазом), поделиться (ровно по центру, только если что-то выбрано), удалить (красная). Заголовок «Выбрано: N».
- **Свой порядок**: вне режима выбора долгое нажатие 0,45 с поднимает ячейку, её можно перетащить; порядок сохраняется на отпускании.
- Удаление: «Выбранные файлы (N) будут удалены из приложения без возможности восстановления.» («Отмена» / «Удалить файлы (N)»). Не удалось → оставить выбранными только неудачные.
- Во время действия подзаголовок «Сохранение…» / «Удаление…», кнопки выключены.

### 8.4 Просмотр: `MediaViewerController`, `MediaPageController`
- `UIPageViewController` (scroll, зазор 24), соседи берутся из живого списка медиатеки. Панели стоят на месте, листается только медиа. Вибрация при перелистывании.
- **Ширина < 600 (portrait)**: сверху «назад», дата, «…»; снизу «поделиться» слева, капсула «повернуть · инфо · править» в центре, «удалить» справа; полоса видео над ними.
  **Landscape**: всё в верхнем ряду (назад, поделиться, дата, править, инфо, повернуть, удалить, «…»), отступы 20. Высота элементов 48, иконки 19 pt, фон `UIGlassEffect`.
- Дата: «31 декабря» (с годом, если год другой) 15 semibold, под ней время 12.
- Меню «…»: «Сохранить в скрытое», «Заменить файл другим», «Выбрать аватарку» (только для видео).
- Тап прячет и показывает панели (0,2 с), двойной тап — зум ×3 в точку или обратно, щипок до ×6. Поворот на 90° только в просмотре, файл не меняется.
- Видео: первый кадр показывается, пока плеер не готов; звук по умолчанию выключен (выбор действует до закрытия просмотра), повтор по кругу. `usesExternalPlaybackWhileExternalScreenIsActive = false`: ТВ рисует наша сцена.
  Плеер запускать только после `beginLibraryPlayback` (камера отдала аудиосессию).
- `VideoProgressBar` (56 pt, стекло): play/pause, слайдер, кнопка ТВ (только если ТВ подключён), звук. `ScrubSlider` двигает значение относительно пальца, касание само по себе позицию не меняет.
  Во время перемотки видео на паузе, кнопки сменяются временем (`м:сс.сс` и общее `м:сс`); допуск 0,1 с, на отпускании точно; потом воспроизведение продолжается, если шло.
  Кнопка ТВ: `pip.exit` (mini), `rectangle.inset.filled` (half), `pip.enter` (full).
- Свайп вниз закрывает: только без зума, скорость вниз > 1,2 горизонтальной, не с панелей. Медиа уменьшается до ×0,5, фон гаснет. Порог 20 % высоты или 900 pt/с → улетает в свою ячейку сетки за 0,3 с; иначе пружина 0,35 с, damping 0,85.
- «Инфо»: «Размер: 3840 × 2160», «Вес: …», «Формат: MP4», «Длительность: м:сс».
- Удаление → соседний файл (сначала следующий), нет соседей → закрыть. «Это видео/фото будет удалено из приложения без возможности восстановления.»
- «Заменить файл другим»: пикер на 1 файл → «Заменить файл?» («Отмена» / «Заменить») → импорт → `swap`. Алерт показывать в completion закрытия пикера, иначе он окажется под ним.
- `VideoCoverPickerController`: только landscape, слайдер по кадрам, кадры генерируются по одному, нужен последний запрошенный (допуск 0,4 с, на отпускании 0), «Отмена» / «Сделать обложкой».
- `cancelPendingWork()` у сетки и просмотра отменяет задачи и останавливает плееры.

### 8.5 Экран PIN: `LibraryPasswordController` + SwiftUI
Копия системного экрана код-пароля, чёрный фон. **4 цифры** (`PINEntryModel.length`).
- Portrait: заголовок на 0,224 высоты, клавиши `min(ширина·0,2; 92)` с 0,354 высоты, зазоры 20/24, «Удалить»/«Отменить» на 0,91. Landscape: клавиши 56, зазоры 10/14.
- Клавиша: круг, белый 0,13 с градиентом и обводкой 0,22; срабатывает на касание (`DragGesture(minimumDistance: 0)`), при нажатии 0,85 и чёрный текст, гаснет 0,45 с. Под цифрами русские и латинские буквы: 2 АБВГ/ABC, 3 ДЕЖЗ/DEF, 4 ИЙКЛ/GHI, 5 МНОП/JKL, 6 РСТУ/MNO, 7 ФХЦЧ/PQRS, 8 ШЩЪЫ/TUV, 9 ЬЭЮЯ/WXYZ.
- Тексты: «Введите код-пароль»; пауза — «Повторите через 42 с», от минуты — «Повторите через N мин» (вверх). Точки 13 pt, зазор 24.
- Фазы: `entering → checking → rejected | granted`. Ошибка: тряска 0,42 с (не при Reduce Motion), через 0,45 с поле очищается. Успех: 0,35 с → клавиши гаснут → 0,45 с → `onGranted`. Отклики: лёгкий на цифру, error, success.
- Клавиатура появляется, когда форма view совпала с ориентацией сцены и поворот закончился (проверка каждые 0,1 с, не дольше 1,5 с): иначе при запуске «на боку» она мелькнёт повёрнутой.

## 9. Редакторы (`Editor/`)

### 9.1 Общий вид (фото и видео)
Полный экран поверх просмотра (слой маршрута `editor`), тёмный, повороты `.allButUpsideDown`.
- Верх (44 pt, отступы 16): «Отменить» (17, белая) слева, «Готово» (17 semibold, жёлтая) справа.
- Середина — превью на чёрном, под ним панель инструмента высотой 84 (отступы 20) и ряд вкладок 54 (отступы 40): иконка над подписью 10 pt, активная жёлтая, остальные белые 0,55.
- «Готово» → алерт «Сохранить как новое фото/видео или заменить исходное?»: «Сохранить как новое фото/видео», «Заменить исходное» (красная), «Отмена».
- Сохранение: затемнение 0,75 со спиннером, «Сохранение фото…» / «Сохранение видео… 40%»; у видео кнопка «Отменить». Успех → вибрация и закрыть. Ошибка: «Не удалось сохранить фото/видео.» и причина. Отмена — без сообщения.
- Профиль-владелец файла запоминается при открытии (`media.profile(owning:)`). `cancelPendingWork()` отменяет сохранение.

### 9.2 Кадрирование: `CropOverlayView` + `CropGeometry` + `AspectRatioStrip`
- Пресеты (`UISegmentedControl` в горизонтальном `UIScrollView`; в landscape на всю ширину): Оригинал, Свободно, Экран, 16:9, 9:16, 1:1, 4:3, 3:4. «Экран» — пропорции экрана телефона, повёрнутые под ориентацию кадра.
  «Оригинал» сбрасывает рамку на весь кадр, «Свободно» оставляет рамку и отпускает пропорции, остальные вписывают наибольшую рамку вокруг текущего центра.
- Жесты: угол (радиус 36 pt) меняет размер, противоположный угол неподвижен; внутри рамки — двигает рамку; вне рамки или двумя пальцами — двигает картинку; щипок приближает картинку 1…8 вокруг центра рамки. Картинка всегда закрывает рамку.
- Минимум рамки 50 pt на экране и 0,05 от стороны кадра. Затемнение вне рамки 0,55, контур 1,5, сетка третей 0,75 (белый 0,35), уголки 18×3.
- Состояние хранить нормированным (0…1), чтобы оно пережило поворот телефона. Результат — `normalizedCrop()`: часть медиа, видимая в рамке.
- Подсказка: «Рамку двигайте и тяните за углы. Щипок приближает картинку, двумя пальцами или за рамкой её можно сдвинуть.»
- Вся математика — в чистом `CropGeometry` (`viewRect`, `normalized`, `clamped`, `aspectRect`, `clampedOffset`, `visibleRect`, `offset(afterZoomFrom:)`, `resized`).

### 9.3 Фото: `PhotoEditorViewController`, `PhotoRenderer`
- Вкладки «Кадр» (`crop`) и «Поворот» (`rotate.left`): «Повернуть на 90°» (**по часовой**), «Сейчас: 90°», «Сбросить всё» (красная). Поворот сбрасывает рамку на весь кадр и пресет на «Оригинал».
- На экране превью до 4096 px. Сохраняется **оригинал в полном разрешении**: `PhotoEdit(quarterTurns, crop)` → поворот → обрезка в пикселях (`.integral`) → запись через ImageIO, качество 0,92.
- Формат исходника сохраняется, если ImageIO умеет его писать (с тем же написанием расширения), иначе JPEG. Метаданные (EXIF, GPS, TIFF) переносятся, orientation = 1, размеры в EXIF обновляются.

### 9.4 Видео: `VideoEditorViewController`, `TrimControlView`, `VideoEditComposition`
- Вкладки «Обрезка» (`scissors`), «Кадр» (`crop`), «Звук» (`speaker.wave.2.fill`, `UISwitch`).
- **Обрезка**: play/pause 44 pt в одной плашке с лентой (высота 54, 10 кадров до 160 px), жёлтые ручки 20 pt с шевронами, рамка 2, затемнение вне отрезка 0,65, белый указатель времени. Минимальный отрезок 0,5 с.
  Ручка ставит видео на паузу и показывает кадр; тап и ведение по ленте перематывают. Под лентой «0:01.0 — 0:05.5  ·  0:04.5», на превью «0:01.0 / 0:08.0».
  Плеер играет сразу и крутит только выбранный отрезок (наблюдатель 0,05 с; за 0,04 с до конца — назад к началу). `allowsExternalPlayback = false`.
- **Кадр**: слева кнопка поворота на 90° (**против часовой**), справа пресеты. Поворот сбрасывает рамку. Слой плеера поворачивается трансформацией, при нечётном повороте стороны меняются местами.
- **Сборка** (`AVMutableComposition`): вставить отрезок (границы прижать к длительности, минимум 0,1 с, файл короче 0,2 с — ошибка), звук — если не выключен.
  Только обрезка по времени и/или звук → `AVAssetExportPresetPassthrough`, `preferredTransform` остаётся у дорожки: быстро и без потери качества.
  Есть поворот или кадр → `AVAssetExportPresetHighestQuality` + `AVMutableVideoComposition`: preferred transform → сдвиг в ноль → повороты (x, y) → (y, w − x) → сдвиг рамки; `renderSize` чётный; `frameDuration` по `nominalFrameRate`, иначе 30.
- Экспорт в mp4 во временный файл медиатеки; прогресс через `session.states(updateInterval: 0.1)`.

### 9.5 `EditService`
`savePhoto` / `saveVideo(…, replacingOriginal:)`: рендер во временный файл (`media.editingURL`) вне главного потока → `Task.checkCancellation()` → `replaceOriginal` (если файл принадлежит профилю) или `addEdited`.
Отменённое или упавшее сохранение не оставляет файлов и не трогает оригинал. Новое видео получает новое имя и дату «сейчас», замена сохраняет даты.

## 10. Тесты (`JustCameraTests/`, Swift Testing)
Чистая логика и сервисы на временной папке или хранилище в памяти. Имя файла = `<Тип>Tests.swift`. Что обязательно проверять:

| Набор | Проверки |
|---|---|
| AccessSession | старт под замком; верный PIN открывает свой профиль; задержка после ошибок и сброс после успеха; автоблокировка только после 5 с; отписка наблюдателей; новая соль после входа. Добавить: уход в фон во время проверки PIN не отменяет автоблокировку |
| PINCredential, PINAttemptPolicy | тестовый вектор PBKDF2; случайная соль; рост и потолок задержек; перевод часов назад; запись в Keychain |
| PINEntryModel | ввод и удаление цифр, 4-я запускает проверку, пауза не принимает ввод, «Отменить» только когда можно, тексты паузы |
| AppRoute | путь вглубь и назад, `lock` отовсюду, экраны нельзя перескочить |
| AudioSessionService | выбор AirPods и Bluetooth, режим `playback` включается |
| CaptureEngine, CameraPositionStore | цикл зума и предел устройства, тексты про доступ, начальное состояние, память последней камеры |
| RecordingFrameSize, RecordingPipeline | область 16:9, поворот осей, `levelBand`; кадры превращаются в воспроизводимый файл нужного профиля; остановка без кадров |
| ExternalDisplayService, CameraDisplayGeometry, TVPictureInPicture | когда сцена включена, `viewport`, место окна, режим видео помнится |
| FileMediaStore, StagingRecovery | запись в профиль, где началась; порядок; отказ на чужие файлы; события по профилям; восстановление |
| LibraryGridModel, форматирование | вставки, удаления, перезагрузки; выбор диапазоном; сводка; «гб» с 1 ГБ |
| CropGeometry, TrimGeometry, PhotoRenderer, EditService | обратимость преобразований, минимумы, повороты по часовой, метаданные, замена сохраняет URL и даты, отмена не оставляет файлов |
| VideoProgressBar | текущее время с сотыми вниз, общее без дроби |

Для `RecordingPipeline` подавать синтетические кадры и звук; для проверок видео генерировать короткий mp4 через `AVAssetWriter` (вход с `expectsMediaDataInRealTime = true`, иначе в симуляторе тест может зависнуть).

## 11. Порядок работ
Каждый шаг собирается, проходит тесты и коммитится отдельно.
1. Проект, цели, схема, Info.plist, launch screen, `scripts/check.sh`, пустой `ViewController`.
2. `Access/` целиком с тестами; экран PIN; `AppRoute`, `AppCoordinator`, шторка и автоблокировка.
3. `AudioSessionService`, `CaptureEngine`, превью и кнопки камеры; ориентация (6.4). **Проверить на iPhone, прежде чем идти дальше.**
4. `FileMediaStore` и тесты; `RecordingPipeline` и прогрев; запись на iPhone обеими камерами, со сменой камеры и уходом в фон.
5. Сетка медиатеки, импорт, экспорт, удаление, выбор, порядок.
6. Просмотр, `VideoProgressBar`, свайп вниз, замена, обложки.
7. Редакторы и `EditService`.
8. Внешний экран: камера, затем фото и видео, затем окно поверх камеры.
9. Фильтр кожи.
10. Проход по списку ниже на iPhone.

## 12. Где легко ошибиться
- **Аудиосессия**: AVCaptureSession сама меняет её при смене камеры, формат звука прыгает, writer падает. Отключить автонастройку, фильтровать буферы.
- **Фрагменты mp4** (`movieFragmentInterval`) не включать: writer падал при смене камеры (−11800 / −16341). Плата: при падении приложения во время записи файл теряется.
- **Первый кадр записи**: без прогрева первые секунды стоят.
- **Ориентация**: камера не должна крутиться с анимацией, PIN не должен мелькать боком, превью не должно проступать под замком.
- **Системный алерт над камерой** оказывается вверх ногами: там своя карточка.
- **PHPicker**: не наследовать; без `photoLibrary: .shared()` нет идентификаторов; общие типы (`public.movie`) отдают перекодированную копию.
- **Алерт сразу после закрытия пикера** показывать в completion, иначе он окажется под ним.
- **ТВ**: `AVPlayer` не должен сам занимать внешний экран.
- **Профиль** брать один раз в начале операции и передавать дальше: пока она идёт, приложение может заблокироваться или сменить профиль.

## 13. Проверка на iPhone (симулятор не покрывает)
- Холодный старт в portrait и landscape: сразу PIN, без кусков камеры и без поворота; оба кода; пауза после 5-й ошибки; блокировка после 5 с в фоне из камеры, медиатеки, просмотра, редактора и импорта; чёрная шторка в переключателе.
- Первый запуск: запросы доступа; отказ → алерт с «Открыть Настройки».
- Запись: рамка на превью = файл; обе стороны landscape, обе камеры, зум, телефон вертикально; первая запись без застывшего начала; смена камеры, звонок, сворачивание во время записи — файл цел.
- AirPods как микрофон; вибрация кнопок во время записи; кнопка наушников, в том числе под замком.
- Импорт HEIC, RAW, Live Photo, 4K из iCloud и из альбома «Скрытые» (Face ID); оригиналы без перекодирования.
- Правки: HEIC остаётся HEIC с геометкой; фото 48 Мп; отмена экспорта; миниатюра обновилась; поворот телефона не сбивает рамку.
- ТВ: камера с ровным горизонтом; фото с зумом; видео в трёх режимах; звук; подключение и отключение на ходу; под замком медиа не видно.
- Фильтр кожи в 4K без рывков, виден в превью, на ТВ и в файле.
- iPhone с маленьким экраном: нижняя панель просмотра и пресеты кадра не тесны. VoiceOver называет кнопки, Reduce Motion убирает сдвиги и тряску.

---

# Часть B. Настройка Claude Code

Нужна, если собирать и развивать проект в Claude Code. Файлы приведены целиком; источник правды — сами файлы в репозитории, здесь копия на 2026-12-31.

## B1. Что где лежит

| Файл | Область | Зачем |
|---|---|---|
| `CLAUDE.md` | проект, в git | карта проекта, правила, команды, решения владельца; читается в начале каждой сессии |
| `PROGRESS.md` | проект, в git | что в работе, известные баги, список проверок на iPhone; до ~60 строк |
| `Docs/ARCHITECTURE.md` | проект, в git | модули, потоки, данные; читать при рефакторинге и новом сервисе или экране |
| `.claude/settings.json` | проект, в git | плагин, права, строка состояния |
| `.claude/statusline.sh` | проект, в git | модель, заполнение контекста, стоимость, лимит 5 ч, ветка |
| `.claude/skills/commit/SKILL.md` | проект, в git | скилл `/commit` |
| `scripts/check.sh`, `scripts/install.sh` | проект, в git | сборка с тестами; установка на iPhone |
| `~/.claude/CLAUDE.md` | пользователь | правила для всех проектов |
| `~/.claude/settings.json` | пользователь | стиль ответов, память, плагин |
| `~/.claude.json` | пользователь | MCP-серверы (править командой `claude mcp`, не руками) |

Для новой сборки `CLAUDE.md` завести на шаге 1 (разделы «Структура» и «Где искать» — по мере появления кода), `PROGRESS.md` начать пустым.

## B2. Что установить
- Xcode 27.3 с симулятором iPhone 17; `xcbeautify` (`brew install xcbeautify`); `jq` есть в macOS.
- Скрипты сделать исполняемыми: `chmod +x scripts/*.sh .claude/statusline.sh`.

## B3. MCP-серверы

| Сервер | Как подключить | Для чего |
|---|---|---|
| `xcode` | `claude mcp add --scope user --transport stdio xcode -- xcrun mcpbridge` | быстрая проверка ошибок компиляции (проверка файла — доли секунды, сборка после правки — около 3 с). Xcode должен разрешать внешних агентов: Settings → Intelligence |
| context-mode | приходит с плагином (B4) | длинный вывод обрабатывается вне контекста |
| `uxkin` | необязателен, нужен вход через `/mcp` | примеры экранов реальных iOS-приложений |

Работа с `xcode`: `XcodeOpenWorkspace` (полный путь к `.xcodeproj`) → `XcodeRefreshCodeIssuesInFile` по изменённому файлу → `BuildProject` с `buildForTesting: true`, если задеты другие файлы.
Тесты через него не запускать (ответ около 20 КБ), для этого `scripts/check.sh`.

## B4. Плагины и скиллы

| Плагин | Нужен | Что даёт |
|---|---|---|
| `context-mode` (marketplace GitHub `mksglu/context-mode`) | да, включён в `.claude/settings.json` | экономия контекста |
| `mobile-app-design`, `swiftui-app-design` | по желанию | `ios-review`, `ios-screens`, `swiftui-screens`: проверка и сборка экранов iPhone |
| `design` | по желанию | критика дизайна, доступность, тексты |
| `claude-code-setup` | по желанию | советы по настройке Claude Code |

Собственный скилл проекта один — `/commit`; запускает его только пользователь (`disable-model-invocation: true`). Хуков и субагентов нет.

`.claude/skills/commit/SKILL.md`:

````markdown
---
name: commit
description: Проверить сборку и тесты, обновить PROGRESS.md и сделать коммит на русском в master
argument-hint: "[что вошло в коммит, необязательно]"
disable-model-invocation: true
---

Сделай коммит текущих изменений. Подсказка от владельца (может быть пустой): $ARGUMENTS

1. **Что меняется.** `git status --short` и `git diff --stat`. Если менять нечего, скажи это и остановись.
   Ветка должна быть `master`; если другая, остановись и спроси.
2. **Проверка.** Если изменены `*.swift`, storyboard или `project.pbxproj`, запусти `scripts/check.sh`.
   Не запускай повторно, если он уже прошёл в этой сессии после последней правки кода.
   Упал → не коммить, покажи ошибки. Менялись только документы или настройки → пропусти.
3. **PROGRESS.md.** Если изменение заметно пользователю и ещё не записано, добавь одну короткую строку в «Сделано».
   Что симулятор не покрывает, допиши в «Проверить на iPhone». Новое решение владельца — в `CLAUDE.md`.
   Держи файл около 60 строк: похожие пункты объединяй.
4. **Состав.** Добавляй файлы по именам, без `git add -A`. Разные задачи — разные коммиты.
   Непонятные новые файлы не добавляй, а назови их в ответе. Секреты и PIN-коды не коммить.
5. **Сообщение.** На русском. Первая строка — что изменилось для пользователя, до ~70 символов;
   ниже, если нужно, 1–3 строки «почему». Никогда не «-» и не «no message».
6. **Нельзя без отдельной просьбы:** push, новая ветка, `--amend`, `--no-verify`.
7. **Ответ.** Одна строка: короткий хеш и заголовок. Плюс то, что осталось вне коммита, если осталось.
````

## B5. Права и настройки проекта: `.claude/settings.json`

````json
{
  "extraKnownMarketplaces": {
    "context-mode": {
      "source": {
        "source": "github",
        "repo": "mksglu/context-mode"
      }
    }
  },
  "enabledPlugins": {
    "context-mode@context-mode": true
  },
  "permissions": {
    "allow": [
      "mcp__plugin_context-mode_context-mode"
    ],
    "deny": [
      "Read(./DerivedData/**)",
      "Read(./build/**)",
      "Read(./.build/**)",
      "Read(./**/*.xcassets/**)",
      "Read(./**/xcuserdata/**)",
      "Read(./**/*.xcuserstate)",
      "Read(./.cursor/**)",
      "Read(./.git/**)",
      "Read(./**/*.png)",
      "Read(./**/*.jpg)",
      "Read(./**/*.mov)",
      "Read(./**/*.mp4)",
      "Read(./**/.DS_Store)",
      "Bash(git push *--force*)",
      "Bash(git push -f*)",
      "Bash(git push * -f*)",
      "Bash(git push * +*)"
    ]
  },
  "statusLine": {
    "type": "command",
    "command": "bash \"$(git rev-parse --show-toplevel 2>/dev/null || pwd)/.claude/statusline.sh\""
  }
}
````

Запреты на чтение экономят контекст (сборка, ассеты, медиа), запреты `git push` защищают от force-push. Свои права модель не расширяет.

`.claude/statusline.sh`:

````bash
#!/bin/bash
# Строка состояния Claude Code: модель | заполнение контекста | стоимость сессии | лимит 5 ч | ветка.
input=$(cat)
model=$(jq -r '.model.display_name // "?"' <<<"$input")
pct=$(jq -r '.context_window.used_percentage // 0' <<<"$input" | cut -d. -f1)
cost=$(jq -r '.cost.total_cost_usd // 0' <<<"$input")
limit=$(jq -r '.rate_limits.five_hour.used_percentage // empty' <<<"$input" | cut -d. -f1)
dir=$(jq -r '.workspace.current_dir // "."' <<<"$input")
branch=$(git -C "$dir" branch --show-current 2>/dev/null)

if   [ "$pct" -ge 75 ]; then color='\033[31m'; hint=' → /compact или /clear'
elif [ "$pct" -ge 50 ]; then color='\033[33m'; hint=''
else                         color='\033[32m'; hint=''; fi
reset='\033[0m'

filled=$((pct / 10)); bar=''
for i in $(seq 1 10); do [ "$i" -le "$filled" ] && bar+='▓' || bar+='░'; done

line="[$model] ${color}${bar} ${pct}%${hint}${reset} | \$$(LC_NUMERIC=C printf '%.2f' "$cost")"
[ -n "$limit" ] && line+=" | 5ч: ${limit}%"
[ -n "$branch" ] && line+=" | $branch"
printf '%b\n' "$line"
````

## B6. Настройки пользователя: `~/.claude/settings.json`
Важное для этого проекта: `"outputStyle": "Concise"`, `"autoMemoryEnabled": false`, плагин `context-mode@context-mode`, `"autoCompactWindow": 300000` для используемой модели. Остальное — на вкус.

## B7. Правила для всех проектов: `~/.claude/CLAUDE.md`

````markdown
# Экономия токенов (всегда)
- Отвечай коротко, по-русски.
- Экономия не за счёт правильности: не хватает данных — дочитай, не угадывай.
- Карта проекта лежит в AGENTS.md или CLAUDE.md: опирайся на неё, не исследуй проект заново.
  Разошлась с кодом — поправь. Карты нет и предстоит работа с кодом (не разовый вопрос) — создай AGENTS.md
  (папки и ключевые файлы по 1 строке, команды, правила), CLAUDE.md = `@AGENTS.md`.
- Сборка и тесты — через скрипт в scripts/, который печатает лишь ошибки и итог; нет скрипта — создай.
  Сырой вывод сборщиков (xcodebuild, npm, gradle) в чат не пускай.
- Xcode-проекты: ошибки компиляции по ходу правок ищи через Xcode MCP (`mcp__xcode__*`), это секунды.
  `XcodeOpenWorkspace` (полный путь к .xcworkspace, если он есть, иначе к .xcodeproj) даёт `workspaceIdentifier`;
  дальше `XcodeRefreshCodeIssuesInFile` (путь внутри проекта, вида `App/Camera/File.swift`; ответ «cancelled» — повтори),
  а если менялось то, чем пользуются другие файлы, — `BuildProject` с `buildForTesting: true`.
  Тесты через MCP не запускай (ответ ~20 КБ) — только скриптом в конце. `DocumentationSearch` (~15 КБ) — лишь
  когда без документации Apple не обойтись. MCP не отвечает — работай как обычно, через скрипт.
- Проверка = один запуск в конце, без двойных сборок. Скриншоты и ручной запуск приложения — только если попрошу.
- Файлы до ~300 строк читай целиком, большие: grep -n → Read с offset. Read всегда с `limit`.
- Вывод Bash больше ~4 КБ обрезается: фильтруй его или бери ctx_execute.
- Не читай сгенерированное: lock-файлы, ассеты, build/, DerivedData, node_modules.
  *.xcodeproj — только для настроек сборки, через grep.
- Независимые вызовы и правки одного файла — в одном сообщении. Успешный Edit не перепроверяй.
- Без субагентов, если не прошу.
- Узнал важное, чего не видно из кода, — допиши 1 строку в карту проекта.
````

## B8. Правила проекта: `CLAUDE.md`

````markdown
# JustCamera: iOS-камера с приватной медиатекой (UIKit, Swift 5, iOS 27+)

Приложение снимает видео и фото, хранит их в приватной медиатеке с PIN (профили «владелец» и «гость»),
умеет редактировать фото и видео, импортировать из Фото и выводить картинку на внешний экран (ТВ).

## Стек
- UIKit, storyboard (`Base.lproj/Main.storyboard`), AppDelegate + SceneDelegate.
- AVFoundation (AVCaptureSession, AVAssetWriter), Core Image, PhotoKit.
- Swift 5.0, `SWIFT_STRICT_CONCURRENCY = minimal`.
- Сервисы с одним владельцем потока, собраны в `AppEnvironment` и передаются экранам явно.
  Очереди: `CaptureEngine.sessionQueue`, `RecordingPipeline.writerQueue` / `prewarmQueue`, очередь `AudioSessionService`.
- Сторонних зависимостей нет и не добавлять без спроса.
- Тесты: Swift Testing (`@Test`, `#expect`) в `JustCameraTests/`.
- Цель приложения в Xcode называется `TestCamera` (модуль `TestCamera`, в тестах `@testable import TestCamera`),
  схема — `JustCamera`.

## Структура (всё в `JustCamera/`)
Подробно (модули, зависимости, потоки, хранение) → `Docs/ARCHITECTURE.md`.
`Docs/REBUILD.md` — полное описание приложения и настройки для сборки с нуля другой моделью; для обычных задач не читать.
- `App/` — `AppDelegate`, `SceneDelegate`, `AppEnvironment` (сборка сервисов), `AppCoordinator` (+`+Presentation`,
  вся навигация и реакция на блокировку), `AppRoute` (машина Locked → Camera → Library → Viewer → Editor),
  `AppOverlay` (алерты), `ButtonHaptics`.
- `Access/` — `AccessSession` (профиль, блокировка, автоблокировка, проверка PIN), `ProfileID`,
  `PINCredential`, `PINAttemptPolicy`, `AccessStorage` + `KeychainAccessStorage`.
- `Audio/` — `AudioSessionService`, единственный владелец `AVAudioSession`.
- `Camera/` — `CaptureEngine` (`AVCaptureSession`), `CaptureState`, `ZoomLevel`, `CameraPositionStore`; запись: `RecordingPipeline`
  + `RecordingWriter`, `RecordingFrameSize`, `RecordingAudioFormat`; фильтр кожи: `SkinSmoother` + `FaceTracker` (маска лица);
  экран камеры `ViewController` (+`+Capture`, `+Television`, `+SkinFilter`); `CameraDisplay.swift` — сцена и вид ТВ.
- `Display/` — `ExternalDisplayService`, `ExternalDisplayContent`, `CameraFrameSink`, `TVPictureInPicture` (окно видео на ТВ, `TVVideoLayout`).
- `Library/` — всё о медиатеке:
  - хранилище: `MediaStore` (протокол) → `FileMediaStore` (+`+Import`, `+Edits`, `+Order` — свой порядок файлов),
    `MediaChangeBroadcaster`, `StagingRecovery`, `LibraryModels` (`SavedMedia`), `MediaImage` (миниатюры), `CoverStore` (обложки видео);
  - сетка: `VideoLibraryViewController` (+`+Chrome`, `+Selection`, `+Actions`, `+Playback`), `LibraryGridModel`, `VideoCell`,
    `LibraryEdgeSwipe` (свайп назад), `VideoCoverPickerController` (выбор обложки);
  - просмотр: `MediaViewerController` (+`+Dismiss`, `+Replace`), `MediaPageController`, `MediaViewerTopBar`, `MediaViewerBottomBar`,
    `VideoProgressBar`, `MediaFileInfo` (данные для «Инфо»);
  - PIN: `LibraryPasswordController` — обёртка над SwiftUI `PINEntryView`, `PINKeypad`, `PINEntryModel`, `PINEntryPrompt`;
  - импорт и экспорт: `LibraryImport` + `ImportPhotoPickerHost`, `PhotoPickerSupport`, `HiddenAlbumConfirmation`, `UIButton+HiddenAlbumBadge`.
- `Editor/` — `EditService` (сохранение правок), `PhotoRenderer`, `VideoEditComposition`, `CropGeometry`, `TrimGeometry`;
  экраны `PhotoEditor`, `VideoEditorViewController`, `CropOverlayView`, `AspectRatioStrip`, `TrimControlView`.

Где искать по задаче:
- камера, разрешения, зум, смена камеры → `Camera/CaptureEngine.swift`
- запись, writer, прогрев → `Camera/RecordingPipeline.swift`, `RecordingWriter.swift`; кнопки → `Camera/ViewController+Capture.swift`
- профили, блокировка, проверка PIN → `Access/AccessSession.swift`; вид экрана PIN → `Library/PINEntryView.swift`; реакция UI на блокировку → `App/AppCoordinator.swift`
- открыть/закрыть экран → `App/AppCoordinator+Presentation.swift` (+ `AppRoute`, если новый маршрут)
- сохранение, удаление, импорт, экспорт файлов → `Library/FileMediaStore*.swift`
- сохранение правок → `Editor/EditService.swift`; звук и Bluetooth → `Audio/AudioSessionService.swift`; ТВ → `Display/`, вид ТВ — `Camera/CameraDisplay.swift`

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
- Работать на ветке `master`, по коммиту на шаг; новые ветки не создавать.
- Не коммитить и не пушить, пока об этом не попросили в текущем сообщении. Не делать force-push.
- Сообщения коммитов всегда писать на русском.
- Попросили закоммитить → делать по `.claude/skills/commit/SKILL.md` (он же `/commit`).
- Не реструктурировать код «заодно»: только то, что нужно для задачи.
- Новые файлы держать до ~300 строк, один основной тип на файл, имя файла = имя типа.
- Всё, что трогает UI, — на главном потоке. Никаких долгих `queue.sync` с главного потока.
- AVCaptureSession меняется только на `sessionQueue`, состояние writer — только на `writerQueue`.
- Любая операция с файлами медиатеки должна знать свой профиль (`ProfileID`).
- Не писать PIN-коды и другие секреты в документы, логи и сообщения коммитов.
- Отладочный вывод только под `#if DEBUG`.

## Не читать (запрещено в `.claude/settings.json`)
`DerivedData/`, `build/`, `*.xcassets`, `xcuserdata/`, `.cursor/` (правила для Cursor, важное уже перенесено сюда),
`.git/`. `project.pbxproj` читать только при изменении настроек сборки, и точечно через grep.

## Сборка и тесты
- Сборка + юнит-тесты (~1 мин): `scripts/check.sh`. Другой симулятор: `SIMULATOR="iPhone 17 Pro" scripts/check.sh`.
- Сборка, установка и запуск на iPhone: `scripts/install.sh [UDID]`, без предварительной сборки под симулятор.
- Схема `JustCamera`, цели `TestCamera` (приложение), `JustCameraTests`, `JustCameraUITests`.
- Если нужен сам `xcodebuild` — только с `2>&1 | xcbeautify --quiet`: сырой вывод огромный.

Камеру, запись, Bluetooth, ТВ и Keychain на устройстве в симуляторе не проверить: такие изменения проверяет
человек на iPhone (список «проверить на iPhone» — в `PROGRESS.md`).

## Решения владельца (не менять без его просьбы)
- Кнопка наушников под замком не запускает запись, а только останавливает идущую.
- Медиатека остаётся в iCloud-бэкапе: `isExcludedFromBackup = false` в `FileMediaStore.protect`.
- Swift 6 (шаг 10 миграции) не делать.

## Состояние проекта
Перед работой с кодом прочитать начало `PROGRESS.md` (`limit: 20`): что в работе и известные баги.
Остальное там (сделанное, проверки на iPhone) — только по задаче. После работы обновить его (коротко).
````

## B9. Скрипты
`scripts/check.sh` — сборка и юнит-тесты, печатает ошибки и `OK` / `FAILED`:

````bash
#!/bin/bash
# Сборка и юнит-тесты; печатает только ошибки и итог.
set -o pipefail
cd "$(dirname "$0")/.." || exit 1
xcodebuild -project JustCamera.xcodeproj -scheme JustCamera \
  -destination "platform=iOS Simulator,name=${SIMULATOR:-iPhone 17}" -only-testing:JustCameraTests \
  test 2>&1 | xcbeautify -qq --disable-logging --disable-colored-output | tail -40
code=$?
[ $code -eq 0 ] && echo "OK" || echo "FAILED ($code)"
exit $code
````

`scripts/install.sh [UDID]` — сборка, установка и запуск на подключённом iPhone:

````bash
#!/bin/bash
# Сборка под подключённый iPhone, установка и запуск; печатает только ошибки и итог.
# UDID можно передать первым аргументом.
set -o pipefail
cd "$(dirname "$0")/.." || exit 1
udid=${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /connected|available/' | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1)}
[ -n "$udid" ] || { echo "iPhone не найден"; exit 1; }
args=(-project JustCamera.xcodeproj -scheme JustCamera -destination "id=$udid")
xcodebuild "${args[@]}" -allowProvisioningUpdates build 2>&1 | xcbeautify --quiet | grep -E "❌|error|Failed|Succeeded" | head -30
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "Сборка FAILED"; exit 1; }
settings=$(xcodebuild "${args[@]}" -showBuildSettings -json 2>/dev/null | python3 -c '
import json, sys
s = next(t["buildSettings"] for t in json.load(sys.stdin) if t["target"] == "TestCamera")
print(s["CODESIGNING_FOLDER_PATH"]); print(s["PRODUCT_BUNDLE_IDENTIFIER"])')
app=$(sed -n 1p <<<"$settings"); bundle=$(sed -n 2p <<<"$settings")
[ -d "$app" ] || { echo "Не найдено приложение: $app"; exit 1; }
xcrun devicectl device install app --device "$udid" "$app" 2>&1 | grep -iE "error|installed"
[ "${PIPESTATUS[0]}" -eq 0 ] || { echo "Установка FAILED"; exit 1; }
echo "Установлено"
xcrun devicectl device process launch --device "$udid" "$bundle" 2>&1 | grep -iE "error|launched" | head -5
````

## B10. Как давать задачу
1. Открыть пустую папку с git, положить туда этот файл и создать файлы из части B.
2. Попросить: «Прочитай `Docs/REBUILD.md`, часть A, и выполни шаг 1 из раздела 11». Дальше по одному шагу; после каждого `scripts/check.sh` и `/commit`.
3. Шаги 3, 4, 6, 8 и 9 проверять на iPhone (раздел 13): симулятор не покажет ошибок камеры, звука и ТВ.
