import Combine
import UIKit

@MainActor
final class HistoryViewController: UIViewController {
    private enum Segment: Int {
        case sessions = 0
        case favorites = 1
    }

    private let store: CaptureStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let segmentedControl = UISegmentedControl(items: ["Sessions (0)", "Favorites (0)"])
    private var moreBarItem: UIBarButtonItem?
    private lazy var toast = ToastPresenter(hostView: view)
    private var cancellables: Set<AnyCancellable> = []

    private var selectedSegment: Segment {
        Segment(rawValue: segmentedControl.selectedSegmentIndex) ?? .sessions
    }

    init(store: CaptureStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "History"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        let moreItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"),
            menu: makeMoreMenu()
        )
        moreBarItem = moreItem
        navigationItem.rightBarButtonItem = moreItem

        segmentedControl.selectedSegmentIndex = 0
        segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 68
        tableView.register(SegmentedControlCell.self, forCellReuseIdentifier: SegmentedControlCell.reuseIdentifier)
        tableView.register(SessionTableViewCell.self, forCellReuseIdentifier: SessionTableViewCell.reuseIdentifier)
        tableView.register(CaptureTableViewCell.self, forCellReuseIdentifier: CaptureTableViewCell.reuseIdentifier)
        tableView.register(EmptyStateCell.self, forCellReuseIdentifier: EmptyStateCell.reuseIdentifier)

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshUI()
            }
            .store(in: &cancellables)

        refreshUI()
    }

    private func refreshUI() {
        segmentedControl.setTitle("Sessions (\(store.sessions.count))", forSegmentAt: 0)
        segmentedControl.setTitle("Favorites (\(store.favorites.count))", forSegmentAt: 1)
        moreBarItem?.menu = makeMoreMenu()
        tableView.reloadData()
    }

    @objc private func segmentChanged() {
        moreBarItem?.menu = makeMoreMenu()
        tableView.reloadData()
    }

    private func makeMoreMenu() -> UIMenu {
        let logsAction = UIAction(title: "Proxy Logs") { [weak self] _ in
            guard let self else { return }
            let logsVC = ProxyLogViewController(store: self.store)
            let nav = UINavigationController(rootViewController: logsVC)
            self.present(nav, animated: true)
        }

        let clearAction: UIAction
        if selectedSegment == .sessions {
            clearAction = UIAction(
                title: "Clear All Sessions",
                attributes: store.sessions.isEmpty ? [.destructive, .disabled] : [.destructive]
            ) { [weak self] _ in
                self?.confirmClearSessions()
            }
        } else {
            clearAction = UIAction(
                title: "Clear All Favorites",
                attributes: store.favorites.isEmpty ? [.destructive, .disabled] : [.destructive]
            ) { [weak self] _ in
                self?.confirmClearFavorites()
            }
        }

        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [logsAction]),
            clearAction,
        ])
    }

    private func confirmClearSessions() {
        let alert = UIAlertController(title: "Clear all capture sessions?", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "Clear \(store.sessions.count) Sessions", style: .destructive) { [weak self] _ in
            Task { @MainActor in
                await self?.store.clearAllSessions()
            }
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.barButtonItem = moreBarItem
        present(alert, animated: true)
    }

    private func confirmClearFavorites() {
        let alert = UIAlertController(title: "Clear all favorite requests?", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "Clear \(store.favorites.count) Favorites", style: .destructive) { [weak self] _ in
            self?.store.clearAllFavorites()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.barButtonItem = moreBarItem
        present(alert, animated: true)
    }
}

extension HistoryViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 1 }
        switch selectedSegment {
        case .sessions:
            return max(1, store.sessions.count)
        case .favorites:
            return max(1, store.favorites.count)
        }
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        switch selectedSegment {
        case .sessions:
            return store.sessions.isEmpty ? nil : "Swipe left on a session to delete it."
        case .favorites:
            return store.favorites.isEmpty ? nil : "Swipe left on a request to remove it from Favorites."
        }
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? 10 : 6
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 0 ? 4 : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: SegmentedControlCell.reuseIdentifier, for: indexPath) as! SegmentedControlCell
            cell.embed(segmentedControl)
            return cell
        }

        switch selectedSegment {
        case .sessions:
            if store.sessions.isEmpty {
                let cell = tableView.dequeueReusableCell(withIdentifier: EmptyStateCell.reuseIdentifier, for: indexPath) as! EmptyStateCell
                cell.configure(
                    title: "No Sessions Yet",
                    message: "Each capture session is automatically saved with its exact date and time.",
                    showReset: false
                )
                return cell
            }
            let cell = tableView.dequeueReusableCell(withIdentifier: SessionTableViewCell.reuseIdentifier, for: indexPath) as! SessionTableViewCell
            let session = store.sessions[indexPath.row]
            cell.configure(session: session, isActive: session.id == store.activeSessionID)
            return cell

        case .favorites:
            if store.favorites.isEmpty {
                let cell = tableView.dequeueReusableCell(withIdentifier: EmptyStateCell.reuseIdentifier, for: indexPath) as! EmptyStateCell
                cell.configure(
                    title: "No Favorites Yet",
                    message: "Star any request from the list or detail screen to save it here.",
                    showReset: false
                )
                return cell
            }
            let cell = tableView.dequeueReusableCell(withIdentifier: CaptureTableViewCell.reuseIdentifier, for: indexPath) as! CaptureTableViewCell
            let item = store.favorites[indexPath.row]
            cell.configure(with: item.capture, isFavorite: true, showDate: true)
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        switch selectedSegment {
        case .sessions:
            guard store.sessions.indices.contains(indexPath.row) else { return }
            let session = store.sessions[indexPath.row]
            let detail = SessionDetailViewController(sessionID: session.id, store: store)
            navigationController?.pushViewController(detail, animated: true)

        case .favorites:
            guard store.favorites.indices.contains(indexPath.row) else { return }
            let item = store.favorites[indexPath.row]
            let detail = CaptureDetailViewController(capture: item.capture, store: store)
            navigationController?.pushViewController(detail, animated: true)
        }
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        guard indexPath.section == 1 else { return false }
        switch selectedSegment {
        case .sessions: return !store.sessions.isEmpty
        case .favorites: return !store.favorites.isEmpty
        }
    }

    func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete, indexPath.section == 1 else { return }
        switch selectedSegment {
        case .sessions:
            store.deleteSessions(at: IndexSet(integer: indexPath.row))
        case .favorites:
            store.removeFavorites(at: IndexSet(integer: indexPath.row))
        }
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1,
              selectedSegment == .favorites,
              store.favorites.indices.contains(indexPath.row)
        else { return nil }

        let item = store.favorites[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let remove = UIAction(title: "Remove from Favorites", attributes: .destructive) { _ in
                self.store.removeFavorite(item)
            }
            let copyURL = UIAction(title: "Copy URL") { _ in
                self.toast.copy(item.capture.fullURL, label: "Copied URL")
            }
            let copyCURL = UIAction(title: "Copy as cURL") { _ in
                self.toast.copy(item.capture.cURLCommand, label: "Copied cURL")
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [remove]),
                copyURL,
                copyCURL,
            ])
        }
    }
}

// MARK: - Session Detail Controller

@MainActor
final class SessionDetailViewController: UIViewController {
    private let sessionID: UUID
    private let store: CaptureStore

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)
    private lazy var domainItem = UIBarButtonItem(
        title: store.domainFilter.title,
        style: .plain,
        target: self,
        action: #selector(cycleDomain)
    )
    private lazy var toast = ToastPresenter(hostView: view)

    private var searchText = ""
    private var selectedFilter: CaptureFilter = .all
    private var cancellables: Set<AnyCancellable> = []

    private var session: CaptureSession? {
        store.sessions.first { $0.id == sessionID }
    }

    private var filteredCaptures: [Capture] {
        guard let session else { return [] }
        return session.captures.filter { capture in
            store.domainFilter.matches(host: capture.host) && selectedFilter.matches(capture) && capture.matches(query: searchText)
        }
    }

    init(sessionID: UUID, store: CaptureStore) {
        self.sessionID = sessionID
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = session?.formattedCompactDateTime ?? "Session"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        let deleteItem = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(confirmDeleteSession)
        )
        deleteItem.tintColor = .systemRed
        deleteItem.accessibilityLabel = "Delete session"
        domainItem.accessibilityHint = "Switches between all domains and the domains saved in Settings"
        navigationItem.rightBarButtonItems = [deleteItem, domainItem]

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Filter session requests"
        navigationItem.searchController = searchController
        definesPresentationContext = true

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        tableView.register(FilterChipsCell.self, forCellReuseIdentifier: FilterChipsCell.reuseIdentifier)
        tableView.register(CaptureTableViewCell.self, forCellReuseIdentifier: CaptureTableViewCell.reuseIdentifier)
        tableView.register(EmptyStateCell.self, forCellReuseIdentifier: EmptyStateCell.reuseIdentifier)

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.domainItem.title = self.store.domainFilter.title
                self.tableView.reloadData()
            }
            .store(in: &cancellables)
    }

    @objc private func cycleDomain() {
        guard !store.domainFilter.domains.isEmpty else {
            navigationController?.pushViewController(SettingsViewController(store: store), animated: true)
            return
        }
        Haptics.selection()
        store.domainFilter.selectNext()
    }

    @objc private func confirmDeleteSession(_ sender: UIBarButtonItem) {
        guard let session else { return }
        let alert = UIAlertController(title: "Delete this capture session?", message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: "Delete Session", style: .destructive) { [weak self] _ in
            Task { @MainActor in
                await self?.store.deleteSession(session)
                self?.navigationController?.popViewController(animated: true)
            }
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.barButtonItem = sender
        present(alert, animated: true)
    }
}

extension SessionDetailViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        searchText = searchController.searchBar.text ?? ""
        tableView.reloadData()
    }
}

extension SessionDetailViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 {
            return (session?.captures.isEmpty ?? true) ? 0 : 1
        }
        return max(1, filteredCaptures.count)
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if section == 0 {
            return (session?.captures.isEmpty ?? true) ? 0.01 : 8
        }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 0 ? 4 : 16
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section == 1, let session else { return nil }
        let container = UIView()
        let left = UILabel()
        left.text = "TRAFFIC"
        left.font = .preferredFont(forTextStyle: .footnote)
        left.textColor = .secondaryLabel
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = UILabel()
        right.text = "\(filteredCaptures.count) · \(Capture.formatBytes(session.totalBytes))"
        right.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        right.textColor = .secondaryLabel
        right.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(left)
        container.addSubview(right)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            left.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            left.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            right.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            right.centerYAnchor.constraint(equalTo: left.centerYAnchor),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: FilterChipsCell.reuseIdentifier, for: indexPath) as! FilterChipsCell
            let all = (session?.captures ?? []).filter { store.domainFilter.matches(host: $0.host) }
            var counts: [CaptureFilter: Int] = [:]
            for filter in CaptureFilter.allCases {
                counts[filter] = filter == .all ? all.count : all.reduce(0) { $0 + (filter.matches($1) ? 1 : 0) }
            }
            cell.configure(selected: selectedFilter, counts: counts)
            cell.onSelect = { [weak self] filter in
                self?.selectedFilter = filter
                self?.tableView.reloadData()
            }
            return cell
        }

        if filteredCaptures.isEmpty {
            let cell = tableView.dequeueReusableCell(withIdentifier: EmptyStateCell.reuseIdentifier, for: indexPath) as! EmptyStateCell
            let isEmptySession = session?.captures.isEmpty ?? true
            cell.configure(
                title: isEmptySession ? "No Requests" : "No Matching Requests",
                message: isEmptySession ? "No requests recorded in this session." : "Try a different search query or filter.",
                showReset: !isEmptySession
            )
            cell.onResetFilters = { [weak self] in
                self?.searchText = ""
                self?.searchController.searchBar.text = ""
                self?.selectedFilter = .all
                self?.store.domainFilter.selectAll()
                self?.tableView.reloadData()
            }
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: CaptureTableViewCell.reuseIdentifier, for: indexPath) as! CaptureTableViewCell
        let capture = filteredCaptures[indexPath.row]
        cell.configure(with: capture, isFavorite: store.isFavorite(capture))
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, filteredCaptures.indices.contains(indexPath.row) else { return }
        let detail = CaptureDetailViewController(capture: filteredCaptures[indexPath.row], store: store)
        navigationController?.pushViewController(detail, animated: true)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == 1, filteredCaptures.indices.contains(indexPath.row) else { return nil }
        let capture = filteredCaptures[indexPath.row]
        let isFav = store.isFavorite(capture)
        let action = UIContextualAction(style: .normal, title: isFav ? "Unfavorite" : "Favorite") { [weak self] _, _, completion in
            guard let self else {
                completion(false)
                return
            }
            let added = self.store.toggleFavorite(capture)
            self.toast.show(added ? "Added to Favorites" : "Removed from Favorites")
            completion(true)
        }
        action.image = UIImage(systemName: isFav ? "star.slash" : "star.fill")
        action.backgroundColor = .systemOrange
        return UISwipeActionsConfiguration(actions: [action])
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPath.section == 1, filteredCaptures.indices.contains(indexPath.row) else { return nil }
        let capture = filteredCaptures[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let isFav = self.store.isFavorite(capture)
            let favAction = UIAction(title: isFav ? "Remove from Favorites" : "Add to Favorites") { _ in
                let added = self.store.toggleFavorite(capture)
                self.toast.show(added ? "Added to Favorites" : "Removed from Favorites")
            }
            let copyURL = UIAction(title: "Copy URL") { _ in
                self.toast.copy(capture.fullURL, label: "Copied URL")
            }
            let copyCURL = UIAction(title: "Copy as cURL") { _ in
                self.toast.copy(capture.cURLCommand, label: "Copied cURL")
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [favAction]),
                copyURL,
                copyCURL,
            ])
        }
    }
}

// MARK: - Helper Cells

private final class SegmentedControlCell: UITableViewCell {
    static let reuseIdentifier = "SegmentedControlCell"

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func embed(_ control: UISegmentedControl) {
        if control.superview !== contentView {
            control.removeFromSuperview()
            control.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(control)
            NSLayoutConstraint.activate([
                control.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
                control.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
                control.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                control.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            ])
        }
    }
}

private final class SessionTableViewCell: UITableViewCell {
    static let reuseIdentifier = "SessionTableViewCell"

    private let dateLabel = UILabel()
    private let activeBadge = BadgeLabel()
    private let durationLabel = UILabel()
    private let metaLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator

        dateLabel.font = .monospacedSystemFont(ofSize: 14.5, weight: .semibold)
        dateLabel.textColor = .label

        activeBadge.configureActivePill()

        durationLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        durationLabel.textColor = .secondaryLabel
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [dateLabel, UIView(), activeBadge, durationLabel])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        metaLabel.numberOfLines = 1

        let root = UIStackView(arrangedSubviews: [topRow, metaLabel])
        root.axis = .vertical
        root.spacing = 5
        root.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            root.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            root.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(session: CaptureSession, isActive: Bool) {
        dateLabel.text = session.formattedStartDateTime
        activeBadge.isHidden = !isActive
        if isActive {
            durationLabel.isHidden = true
        } else if let duration = session.formattedDuration {
            durationLabel.text = duration
            durationLabel.isHidden = false
        } else {
            durationLabel.isHidden = true
        }

        let monoFont = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let dot = NSAttributedString(
            string: " · ",
            attributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.quaternaryLabel]
        )
        let reqWord = session.requestCount == 1 ? "request" : "requests"
        let meta = NSMutableAttributedString(
            string: "\(session.requestCount) \(reqWord)",
            attributes: [.font: monoFont, .foregroundColor: UIColor.secondaryLabel]
        )
        meta.append(dot)
        meta.append(NSAttributedString(
            string: Capture.formatBytes(session.totalBytes),
            attributes: [.font: monoFont, .foregroundColor: UIColor.secondaryLabel]
        ))
        if session.errorCount > 0 {
            meta.append(dot)
            meta.append(NSAttributedString(
                string: "\(session.errorCount) err",
                attributes: [.font: monoFont, .foregroundColor: UIColor.systemRed]
            ))
        }
        metaLabel.attributedText = meta
    }
}
