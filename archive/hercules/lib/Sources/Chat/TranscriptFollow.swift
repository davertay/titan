import SwiftUI

/// Where the transcript's viewport sits against its content, in the content's coordinates.
struct TranscriptViewport: Equatable {
    /// The top of the visible region.
    var offset: CGFloat
    /// The height of the visible region.
    var height: CGFloat
    var contentHeight: CGFloat

    init(offset: CGFloat, height: CGFloat, contentHeight: CGFloat) {
        self.offset = offset
        self.height = height
        self.contentHeight = contentHeight
    }

    init(_ geometry: ScrollGeometry) {
        self.init(
            offset: geometry.visibleRect.minY,
            height: geometry.visibleRect.height,
            contentHeight: geometry.contentSize.height
        )
    }

    /// How far the content runs below the visible region; zero or less when the bottom is in view.
    var distanceFromBottom: CGFloat { contentHeight - (offset + height) }
}

/// The live transcript's follow-if-at-bottom contract, apart from the view. The transcript follows new
/// content only while the viewport is at, or within ``bottomThreshold`` of, the bottom; scrolling up or
/// toggling a Turn's disclosure stops it. While not following, content that lands raises the "Jump to
/// latest" pill, which a jump or a return to the bottom clears, resuming following.
struct TranscriptFollow: Equatable {
    /// How close to the bottom still counts as at the bottom.
    static let bottomThreshold: CGFloat = 24

    private(set) var isFollowing = true
    /// Whether content has landed since following stopped.
    private(set) var hasUnseenContent = false

    var showsJumpToLatest: Bool { !isFollowing && hasUnseenContent }

    /// New content landed. Unseen unless following, since a following viewport is pinned to it.
    mutating func contentArrived() {
        if !isFollowing { hasUnseenContent = true }
    }

    /// The viewport moved from `old` to `new`, by the user scrolling or the content or window resizing.
    /// Returns whether the view should pin to the bottom: following, and the bottom moved away without
    /// the user scrolling up — a scroll up within the threshold must not be snapped back.
    mutating func viewportChanged(from old: TranscriptViewport, to new: TranscriptViewport) -> Bool {
        let scrolledUp = new.offset < old.offset
        if new.distanceFromBottom <= Self.bottomThreshold {
            isFollowing = true
            hasUnseenContent = false
        } else if scrolledUp {
            isFollowing = false
        }
        return isFollowing && !scrolledUp
            && new.distanceFromBottom > 0 && new.distanceFromBottom > old.distanceFromBottom
    }

    /// The user expanded or collapsed a Turn's work: stop following, as a scroll up does, so the layout
    /// change leaves the clicked line where it is rather than snapping to the bottom. Must land before
    /// the layout change reaches ``viewportChanged(from:to:)``, which resumes following only if the
    /// viewport ends up back within the threshold of the bottom.
    mutating func disclosureToggled() {
        isFollowing = false
    }

    /// The user asked for the latest: follow again from here.
    mutating func jumpToLatest() {
        isFollowing = true
        hasUnseenContent = false
    }
}
