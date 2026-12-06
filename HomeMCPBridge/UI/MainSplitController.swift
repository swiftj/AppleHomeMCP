import Foundation
import UIKit

// MARK: - Main Split Controller (Finder-style sidebar)

class MainSplitController: UISplitViewController {

    enum SidebarItem: String, CaseIterable {
        case status = "Status"
        case devices = "Devices"
        case mcpPost = "MCPPost"
        case settings = "Settings"
        case log = "Log"

        var icon: UIImage? {
            switch self {
            case .status: return UIImage(systemName: "house.fill")
            case .devices: return UIImage(systemName: "lightbulb.fill")
            case .mcpPost: return UIImage(systemName: "arrow.up.circle.fill")
            case .settings: return UIImage(systemName: "gearshape.fill")
            case .log: return UIImage(systemName: "doc.text.fill")
            }
        }
    }

    private var sidebarVC: SidebarCollectionViewController!
    var selectedIndex: Int = 0

    init() {
        super.init(style: .doubleColumn)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // Configure for Mac Catalyst native sidebar
        primaryBackgroundStyle = .sidebar
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile

        // Column widths
        preferredPrimaryColumnWidthFraction = 0.25
        minimumPrimaryColumnWidth = 200
        maximumPrimaryColumnWidth = 280

        // Create sidebar with collection view (native sidebar style)
        sidebarVC = SidebarCollectionViewController { [weak self] item in
            self?.showDetailViewController(for: item)
        }
        setViewController(sidebarVC, for: .primary)

        // Show initial detail
        showDetailViewController(for: .status)
    }

    private func showDetailViewController(for item: SidebarItem) {
        selectedIndex = SidebarItem.allCases.firstIndex(of: item) ?? 0

        // Create the content view controller
        let contentVC: UIViewController
        switch item {
        case .status:
            contentVC = StatusViewController()
        case .devices:
            contentVC = DevicesViewController()
        case .mcpPost:
            contentVC = MCPPostViewController()
        case .settings:
            contentVC = SetupViewController()
        case .log:
            contentVC = LogViewController()
        }

        // Wrap all view controllers in UINavigationController for proper layout
        // This ensures content doesn't display behind the sidebar
        let navController = UINavigationController(rootViewController: contentVC)
        navController.navigationBar.isHidden = true
        setViewController(navController, for: .secondary)
    }

    func selectItem(_ item: SidebarItem) {
        sidebarVC.selectItem(item)
        showDetailViewController(for: item)
    }
}

// Native sidebar using UICollectionView with .sidebar appearance
class SidebarCollectionViewController: UIViewController {
    typealias SelectionHandler = (MainSplitController.SidebarItem) -> Void

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, MainSplitController.SidebarItem>!
    private let selectionHandler: SelectionHandler

    init(selectionHandler: @escaping SelectionHandler) {
        self.selectionHandler = selectionHandler
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureCollectionView()
        configureDataSource()
        applyInitialSnapshot()

        // Select first item by default
        DispatchQueue.main.async {
            let indexPath = IndexPath(item: 0, section: 0)
            self.collectionView.selectItem(at: indexPath, animated: false, scrollPosition: [])
        }
    }

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { _, layoutEnvironment in
            var config = UICollectionLayoutListConfiguration(appearance: .sidebar)
            config.showsSeparators = false
            config.headerMode = .none
            return NSCollectionLayoutSection.list(using: config, layoutEnvironment: layoutEnvironment)
        }

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.backgroundColor = .clear
        view.addSubview(collectionView)
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, MainSplitController.SidebarItem> { cell, indexPath, item in
            var config = cell.defaultContentConfiguration()
            config.text = item.rawValue
            config.image = item.icon
            cell.contentConfiguration = config
        }

        dataSource = UICollectionViewDiffableDataSource<Int, MainSplitController.SidebarItem>(collectionView: collectionView) { collectionView, indexPath, item in
            return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
        }
    }

    private func applyInitialSnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<Int, MainSplitController.SidebarItem>()
        snapshot.appendSections([0])
        snapshot.appendItems(MainSplitController.SidebarItem.allCases, toSection: 0)
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    func selectItem(_ item: MainSplitController.SidebarItem) {
        guard let index = MainSplitController.SidebarItem.allCases.firstIndex(of: item) else { return }
        let indexPath = IndexPath(item: index, section: 0)
        collectionView.selectItem(at: indexPath, animated: true, scrollPosition: [])
    }
}

extension SidebarCollectionViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        selectionHandler(item)
    }
}

// Legacy alias for compatibility
typealias MainTabController = MainSplitController
