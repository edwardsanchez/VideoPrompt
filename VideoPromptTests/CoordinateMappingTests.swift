import CoreGraphics
import Foundation
import Testing
import SwiftUI
@testable import VideoPrompt

struct CoordinateMappingTests {
    private let videoSize = CGSize(width: 160, height: 90)

    private func mapper(_ width: Double, _ height: Double) -> VideoCoordinateMapper {
        VideoCoordinateMapper(surfaceSize: CGSize(width: width, height: height), videoSize: videoSize)
    }

    private func close(_ a: NormalizedPoint?, _ b: NormalizedPoint, tolerance: Double = 1e-9) -> Bool {
        guard let a else { return false }
        return abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    @Test func wideSurfacePillarboxesAndRejectsSideBars() {
        let mapper = mapper(400, 100)
        let rect = mapper.videoRect
        #expect(abs(rect.height - 100) < 1e-9)
        #expect(abs(rect.width - 1600.0 / 9.0) < 1e-9)
        #expect(abs(rect.midX - 200) < 1e-9)

        #expect(mapper.normalizedPoint(for: CGPoint(x: 50, y: 50)) == nil)
        #expect(mapper.normalizedPoint(for: CGPoint(x: 350, y: 50)) == nil)
        #expect(close(mapper.normalizedPoint(for: CGPoint(x: 200, y: 50)), NormalizedPoint(x: 0.5, y: 0.5)))
    }

    @Test func tallSurfaceLetterboxesAndRejectsTopAndBottomBars() {
        let mapper = mapper(160, 400)
        #expect(mapper.videoRect == CGRect(x: 0, y: 155, width: 160, height: 90))

        #expect(mapper.normalizedPoint(for: CGPoint(x: 80, y: 50)) == nil)
        #expect(mapper.normalizedPoint(for: CGPoint(x: 80, y: 300)) == nil)
        #expect(close(mapper.normalizedPoint(for: CGPoint(x: 0, y: 155)), NormalizedPoint(x: 0, y: 0)))
        #expect(close(mapper.normalizedPoint(for: CGPoint(x: 160, y: 245)), NormalizedPoint(x: 1, y: 1)))
    }

    @Test func sameImageLocationKeepsNormalizedCoordinatesAcrossResizes() {
        // The image point a quarter across and three-quarters down, located by hand in each surface.
        let exactFit = mapper(320, 180)            // video rect 320×180 at origin
        let letterboxed = mapper(640, 480)         // video rect 640×360 at y = 60
        let pillarboxed = mapper(1000, 180)        // video rect 320×180 at x = 340
        let expected = NormalizedPoint(x: 0.25, y: 0.75)

        #expect(close(exactFit.normalizedPoint(for: CGPoint(x: 80, y: 135)), expected))
        #expect(close(letterboxed.normalizedPoint(for: CGPoint(x: 160, y: 330)), expected))
        #expect(close(pillarboxed.normalizedPoint(for: CGPoint(x: 420, y: 135)), expected))
    }

    @Test func clampedMappingPinsToImageEdges() {
        let mapper = mapper(400, 100)
        let left = mapper.clampedNormalizedPoint(for: CGPoint(x: 0, y: 50))
        #expect(close(left, NormalizedPoint(x: 0, y: 0.5)))
        #expect(close(mapper.clampedNormalizedPoint(for: CGPoint(x: 1000, y: -20)), NormalizedPoint(x: 1, y: 0)))
        #expect(close(mapper.clampedNormalizedPoint(for: CGPoint(x: 200, y: 50)), NormalizedPoint(x: 0.5, y: 0.5)))
    }

    @Test(arguments: [CGSize(width: 400, height: 100), CGSize(width: 160, height: 400), CGSize(width: 333, height: 187)])
    func surfaceAndNormalizedPointsRoundTrip(surface: CGSize) {
        let mapper = VideoCoordinateMapper(surfaceSize: surface, videoSize: videoSize)
        for point in [NormalizedPoint(x: 0, y: 0), NormalizedPoint(x: 1, y: 1), NormalizedPoint(x: 0.3, y: 0.85)] {
            let surfacePoint = mapper.surfacePoint(for: point)
            #expect(close(mapper.normalizedPoint(for: surfacePoint), point, tolerance: 1e-9), "\(point) -> \(surfacePoint) -> \(String(describing: mapper.normalizedPoint(for: surfacePoint)))")
        }
    }

    @Test func surfaceRectScalesWithVideoRect() {
        let mapper = mapper(640, 480)
        let rect = mapper.surfaceRect(for: NormalizedRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25))
        #expect(rect == CGRect(x: 160, y: 240, width: 320, height: 90))
    }

    @Test func emptySurfaceOrVideoMapsNothing() {
        let empty = VideoCoordinateMapper(surfaceSize: .zero, videoSize: videoSize)
        #expect(empty.videoRect == .zero)
        #expect(empty.normalizedPoint(for: .zero) == nil)
        #expect(empty.clampedNormalizedPoint(for: CGPoint(x: 5, y: 5)) == NormalizedPoint(x: 0, y: 0))

        let noVideo = VideoCoordinateMapper(surfaceSize: CGSize(width: 100, height: 100), videoSize: .zero)
        #expect(noVideo.normalizedPoint(for: CGPoint(x: 50, y: 50)) == nil)
    }

    @Test func rectangleFromCornersNormalizesOrder() {
        let rect = NormalizedRect(corner: NormalizedPoint(x: 0.8, y: 0.2), corner: NormalizedPoint(x: 0.3, y: 0.6))
        #expect(abs(rect.x - 0.3) < 1e-12 && abs(rect.y - 0.2) < 1e-12)
        #expect(abs(rect.width - 0.5) < 1e-12 && abs(rect.height - 0.4) < 1e-12)
    }

    @Test func pinchAndKeyStepsPreserveTheSourcePointUnderTheCursor() {
        var view = mapper(640, 480)
        let cursor = CGPoint(x: 160, y: 330)
        let source = NormalizedPoint(x: 0.25, y: 0.75)
        for factor in [1.25, 1.72, 0.8, 0.5, 0.65, 1.25] {
            view.zoom = view.zoom.magnified(by: factor, at: cursor, in: view.fitRect)
            #expect(close(view.normalizedPoint(for: cursor), source))
        }
        let next = CGPoint(x: 275, y: 240)
        view.zoom = ImageZoom().magnified(by: 2, at: cursor, in: view.fitRect)
        let underNext = view.clampedNormalizedPoint(for: next)
        view.zoom = view.zoom.magnified(by: 1.25, at: next, in: view.fitRect)
        #expect(close(view.normalizedPoint(for: next), underNext))
    }

    @Test func animatedZoomAndResetKeepTheAnchorAndMarksAligned() {
        var view = mapper(640, 480)
        let cursor = CGPoint(x: 160, y: 330)
        let target = view.zoom.magnified(by: 1.25, at: cursor, in: view.fitRect)
        let start = view.zoom.animatableData
        let end = target.animatableData
        for fraction in [0.0, 0.25, 0.5, 0.75, 1.0, 0.5, 0.0] {
            view.zoom.animatableData = start + (end - start).scaled(by: fraction)
            #expect(abs(view.videoRect.width - CGFloat(640 + 160 * fraction)) < 1e-9)
            #expect(close(view.normalizedPoint(for: cursor), NormalizedPoint(x: 0.25, y: 0.75)))
            #expect(view.surfacePoint(for: NormalizedPoint(x: 0.5, y: 0.5))
                    == CGPoint(x: 320 + 40 * fraction, y: 240 - 22.5 * fraction))
        }
        #expect(view.videoRect == view.fitRect)
    }

    @Test func changingAnchorsWhileCrossingFitDoesNotMoveTheNewTarget() {
        var view = mapper(640, 480)
        view.zoom = view.zoom.magnified(by: 1.25, at: CGPoint(x: 160, y: 330), in: view.fitRect)
        let next = CGPoint(x: 450, y: 220)
        let source = view.clampedNormalizedPoint(for: next)
        for factor in [0.8, 0.8, 1.25, 1.25] {
            view.zoom = view.zoom.magnified(by: factor, at: next, in: view.fitRect)
            #expect(close(view.normalizedPoint(for: next), source))
        }
    }

    @Test func zoomUsesTheCenterOutsideTheImageAndPreservesItOnResize() {
        var view = mapper(640, 480)
        let center = CGPoint(x: 320, y: 240)
        for cursor in [nil, CGPoint(x: 150, y: 20), CGPoint(x: -10, y: 60)] {
            view.zoom = ImageZoom().magnified(by: 2, at: cursor, in: view.fitRect)
            #expect(view.videoRect == CGRect(x: -320, y: -120, width: 1280, height: 720))
        }
        view.zoom = ImageZoom().magnified(by: 2, at: CGPoint(x: 160, y: 330), in: view.fitRect)
        let focus = view.clampedNormalizedPoint(for: center)
        view.zoom = view.zoom.magnified(by: 1.25, at: nil, in: view.fitRect)
        #expect(close(view.normalizedPoint(for: center), focus))
        view.surfaceSize = CGSize(width: 1200, height: 180)
        #expect(close(view.normalizedPoint(for: CGPoint(x: 600, y: 90)), focus))
    }

    @Test func zoomedMarksUseOriginalCoordinatesAndFitRestoresTheWholeImage() {
        var view = mapper(640, 480)
        view.zoom = view.zoom.magnified(by: 2, at: CGPoint(x: 160, y: 330), in: view.fitRect)
        #expect(view.videoRect == CGRect(x: -160, y: -210, width: 1280, height: 720))
        #expect(view.surfaceRect(for: NormalizedRect(x: 0.25, y: 0.5, width: 0.25, height: 0.25))
                == CGRect(x: 160, y: 150, width: 320, height: 180))
        #expect(close(view.normalizedPoint(for: CGPoint(x: 480, y: 150)), NormalizedPoint(x: 0.5, y: 0.5)))
        view.zoom = view.zoom.magnified(by: 0.5, at: CGPoint(x: 160, y: 330), in: view.fitRect)
        #expect(view.videoRect == view.fitRect)
        view.zoom = view.zoom.magnified(by: 0.01, at: nil, in: view.fitRect)
        #expect(view.zoom.scale == 0.125)
        #expect(view.normalizedPoint(for: CGPoint(x: 90, y: 90)) == nil)
        view.zoom = view.zoom.magnified(by: 1000, at: nil, in: view.fitRect)
        #expect(view.zoom.scale == 16)
    }

    @Test func panningReachesEveryEdgeAndStopsThere() {
        var view = mapper(640, 480)
        func pan(_ x: CGFloat, _ y: CGFloat) {
            view.zoom = view.zoom.panned(by: CGSize(width: x, height: y), in: view.fitRect, surface: view.surfaceSize)
        }
        // The letterboxed image already fits, so it stays put.
        pan(50, 50)
        #expect(view.videoRect == view.fitRect)

        view.zoom = view.zoom.magnified(by: 2, at: nil, in: view.fitRect)
        pan(30, -40)
        #expect(view.videoRect == CGRect(x: -290, y: -160, width: 1280, height: 720))
        pan(5000, 5000)
        #expect(abs(view.videoRect.minX) < 1e-9 && abs(view.videoRect.minY) < 1e-9)
        pan(-5000, -5000)
        #expect(abs(view.videoRect.maxX - 640) < 1e-9 && abs(view.videoRect.maxY - 480) < 1e-9)
        #expect(close(view.normalizedPoint(for: CGPoint(x: 640, y: 480)), NormalizedPoint(x: 1, y: 1)))
    }

    @Test func panningAnImageLeftPastItsEdgeOnlyBringsItBack() {
        var view = mapper(640, 480)
        view.zoom = view.zoom.magnified(by: 0.5, at: CGPoint(x: 0, y: 240), in: view.fitRect)
        let start = view.videoRect
        let fit = view.fitRect
        #expect(view.zoom.panned(by: CGSize(width: -20, height: 0), in: fit, surface: view.surfaceSize).rect(in: fit) == start)
        #expect(view.zoom.panned(by: CGSize(width: 20, height: 0), in: fit, surface: view.surfaceSize).rect(in: fit).minX == 20)
        #expect(view.zoom.panned(by: CGSize(width: 900, height: 0), in: fit, surface: view.surfaceSize).rect(in: fit).midX == 320)
    }
}
