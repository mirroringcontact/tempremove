# JustCamera: целевая архитектура

Читать только при рефакторинге. Источник: разбор от 2026-12-09
(https://claude.ai/artifact/2qoocyNAsUH532wocJs9jN). Код по этому плану пока не менялся.

## Сейчас
`ViewController` (Camera/) — центр всего: ~60 свойств и три файла расширений (~1 350 строк).
Камера, запись, профили, блокировка, ТВ и навигация живут в нём. Остальные экраны достают его через
`AppDelegate.cameraController` и поиск по родителям. `VideoLibrary` — enum со статикой и глобальным профилем.

## Цель
Экраны только показывают состояние и отдают команды. Логика живёт в сервисах с одним владельцем потока.
Зависимости идут сверху вниз: экран не знает про другие экраны, сервис не знает про UIKit.

| Модуль | Отвечает за | Заменяет сейчас |
|---|---|---|
| AppCoordinator | навигация, реакция на блокировку (закрыть всё, отменить задачи), шторка в фоне | `overlays`, `showOverlay`/`closeOverlay`, `showCameraAfterUnlock`, `cameraRoot`, `AppDelegate.cameraController` |
| AccessSession | текущий профиль, PIN (хеш в Keychain, лимит попыток), автоблокировка | `isAppLocked`, `VideoLibrary.signIn`, PIN в `LibraryPasswordController` |
| CaptureEngine | `AVCaptureSession`, входы с откатом, качество, зум, прерывания, разрешения, поворот | большая часть `ViewController+Capture`, зум из `ViewController` |
| RecordingPipeline | одна запись = объект с профилем и URL; кадры, writer, фрагменты, стоп в фоне, прогрев | `startRecording`, `stopRecording`, `handleVideo`, `handleAudio`, `prewarmRecordingPipeline` |
| AudioSession | единственный владелец `AVAudioSession`: запись, просмотр, Bluetooth | `setupAudioSession`, `begin/endLibraryPlayback`, часть `ButtonHaptics` |
| MediaStore | папки профилей, защита файлов, список, удаление, замена, миграции, staging, миниатюры, поток изменений | `enum VideoLibrary`, `ThumbnailCache`, `VideoLibrary.didChange` |
| EditService | экспорт правок видео, полноразмерное фото через ImageIO с метаданными, отменяемые задачи | `saveEditedVideo`, `saveEditedPhoto`, `renderedImage` |
| Import / Export | PhotoKit: импорт с прогрессом, экспорт в скрытый альбом | `LibraryImport`, `importResource`, `exportToHiddenPhotos` |
| ExternalDisplay | сцена ТВ, показывает то, что сказано в модели | `ViewController+Television`, `CameraDisplayDelegate` |

## Поток данных: запись
Кнопка → модель экрана камеры → берёт `ProfileID` у `AccessSession` (отказ, если заблокировано) →
`RecordingPipeline` создаёт запись с этим профилем, берёт кадры у `CaptureEngine` →
по остановке `MediaStore.save(file, profile)` в профиль, с которым запись началась →
`MediaStore` публикует изменение, медиатека слушает только свой профиль.

## Правила потоков
- UI и модели экранов — `@MainActor`.
- `AccessSession`, `MediaStore`, `EditService` — actor.
- `CaptureEngine` и `RecordingPipeline` на своих серийных очередях (требование AVFoundation),
  наружу только `Sendable`-состояния. Никаких `queue.sync` с главного потока.
- Зависимости собираются в `AppEnvironment` в `SceneDelegate` и передаются в конструкторы.
  Синглтоны и статика уходят, протоколы сервисов позволяют подменять их в тестах.

## План миграции (каждый шаг — отдельный коммит, приложение работает после каждого)
1. Страховка: юнит-тесты на чистую логику, предупреждения конкуренции `minimal` без смены Swift 5.
2. AccessSession: профиль, блокировка, таймер; PIN как хеш с солью в Keychain; `ProfileID` явным параметром.
3. MediaStore: экземпляр за протоколом, методы принимают `ProfileID`, типизированный поток вместо
   `NotificationCenter`, очистка и восстановление `RecordingStaging` при запуске.
4. AudioSessionService.
5. CaptureEngine: смена камеры с откатом, поток состояний (готов, работает, прерван, ошибка).
6. RecordingPipeline: фрагментированная запись, стоп в фоне, каждая запись знает профиль и URL.
   (Фоновый прогрев writer и `CIContext` уже сделан в 1cdac5a.)
7. ExternalDisplayService.
8. AppCoordinator: машина состояний Locked → Camera → Library → Viewer → Editor, шторка при `sceneWillResignActive`.
9. Экраны медиатеки: разделить `VideoLibraryViewController`, редакторы через `EditService`.
10. Swift 6: локальные Swift-пакеты, переводить по одному, начиная с MediaStore и AccessSession.

Шаги 2–4 первыми закрывают баги 1, 2 и 4.
