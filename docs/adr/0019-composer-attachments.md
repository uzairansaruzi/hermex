# 0019. Composer attachments

Area: chat-composer

## Preview the staged photo

The composer tile only needs a thumbnail. Opening it uses the staged file and downsamples it to the same pixel budget as a sent photo. The thumbnail remains a fallback if the file disappears. The size shown with the preview always refers to the original attachment when available.

## Forward scene environment into the attachment picker overlay host

The attachment picker's overlay is a sibling `UIHostingController` that does not inherit SwiftUI's scene environment. `CustomAttachmentPicker` forwards it so camera and media work starts and stops with its owner, and sets the root font the host would otherwise miss.

Lives in: `HermesMobile/Features/Chat/CustomAttachmentPicker.swift`

## Install the attachment picker overlay beside the hosting root view

A `UIHostingController`'s root view does not support UIKit subviews. `CustomAttachmentPicker` installs its overlay beside the root view in their common container instead.

Lives in: `HermesMobile/Features/Chat/CustomAttachmentPicker.swift`

## Create the keyboard layout guide before the keyboard appears

On iOS 18, a `keyboardLayoutGuide` first read while the keyboard is already on screen reports no keyboard until the keyboard hides and shows again, so the attachment menu opened behind it. The picker's anchor view creates the root view's guide as soon as it joins a window, before the composer can take focus.

Lives in: `HermesMobile/Features/Chat/CustomAttachmentPicker.swift`

## Leave the inline Photos picker unclipped before iOS 27

On iOS 18, the inline `PhotosPicker`'s remote view is screen-sized inside its smaller frame. Clipping the panel to its rounded shape hid about 40% of that view, and the Photos service then drops every touch as occluded (#1886). Below iOS 27 the panel skips the clip in Photos mode and has square corners there. iOS 27 is verified with the clip; iOS 26 is unverified and uses the same workaround as iOS 18.

Lives in: `HermesMobile/Features/Chat/CustomAttachmentPicker.swift`

## Detach the camera preview off the main thread

Detaching the preview layer makes `AVCaptureSession` rebuild its graph and wait for it; on device that held the main thread for about 9 s after leaving the camera (#809). `HermexAttachmentCameraController.detachPreviewLayer` sets the layer's `session` to nil on its session queue, off the main thread.

Lives in: `HermesMobile/Features/Chat/CameraPickerView.swift`, `HermesMobileTests/ChatComposerSendGateTests.swift`

## Use the virtual back camera for close focus

The wide-angle camera alone cannot focus on subjects closer than about 20 cm, so close-up shots of documents and objects came out blurry. The back camera prefers the triple, dual-wide or dual virtual device, which can switch to the ultra-wide lens to focus closer, as the Camera app does. A virtual device with an ultra-wide lens starts at zoom 1.0 on that lens. `startAtWideAngleFraming` sets the first switch-over zoom factor so the preview opens at the usual 1x framing. It runs after session configuration, because applying the session preset resets the zoom.

Pinch-to-zoom sets `videoZoomFactor` on that same virtual device. Its automatic lens switching hands off to the ultra-wide lens below 1x and to the telephoto lens past its switch-over factor, so the app never swaps inputs to change lenses. Zoom stops at 10× the wide-angle framing, where digital crop gets too soft to read.

Lives in: `HermesMobile/Features/Chat/CameraPickerView.swift`

## Synthesize text for attachment-only sends

The server requires non-empty message text. An attachment-only send synthesizes the message the web UI sends (`static/messages.js`).

Lives in: `HermesMobile/Models/UploadResponse.swift`

## Keep queued canonical sends' photo chips client-side

A canonical send carries its photos as `attachments` (#1644), but the host's `pending` lists text only; a dashboard prompt names its photos in `text` instead. `HermesChatTurnCoordinator` keeps the chips of each queued canonical send's photos, by admission, in memory only, until its turn starts or a Stop withdraws it. The queued bubble and the row its turn opens with take their chips from there.

Lives in: `HermesMobile/Features/Chat/HermesChatTurnCoordinator.swift`
