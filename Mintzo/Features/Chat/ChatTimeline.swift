import MintzoCore
import SwiftUI
import UIKit

/// One row of the conversation as the list sees it.
struct ChatTimelineRow: Equatable, Identifiable {
    let id: String
    /// `nil` for the button that loads earlier messages.
    let entry: TimelineEntry?
    let isOutgoing: Bool
    /// Whatever else changes how the row looks and is not part of the entry (the button shows a spinner while it loads).
    var isBusy = false
}

/// Lets the screen that owns the list move it, without the list redrawing the screen.
@MainActor
final class ChatTimelineHandle {
    fileprivate weak var controller: ChatTimelineController?

    func scrollToEnd(animated: Bool) {
        controller?.scrollToEnd(animated: animated)
    }

    /// Brings a row to the middle of the screen; if it is not in the list yet, when it arrives.
    func scroll(toRow id: String, animated: Bool) {
        controller?.scroll(toRow: id, animated: animated)
    }
}

/// The conversation as a list that knows the height of every row before it is shown, so that nothing moves when rows
/// come into view: the rows are measured one by one when they arrive (and again if their width changes), the position
/// of each is the sum of the ones above, and whatever the reader was looking at is put back where it was after every
/// change.
struct ChatTimeline: UIViewControllerRepresentable {
    let rows: [ChatTimelineRow]
    /// Changes when something outside the rows changes how they look (the palette of reactions, whether a message can
    /// be answered); the rows on screen are built again.
    let signature: Int
    /// Changes when the size, weight or direction of the text changes: every row has to be measured again too.
    let layoutSignature: Int
    /// What covers the top and the bottom of the list: the navigation bar, and the composer with the keyboard.
    let topInset: CGFloat
    let bottomInset: CGFloat
    /// The row the chat opens on, when it is not the last one.
    let landingId: String?
    let handle: ChatTimelineHandle
    let onPlaced: () -> Void
    let onTap: () -> Void
    let content: (ChatTimelineRow) -> AnyView

    func makeUIViewController(context: Context) -> ChatTimelineController {
        let controller = ChatTimelineController()
        handle.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: ChatTimelineController, context: Context) {
        handle.controller = controller
        controller.content = content
        controller.onPlaced = onPlaced
        controller.onTap = onTap
        controller.update(
            rows: rows, signature: signature, layoutSignature: layoutSignature, topInset: topInset,
            bottomInset: bottomInset, landingId: landingId)
    }
}

final class ChatTimelineController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate,
    UIGestureRecognizerDelegate
{
    static let spacing: CGFloat = 2
    static let horizontalPadding: CGFloat = 10
    static let verticalPadding: CGFloat = 8

    var content: (ChatTimelineRow) -> AnyView = { _ in AnyView(EmptyView()) }
    var onPlaced: () -> Void = {}
    var onTap: () -> Void = {}

    private struct Measured {
        let row: ChatTimelineRow
        let width: CGFloat
        var height: CGFloat
    }

    private let layout = ChatListLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private lazy var registration = UICollectionView.CellRegistration<ChatTimelineCell, ChatTimelineRow> {
        [weak self] cell, _, row in
        self?.configure(cell, row: row)
    }
    private let sizer = RowSizer()

    private var rows: [ChatTimelineRow] = []
    private var ids: [String] = []
    private var indexById: [String: Int] = [:]
    private var heights: [CGFloat] = []
    private var geometry = ListGeometry(heights: [], spacing: ChatTimelineController.spacing)
    private var measured: [String: Measured] = [:]
    private var signature = 0
    private var layoutSignature = 0
    private var topInset: CGFloat = 0
    private var bottomInset: CGFloat = 0
    private var landingId: String?
    private var appliedViewport = CGSize.zero
    private var hasPlaced = false
    /// Whether the reader is at the end of the conversation; only a scroll of theirs (or a request to go there) moves it.
    private var pinnedToEnd = true
    private var pendingScrollId: (id: String, animated: Bool)?
    private var reportedHeights: [String: CGFloat] = [:]
    private var isFlushScheduled = false
    private var logged = 0

    // MARK: Setup

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.automaticallyAdjustsScrollIndicatorInsets = false
        collectionView.alwaysBounceVertical = true
        collectionView.allowsSelection = false
        collectionView.keyboardDismissMode = .interactive
        // A tap on the status bar is not meant to throw the conversation to its oldest message.
        collectionView.scrollsToTop = false
        collectionView.showsHorizontalScrollIndicator = false
        view.addSubview(collectionView)

        // Tapping the conversation takes the keyboard away, without taking the touch from links and buttons.
        let tap = UITapGestureRecognizer(target: self, action: #selector(didTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        collectionView.addGestureRecognizer(tap)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // The navigation bar takes its edge effect from the scroll view of the screen it belongs to.
        var ancestor = parent
        while let controller = ancestor, !(controller is UINavigationController), !(controller is UITabBarController) {
            controller.setContentScrollView(collectionView, for: .top)
            ancestor = controller.parent
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0, size != appliedViewport else { return }
        let widthChanged = size.width != appliedViewport.width
        let anchor = captureAnchor()
        appliedViewport = size
        if widthChanged { remeasure() }
        relayout(anchor: anchor, reload: false)
    }

    @objc private func didTap() { onTap() }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }

    // MARK: Updates

    func update(
        rows newRows: [ChatTimelineRow], signature: Int, layoutSignature: Int, topInset: CGFloat, bottomInset: CGFloat,
        landingId: String?
    ) {
        if !hasPlaced { self.landingId = landingId }
        let rowsChanged = newRows != rows
        let insetsChanged = topInset != self.topInset || bottomInset != self.bottomInset
        let signatureChanged = signature != self.signature
        let layoutChanged = layoutSignature != self.layoutSignature
        guard rowsChanged || insetsChanged || signatureChanged || layoutChanged else { return }

        _ = view
        let anchor = captureAnchor()
        let previousIds = ids
        let previousLast = ids.last
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.signature = signature
        self.layoutSignature = layoutSignature
        if rowsChanged {
            rows = newRows
            ids = newRows.map(\.id)
            indexById = [:]
            for (index, id) in ids.enumerated() { indexById[id] = index }
        }
        if layoutChanged { measured = [:] }
        if rowsChanged || layoutChanged { remeasure() }
        let reload = rowsChanged && ids != previousIds
        let lastChanged = rowsChanged && ids.last != previousLast && previousLast != nil
        if lastChanged, hasPlaced, pinnedToEnd || rows.last?.isOutgoing == true {
            pinnedToEnd = true
        }
        relayout(anchor: anchor, reload: reload, animateEnd: lastChanged && view.window != nil)
        if !reload, rowsChanged || signatureChanged || layoutChanged { reconfigureVisibleCells() }
        if let pending = pendingScrollId, indexById[pending.id] != nil {
            pendingScrollId = nil
            scroll(toRow: pending.id, animated: pending.animated)
        }
    }

    func scrollToEnd(animated: Bool) {
        guard hasPlaced else { return }
        pinnedToEnd = true
        setOffset(endOffset, animated: animated)
    }

    func scroll(toRow id: String, animated: Bool) {
        guard hasPlaced, let index = indexById[id] else {
            pendingScrollId = (id, animated)
            return
        }
        let target = ListPlacement.centeringOffset(
            of: index, geometry: geometry, viewportHeight: collectionView.bounds.height,
            insetTop: topInset, insetBottom: bottomInset)
        pinnedToEnd = endOffset - target <= ScrollEnd.tolerance
        setOffset(target, animated: animated)
    }

    // MARK: Measuring

    /// The height of every row: the ones measured before at this width are kept, the rest are measured now.
    private func remeasure() {
        let width = view.bounds.width - 2 * Self.horizontalPadding
        guard width > 0 else { return }
        sizer.width = width
        var newHeights: [CGFloat] = []
        newHeights.reserveCapacity(rows.count)
        for row in rows {
            if let known = measured[row.id], known.width == width, known.row == row {
                newHeights.append(known.height)
                continue
            }
            let height = pixelCeil(sizer.height(of: content(row)))
            measured[row.id] = Measured(row: row, width: width, height: height)
            newHeights.append(height)
        }
        heights = newHeights
        if measured.count > 3 * rows.count + 30 { measured = measured.filter { indexById[$0.key] != nil } }
    }

    private func pixelCeil(_ value: CGFloat) -> CGFloat {
        let scale = max(view.window?.screen.scale ?? traitCollection.displayScale, 1)
        return (value * scale).rounded(.up) / scale
    }

    /// A row on screen found itself taller or shorter than it was measured. The corrections of one turn of the run loop
    /// are applied together, and the reader stays on the line they were reading.
    fileprivate func heightReported(id: String, height: CGFloat) {
        guard let index = indexById[id], index < heights.count else { return }
        let height = pixelCeil(height)
        guard height > 0 else { return }
        if abs(heights[index] - height) < 0.5 {
            reportedHeights[id] = nil
            return
        }
        reportedHeights[id] = height
        guard !isFlushScheduled else { return }
        isFlushScheduled = true
        Task { @MainActor [weak self] in self?.flushReportedHeights() }
    }

    private func flushReportedHeights() {
        isFlushScheduled = false
        guard !reportedHeights.isEmpty else { return }
        let anchor = captureAnchor()
        var moved: CGFloat = 0
        for (id, height) in reportedHeights {
            guard let index = indexById[id], index < heights.count else { continue }
            moved += height - heights[index]
            heights[index] = height
            measured[id]?.height = height
        }
        let count = reportedHeights.count
        reportedHeights = [:]
        relayout(anchor: anchor, reload: false)
        trace("corrected rows=\(count) delta=\(Int(moved))")
    }

    // MARK: Layout and position

    private var endOffset: CGFloat {
        ListPlacement.endOffset(
            contentHeight: geometry.contentHeight, viewportHeight: collectionView.bounds.height,
            insetTop: topInset, insetBottom: bottomInset)
    }

    private func captureAnchor() -> ListAnchor? {
        guard hasPlaced, !pinnedToEnd else { return nil }
        let visibleTop = collectionView.contentOffset.y + collectionView.contentInset.top
        // The button that loads earlier messages is not a place to hold on to: the messages it brings arrive below it.
        let firstMessage = rows.firstIndex { $0.entry != nil } ?? 0
        return ListPlacement.anchor(ids: ids, geometry: geometry, visibleTop: visibleTop, minimumIndex: firstMessage)
    }

    private func relayout(anchor: ListAnchor?, reload: Bool, animateEnd: Bool = false) {
        guard view.bounds.width > 0, view.bounds.height > 0, heights.count == rows.count else {
            if reload { collectionView.reloadData() }
            return
        }
        let visibleHeight = view.bounds.height - topInset - bottomInset
        let topPadding = ListPlacement.topPadding(
            heights: heights, spacing: Self.spacing, padding: Self.verticalPadding, visibleHeight: visibleHeight)
        geometry = ListGeometry(
            heights: heights, spacing: Self.spacing, topPadding: topPadding, bottomPadding: Self.verticalPadding)
        layout.update(geometry: geometry, horizontalInset: Self.horizontalPadding)
        let inset = UIEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: 0)
        if collectionView.contentInset != inset {
            collectionView.contentInset = inset
            collectionView.verticalScrollIndicatorInsets = inset
        }
        // The first position is taken before any row is built, so that the rows at the top of the list are not built
        // (and their downloads started) for a screen nobody sees.
        if !hasPlaced, !rows.isEmpty { collectionView.contentOffset = CGPoint(x: 0, y: initialPlacement().offset) }
        if reload { collectionView.reloadData() }
        collectionView.layoutIfNeeded()

        if !hasPlaced {
            placeInitially()
        } else if pinnedToEnd {
            setOffset(endOffset, animated: animateEnd)
        } else if let anchor, let top = ListPlacement.visibleTop(for: anchor, ids: ids, geometry: geometry) {
            setOffset(
                ListPlacement.clamp(
                    offset: top - topInset, contentHeight: geometry.contentHeight,
                    viewportHeight: collectionView.bounds.height, insetTop: topInset, insetBottom: bottomInset),
                animated: false)
        }
    }

    /// Where the chat opens: on the row it was asked to land on, or at its end.
    private func initialPlacement() -> (offset: CGFloat, landed: Bool) {
        let landed = landingId.flatMap { indexById[$0] }
        guard let landed else { return (endOffset, false) }
        let offset = ListPlacement.clamp(
            offset: geometry.top(of: landed) - topInset, contentHeight: geometry.contentHeight,
            viewportHeight: collectionView.bounds.height, insetTop: topInset, insetBottom: bottomInset)
        return (offset, true)
    }

    private func placeInitially() {
        guard !rows.isEmpty else { return }
        let placement = initialPlacement()
        pinnedToEnd = endOffset - placement.offset <= ScrollEnd.tolerance
        collectionView.contentOffset = CGPoint(x: 0, y: placement.offset)
        hasPlaced = true
        landingId = nil
        trace("placed landing=\(placement.landed)")
        Task { @MainActor [weak self] in self?.onPlaced() }
    }

    private func setOffset(_ y: CGFloat, animated: Bool) {
        guard abs(collectionView.contentOffset.y - y) >= 0.5 else { return }
        collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
    }

    private func trace(_ event: @autoclosure () -> String) {
        guard ExtensionLog.isDetailed, logged < 40 else { return }
        logged += 1
        ExtensionLog.detail(
            "chat: timeline \(event()) rows=\(rows.count) content=\(Int(geometry.contentHeight)) "
                + "offset=\(Int(collectionView.contentOffset.y)) viewport=\(Int(view.bounds.height)) "
                + "inset=\(Int(topInset))/\(Int(bottomInset)) pinned=\(pinnedToEnd)")
    }

    // MARK: Cells

    private func configure(_ cell: ChatTimelineCell, row: ChatTimelineRow) {
        let id = row.id
        let body = content(row)
        cell.contentConfiguration = UIHostingConfiguration {
            body
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { [weak self] height in
                    self?.heightReported(id: id, height: height)
                }
        }
        .margins(.all, 0)
    }

    private func reconfigureVisibleCells() {
        for indexPath in collectionView.indexPathsForVisibleItems where indexPath.item < rows.count {
            guard let cell = collectionView.cellForItem(at: indexPath) as? ChatTimelineCell else { continue }
            configure(cell, row: rows[indexPath.item])
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        rows.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: rows[indexPath.item])
    }

    // MARK: Scrolling

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pendingScrollId = nil
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        pinnedToEnd = endOffset - scrollView.contentOffset.y <= ScrollEnd.tolerance
    }
}

/// Places the rows from the heights it is given, so that UIKit never has to guess them.
final class ChatListLayout: UICollectionViewLayout {
    private var geometry = ListGeometry(heights: [], spacing: 0)
    private var horizontalInset: CGFloat = 0

    func update(geometry: ListGeometry, horizontalInset: CGFloat) {
        self.geometry = geometry
        self.horizontalInset = horizontalInset
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: geometry.contentHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        geometry.indices(intersecting: rect.minY, rect.maxY).map { attributes(at: $0) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        indexPath.item < geometry.count ? attributes(at: indexPath.item) : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width
    }

    private func attributes(at index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        attributes.frame = CGRect(
            x: horizontalInset, y: geometry.top(of: index),
            width: max(0, (collectionView?.bounds.width ?? 0) - 2 * horizontalInset), height: geometry.heights[index])
        return attributes
    }
}

/// A cell that keeps the height the list gave it instead of asking its content.
final class ChatTimelineCell: UICollectionViewCell {
    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        layoutAttributes
    }
}

/// Measures a row the way a cell will show it, without putting it on screen: a hosting controller that is not in any
/// window, so that nothing the row starts when it appears (downloads, previews) runs for rows nobody sees.
@MainActor
private final class RowSizer {
    var width: CGFloat = 0
    private let host = UIHostingController(rootView: AnyView(EmptyView()))

    init() {
        host.view.backgroundColor = .clear
    }

    func height(of row: AnyView) -> CGFloat {
        host.rootView = AnyView(row.frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true))
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
}
