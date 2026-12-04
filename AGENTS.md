# JustCamera

Private camera for one iPhone, forced to landscape-right. The camera is the main screen. A long press on the library button opens the media library. There is no README besides this file.

Scheme `JustCamera`, target `TestCamera`, product `TestCamera.app`, bundle `com.2020apps.camerasample.JustCamera4`, deployment target iOS 27. Remote `git@github.com:mirroringcontact/tempremove.git`. All work happens on `master` in `/Users/vital/Projects/JustCamera`. Do not create a feature branch. The user runs it from Xcode on the phone. Do not use the simulator.

Build: `xcodebuild -scheme JustCamera -destination 'generic/platform=iOS'`. With `-quiet`, warnings are printed as `error: … exit code 0`. The build succeeded when the process exit code is 0. Do not commit `xcuserdata` or `.cursor/`.

All app Swift is in `JustCamera/`:

| File | What it owns |
| --- | --- |
| `ViewController.swift` | Camera, recording, app lock, presenting and closing the library and the video player |
| `VideoLibrary.swift` | Accounts, files on disk, import, library grid, photo viewer, library player |
| `LibraryPasswordController.swift` | Four-digit keypad |
| `SceneDelegate.swift` | Phone scene plus the external TV scene (`CameraDisplayDelegate`) |
| `AppDelegate.swift` | Portrait is allowed only while the photo picker is up |
| `VideoEditor.swift`, `PhotoEditor.swift` | Editors opened from a library item |
| `AppOverlay.swift` | Alerts and overlays attached to the camera controller |
| `DeviceMediaPickerController.swift` | Older picker path. Import goes through `PHPicker` |

## Lock and accounts

The app starts locked (`isAppLocked = true`). It locks again when it returns to the foreground after more than 5 seconds in the background. `SceneDelegate` forwards background and foreground to `ViewController`. The TV scene does not lock the phone.

The keypad has no close button (`allowsCancel = false`). `1301` signs in as `owner`, `7447` as `guest`, via `VideoLibrary.signIn`. The account name is stored in `UserDefaults` key `library.account`. Opening the library after a successful unlock does not ask for the password again.

A successful code must leave the user on the camera. `showCameraAfterUnlock()` runs before the lock overlay finishes dismissing, and removes the library, an open photo or video viewer, and anything those screens presented.

## Storage

Media is plain files under Application Support `Accounts/owner` and `Accounts/guest`. `migrateLegacyLibrary()` moves pre-account files from `Videos/` into `owner`. Keep that migration. There is no Realm database and no Realm package. Do not add one back.

New files get `FileProtectionType.completeUnlessOpen` and stay included in the device backup. `videos()` lists movies and images, newest first (`contentModificationDate`, then `creationDate`). The grid opens at the top.

## Library screen

`VideoLibraryViewController` is a child of the camera, not a modal. Buttons use `UIButton.Configuration.glass()`.

The back button is a glass `chevron.backward` on the left. `Медиатека` and the status line sit in one compact block, vertically centered on that button. The status is `N файлов, SIZE` (`гб` from 1 GB, otherwise `мб`, no space before the unit). While importing it becomes `Импорт i/n · p%`. While selecting, the title is `Выбрано: N`. `Выбрать` / `Готово` is on the right, inset by the system layout margin. Import is a `photo.badge.plus` circle at the bottom left. In selection mode the footer shows `Сохранить в 'скрытое'` (no icon; copies into the Hidden album) and a delete button.

The vertical scroll indicator is pinned to the right edge of the collection view (`automaticallyAdjustsScrollIndicatorInsets = false`, right inset 0).

## Import

Always copy the stored original. `PHPickerConfiguration()` without a photo library never returns `assetIdentifier`. Request `.readWrite` first. Use `PHPickerConfiguration(photoLibrary:)` when authorized or limited, with `preferredAssetRepresentationMode = .current`. Do not subclass `PHPickerViewController`. The host is `ImportPhotoPickerHost`, and `AppDelegate.setPortraitAllowed(true)` is set only while it is presented, so Hidden-album Face ID can rotate.

Copy `PHAssetResource` `.video` or `.photo` first. `.fullSizeVideo`, `.fullSizePhoto`, and `requestAVAsset` are rendered transcodes. On the provider fallback, request only the registered type identifiers. Asking for `public.mpeg-4`, `public.movie`, or a JPEG re-encode when the file is QuickTime or HEIC makes Photos transcode. Hidden assets need `includeHiddenAssets` and `smartAlbumAllHidden`. A file already imported in bad quality is not upgraded. It has to be imported again.

## Playback

Assigning `LibraryPlayerViewController.player` sets `isMuted = true`. Paging replaces the item on that same player, so an unmute sticks until the viewer is opened again. The editor's sound switch is separate (`player.isMuted = !soundSwitch.isOn`). Do not change it for the library.

Unrotated, unzoomed playback uses the system player layer. Rotation and zoom use `FittedVideoView`. A snapshot of `AVPlayerViewController` is black. The external TV scene renders through `CameraDisplayDelegate` and does not own the phone UI.

## Orientation

The phone interface is landscape-right. Info.plist orientations are landscape-right plus portrait only so the picker can rotate. `AppDelegate.supportedInterfaceOrientationsFor` returns portrait only while `allowsPortrait` is true. A crooked layout on the first frame under the debugger is a known debugger-only glitch. Do not chase it.

## Graphify

`.cursor/rules/graphify.mdc` says to query Graphify before searching or editing. The indexed repo is this one (`mirroringcontact/tempremove`). The index contains pushed commits only. If its commit is not HEAD, read the local files.
