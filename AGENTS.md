# JustCamera — agent guide

iOS camera app (Swift / UIKit). One Xcode project, `JustCamera.xcodeproj`, developed on `master` only. Do not create a feature branch.

The graph below is from Graphify on `mirroringcontact/tempremove` at `b2a8c15` (612 symbols, 1554 edges). That commit matched `HEAD` when this file was written. Graph answers are a snapshot: if `commitSha` from a tool differs from `git rev-parse HEAD`, or the working tree is dirty, re-read the local file before editing.

## What the app does

`ViewController` owns an `AVCaptureSession` with video and audio data outputs. Recording is toggled by `recordClicked` and by the remote control: `toggleRecording` → `startRecording` / `stopRecording`. `startRecording` asks `VideoLibrary.recordingURL()` for a UUID `.mp4` under `RecordingStaging`, then `captureOutput` feeds samples to an `AVAssetWriter`. A finished file is moved into the signed-in account folder.

The library stores both movies and images (`SavedMedia`). Stills also arrive from Photos import and from the photo editor. There is no separate photo-output pipeline in the capture session.

An external display is a second scene. `CameraDisplayDelegate` builds a `CameraDisplayView` and calls `connectTVPreview`. Live frames go to `AVSampleBufferDisplayLayer`. Library photos and videos replace that layer and are staged in the largest centered 16:9 rect, independent of the TV's aspect.

## Invariants

- Default orientation is landscape right. `AppDelegate.supportedInterfaceOrientationsFor` returns `.landscapeRight` unless `setPortraitAllowed(true)`. Portrait exists so Hidden-album Face ID can rotate the picker. Turn it back off when that flow ends. The first frame is landscape.
- Idle timer is disabled in `application(_:didFinishLaunchingWithOptions:)`.
- Two accounts, `LibraryUser.owner` and `.guest`, map to `Application Support/Accounts/owner` and `.../guest`. `VideoLibrary.signIn` persists the choice in `UserDefaults` key `library.account`. Never write one account's files into the other folder.
- Files that predate accounts live in `Videos/` and are moved once into the owner folder (`migrateLegacyLibrary`).
- Protection is `FileProtectionType.completeUnlessOpen` via `VideoLibrary.protect`. Files stay in the device backup (`isExcludedFromBackup = false`). This is Data Protection, not an app-level cipher. Do not add CryptoKit or change the protection class casually: locked-device readability and restore both depend on it.
- The app lock is `LibraryPasswordController`, shown from `presentAppLockIfNeeded` on appear, foreground, and become-active while `isAppLocked`. Cancel is disabled. A 4-digit code in `append` selects the account; a wrong code shakes and clears. Do not copy the codes into docs, logs, or commits.
- After a save, post `VideoLibrary.didChange` on the main queue. Library UI listens for it.
- Library video and photos on the TV stay inside the 16:9 stage. Do not let a crop spill outside `mediaContainer`.
- UI copy is hardcoded Russian. Match it. Buttons use `ButtonHaptics`. Modal UI goes through `showAppOverlay` / `ViewController.showOverlay`, not a parallel alert stack.
- `JustCameraTests` and `JustCameraUITests` are stubs. A green test run does not cover capture, library, or TV. `graphify_tests_for` will not invent coverage that is not in the graph.

## Layout

| Path | Owns |
|------|------|
| `JustCamera/AppDelegate.swift` | `@main`, orientation mask, `cameraController` |
| `JustCamera/SceneDelegate.swift` | Phone scene lifecycle, `CameraDisplayDelegate`, `CameraDisplayView` |
| `JustCamera/ViewController.swift` | Session, preview, recording, overlays, library entry, TV attach |
| `JustCamera/VideoLibrary.swift` | `VideoLibrary` storage, `SavedMedia`, and the library browser |
| `JustCamera/LibraryPasswordController.swift` | Lock keypad and account choice |
| `JustCamera/PhotoEditor.swift` | `PhotoEditorViewController` |
| `JustCamera/VideoEditor.swift` | Trim, crop, mute |
| `JustCamera/DeviceMediaPickerController.swift` | Photos import, including Hidden |
| `JustCamera/AppOverlay.swift` | `showAppOverlay` / `closeAppOverlay` |
| `JustCamera/ButtonHaptics.swift` | Button haptics |
| `JustCamera/LayoutDiagnostics.swift` | Frame logging for phone and TV layout |

`VideoLibrary.swift` and `ViewController.swift` are the large files. Do not read them whole.

## Flows

**Record.** `recordClicked` or `remoteControlReceived` → `toggleRecording`. Start creates the staging URL on `writerQueue` and sets `isRecording`. Stop finishes the writer and `VideoLibrary.save` moves the file into `libraryDirectory()`, then posts `didChange`. Failure surfaces through `presentRecordingError`. Session interruptions are `captureSessionInterrupted`, `captureSessionFailed`, and `resumeCaptureSession`.

**Unlock.** `LibraryPasswordController.onSubmit` receives a `LibraryUser`. The app lock calls `VideoLibrary.signIn` and `showCameraAfterUnlock`. Opening the library later reads only the signed-in folder.

**Library.** `videos()` lists image and movie files, newest first. Playback is `presentPhoto` / `presentVideo`. Closing playback returns the camera via `endLibraryPlayback` and `cameraCloseVideoForPaging`.

**Edit.** Library `editContent` opens the editor. `saveEditedPhoto` writes JPEG at quality 0.92 and either replaces the original (keeping its dates, dropping the thumbnail cache) or moves a new file into the library. `saveEditedVideo(source:start:end:crop:muted:)` does the same for a trimmed clip. Both post `didChange`.

**Import and Hidden.** `importMedia` presents `DeviceMediaPickerController`. `loadAlbums` lists `Все фото`, smart albums, and user albums. `.smartAlbumAllHidden` is included even when empty; other smart albums are skipped when empty. Import copies into the signed-in account. `exportToHiddenPhotos` sends a library item back to Hidden Photos. `setPortraitAllowed` wraps the Face ID rotation for that album.

**TV.** Phone `SceneDelegate.scene(_:willConnectTo:)` calls `VideoLibrary.prepareStorage()` and locks landscape right. The external scene's `CameraDisplayDelegate` connects the surface; `sceneDidDisconnect` calls `disconnectTVPreview`. Library zoom publishes a normalized viewport (`publishViewport`, `updateLibraryVideoViewport`, `setPhotoViewport` / `setVideoViewport`).

## Graphify first

Use the Graphify MCP before grep or bulk reads for symbols, callers, dependencies, impact, and tests.

`.cursor/hooks/graphify-watch.py` stops the tool and shows the user a message when this conversation reads, searches, or edits `JustCamera` source before a Graphify call. Docs, plists, storyboards, the Xcode project, and git status are exempt. One Graphify call (`query_graph`, `graphify_find`, `graphify_node`, or the other graph tools) lifts the stop for the rest of the conversation.

**Repository:** `mirroringcontact/tempremove` (this is `repository_id`; the UUID `6a3e3501-be62-4336-8852-b6e2202b3cc3` is the same repo). The server namespace depends on the chat. Discover it; do not hardcode one.

| Need | Tool |
|------|------|
| How a behavior works | `query_graph` |
| Where a type or function is defined | `graphify_find` |
| Body plus neighbors | `graphify_node` |
| Who calls a symbol | `graphify_callers` |
| Directed call path | `graphify_trace` |
| What a change touches | `graphify_impact` with `include_risk=true` |
| Linked tests | `graphify_tests_for` |
| Imports and dependents of a file | `graphify_file_neighbors` |
| Files for a topic | `graphify_rank_files` |
| Index size and commit | `graph_stats` |
| Which repo this token can see | `list_repositories` |

A name that matches several definitions is refused with candidate ids; pass an id. `graphify_node` may return `resolved: semantic` for a nearby symbol. Say so and check `src` before editing. An empty caller list means the index returned none, not that the symbol is unused.

grep and Read are for literals, storyboards, plists, the Xcode project, and uncommitted edits. `Info.plist`, `Base.lproj/*.storyboard`, and `project.pbxproj` are not in the symbol graph.

## Build and repo hygiene

- Build and run from Xcode. No Swift package for app code.
- User-specific Xcode state (`xcuserdata/`, `*.xcuserstate`) and build products are gitignored. The shared scheme `JustCamera.xcscheme` stays tracked.
- Keep a change inside the flow that owns it. A library-save change belongs in `VideoLibrary`; a preview or session change belongs in `ViewController`; a TV-frame change belongs in `CameraDisplayView`.
