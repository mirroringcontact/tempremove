# JustCamera — agent guide

iOS camera app (Swift / UIKit). One Xcode project, `JustCamera.xcodeproj`, developed on `master` only. Do not create a feature branch. After each finished change, commit on `master` and push to `JustCamera/master`. Do not force-push.

Graphify repo `mirroringcontact/tempremove`. A graph answer is a snapshot: if its `commitSha` differs from `git rev-parse HEAD`, or the tree is dirty, re-read the local symbol before editing. Start a new chat when the thread gets long. History is resent on every turn. Cursor keeps Graphify tool results in that history; hooks cannot strip them after the fact for the CallDynamicTool path. Do not paste Graphify bodies into assistant text. Prefer `query_graph` with `skeleton: true` and budget ≤ 2000, then one `graphify_node` for the symbol you edit.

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

Do not read `VideoLibrary.swift`, `ViewController.swift`, or `VideoEditor.swift`. The hook blocks those reads. Ask Graphify for one symbol.

## Graphify first

`query_graph` with `skeleton: true` and a small budget. Open a body only through `graphify_node` for the symbol you will edit. Do not repeat the same question.

The hook blocks source search and edits until this conversation has called Graphify. It always blocks a full read of the three files above. Docs, plists, storyboards, the Xcode project, and git status are exempt.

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
