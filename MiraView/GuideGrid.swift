import SwiftUI
import UIKit

// iPad用の番組表（チャンネル×時間）。
// 番組が数千件になっても軽いように、UICollectionView で「見えている部分のマスだけ」を作って使い回す。

struct GuideGridView: UIViewControllerRepresentable {
    let schedules: [EPGSchedule]
    let states: [Int64: ReserveState]
    let rangeStart: Date
    let rangeEnd: Date
    let onSelect: (EPGProgram, EPGChannel) -> Void

    func makeUIViewController(context: Context) -> GuideGridController {
        GuideGridController()
    }

    func updateUIViewController(_ controller: GuideGridController, context: Context) {
        controller.onSelect = onSelect
        controller.update(schedules: schedules, states: states, rangeStart: rangeStart, rangeEnd: rangeEnd)
    }
}

// MARK: - Layout

final class GuideGridLayout: UICollectionViewLayout {
    static let channelHeaderKind = "channelHeader"
    static let timeKind = "time"
    static let cornerKind = "corner"
    static let nowKind = "now"

    static let baseColumnWidth: CGFloat = 170
    static let basePointsPerMinute: CGFloat = 3
    static let minScale: CGFloat = 0.5
    static let maxScale: CGFloat = 2.5

    let timeWidth: CGFloat = 44
    let headerHeight: CGFloat = 36

    /// ピンチで変わる拡大率（1.0 が標準）。列の幅と1分あたりの高さにかかる
    private(set) var scale: CGFloat = 1
    var columnWidth: CGFloat { Self.baseColumnWidth * scale }
    var pointsPerMinute: CGFloat { Self.basePointsPerMinute * scale }

    func setScale(_ newScale: CGFloat) {
        let clamped = min(max(newScale, Self.minScale), Self.maxScale)
        guard clamped != scale else { return }
        scale = clamped
        needsRecalculation = true
        invalidateLayout()
    }

    private(set) var columns: [GuideColumn] = []
    private var rangeStart = Date()
    private var rangeEnd = Date()
    private var itemFrames: [[CGRect]] = []
    private var contentSize: CGSize = .zero
    private var needsRecalculation = true

    func setData(columns: [GuideColumn], rangeStart: Date, rangeEnd: Date) {
        self.columns = columns
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        needsRecalculation = true
        invalidateLayout()
    }

    private var hourCount: Int {
        max(Int(ceil(rangeEnd.timeIntervalSince(rangeStart) / 3600)), 0)
    }

    private func y(for date: Date) -> CGFloat {
        headerHeight + CGFloat(date.timeIntervalSince(rangeStart) / 60) * pointsPerMinute
    }

    private func x(forColumn column: Int) -> CGFloat {
        timeWidth + CGFloat(column) * columnWidth
    }

    override func prepare() {
        super.prepare()
        guard needsRecalculation else { return }
        needsRecalculation = false
        let bottom = y(for: rangeEnd)
        itemFrames = columns.enumerated().map { index, column in
            column.programs.map { program in
                let top = max(y(for: program.startDate), headerHeight)
                let end = min(y(for: program.endDate), bottom)
                return CGRect(x: x(forColumn: index), y: top, width: columnWidth, height: max(end - top, 0))
            }
        }
        contentSize = CGSize(width: timeWidth + CGFloat(columns.count) * columnWidth, height: bottom)
    }

    override var collectionViewContentSize: CGSize { contentSize }

    // スクロールのたびに見出しの位置（上と左に固定）を計算し直す。番組の枠はキャッシュ済み
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let collectionView else { return nil }
        let offset = collectionView.contentOffset
        var result: [UICollectionViewLayoutAttributes] = []

        // 表示範囲に入る列だけを見る
        let firstColumn = max(Int(floor((rect.minX - timeWidth) / columnWidth)), 0)
        let lastColumn = min(Int(floor((rect.maxX - timeWidth) / columnWidth)), columns.count - 1)
        if firstColumn <= lastColumn {
            for section in firstColumn...lastColumn {
                for (item, frame) in itemFrames[section].enumerated() where frame.height > 0 && frame.intersects(rect) {
                    let attrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item, section: section))
                    attrs.frame = frame
                    result.append(attrs)
                }
                if let header = headerAttributes(section: section, offset: offset) {
                    result.append(header)
                }
            }
        }

        // 時刻の列（左に固定）
        let firstHour = max(Int(floor((rect.minY - headerHeight) / (60 * pointsPerMinute))), 0)
        let lastHour = min(Int(floor((rect.maxY - headerHeight) / (60 * pointsPerMinute))), hourCount - 1)
        if firstHour <= lastHour {
            for hour in firstHour...lastHour {
                result.append(timeAttributes(hour: hour, offset: offset))
            }
        }

        result.append(cornerAttributes(offset: offset))
        if let now = nowAttributes() { result.append(now) }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section < itemFrames.count, indexPath.item < itemFrames[indexPath.section].count else { return nil }
        let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attrs.frame = itemFrames[indexPath.section][indexPath.item]
        return attrs
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String,
                                                       at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let offset = collectionView?.contentOffset ?? .zero
        switch elementKind {
        case Self.channelHeaderKind: return headerAttributes(section: indexPath.section, offset: offset)
        case Self.timeKind: return timeAttributes(hour: indexPath.item, offset: offset)
        case Self.cornerKind: return cornerAttributes(offset: offset)
        case Self.nowKind: return nowAttributes()
        default: return nil
        }
    }

    private func headerAttributes(section: Int, offset: CGPoint) -> UICollectionViewLayoutAttributes? {
        guard section < columns.count else { return nil }
        let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.channelHeaderKind,
                                                     with: IndexPath(item: 0, section: section))
        attrs.frame = CGRect(x: x(forColumn: section), y: max(offset.y, 0), width: columnWidth, height: headerHeight)
        attrs.zIndex = 20
        return attrs
    }

    private func timeAttributes(hour: Int, offset: CGPoint) -> UICollectionViewLayoutAttributes {
        let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.timeKind,
                                                     with: IndexPath(item: hour, section: 0))
        attrs.frame = CGRect(x: max(offset.x, 0),
                             y: headerHeight + CGFloat(hour) * 60 * pointsPerMinute,
                             width: timeWidth,
                             height: 60 * pointsPerMinute)
        attrs.zIndex = 19
        return attrs
    }

    private func cornerAttributes(offset: CGPoint) -> UICollectionViewLayoutAttributes {
        let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.cornerKind,
                                                     with: IndexPath(item: 0, section: 0))
        attrs.frame = CGRect(x: max(offset.x, 0), y: max(offset.y, 0), width: timeWidth, height: headerHeight)
        attrs.zIndex = 21
        return attrs
    }

    private func nowAttributes() -> UICollectionViewLayoutAttributes? {
        let lineY = y(for: Date())
        guard lineY >= headerHeight, lineY <= contentSize.height else { return nil }
        let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.nowKind,
                                                     with: IndexPath(item: 0, section: 0))
        attrs.frame = CGRect(x: timeWidth, y: lineY - 1, width: max(contentSize.width - timeWidth, 0), height: 2)
        attrs.zIndex = 15
        return attrs
    }

    func hourDate(_ hour: Int) -> Date {
        rangeStart.addingTimeInterval(Double(hour) * 3600)
    }
}

struct GuideColumn {
    let channel: EPGChannel
    let programs: [EPGProgram]
}

// MARK: - Controller

final class GuideGridController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    var onSelect: ((EPGProgram, EPGChannel) -> Void)?

    private let layout = GuideGridLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var columns: [GuideColumn] = []
    private var states: [Int64: ReserveState] = [:]
    private var dataSignature = ""
    private var pinchStartScale: CGFloat = 1
    private static let zoomKey = "guideZoom"
    private var channelSignature = ""
    private var timer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .systemBackground
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.bounces = false
        // タップで番組を開く処理は自前で行う（ダブルタップと区別するため）
        collectionView.allowsSelection = false

        let savedZoom = UserDefaults.standard.double(forKey: Self.zoomKey)
        if savedZoom > 0 { layout.setScale(CGFloat(savedZoom)) }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        collectionView.addGestureRecognizer(pinch)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        collectionView.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        singleTap.require(toFail: doubleTap)
        collectionView.addGestureRecognizer(singleTap)
        collectionView.register(GuideProgramCell.self, forCellWithReuseIdentifier: "program")
        collectionView.register(GuideLabelView.self, forSupplementaryViewOfKind: GuideGridLayout.channelHeaderKind,
                                withReuseIdentifier: "header")
        collectionView.register(GuideTimeView.self, forSupplementaryViewOfKind: GuideGridLayout.timeKind,
                                withReuseIdentifier: "time")
        collectionView.register(GuideLabelView.self, forSupplementaryViewOfKind: GuideGridLayout.cornerKind,
                                withReuseIdentifier: "corner")
        collectionView.register(GuideNowView.self, forSupplementaryViewOfKind: GuideGridLayout.nowKind,
                                withReuseIdentifier: "now")
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        // 現在時刻の線と「放送中」の表示を1分ごとに更新
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.layout.invalidateLayout()
            for cell in self.collectionView.visibleCells {
                guard let cell = cell as? GuideProgramCell,
                      let indexPath = self.collectionView.indexPath(for: cell) else { continue }
                self.configure(cell, at: indexPath)
            }
        }
    }

    deinit {
        timer?.invalidate()
    }

    func update(schedules: [EPGSchedule], states: [Int64: ReserveState], rangeStart: Date, rangeEnd: Date) {
        let signature = "\(rangeStart.timeIntervalSince1970)-\(rangeEnd.timeIntervalSince1970)-"
            + schedules.map { "\($0.channel.id):\($0.programs.count)" }.joined(separator: ",")
        let dataChanged = signature != dataSignature
        let statesChanged = states != self.states
        guard dataChanged || statesChanged else { return }

        self.states = states
        if dataChanged {
            dataSignature = signature
            columns = schedules.map { schedule in
                GuideColumn(channel: schedule.channel,
                            programs: schedule.programs
                                .filter { $0.endDate > rangeStart && $0.startDate < rangeEnd }
                                .sorted { $0.startAt < $1.startAt })
            }
            layout.setData(columns: columns, rangeStart: rangeStart, rangeEnd: rangeEnd)
            collectionView.reloadData()
            // 放送波の切り替えなどで並ぶチャンネルが変わったら、左端に戻す（縦位置はそのまま）
            let channels = schedules.map { String($0.channel.id) }.joined(separator: ",")
            if channels != channelSignature {
                channelSignature = channels
                collectionView.layoutIfNeeded()
                collectionView.setContentOffset(CGPoint(x: 0, y: collectionView.contentOffset.y), animated: false)
            }
        } else {
            // 予約状態だけ変わった場合は、見えているマスの表示だけ更新する
            for cell in collectionView.visibleCells {
                guard let cell = cell as? GuideProgramCell,
                      let indexPath = collectionView.indexPath(for: cell) else { continue }
                configure(cell, at: indexPath)
            }
        }
    }

    // MARK: Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        columns.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        columns[section].programs.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "program", for: indexPath) as! GuideProgramCell
        configure(cell, at: indexPath)
        return cell
    }

    private func configure(_ cell: GuideProgramCell, at indexPath: IndexPath) {
        let program = columns[indexPath.section].programs[indexPath.item]
        cell.configure(program: program, state: states[program.id], broadcasting: program.isBroadcasting())
    }

    func collectionView(_ collectionView: UICollectionView,
                        viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        switch kind {
        case GuideGridLayout.channelHeaderKind:
            let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "header",
                                                                       for: indexPath) as! GuideLabelView
            view.label.text = indexPath.section < columns.count ? columns[indexPath.section].channel.name : ""
            return view
        case GuideGridLayout.timeKind:
            let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "time",
                                                                       for: indexPath) as! GuideTimeView
            view.configure(date: layout.hourDate(indexPath.item), showsDay: indexPath.item == 0)
            return view
        case GuideGridLayout.cornerKind:
            let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "corner",
                                                                       for: indexPath) as! GuideLabelView
            view.label.text = ""
            return view
        default:
            return collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "now",
                                                                   for: indexPath)
        }
    }

    // MARK: Gestures

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: collectionView)
        // 上と左の固定見出しの上をタップしたときは何もしない
        let offset = collectionView.contentOffset
        guard point.y - offset.y > layout.headerHeight, point.x - offset.x > layout.timeWidth,
              let indexPath = collectionView.indexPathForItem(at: point) else { return }
        let column = columns[indexPath.section]
        onSelect?(column.programs[indexPath.item], column.channel)
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchStartScale = layout.scale
        case .changed:
            applyScale(pinchStartScale * gesture.scale, anchor: gesture.location(in: collectionView))
        case .ended, .cancelled:
            UserDefaults.standard.set(Double(layout.scale), forKey: Self.zoomKey)
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        let anchor = gesture.location(in: collectionView)
        UIView.animate(withDuration: 0.25) {
            self.applyScale(1, anchor: anchor)
        }
        UserDefaults.standard.set(1.0, forKey: Self.zoomKey)
    }

    /// 指の位置（anchor）の下にある時刻・チャンネルが動かないように拡大率を変える
    private func applyScale(_ newScale: CGFloat, anchor: CGPoint) {
        let oldScale = layout.scale
        let target = min(max(newScale, GuideGridLayout.minScale), GuideGridLayout.maxScale)
        guard target != oldScale else { return }
        let offset = collectionView.contentOffset
        let ratio = target / oldScale
        let contentX = layout.timeWidth + max(anchor.x - layout.timeWidth, 0) * ratio
        let contentY = layout.headerHeight + max(anchor.y - layout.headerHeight, 0) * ratio

        layout.setScale(target)
        collectionView.layoutIfNeeded()

        let size = collectionView.contentSize
        let bounds = collectionView.bounds.size
        let maxX = max(size.width - bounds.width, 0)
        let maxY = max(size.height - bounds.height, 0)
        collectionView.contentOffset = CGPoint(
            x: min(max(contentX - (anchor.x - offset.x), 0), maxX),
            y: min(max(contentY - (anchor.y - offset.y), 0), maxY)
        )
    }
}

// MARK: - Views

final class GuideProgramCell: UICollectionViewCell {
    private let timeLabel = UILabel()
    private let badgeLabel = UILabel()
    private let titleLabel = UILabel()
    private let border = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        badgeLabel.font = .systemFont(ofSize: 10, weight: .bold)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byTruncatingTail

        let topRow = UIStackView(arrangedSubviews: [timeLabel, badgeLabel, UIView()])
        topRow.spacing = 4
        let stack = UIStackView(arrangedSubviews: [topRow, titleLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 3),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -2),
        ])
        contentView.clipsToBounds = true
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = UIColor.separator.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(program: EPGProgram, state: ReserveState?, broadcasting: Bool) {
        timeLabel.text = GuideFormat.time.string(from: program.startDate)
        titleLabel.text = program.name

        var badges: [String] = []
        if broadcasting { badges.append("放送中") }
        switch state {
        case .some(.reserved): badges.append("予約")
        case .some(.conflict): badges.append("重複")
        case .some(.skipped): badges.append("除外")
        case .none: break
        }
        badgeLabel.text = badges.joined(separator: " ")
        badgeLabel.textColor = state == .conflict ? .systemOrange : (state == .reserved ? .systemRed : .systemGreen)

        switch state {
        case .some(.reserved):
            contentView.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
            contentView.layer.borderColor = UIColor.systemRed.cgColor
            contentView.layer.borderWidth = 2
        case .some(.conflict):
            contentView.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.15)
            contentView.layer.borderColor = UIColor.systemOrange.cgColor
            contentView.layer.borderWidth = 2
        default:
            contentView.backgroundColor = broadcasting
                ? UIColor.systemGreen.withAlphaComponent(0.10)
                : .systemBackground
            contentView.layer.borderColor = UIColor.separator.cgColor
            contentView.layer.borderWidth = 0.5
        }
    }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.6 : 1 }
    }
}

final class GuideLabelView: UICollectionReusableView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        label.font = .systemFont(ofSize: 13, weight: .bold)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class GuideTimeView: UICollectionReusableView {
    private let dayLabel = UILabel()
    private let hourLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        dayLabel.font = .systemFont(ofSize: 9)
        dayLabel.textColor = .secondaryLabel
        dayLabel.textAlignment = .center
        hourLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        hourLabel.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [dayLabel, hourLabel])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(date: Date, showsDay: Bool) {
        let hour = Calendar.current.component(.hour, from: date)
        hourLabel.text = "\(hour)"
        // 先頭と、放送日の変わり目（朝4時）に日付を出す
        let showDay = showsDay || hour == 4
        dayLabel.text = showDay ? GuideFormat.day.string(from: date) : " "
    }
}

final class GuideNowView: UICollectionReusableView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemRed
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }
}
