import CoreGraphics
import Testing

@testable import Chat

/// The live transcript's follow-if-at-bottom contract, apart from the view: when it pins to the bottom,
/// when scrolling up stops following, and when the "Jump to latest" pill shows.
@Suite("Transcript follow")
struct TranscriptFollowTests {

    /// A 400pt viewport over `content` points of content, its top at `offset`.
    private static func viewport(offset: CGFloat, content: CGFloat) -> TranscriptViewport {
        TranscriptViewport(offset: offset, height: 400, contentHeight: content)
    }

    @Test("At the bottom, new content pins the viewport to it and raises no pill")
    func atBottomNewContentFollows() {
        var follow = TranscriptFollow()
        let atBottom = Self.viewport(offset: 600, content: 1_000)

        follow.contentArrived()
        let pins = follow.viewportChanged(from: atBottom, to: Self.viewport(offset: 600, content: 1_080))

        #expect(pins)
        #expect(follow.isFollowing)
        #expect(!follow.showsJumpToLatest)
    }

    @Test("Within the threshold of the bottom still counts as at the bottom")
    func nearBottomFollows() {
        var follow = TranscriptFollow()
        let nearBottom = Self.viewport(offset: 590, content: 1_000)

        let pins = follow.viewportChanged(from: nearBottom, to: Self.viewport(offset: 590, content: 1_030))

        #expect(pins)
        #expect(follow.isFollowing)
    }

    @Test("Content that still fits the viewport needs no pin")
    func shortContentDoesNotPin() {
        var follow = TranscriptFollow()

        let pins = follow.viewportChanged(from: Self.viewport(offset: 0, content: 200), to: Self.viewport(offset: 0, content: 300))

        #expect(!pins)
        #expect(follow.isFollowing)
    }

    @Test("Scrolling up stops following; new content then leaves the viewport alone and raises the pill")
    func scrolledUpNewContentShowsPill() {
        var follow = TranscriptFollow()
        let atBottom = Self.viewport(offset: 600, content: 1_000)
        let scrolledUp = Self.viewport(offset: 200, content: 1_000)

        let pinsOnScroll = follow.viewportChanged(from: atBottom, to: scrolledUp)

        #expect(!pinsOnScroll)
        #expect(!follow.isFollowing)
        // Scrolled up but nothing new yet: no pill.
        #expect(!follow.showsJumpToLatest)

        follow.contentArrived()
        let pins = follow.viewportChanged(from: scrolledUp, to: Self.viewport(offset: 200, content: 1_200))

        #expect(!pins)
        #expect(follow.showsJumpToLatest)
    }

    @Test("A small scroll up within the threshold is not snapped back")
    func scrollUpWithinThresholdIsNotPinned() {
        var follow = TranscriptFollow()

        let pins = follow.viewportChanged(from: Self.viewport(offset: 600, content: 1_000), to: Self.viewport(offset: 590, content: 1_000))

        #expect(!pins)
    }

    @Test("Jumping to the latest hides the pill and follows again")
    func jumpResumesFollowing() {
        var follow = TranscriptFollow()
        _ = follow.viewportChanged(from: Self.viewport(offset: 600, content: 1_000), to: Self.viewport(offset: 200, content: 1_000))
        follow.contentArrived()
        #expect(follow.showsJumpToLatest)

        follow.jumpToLatest()

        #expect(follow.isFollowing)
        #expect(!follow.showsJumpToLatest)
        // Mid-jump the viewport closes on the bottom: no pin to fight the scroll.
        let pinsMidJump = follow.viewportChanged(from: Self.viewport(offset: 200, content: 1_200), to: Self.viewport(offset: 500, content: 1_200))
        #expect(!pinsMidJump)
        // Content landing after the jump is followed again.
        let atBottom = Self.viewport(offset: 800, content: 1_200)
        _ = follow.viewportChanged(from: Self.viewport(offset: 500, content: 1_200), to: atBottom)
        follow.contentArrived()
        let pinsAfterJump = follow.viewportChanged(from: atBottom, to: Self.viewport(offset: 800, content: 1_300))
        #expect(pinsAfterJump)
        #expect(!follow.showsJumpToLatest)
    }

    @Test("Scrolling back to the bottom by hand hides the pill and follows again")
    func scrollingBackToBottomResumesFollowing() {
        var follow = TranscriptFollow()
        _ = follow.viewportChanged(from: Self.viewport(offset: 600, content: 1_000), to: Self.viewport(offset: 200, content: 1_000))
        follow.contentArrived()

        _ = follow.viewportChanged(from: Self.viewport(offset: 200, content: 1_200), to: Self.viewport(offset: 800, content: 1_200))

        #expect(follow.isFollowing)
        #expect(!follow.showsJumpToLatest)
    }

    @Test("Scrolling down short of the bottom does not resume following")
    func scrollingDownShortOfBottomStaysPaused() {
        var follow = TranscriptFollow()
        _ = follow.viewportChanged(from: Self.viewport(offset: 600, content: 1_000), to: Self.viewport(offset: 200, content: 1_000))
        follow.contentArrived()

        let pins = follow.viewportChanged(from: Self.viewport(offset: 200, content: 1_200), to: Self.viewport(offset: 400, content: 1_200))

        #expect(!pins)
        #expect(!follow.isFollowing)
        #expect(follow.showsJumpToLatest)
    }

    @Test("Toggling a disclosure stops following, so expanding the last Turn is not snapped to the bottom")
    func disclosureToggleStopsFollowing() {
        var follow = TranscriptFollow()
        let atBottom = Self.viewport(offset: 600, content: 1_000)

        follow.disclosureToggled()
        let pins = follow.viewportChanged(from: atBottom, to: Self.viewport(offset: 600, content: 1_500))

        #expect(!pins)
        #expect(!follow.isFollowing)
        #expect(!follow.showsJumpToLatest)
    }

    @Test("After a disclosure toggle, new content raises the pill")
    func disclosureToggleThenContentShowsPill() {
        var follow = TranscriptFollow()
        let expanded = Self.viewport(offset: 600, content: 1_500)
        follow.disclosureToggled()
        _ = follow.viewportChanged(from: Self.viewport(offset: 600, content: 1_000), to: expanded)

        follow.contentArrived()
        let pins = follow.viewportChanged(from: expanded, to: Self.viewport(offset: 600, content: 1_600))

        #expect(!pins)
        #expect(follow.showsJumpToLatest)
    }

    @Test("After a disclosure toggle, jumping to the latest follows again")
    func disclosureToggleThenJumpResumesFollowing() {
        var follow = TranscriptFollow()
        follow.disclosureToggled()
        follow.contentArrived()

        follow.jumpToLatest()

        #expect(follow.isFollowing)
        #expect(!follow.showsJumpToLatest)
    }

    @Test("After a disclosure toggle, a viewport back within the threshold of the bottom follows again")
    func disclosureToggleThenReturnToBottomResumesFollowing() {
        var follow = TranscriptFollow()
        follow.disclosureToggled()
        follow.contentArrived()

        // Collapsing shrinks the content under the viewport, which settles at the new bottom.
        _ = follow.viewportChanged(from: Self.viewport(offset: 600, content: 1_500), to: Self.viewport(offset: 590, content: 1_000))

        #expect(follow.isFollowing)
        #expect(!follow.showsJumpToLatest)
    }
}
