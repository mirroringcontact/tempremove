# JustCamera — agent guide

iOS camera app (Swift / UIKit): capture, encrypted media library, photo/video editors, TV external display. Xcode project: `JustCamera.xcodeproj`.

## Layout

| Path | Role |
|------|------|
| `JustCamera/` | App sources |
| `JustCamera/AppDelegate.swift` | `@main`, orientation mask, holds `cameraController` |
| `JustCamera/SceneDelegate.swift` | Phone scene + `CameraDisplayDelegate` / `CameraDisplayView` for TV |
| `JustCamera/ViewController.swift` | Camera capture, recording, overlays, library entry |
| `JustCamera/VideoLibrary.swift` | Storage + `VideoLibraryViewController` |
| `JustCamera/PhotoEditor.swift` / `VideoEditor.swift` | In-app editors |
| `JustCamera/LibraryPasswordController.swift` | Library lock / unlock |
| `JustCamera/DeviceMediaPickerController.swift` | Photos import (incl. Hidden) |
| `JustCamera/AppOverlay.swift` | Overlay / alert presentation |
| `JustCameraTests/` | Unit tests (Swift Testing stubs) |
| `JustCameraUITests/` | UI tests (stubs) |

## Default: Graphify first (save tokens)

For symbols, callers, dependencies, change impact, and linked tests — **use Graphify MCP before grep or bulk file reads**.

**Repository:** `mirroringcontact/tempremove` (pass as `repository_id`).

| Need | Tool |
|------|------|
| Architecture / “how does X work?” | `query_graph` |
| Find a type / function by name | `graphify_find` |
| One symbol body + neighbors | `graphify_node` |
| Who calls X | `graphify_callers` |
| Call / dependency path | `graphify_trace` |
| Blast radius / risk | `graphify_impact` (`include_risk=true`) |
| Tests for a symbol/file | `graphify_tests_for` |
| File imports / dependents | `graphify_file_neighbors` |
| Rank files for a topic | `graphify_rank_files` |
| Index size / freshness | `graph_stats` / `list_repositories` |

**grep / Read files only when Graphify does not cover it:** literal strings, plist/project config, unindexed docs, or local uncommitted edits. Graph answers describe the indexed commit — re-read local files before editing if HEAD or the working tree moved.

Prefer `graphify_file_neighbors` / `graphify_node` / targeted reads over dumping large Swift files (`ViewController.swift`, `VideoLibrary.swift`).

## Build, tests, UI

- Open/build with Xcode (`JustCamera.xcodeproj`). No separate package manager for app code.
- Unit/UI targets exist but are mostly placeholders; do not assume graph-linked coverage for camera/library changes.
- UI copy is **Russian** (hardcoded strings). Prefer landscape; portrait is gated for Hidden-album Face ID / picker flows.
- Keep changes focused; match existing UIKit patterns (glass buttons, overlays via `showAppOverlay` / `ViewController`).
