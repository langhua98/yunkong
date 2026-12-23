import AVFoundation
import UIKit

/// 从一段录像里取一帧（可以是边下边放的地址，只下要用的那一点）
struct VideoFrames {
    let url: URL
    init(_ url: URL) { self.url = url }

    func image(at seconds: Double) async -> UIImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 1600, height: 1600)
        g.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        guard let r = try? await g.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: r.image)
    }
}
