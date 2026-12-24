import Combine
import NetworkExtension
import UIKit

@MainActor
final class MainViewController: UIViewController {
    private enum Section: Int, CaseIterable {
        case capture
        case filters
        case traffic
    }

    private let store = CaptureStore()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let searchController = UISearchController(searchResultsController: nil)
    private let refreshControl = UIRefreshControl()
    private lazy var domainItem = UIBarButtonItem(
        title: store.domainFilter.title,
        style: .plain,
        target: self,
        action: #selector(cycleDomain)
    )
    private lazy var toast = ToastPresenter(hostView: view)

    private var cancellables: Set<AnyCancellable> = []
    private var foregroundObserver: NSObjectProtocol?
    private var reloadScheduled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "MitmCat"
        view.backgroundColor = .systemGroupedBackground

        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always

        let historyItem = UIBarButtonItem(
            image: UIImage(systemName: "clock.arrow.circlepath"),
            style: .plain,
            target: self,
            action: #selector(openHistory)
        )
        historyItem.accessibilityLabel = "History and Favorites"
        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            style: .plain,
            target: self,
            action: #selector(openSettings)
        )
        settingsItem.accessibilityLabel = "Settings"
        navigationItem.rightBarButtonItems = [settingsItem, historyItem]
        domainItem.accessibilityHint = "Switches between all domains and the domains saved in Settings"
        navigationItem.leftBarButtonItem = domainItem

        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = "Filter by host, path, method, or status"
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        tableView.sectionHeaderTopPadding = 10
        tableView.register(CaptureToggleCell.self, forCellReuseIdentifier: CaptureToggleCell.reuseIdentifier)
        tableView.register(ErrorBannerCell.self, forCellReuseIdentifier: ErrorBannerCell.reuseIdentifier)
        tableView.register(FilterChipsCell.self, forCellReuseIdentifier: FilterChipsCell.reuseIdentifier)
        tableView.register(CaptureTableViewCell.self, forCellReuseIdentifier: CaptureTableViewCell.reuseIdentifier)
        tableView.register(EmptyStateCell.self, forCellReuseIdentifier: EmptyStateCell.reuseIdentifier)

        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        store.objectWillChange
            .sink { [weak self] _ in
                self?.scheduleReload()
            }
            .store(in: &cancellables)

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.store.refreshCaptures()
            }
        }
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }

    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.domainItem.title = self.store.domainFilter.title
            self.tableView.reloadData()
        }
    }

    @objc private func cycleDomain() {
        guard !store.domainFilter.domains.isEmpty else {
            navigationController?.pushViewController(SettingsViewController(store: store), animated: true)
            return
        }
        Haptics.selection()
        store.domainFilter.selectNext()
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(SettingsViewController(store: store), animated: true)
    }

    @objc private func openHistory() {
        let vc = HistoryViewController(store: store)
        navigationController?.pushViewController(vc, animated: true)
    }

    @objc private func handlePullToRefresh() {
        Task { @MainActor in
            await store.refreshCaptures()
            refreshControl.endRefreshing()
        }
    }

    private var proxySubtitle: String {
        if store.isEffectivelyConnected {
            return "127.0.0.1:11451"
        }
        switch store.tunnel.status {
        case .connecting, .reasserting:
            return "Connecting…"
        case .disconnecting:
            return "Disconnecting…"
        default:
            return "Stopped"
        }
    }

    private func share(_ capture: Capture, sourceView: UIView?) {
        let activity = UIActivityViewController(activityItems: [capture.detailText], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = sourceView ?? view
            popover.sourceRect = sourceView?.bounds ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(activity, animated: true)
    }
}

extension MainViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        if store.searchText != text {
            store.searchText = text
        }
    }
}

extension MainViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .capture:
            let hasError = !(store.tunnel.lastError?.isEmpty ?? true)
            return hasError ? 2 : 1
        case .filters:
            return store.captures.isEmpty ? 0 : 1
        case .traffic:
            return max(1, store.filteredCaptures.count)
        }
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == Section.capture.rawValue else { return nil }
        if !store.isEffectivelyConnected && store.captures.isEmpty {
            return "Intercepts HTTP/HTTPS traffic from apps using the system proxy."
        }
        return nil
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section == Section.traffic.rawValue else { return nil }
        guard !store.captures.isEmpty || store.isEffectivelyConnected else { return nil }

        let container = UIView()
        let left = UILabel()
        left.text = "TRAFFIC"
        left.font = .preferredFont(forTextStyle: .footnote)
        left.textColor = .secondaryLabel
        left.translatesAutoresizingMaskIntoConstraints = false

        let right = UILabel()
        right.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        right.textColor = .secondaryLabel
        right.translatesAutoresizingMaskIntoConstraints = false
        if store.isFiltered {
            right.text = "\(store.filteredCaptures.count) of \(store.captures.count)"
        } else if !store.captures.isEmpty {
            right.text = "\(store.captures.count) · \(Capture.formatBytes(store.totalBytes))"
        }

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

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .capture:
            return 8
        case .filters:
            return store.captures.isEmpty ? 0.01 : 4
        case .traffic:
            return (!store.captures.isEmpty || store.isEffectivelyConnected) ? UITableView.automaticDimension : 0.01
        }
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .capture:
            return (!store.isEffectivelyConnected && store.captures.isEmpty) ? UITableView.automaticDimension : 6
        case .filters:
            return store.captures.isEmpty ? 0.01 : 4
        case .traffic:
            return 16
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        switch sec {
        case .capture:
            if indexPath.row == 0 {
                let cell = tableView.dequeueReusableCell(withIdentifier: CaptureToggleCell.reuseIdentifier, for: indexPath) as! CaptureToggleCell
                let isActive = store.isEffectivelyConnected || store.tunnel.isConnectedOrConnecting
                let isBusy = store.isStartingVPN || store.tunnel.isTransitioning
                let isDisabled = store.tunnel.status == .disconnecting || store.isStartingVPN
                cell.configure(
                    subtitle: proxySubtitle,
                    isOn: isActive,
                    isBusy: isBusy,
                    isDisabled: isDisabled
                )
                cell.onToggle = { [weak self] enabled in
                    self?.store.setVPNEnabled(enabled)
                }
                return cell
            } else {
                let cell = tableView.dequeueReusableCell(withIdentifier: ErrorBannerCell.reuseIdentifier, for: indexPath) as! ErrorBannerCell
                cell.configure(message: store.tunnel.lastError ?? "")
                cell.onDismiss = { [weak self] in
                    self?.store.tunnel.clearError()
                }
                return cell
            }

        case .filters:
            let cell = tableView.dequeueReusableCell(withIdentifier: FilterChipsCell.reuseIdentifier, for: indexPath) as! FilterChipsCell
            var counts: [CaptureFilter: Int] = [:]
            for filter in CaptureFilter.allCases {
                counts[filter] = store.count(for: filter)
            }
            cell.configure(selected: store.selectedFilter, counts: counts)
            cell.onSelect = { [weak self] filter in
                self?.store.selectedFilter = filter
            }
            return cell

        case .traffic:
            if store.filteredCaptures.isEmpty {
                let cell = tableView.dequeueReusableCell(withIdentifier: EmptyStateCell.reuseIdentifier, for: indexPath) as! EmptyStateCell
                if store.isFiltered {
                    cell.configure(
                        title: "No Matching Requests",
                        message: "Try a different search query or clear your filters.",
                        showReset: true
                    )
                } else if store.isEffectivelyConnected {
                    cell.configure(
                        title: "Listening for Traffic",
                        message: "Open Safari or another app to inspect HTTP and HTTPS requests.",
                        showReset: false
                    )
                } else {
                    cell.configure(
                        title: "No Captures Yet",
                        message: "Enable Capture above to start inspecting requests.",
                        showReset: false
                    )
                }
                cell.onResetFilters = { [weak self] in
                    guard let self else { return }
                    self.searchController.searchBar.text = ""
                    self.store.resetFilters()
                }
                return cell
            }

            let cell = tableView.dequeueReusableCell(withIdentifier: CaptureTableViewCell.reuseIdentifier, for: indexPath) as! CaptureTableViewCell
            let capture = store.filteredCaptures[indexPath.row]
            cell.configure(with: capture, isFavorite: store.isFavorite(capture))
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == Section.traffic.rawValue,
              !store.filteredCaptures.isEmpty,
              store.filteredCaptures.indices.contains(indexPath.row)
        else { return }
        let capture = store.filteredCaptures[indexPath.row]
        let detail = CaptureDetailViewController(capture: capture, store: store)
        navigationController?.pushViewController(detail, animated: true)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard indexPath.section == Section.traffic.rawValue,
              !store.filteredCaptures.isEmpty,
              store.filteredCaptures.indices.contains(indexPath.row)
        else { return nil }

        let capture = store.filteredCaptures[indexPath.row]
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
        guard indexPath.section == Section.traffic.rawValue,
              !store.filteredCaptures.isEmpty,
              store.filteredCaptures.indices.contains(indexPath.row)
        else { return nil }

        let capture = store.filteredCaptures[indexPath.row]
        let cell = tableView.cellForRow(at: indexPath)

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let isFav = self.store.isFavorite(capture)
            let favAction = UIAction(
                title: isFav ? "Remove from Favorites" : "Add to Favorites",
                image: UIImage(systemName: isFav ? "star.slash" : "star")
            ) { _ in
                let added = self.store.toggleFavorite(capture)
                self.toast.show(added ? "Added to Favorites" : "Removed from Favorites")
            }

            var copyActions: [UIAction] = [
                UIAction(title: "Copy URL") { _ in
                    self.toast.copy(capture.fullURL, label: "Copied URL")
                },
                UIAction(title: "Copy as cURL") { _ in
                    self.toast.copy(capture.cURLCommand, label: "Copied cURL")
                },
            ]
            if !capture.respPreview.isEmpty {
                copyActions.append(UIAction(title: "Copy Response Body") { _ in
                    self.toast.copy(capture.respPreview, label: "Copied Response Body")
                })
            }

            let shareAction = UIAction(title: "Share Capture", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                self.share(capture, sourceView: cell)
            }

            return UIMenu(children: [
                UIMenu(options: .displayInline, children: [favAction]),
                UIMenu(options: .displayInline, children: copyActions),
                shareAction,
            ])
        }
    }
}

// MARK: - Capture Toggle & Error Cells

private final class CaptureToggleCell: UITableViewCell {
    static let reuseIdentifier = "CaptureToggleCell"

    var onToggle: ((Bool) -> Void)?

    private let titleLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let subtitleLabel = UILabel()
    private let toggleSwitch = UISwitch()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        titleLabel.text = "Capture"
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.textColor = .label

        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)

        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel

        let subtitleStack = UIStackView(arrangedSubviews: [spinner, subtitleLabel])
        subtitleStack.axis = .horizontal
        subtitleStack.alignment = .center
        subtitleStack.spacing = 6

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleStack])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        toggleSwitch.onTintColor = .systemGreen
        toggleSwitch.addTarget(self, action: #selector(switchChanged), for: .valueChanged)
        accessoryView = toggleSwitch

        contentView.addSubview(textStack)
        NSLayoutConstraint.activate([
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(subtitle: String, isOn: Bool, isBusy: Bool, isDisabled: Bool) {
        subtitleLabel.text = subtitle
        if toggleSwitch.isOn != isOn {
            toggleSwitch.setOn(isOn, animated: true)
        }
        toggleSwitch.isEnabled = !isDisabled
        if isBusy {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }

    @objc private func switchChanged() {
        onToggle?(toggleSwitch.isOn)
    }
}

private final class ErrorBannerCell: UITableViewCell {
    static let reuseIdentifier = "ErrorBannerCell"

    var onDismiss: (() -> Void)?

    private let messageLabel = UILabel()
    private let dismissButton = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        messageLabel.font = .preferredFont(forTextStyle: .footnote)
        messageLabel.textColor = .systemRed
        messageLabel.numberOfLines = 0

        dismissButton.setTitle("Dismiss", for: .normal)
        dismissButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        dismissButton.setTitleColor(.systemRed, for: .normal)
        dismissButton.setContentHuggingPriority(.required, for: .horizontal)
        dismissButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dismissButton.addAction(UIAction { [weak self] _ in
            self?.onDismiss?()
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [messageLabel, dismissButton])
        stack.axis = .horizontal
        stack.alignment = .top
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(message: String) {
        messageLabel.text = message
    }
}
