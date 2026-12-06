import UIKit

final class ClipboardHistoryPanel: UIView, UITableViewDataSource, UITableViewDelegate {
    private let table = UITableView(frame: .zero, style: .plain)
    private let title = UILabel()
    private let back = UIButton(type: .system)
    private let notice = UILabel()
    private let emptyIcon = UIImageView(image: UIImage(systemName: "clipboard"))
    private let empty = UILabel()
    private let clearButton = UIButton(type: .system)
    private var pinned: [ClipboardHistoryStore.Entry] = []
    private var recent: [ClipboardHistoryStore.Entry] = []
    var headerHeight: CGFloat = 56 { didSet { setNeedsLayout() } }
    var contentMargins = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12) { didSet { setNeedsLayout() } }
    var onSelect: ((ClipboardHistoryStore.Entry) -> Void)?
    var onClear: (() -> Void)?
    var onTogglePin: ((ClipboardHistoryStore.Entry) -> Void)?
    var onBack: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "vime.clipboard.history"
        title.text = String(localized: "剪贴板历史"); title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.accessibilityTraits = .header
        addSubview(title)
        back.setImage(UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
        back.accessibilityLabel = String(localized: "返回快捷设置")
        back.accessibilityIdentifier = "vime.clipboard.history.back"
        back.addAction(UIAction { [weak self] _ in self?.onBack?() }, for: .touchUpInside)
        addSubview(back)
        notice.text = Self.defaultNotice
        notice.font = .systemFont(ofSize: 12)
        notice.adjustsFontSizeToFitWidth = true; notice.minimumScaleFactor = 0.8
        addSubview(notice)
        clearButton.setTitle(String(localized: "清空"), for: .normal)
        clearButton.titleLabel?.font = .systemFont(ofSize: 15)
        clearButton.accessibilityIdentifier = "vime.clipboard.history.clear"
        clearButton.accessibilityHint = String(localized: "删除最近的记录，固定的条目会保留")
        clearButton.addAction(UIAction { [weak self] _ in self?.onClear?() }, for: .touchUpInside)
        addSubview(clearButton)
        table.dataSource = self; table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 106
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.sectionHeaderTopPadding = 0
        table.contentInsetAdjustmentBehavior = .never
        table.keyboardDismissMode = .none
        table.register(HistoryCell.self, forCellReuseIdentifier: "clipboard")
        table.accessibilityIdentifier = "vime.clipboard.history.list"
        if #available(iOS 26.0, *) {
            for edge in [table.topEdgeEffect, table.bottomEdgeEffect, table.leftEdgeEffect, table.rightEdgeEffect] { edge.isHidden = true }
        }
        addSubview(table)
        emptyIcon.contentMode = .scaleAspectFit; emptyIcon.isAccessibilityElement = false
        addSubview(emptyIcon)
        empty.numberOfLines = 0; empty.textAlignment = .center
        empty.font = .systemFont(ofSize: 13)
        empty.accessibilityIdentifier = "vime.clipboard.history.empty"
        addSubview(empty)
        applyTheme()
        present([], message: String(localized: "正在读取历史…"))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static var defaultNotice: String { String(localized: "最近 24 小时 · 固定的条目不过期 · 仅本机保存") }

    func present(_ entries: [ClipboardHistoryStore.Entry], message: String? = nil) {
        pinned = entries.filter(\.isPinned); recent = entries.filter { !$0.isPinned }
        notice.text = Self.defaultNotice
        empty.text = message ?? String(localized: "暂无剪贴板历史\n开启功能后，近期复制的文字会保留在这里")
        empty.isHidden = !entries.isEmpty; emptyIcon.isHidden = !entries.isEmpty
        table.isHidden = entries.isEmpty
        clearButton.isEnabled = !recent.isEmpty
        table.reloadData()
    }

    /// A short-lived note in place of the retention line, such as a full pin list.
    func showNotice(_ text: String, duration: TimeInterval = 4) {
        notice.text = text
        UIAccessibility.post(notification: .announcement, argument: text)
        // Then the retention line returns, unless something else replaced the note.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.notice.text == text else { return }
            self.notice.text = Self.defaultNotice
        }
    }
    var noticeText: String? { notice.text }

    private func entry(at indexPath: IndexPath) -> ClipboardHistoryStore.Entry? {
        let rows = rows(in: indexPath.section)
        return rows.indices.contains(indexPath.row) ? rows[indexPath.row] : nil
    }

    private func rows(in section: Int) -> [ClipboardHistoryStore.Entry] {
        section == 0 ? pinned : recent
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let left = contentMargins.left, right = bounds.width - contentMargins.right
        let diameter = min(36, headerHeight - 8)
        back.frame = CGRect(x: left, y: (headerHeight - diameter) / 2, width: diameter, height: diameter)
        back.layer.cornerRadius = diameter / 2
        clearButton.frame = CGRect(x: right - 50, y: 0, width: 50, height: headerHeight)
        title.frame = CGRect(x: back.frame.maxX + 12, y: 0,
            width: max(0, clearButton.frame.minX - back.frame.maxX - 24), height: headerHeight)
        notice.frame = CGRect(x: left + 4, y: headerHeight, width: max(0, right - left - 8), height: 28)
        table.frame = CGRect(x: left, y: notice.frame.maxY, width: max(0, right - left),
            height: max(0, bounds.height - notice.frame.maxY))
        emptyIcon.frame = CGRect(x: bounds.midX - 16, y: max(notice.frame.maxY, table.frame.midY - 40), width: 32, height: 32)
        empty.frame = CGRect(x: left + 8, y: emptyIcon.frame.maxY + 8, width: max(0, right - left - 16), height: 48)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows(in: section).count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "clipboard", for: indexPath) as! HistoryCell
        if let entry = entry(at: indexPath) {
            cell.present(entry)
            cell.onTogglePin = { [weak self] in self?.onTogglePin?(entry) }
        }
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let entry = entry(at: indexPath) else { return }
        onSelect?(entry)
    }

    /// Group titles appear once something is pinned; plain history stays as it was.
    private func title(for section: Int) -> String? {
        guard !pinned.isEmpty, !rows(in: section).isEmpty else { return nil }
        return section == 0 ? String(localized: "已固定") : String(localized: "最近")
    }
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        title(for: section) == nil ? 0 : 28
    }
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let text = title(for: section) else { return nil }
        let header = UIView()
        let label = UILabel(frame: CGRect(x: 4, y: 0, width: tableView.bounds.width - 8, height: 24))
        label.autoresizingMask = [.flexibleWidth]
        label.text = text; label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = KeyboardPalette.text.withAlphaComponent(0.55)
        label.accessibilityTraits = .header
        header.addSubview(label)
        return header
    }

    func applyTheme() {
        title.textColor = KeyboardPalette.text
        back.backgroundColor = KeyboardPalette.key; back.tintColor = KeyboardPalette.text
        clearButton.tintColor = KeyboardPalette.accent
        for item in [notice, empty] { item.textColor = KeyboardPalette.text.withAlphaComponent(0.55) }
        emptyIcon.tintColor = KeyboardPalette.text.withAlphaComponent(0.35)
        table.reloadData()
    }

    private final class HistoryCell: UITableViewCell {
        private let card = UIView()
        private let preview = UILabel()
        private let time = UILabel()
        private let action = UILabel()
        private let arrow = UIImageView(image: UIImage(systemName: "chevron.right"))
        private let pin = UIButton(type: .system)
        private var pinned = false
        var onTogglePin: (() -> Void)?

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            backgroundColor = .clear; selectionStyle = .none
            card.layer.cornerRadius = 14; card.layer.cornerCurve = .continuous
            contentView.addSubview(card)
            card.translatesAutoresizingMaskIntoConstraints = false
            preview.font = .systemFont(ofSize: 16); preview.numberOfLines = 2
            preview.lineBreakMode = .byTruncatingTail
            time.font = .systemFont(ofSize: 12)
            action.font = .systemFont(ofSize: 12); action.text = String(localized: "点击输入")
            arrow.contentMode = .scaleAspectFit
            pin.addAction(UIAction { [weak self] _ in self?.onTogglePin?() }, for: .touchUpInside)
            for view in [preview, time, action, arrow, pin] { view.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(view) }
            NSLayoutConstraint.activate([
                card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor), card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                card.topAnchor.constraint(equalTo: contentView.topAnchor), card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
                pin.topAnchor.constraint(equalTo: card.topAnchor, constant: 4), pin.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
                pin.widthAnchor.constraint(equalToConstant: 40), pin.heightAnchor.constraint(equalToConstant: 40),
                preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16), preview.trailingAnchor.constraint(equalTo: pin.leadingAnchor, constant: -2),
                preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 13),
                time.leadingAnchor.constraint(equalTo: preview.leadingAnchor), time.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 10),
                time.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
                action.centerYAnchor.constraint(equalTo: time.centerYAnchor), action.trailingAnchor.constraint(equalTo: arrow.leadingAnchor, constant: -6),
                time.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -8),
                arrow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16), arrow.centerYAnchor.constraint(equalTo: time.centerYAnchor),
                arrow.widthAnchor.constraint(equalToConstant: 8), arrow.heightAnchor.constraint(equalToConstant: 13)
            ])
            isAccessibilityElement = true; accessibilityTraits = .button
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func present(_ entry: ClipboardHistoryStore.Entry) {
            preview.text = String(String.UnicodeScalarView(entry.text.unicodeScalars.prefix(240)))
            pinned = entry.isPinned
            let age = Date().timeIntervalSince(entry.capturedAt)
            time.text = entry.isPinned ? String(localized: "已固定") : age < 60 ? String(localized: "刚刚") : age < 3600 ? String(localized: "\(Int(age / 60)) 分钟前") : entry.capturedAt.formatted(date: .omitted, time: .shortened)
            card.backgroundColor = KeyboardPalette.key
            preview.textColor = KeyboardPalette.text
            for item in [time, action] { item.textColor = KeyboardPalette.text.withAlphaComponent(0.55) }
            arrow.tintColor = KeyboardPalette.text.withAlphaComponent(0.55)
            pin.setImage(UIImage(systemName: entry.isPinned ? "pin.fill" : "pin",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
            pin.tintColor = entry.isPinned ? KeyboardPalette.accent : KeyboardPalette.text.withAlphaComponent(0.4)
            pin.accessibilityIdentifier = "vime.clipboard.history.pin.\(entry.id)"
            accessibilityIdentifier = "vime.clipboard.history.item.\(entry.id)"
            accessibilityLabel = preview.text
            accessibilityValue = time.text
            accessibilityHint = String(localized: "输入这条历史记录的完整文本")
            accessibilityCustomActions = [UIAccessibilityCustomAction(
                name: entry.isPinned ? String(localized: "取消固定") : String(localized: "固定")) { [weak self] _ in
                    self?.onTogglePin?(); return true
                }]
        }
    }
}
