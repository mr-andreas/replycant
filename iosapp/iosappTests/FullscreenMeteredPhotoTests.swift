import Testing
@testable import iosapp

// A metered fullscreen open used to download the original. These tests
// pin the choice of the largest stored thumbnail, including a tall
// preview whose width is smaller than the grid square.
struct FullscreenMeteredPhotoTests {
    private func entry(
        name: String,
        width: Int,
        height: Int
    ) -> ThumbnailSetManifest.Spec.Entry {
        .init(
            name: name,
            sha256: name,
            width: width,
            height: height,
            filesize: 1
        )
    }

    private func thumbnailSet(
        _ entries: [ThumbnailSetManifest.Spec.Entry]
    ) -> ThumbnailSetManifest {
        ThumbnailSetManifest(
            originalRef: "device-a/media.replycant.com/v1alpha1/Original/photo",
            thumbnails: entries,
            name: "photo-thumbs",
            deviceSpace: "device-a"
        )
    }

    private func previewAndGrid() -> ThumbnailSetManifest {
        thumbnailSet([
            entry(name: "grid", width: 225, height: 225),
            entry(name: "preview", width: 100, height: 1024),
        ])
    }

    // A tall 1024 thumbnail is narrower than the 225 square. Width order
    // would pick the grid crop and leave fullscreen blurry.
    @Test func tallPreviewBeatsTheWiderGridSquare() {
        let chosen = largestThumbnailEntry(in: previewAndGrid())
        #expect(chosen?.name == "preview")
    }

    // Cellular and Low Data Mode are the paths that bill for the original.
    @Test func meteredLoadUsesTheLargestThumbnail() {
        let source = fullscreenPhotoBytes(
            isMetered: true,
            thumbnailSet: previewAndGrid()
        )
        #expect(source == .largestThumbnail(
            entry(name: "preview", width: 100, height: 1024)
        ))
    }

    // Wi-Fi still has the original. The thumbnail is only the substitute.
    @Test func unmeteredLoadUsesTheOriginal() {
        let source = fullscreenPhotoBytes(
            isMetered: false,
            thumbnailSet: previewAndGrid()
        )
        #expect(source == .remoteOriginal)
    }

    // An item with no thumbnail still has to appear, so the original
    // remains the fallback rather than an empty fullscreen page.
    @Test func meteredLoadWithoutAThumbnailUsesTheOriginal() {
        #expect(fullscreenPhotoBytes(
            isMetered: true,
            thumbnailSet: nil
        ) == .remoteOriginal)
        #expect(fullscreenPhotoBytes(
            isMetered: true,
            thumbnailSet: thumbnailSet([])
        ) == .remoteOriginal)
    }

    // The grid already stores the 225 JPEG as t/{id}. Reusing that key
    // would show the grid crop blown up to fill the screen.
    @Test func previewCacheKeyIsSeparateFromTheGridThumbnail() {
        let itemId = "photo-1"
        let preview = ImageDiskCacheManager.key(kind: .preview, itemId: itemId)
        let grid = ImageDiskCacheManager.key(kind: .thumbnail, itemId: itemId)
        #expect(preview == "p/\(itemId)")
        #expect(preview != grid)
    }
}
