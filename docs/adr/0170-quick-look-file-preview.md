# 0170. Quick Look file preview

Area: workspace

## Split the file name by hand for the temporary file

`QuickLookTemporaryFile.write` takes the last `/`-separated component of the name itself instead of using `URL(fileURLWithPath:)`. That initializer resolves dot names such as `.` and `..` against the working directory instead of leaving them to the `File` fallback name.

Lives in: `HermesMobile/Features/Shared/QuickLookFilePreview.swift`

## Tell TypeScript from a transport stream by content, not extension

iOS maps `.ts` to MPEG-2 transport stream and has no type for `.mts` or `.cts`, so Quick Look shows TypeScript source as a blank page with a file size (seen on iOS 27.3). `BotArtifactPreviewModel.load` shows a `.ts`, `.mts` or `.cts` file in the source viewer when its bytes are UTF-8 without a NUL, and leaves anything else to Quick Look. A file over 5 MB also goes there, because the source viewer builds a row for every line in the app's own memory. A transport stream always holds NUL bytes, in its program tables (#2056).

hermes-webui's `/api/file` decodes any file as text with replacement characters and reports no binary flag. `APIClient.file` marks content with a NUL as binary, so a transport stream there shows No Preview instead of garbage.

Lives in: `HermesMobile/Features/Bots/BotArtifactPreview.swift`, `HermesMobile/Networking/APIClient+Workspace.swift`

## Sweep leftover temporary files at launch

Previews, exports, spoken replies and voice recordings delete their temporary file when their owner goes away, which never happens when iOS ends the app, and iOS doesn't promise to empty `tmp`. `HermesMobileApp` calls `TemporaryFile.sweepLeftovers` once, synchronously, before any scene can create a file, so it can't delete one in use. Every file it may delete is named by `TemporaryFile`, so a new kind is swept without a second list.

A folder named only by a UUID goes too. SwiftUI's `fileExporter` writes a full copy of the file to `tmp/<UUID>/` when the save sheet opens and leaves it there after the sheet closes; seen on iOS 27.2, up to 36.9 MB for one video.

Voice recordings (`voice-note-*`, `hermex-composer-stt-*`) go too, even though one can be the only copy of what someone said: nothing in Hermex can open a recording from an earlier run, so keeping it only leaves private audio on the device. A failed dictation held for Retry (ADR 0031) is safe while the app runs, because the sweep never runs again in the same process.

Any name Hermex doesn't know is left alone, because it may belong to iOS.

Lives in: `HermesMobile/Features/Workspace/FileExportSupport.swift`, `HermesMobile/HermesMobileApp.swift`, `HermesMobileTests/HermesMediaFileTests.swift`
