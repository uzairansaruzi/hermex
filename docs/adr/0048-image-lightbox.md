# 0048. Image lightbox

Area: chat-transcript

## Open the lightbox pager with a unit-point anchor

Across n pages, page i sits at unit point i / (n - 1). The eager stack needs this initial anchor as well as the selected `scrollPosition` ID. On Duo the horizontal safe area belongs to the controls. The page spans the entire viewport, including that inset, from the first layout. Otherwise the starting offset can expose part of the previous image.

Lives in: `HermesMobile/Features/Chat/ImageLightboxPager.swift`

## Keep the current image and its zoom with the open gallery

Folding Duo can resize a viewer in place or rebuild the full-screen cover above Files. A resize realigns the selected page. A rebuilt cover reads the same selection, control visibility and image-relative center from its gallery. Each image remembers only its scale and center so the viewer can still release distant pages. UIKit can lay out a discarded scroll view at fit scale during the handoff. Only a scroll view attached to a window can save a new position.

Lives in: `HermesMobile/Features/Chat/ImageLightboxPager.swift`, `HermesMobile/Features/Chat/ImageLightboxView.swift`

## Limit the lightbox dismiss pan to one finger

`ZoomableImageView`'s dismiss pan sets `maximumNumberOfTouches = 1`, so a two-finger pinch that drifts downward stays a zoom instead of closing the viewer.

Lives in: `HermesMobile/Features/Chat/ImageLightboxView.swift`

## Run the dismiss pan alongside the scroll pan only

At fit scale the scroll view's own pan has nothing to scroll, so `ZoomableImageView`'s coordinator lets the dismiss pan recognize simultaneously with it, which avoids a `require(toFail:)` delay on every touch. Nothing else pairs with the dismiss drag: sharing with the pinch would let a zoom and a dismiss animate the same image view at once.

Lives in: `HermesMobile/Features/Chat/ImageLightboxView.swift`

## Leave a zoomed image's transform to the scroll view

When a dismiss drag in `ZoomableImageView` is cancelled while the scroll view is zoomed, the image view's transform is not reset. Once zoomed, the transform belongs to the `UIScrollView`; resetting it would snap the image back to fit while `zoomScale` still says otherwise.

Lives in: `HermesMobile/Features/Chat/ImageLightboxView.swift`
