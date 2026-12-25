import CoreGraphics
import FormatChefCore
import Testing
@testable import FormatChef

struct CropFrameTests {
    private func handle(_ x: CGFloat, _ y: CGFloat) -> CropFrame.Handle { CropFrame.Handle(x: x, y: y) }

    @Test func theWholePictureIsNoCrop() {
        var frame = CropFrame(picture: PixelSize(1920, 1080))
        #expect(frame.area == nil)
        frame.drag(handle(1, 0), to: CGPoint(x: 960, y: 5))
        #expect(frame.area == CropArea(x: 0, y: 0, width: 0.5, height: 1))
        #expect(CropFrame(picture: PixelSize(1920, 1080), area: frame.area).rect == frame.rect)
        frame.drag(handle(1, 0), to: CGPoint(x: 5000, y: 5))
        #expect(frame.area == nil)
    }

    @Test func handlesStayInsideAndDoNotCross() {
        var frame = CropFrame(picture: PixelSize(1000, 500))
        frame.drag(handle(-1, -1), to: CGPoint(x: 5000, y: 5000))
        #expect(frame.rect == CGRect(x: 936, y: 436, width: 64, height: 64))
        frame.drag(handle(-1, -1), to: CGPoint(x: -50, y: -50))
        #expect(frame.area == nil)
        frame.drag(handle(0, 1), to: CGPoint(x: 0, y: 200))
        frame.move(to: CGPoint(x: 40, y: 900))
        #expect(frame.rect == CGRect(x: 0, y: 300, width: 1000, height: 200))
    }

    @Test func aShapeHoldsWhicheverHandleIsPulled() {
        for size in [PixelSize(1920, 1080), PixelSize(1080, 1920), PixelSize(500, 501)] {
            for ratio in [1, 16.0 / 9, 9.0 / 16, 4.0 / 5] as [CGFloat] {
                var frame = CropFrame(picture: size)
                frame.setRatio(ratio)
                let picture = CGRect(x: -0.01, y: -0.01, width: Double(size.width) + 0.02, height: Double(size.height) + 0.02)
                // As large as it can be.
                #expect(abs(frame.rect.width - picture.width) < 0.1 || abs(frame.rect.height - picture.height) < 0.1)
                for handle in CropFrame.Handle.all {
                    for point in [CGPoint(x: 100, y: 90), CGPoint(x: 400, y: 300), CGPoint(x: -20, y: 9000), CGPoint(x: 333, y: -5)] {
                        frame.drag(handle, to: point)
                        #expect(abs(frame.rect.width / frame.rect.height - ratio) < 0.001 && picture.contains(frame.rect), "\(size) \(ratio) \(handle) \(point) \(frame.rect)")
                    }
                }
            }
        }
    }

    @Test func typedNumbersKeepTheCornerAndTheShape() {
        var frame = CropFrame(picture: PixelSize(1920, 1080))
        frame.setWidth(800)
        frame.setHeight(600)
        frame.move(to: CGPoint(x: 100, y: 50))
        #expect(frame.pixels == CGRect(x: 100, y: 50, width: 800, height: 600))
        frame.setRatio(1)
        frame.setWidth(500)
        #expect(frame.pixels.size == CGSize(width: 500, height: 500))
        frame.setHeight(99_999)
        #expect(frame.rect.width == frame.rect.height && frame.rect.maxX <= 1920 && frame.rect.maxY <= 1080)
    }

    @Test func aPictureSmallerThanTheSmallestFrameCanStillBeShown() {
        var frame = CropFrame(picture: PixelSize(20, 10))
        frame.drag(handle(1, 1), to: .zero)
        #expect(frame.area == nil)
    }

    @Test func turningGoesRoundAndBack() {
        let area = CropArea(x: 0.125, y: 0.25, width: 0.5, height: 0.25)
        #expect(area.turned(by: 90) == CropArea(x: 0.5, y: 0.125, width: 0.25, height: 0.5))
        for turn in [0, 90, 180, 270] { #expect(area.turned(by: turn).turned(by: 360 - turn) == area) }
        #expect(area.turned(by: 90).turned(by: 90) == area.turned(by: 180))
    }
}
