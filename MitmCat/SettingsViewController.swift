import UIKit

@MainActor
final class SettingsViewController: UITableViewController {
    private let store: CaptureStore

    private var domains: [String] { store.domainFilter.domains }

    init(store: CaptureStore) {
        self.store = store
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        navigationItem.largeTitleDisplayMode = .never
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Cell")
    }

    private func promptForDomain(replacing old: String? = nil, text: String? = nil, error: String? = nil) {
        let alert = UIAlertController(
            title: old == nil ? "Add Domain" : "Edit Domain",
            message: error,
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.text = text ?? old
            field.placeholder = "example.com"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let input = alert?.textFields?.first?.text ?? ""
            if self.store.domainFilter.save(input, replacing: old) {
                self.tableView.reloadData()
            } else {
                let message = DomainFilter.normalize(input) == nil
                    ? "Enter a full domain, such as example.com."
                    : "This domain is already in the list."
                self.promptForDomain(replacing: old, text: input, error: message)
            }
        })
        present(alert, animated: true)
    }

    // MARK: - Table

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        domains.count + 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "Domain Filter"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "Matches every host ending with the domain: example.com also matches api.example.com, abc-example.com and abcexample.com. Tap to edit, swipe to delete."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        if indexPath.row < domains.count {
            content.text = domains[indexPath.row]
        } else {
            content.text = "Add Domain"
            content.image = UIImage(systemName: "plus")
            content.textProperties.color = view.tintColor
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        promptForDomain(replacing: indexPath.row < domains.count ? domains[indexPath.row] : nil)
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.row < domains.count
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete, indexPath.row < domains.count else { return }
        store.domainFilter.remove(domains[indexPath.row])
        tableView.deleteRows(at: [indexPath], with: .automatic)
    }
}
