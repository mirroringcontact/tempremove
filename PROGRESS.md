# PROGRESS

Обновлять в конце каждой сессии. Коротко: факты, а не история.
Полный разбор багов: https://claude.ai/artifact/2qoocyNAsUH532wocJs9jN (номера ниже совпадают с ним).

## Сделано
- Код разнесён по папкам App / Camera / Library / Editor, неиспользуемый код удалён (f5b3fe3).
- Переключатель качества 4K / 1920 вверху экрана камеры (2b59ce5), тест на `CaptureQuality`.
- Камера, медиатека и экран PIN поворачиваются в landscape left (e7c215f, 51955f7).
- 2026-12-09, 1cdac5a: старт записи больше не блокирует главный поток.
  `startRecording` сбрасывает состояние writer асинхронно; `handleVideo` держит `writerQueue`
  только на короткие чтения и append, создание `AVAssetWriter` и 4K-рендер вынесены наружу.
  Видимая 2-секундная «прогревочная» запись заменена невидимым фоновым прогревом
  (`prewarmRecordingPipeline` на `prewarmQueue`). Закрывает баг 10 и большую часть бага 11.
- 2026-12-09: настроена работа с Claude Code (CLAUDE.md, PROGRESS.md, Docs/ARCHITECTURE.md, .claude/settings.json).
- Миграция, шаг 1 (2026-12-10): чистая логика вынесена и покрыта тестами — `CropGeometry`,
  `TrimGeometry`, `RecordingFrameSize`, `CameraDisplayView.stageRect/sanitizedViewport/frame`,
  `filesWord/sizeText`. `SWIFT_STRICT_CONCURRENCY = minimal` (Swift 5).
  Тесты раньше вообще не собирались: цель приложения называется `TestCamera` (модуль `TestCamera`),
  а `TEST_HOST` и `@testable import` указывали на `JustCamera`. Исправлено, тесты идут.

## В работе
- Миграция по плану Docs/ARCHITECTURE.md, по коммиту на шаг прямо в master (так решил владелец 2026-12-09).

## Следующие шаги (по плану миграции из Docs/ARCHITECTURE.md)
1. Юнит-тесты на чистую логику (кроп, вьюпорт, триммер, размер кадра).
2. AccessSession: профиль передаётся явным параметром, PIN как хеш в Keychain, лимит попыток (баги 1, 2).
3. MediaStore вместо `enum VideoLibrary`, очистка `RecordingStaging` при запуске (баги 4, 12).

## Решения
- Без сторонних зависимостей.
- Целевая архитектура: экраны только показывают состояние, сервисы (AccessSession, MediaStore,
  CaptureEngine, RecordingPipeline, AudioSession, EditService, Import/Export, ExternalDisplay) владеют логикой.
  Мигрировать снизу вверх по одному шагу, приложение работает после каждого.
- Swift 6 только после выноса сервисов, по одному модулю.

## Известные баги (критичные и высокие)
1. Критично: текущий профиль (владелец/гость) глобальный и читается в момент сохранения,
   файлы могут попасть в чужой профиль. `VideoLibrary.swift`, `ViewController+Capture.swift`, `LibraryImport.swift`.
2. Критично: PIN-коды зашиты в код, нет лимита попыток. `LibraryPasswordController.swift`.
3. Высокая: «Заменить исходное» в фоторедакторе уменьшает фото до 4096 px и теряет метаданные. `PhotoEditor.swift`.
4. Высокая: запись не останавливается в фоне, `.mp4` без фрагментов теряется целиком при падении,
   `RecordingStaging` не чистится. `ViewController+Capture.swift`, `VideoLibrary.swift`.
5. Высокая: смена камеры удаляет вход до проверки `canAddInput`, без отката.
6. Высокая: кнопка наушников запускает запись без проверки блокировки. `ViewController.swift`.
7. Блокер релиза: строки разрешений камеры/микрофона/Фото — заглушки; нет обработки отказа в доступе.

Средние и низкие (8–25): см. документ по ссылке выше.
Остаток бага 11: проверка отладчика через `sysctl` в `ViewController.swift` попадает в релиз.

## Открытые вопросы к владельцу
- Должна ли запись с наушников работать под замком (баг 6)?
- Должна ли медиатека попадать в iCloud-бэкап (баг 24)?
