import Photos
import SwiftUI
import UIKit

/// A UIKit grid, because it stays smooth with tens of thousands of photos
/// and has the drag-to-select gesture people know from Photos.
struct PhotoGrid: UIViewControllerRepresentable {
    let model: PickerModel
    // Read here so SwiftUI calls updateUIViewController when they change.
    let contentVersion: Int
    let selectionVersion: Int

    func makeUIViewController(context: Context) -> PhotoGridController { PhotoGridController(model: model) }

    func updateUIViewController(_ controller: PhotoGridController, context: Context) {
        controller.show(content: contentVersion, selection: selectionVersion)
    }
}

final class PhotoGridController: UICollectionViewController {
    private let model: PickerModel
    private let images = PHCachingImageManager()
    private var contentVersion = -1
    private var selectionVersion = -1
    private var isChoosing = false
    private var thumbnail = CGSize(width: 300, height: 300)

    init(model: PickerModel) {
        self.model = model
        super.init(collectionViewLayout: UICollectionViewCompositionalLayout { _, environment in
            let columns = environment.container.effectiveContentSize.width > 600 ? 6 : 3
            let share = 1 / CGFloat(columns)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(share), heightDimension: .fractionalHeight(1)))
            let row = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalWidth(share)),
                repeatingSubitem: item, count: columns)
            row.interItemSpacing = .fixed(6)
            let section = NSCollectionLayoutSection(group: row)
            section.interGroupSpacing = 6
            return section
        })
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.register(PhotoCell.self, forCellWithReuseIdentifier: "photo")
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.isEditing = true
        collectionView.accessibilityIdentifier = "photoGrid"
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let side = collectionView.bounds.width / 3 * traitCollection.displayScale
        if side > 0 { thumbnail = CGSize(width: side, height: side) }
    }

    func show(content: Int, selection: Int) {
        loadViewIfNeeded()
        if content != contentVersion {
            contentVersion = content
            selectionVersion = selection
            collectionView.reloadData()
        } else if selection != selectionVersion {
            selectionVersion = selection
            collectionView.indexPathsForSelectedItems?.forEach { collectionView.deselectItem(at: $0, animated: false) }
            collectionView.indexPathsForVisibleItems.forEach(syncSelection)
        }
        dimOthers()
    }

    /// Once something is chosen, everything else steps back.
    private func dimOthers() {
        let choosing = !model.selected.isEmpty
        guard choosing != isChoosing else { return }
        isChoosing = choosing
        // Includes cells prepared just off screen.
        for case let cell as PhotoCell in collectionView.subviews { cell.isChoosing = choosing }
    }

    /// The model owns the selection; cells catch up as they come on screen.
    private func syncSelection(_ path: IndexPath) {
        guard path.item < model.assets.count, model.isSelected(model.assets[path.item]) else { return }
        collectionView.selectItem(at: path, animated: false, scrollPosition: [])
    }

    override func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { model.assets.count }

    override func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        let cell = view.dequeueReusableCell(withReuseIdentifier: "photo", for: path) as! PhotoCell
        let asset = model.assets[path.item]
        cell.show(asset, sent: model.wasSent(asset), images: images, size: thumbnail)
        cell.isChoosing = isChoosing
        syncSelection(path)
        return cell
    }

    override func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
        model.set(model.assets[path.item], selected: true)
        dimOthers()
    }
    override func collectionView(_ view: UICollectionView, didDeselectItemAt path: IndexPath) {
        model.set(model.assets[path.item], selected: false)
        dimOthers()
    }
    override func collectionView(_ view: UICollectionView, shouldBeginMultipleSelectionInteractionAt path: IndexPath) -> Bool { true }
}

private final class PhotoCell: UICollectionViewCell {
    private let photo = UIImageView()
    private let check = UIImageView()
    private let duration = UILabel()
    private let sentMark = UIImageView()
    private var request: PHImageRequestID?
    private var assetID = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        photo.contentMode = .scaleAspectFill
        photo.clipsToBounds = true
        photo.backgroundColor = .secondarySystemFill
        contentView.clipsToBounds = true
        contentView.layer.cornerCurve = .continuous
        duration.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        duration.textColor = .white
        let symbols = UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
        check.image = UIImage(systemName: "checkmark.circle.fill")?
            .applyingSymbolConfiguration(symbols.applying(UIImage.SymbolConfiguration(paletteColors: [.black, .white])))
        sentMark.preferredSymbolConfiguration = .init(pointSize: 14, weight: .semibold)
        sentMark.image = UIImage(systemName: "desktopcomputer")
        sentMark.tintColor = .white
        for label in [duration, sentMark] {
            label.layer.shadowOpacity = 0.7
            label.layer.shadowRadius = 2
            label.layer.shadowOffset = .zero
        }
        for view in [photo, duration, sentMark, check] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        NSLayoutConstraint.activate([
            photo.topAnchor.constraint(equalTo: contentView.topAnchor),
            photo.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            photo.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            photo.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
        ])
        NSLayoutConstraint.activate([
            check.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            check.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            duration.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 13),
            duration.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            sentMark.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 13),
            sentMark.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11)
        ])
        isAccessibilityElement = true
        updateSelection()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override var isSelected: Bool { didSet { updateSelection() } }
    var isChoosing = false { didSet { updateSelection() } }

    private func updateSelection() {
        // Chosen photos turn into rounded drops.
        contentView.layer.cornerRadius = isSelected ? 34 : 10
        photo.alpha = isChoosing && !isSelected ? 0.5 : 1
        check.isHidden = !isSelected
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }

    func show(_ asset: PHAsset, sent: Bool, images: PHImageManager, size: CGSize) {
        if let request { images.cancelImageRequest(request) }
        if assetID != asset.localIdentifier { photo.image = nil }
        assetID = asset.localIdentifier
        let isVideo = asset.mediaType == .video
        duration.text = isVideo ? Duration.seconds(asset.duration).formatted(.time(pattern: .minuteSecond)) : nil
        sentMark.isHidden = !sent
        accessibilityLabel = [isVideo ? "Video" : "Photo", asset.creationDate?.formatted(date: .abbreviated, time: .shortened), sent ? "already sent" : nil]
            .compactMap { $0 }.joined(separator: ", ")

        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let id = assetID
        request = images.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { [weak self] image, _ in
            guard let self, self.assetID == id, let image else { return }
            self.photo.image = image
        }
    }
}
