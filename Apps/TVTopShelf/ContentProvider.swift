import Foundation
import MediaCore
import TVServices

/// The Top Shelf: what the Home Screen shows above Mezzanine's icon when it is in the top row.
/// Continue Watching (with next episodes), as the app last wrote them (`TopShelfSnapshot` in the app
/// group). Selecting a tile opens its page; Play plays it. With nothing written (signed out, a
/// fresh install) the system shows the app's static Top Shelf image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        guard let folder = TopShelfSnapshot.folder(), let snapshot = TopShelfSnapshot.read(from: folder) else {
            return completionHandler(nil)
        }
        let sections = snapshot.sections.compactMap { section -> TVTopShelfItemCollection<TVTopShelfSectionedItem>? in
            let items = section.items.map { entry -> TVTopShelfSectionedItem in
                let item = TVTopShelfSectionedItem(identifier: "\(entry.id.serverID)/\(entry.id.key)")
                item.title = entry.title
                item.imageShape = .hdtv
                if let image = entry.image {
                    item.setImageURL(folder.appendingPathComponent(image), for: [.screenScale1x, .screenScale2x])
                }
                if let progress = entry.progress { item.playbackProgress = progress }
                item.displayAction = TVTopShelfAction(url: AppLink.show(entry.id).url)
                item.playAction = TVTopShelfAction(url: AppLink.play(entry.id).url)
                return item
            }
            guard !items.isEmpty else { return nil }
            let collection = TVTopShelfItemCollection(items: items)
            collection.title = section.title
            return collection
        }
        completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
    }
}
