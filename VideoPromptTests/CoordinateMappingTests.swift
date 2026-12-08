import CoreGraphics
import Foundation
import Testing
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
}
