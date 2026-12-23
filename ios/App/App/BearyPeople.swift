import UIKit
import Vision
import UserNotifications

// 人物页轻版（2026-12-23 Li 点头）：手动 @ 建档为主，照片认人默认关、
// 只扫日记内照片、本机 Vision 聚组，暗格/上锁永不参与，特征只存本机。
// 入口回顾页照片下无卡片模块；编辑器输入 @ 弹人物选择，插入 @名字，
// 档案提及时间线按正文 @名字 派生关联。

struct BearyPerson: Codable {
    var id: String
    var name: String
    var birthdayMonth: Int?
    var birthdayDay: Int?
    var birthdayYear: Int?
    var reminderOn: Bool
    var createdAt: Int
}

struct BearyFacePhotoRef: Codable, Hashable {
    var entryId: String
    var imageKey: String
}

struct BearyFaceGroup: Codable {
    var id: String
    var personId: String?
    var photos: [BearyFacePhotoRef]
    var featureData: Data?
    var ignored: Bool
}

enum BearyPeopleStore {
    private static let peopleKey = "beary.people.v1"
    private static let scanOnKey = "beary.people.photoRecognition"
    private static let queue = DispatchQueue(label: "beary.people.store")
    /// 人脸组代次：关认人开关／全删时递增。在途扫描开扫时拍下
    /// 代次、写回时比对，过期写整笔丢弃——关开关后在途扫描的
    /// saveGroups 不许把已清的组写回来（与检查点 clearEpoch
    /// 同口径）。代次读写经锁，扫描在后台队列、开关在主线程。
    private static let generationLock = NSLock()
    private static var groupsGeneration = 0

    static var currentGroupsGeneration: Int {
        generationLock.withLock { groupsGeneration }
    }

    static var photoRecognitionOn: Bool {
        get { UserDefaults.standard.bool(forKey: scanOnKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: scanOnKey)
            if !newValue { clearGroups() }
        }
    }

    static func people() -> [BearyPerson] {
        guard let data = UserDefaults.standard.data(forKey: peopleKey),
              let list = try? JSONDecoder().decode([BearyPerson].self, from: data) else { return [] }
        return list
    }

    static func savePeople(_ list: [BearyPerson]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: peopleKey)
        }
    }

    @discardableResult
    static func addPerson(name: String) -> BearyPerson {
        var list = people()
        if let existing = list.first(where: { $0.name == name }) { return existing }
        let person = BearyPerson(id: UUID().uuidString, name: name, birthdayMonth: nil,
                                 birthdayDay: nil, birthdayYear: nil, reminderOn: true,
                                 createdAt: Int(Date().timeIntervalSince1970 * 1000))
        list.append(person)
        savePeople(list)
        return person
    }

    static func updatePerson(_ person: BearyPerson) {
        var list = people()
        if let idx = list.firstIndex(where: { $0.id == person.id }) { list[idx] = person }
        savePeople(list)
        scheduleBirthdayReminder(person)
    }

    static func deletePerson(id: String) {
        savePeople(people().filter { $0.id != id })
        var groups = groups()
        for i in groups.indices where groups[i].personId == id { groups[i].personId = nil }
        saveGroups(groups)
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: ["beary.people.birthday.\(id)"])
    }

    // 人脸组与特征只存本机 Application Support，不同步。
    private static var groupsURL: URL? {
        guard let dir = BearyPaths.appSupport else { return nil }
        return dir.appendingPathComponent("beary-people-face-groups.json")
    }

    static func groups() -> [BearyFaceGroup] {
        guard let url = groupsURL, let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([BearyFaceGroup].self, from: data) else { return [] }
        return list
    }

    /// 存人脸组。generation 为开扫／读组时拍下的代次（扫描路
    /// 必传）；界面即时改组不传、按调用时当前代次。写在串行
    /// 队列里落盘前再比对代次：排队期间关了开关／全删，过期
    /// 写丢弃，不把已清的组写回来。
    static func saveGroups(_ list: [BearyFaceGroup], generation: Int? = nil) {
        guard let url = groupsURL, let data = try? JSONEncoder().encode(list) else { return }
        let expected = generation ?? currentGroupsGeneration
        queue.async {
            guard expected == currentGroupsGeneration else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 清人脸组（关认人开关／全删共用）：先递增代次作废在途
    /// 写，再经同一串行队列同步删文件——排在前面的写先落盘
    /// 再被删、排在后面的过期写被代次挡下，两种时序都不残留。
    /// 文件本就不存在算清净；删失败回 false 给调用方计数。
    @discardableResult
    static func clearGroups() -> Bool {
        generationLock.withLock { groupsGeneration += 1 }
        return queue.sync {
            guard let url = groupsURL,
                  FileManager.default.fileExists(atPath: url.path) else { return true }
            do {
                try FileManager.default.removeItem(at: url)
                return true
            } catch {
                return false
            }
        }
    }

    /// 清除本机数据时的人物全删：人脸组文件＋人物档案键＋生日
    /// 提醒（标题含人名）一并清。认人开关是设置，不在清除范围，
    /// 不动。回 false 表示组文件没删掉，调用方计入失败数。
    @discardableResult
    static func clearAllLocalData() -> Bool {
        let birthdayIds = people().map { "beary.people.birthday.\($0.id)" }
        if !birthdayIds.isEmpty {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: birthdayIds)
            center.removeDeliveredNotifications(withIdentifiers: birthdayIds)
        }
        UserDefaults.standard.removeObject(forKey: peopleKey)
        return clearGroups()
    }

    static func scheduleBirthdayReminder(_ person: BearyPerson) {
        let center = UNUserNotificationCenter.current()
        let identifier = "beary.people.birthday.\(person.id)"
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        guard person.reminderOn, let month = person.birthdayMonth, let day = person.birthdayDay else { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            var comps = DateComponents()
            comps.month = month
            comps.day = day
            comps.hour = 9
            // 提前一天：触发日减一天由日历组件表达，跨月由系统处理不准时
            // 退回生日当天 9 点（轻版口径，档案页明示提前一天提醒）。
            if day > 1 { comps.day = day - 1 }
            let content = UNMutableNotificationContent()
            content.title = person.name
            content.body = NSLocalizedString("people.birthday.reminder_body", comment: "")
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        }
    }

    /// 提及派生：正文含 @名字（编辑器插入）或姓名命中，均算提及；
    /// 只认内容可露档（暗格/上锁/示例/占位不进时间线与照片墙）。
    static func mentions(of person: BearyPerson, in entries: [Entry]) -> [Entry] {
        entries.filter { entry in
            guard entry.isContentExposable else { return false }
            let body = (entry.title ?? "") + "\n" + (entry.content ?? "")
            return body.contains("@" + person.name) || body.contains(person.name)
        }.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    static func visibleEntries() -> [Entry] {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        return BearyDiaryBookStore.visibleLocalEntries(accountId: accountId)
    }
}

// MARK: - 照片认人（默认关，只扫日记内照片）

enum BearyFaceScanner {
    private static var scanning = false

    static func scanIfEnabled(entries: [Entry], completion: @escaping () -> Void) {
        guard BearyPeopleStore.photoRecognitionOn, !scanning else { completion(); return }
        scanning = true
        let refs: [BearyFacePhotoRef] = entries
            .filter { $0.isContentExposable }
            .flatMap { entry in (entry.images ?? []).map { BearyFacePhotoRef(entryId: entry.id ?? "", imageKey: $0) } }
            .filter { !$0.entryId.isEmpty }
        let known = Set(BearyPeopleStore.groups().flatMap { $0.photos })
        let todo = Array(refs.filter { !known.contains($0) }.prefix(200))
        // 开扫拍代次：扫描途中关开关／全删会递增代次，本轮写回
        // 凭旧代次被丢弃，不把已清的人脸组写回来。
        let generation = BearyPeopleStore.currentGroupsGeneration
        scanNext(todo, index: 0, generation: generation) {
            scanning = false
            completion()
        }
    }

    private static func scanNext(_ refs: [BearyFacePhotoRef], index: Int, generation: Int, done: @escaping () -> Void) {
        guard index < refs.count, BearyPeopleStore.photoRecognitionOn else { done(); return }
        let ref = refs[index]
        guard let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) else {
            scanNext(refs, index: index + 1, generation: generation, done: done)
            return
        }
        BearyImageLoader.shared.load(url: url, downsampleToWidth: 640) { image in
            DispatchQueue.global(qos: .utility).async {
                if let image = image, let cg = image.cgImage {
                    process(cgImage: cg, ref: ref, generation: generation)
                }
                DispatchQueue.main.async { scanNext(refs, index: index + 1, generation: generation, done: done) }
            }
        }
    }

    private static func process(cgImage: CGImage, ref: BearyFacePhotoRef, generation: Int) {
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let faces = request.results, !faces.isEmpty else { return }
        // 一张照片多人：只取最大脸进组（轻版，宁拆不并）。
        guard let face = faces.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return }
        let w = CGFloat(cgImage.width), h = CGFloat(cgImage.height)
        let box = face.boundingBox
        let cropRect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h,
                              width: box.width * w, height: box.height * h)
            .insetBy(dx: -box.width * w * 0.25, dy: -box.height * h * 0.25)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard cropRect.width > 24, cropRect.height > 24,
              let cropped = cgImage.cropping(to: cropRect) else { return }
        let printRequest = VNGenerateImageFeaturePrintRequest()
        let printHandler = VNImageRequestHandler(cgImage: cropped, options: [:])
        guard (try? printHandler.perform([printRequest])) != nil,
              let print = printRequest.results?.first as? VNFeaturePrintObservation else { return }
        var groups = BearyPeopleStore.groups()
        var bestIndex: Int?
        var bestDistance: Float = 0.72
        for (i, group) in groups.enumerated() where !group.ignored {
            guard let data = group.featureData,
                  let other = try? NSKeyedUnarchiver.unarchivedObject(
                    ofClass: VNFeaturePrintObservation.self, from: data) else { continue }
            var distance: Float = 0
            if (try? print.computeDistance(&distance, to: other)) != nil, distance < bestDistance {
                bestDistance = distance
                bestIndex = i
            }
        }
        if let idx = bestIndex {
            if !groups[idx].photos.contains(ref) { groups[idx].photos.append(ref) }
        } else {
            let data = try? NSKeyedArchiver.archivedData(withRootObject: print, requiringSecureCoding: true)
            groups.append(BearyFaceGroup(id: UUID().uuidString, personId: nil,
                                         photos: [ref], featureData: data, ignored: false))
        }
        BearyPeopleStore.saveGroups(groups, generation: generation)
    }
}

// MARK: - 回顾页人物模块（无卡片：标题+箭头，内容露出来）

enum BearyPeopleModule {
    static func make(entries: [Entry], width: CGFloat, onTap: @escaping () -> Void) -> UIView {
        let people = BearyPeopleStore.people()
        let unnamed = BearyPeopleStore.groups().filter { $0.personId == nil && !$0.ignored }
        let container = UIView()
        container.frame = CGRect(x: 0, y: 0, width: width, height: 96)
        let title = UILabel()
        title.font = BearyDynamicType.sectionTitleFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = BearyColors.ink
        title.text = NSLocalizedString("people.title", comment: "")
        title.frame = CGRect(x: 20, y: 0, width: width - 64, height: 28)
        container.addSubview(title)
        let chevron = BearyIconImageView.make(
            image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        chevron.frame = CGRect(x: width - 36, y: 6, width: 16, height: 16)
        container.addSubview(chevron)
        // 内容露出来：最近提及的人物首字圆 + 名字横排，未命名组提示起名。
        let sorted = people.sorted { a, b in
            let la = BearyPeopleStore.mentions(of: a, in: entries).first?.createdAt ?? a.createdAt
            let lb = BearyPeopleStore.mentions(of: b, in: entries).first?.createdAt ?? b.createdAt
            return la > lb
        }
        var x: CGFloat = 20
        for person in sorted.prefix(6) {
            let chip = makeAvatarChip(name: person.name)
            chip.frame = CGRect(x: x, y: 36, width: 52, height: 60)
            container.addSubview(chip)
            x += 60
            if x > width - 72 { break }
        }
        if sorted.isEmpty {
            let empty = UILabel()
            empty.font = BearyDynamicType.secondaryFont()
            empty.adjustsFontForContentSizeCategory = true
            empty.textColor = BearyColors.gray
            empty.text = unnamed.isEmpty
                ? NSLocalizedString("people.module.empty", comment: "")
                : String(format: NSLocalizedString("people.module.unnamed_format", comment: ""), unnamed.count)
            empty.frame = CGRect(x: 20, y: 40, width: width - 40, height: 24)
            container.addSubview(empty)
        } else if !unnamed.isEmpty {
            let hint = UILabel()
            hint.font = BearyDynamicType.captionFont()
            hint.adjustsFontForContentSizeCategory = true
            hint.textColor = BearyColors.orange
            hint.text = String(format: NSLocalizedString("people.module.unnamed_format", comment: ""), unnamed.count)
            hint.frame = CGRect(x: 20, y: 96 - 20, width: width - 40, height: 18)
            container.addSubview(hint)
            container.frame.size.height = 116
        }
        let button = UIButton(type: .custom)
        button.frame = container.bounds
        button.accessibilityLabel = NSLocalizedString("people.title", comment: "")
        button.addAction(UIAction { _ in onTap() }, for: .touchUpInside)
        button.bearyAddPressFeedback()
        container.addSubview(button)
        return container
    }

    static func makeAvatarChip(name: String) -> UIView {
        let chip = UIView()
        let circle = UIView()
        circle.backgroundColor = BearyColors.surface2
        circle.frame = CGRect(x: 4, y: 0, width: 44, height: 44)
        circle.layer.cornerRadius = circle.bounds.height / 2
        chip.addSubview(circle)
        let initial = UILabel()
        initial.font = BearyDynamicType.cardTitleFont()
        initial.adjustsFontForContentSizeCategory = true
        initial.textColor = BearyColors.ink
        initial.textAlignment = .center
        initial.text = String(name.prefix(1))
        initial.frame = circle.bounds
        circle.addSubview(initial)
        let label = UILabel()
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.text = name
        label.frame = CGRect(x: 0, y: 46, width: 52, height: 16)
        chip.addSubview(label)
        return chip
    }
}

// MARK: - 人物列表

final class BearyPeopleListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private var entries: [Entry] = []
    private var people: [BearyPerson] = []
    private var unnamed: [BearyFaceGroup] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        title = NSLocalizedString("people.title", comment: "")
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .add, target: self, action: #selector(addPersonTapped))
        // 全屏呈现无下滑关闭：左上玻璃圆关闭钮（无它进了出不来）。
        let closeButton = BearyButton.closeButton()
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        navigationItem.leftBarButtonItem = UIBarButtonItem(customView: closeButton)
        tableView.backgroundColor = BearyColors.bg
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    /// 只刷数据与表格，不触发扫描。扫描完成回调只能调它：
    /// scanIfEnabled 在认人关/扫描中/无待扫时同步回调 completion，
    /// 回调若再调 reload 会 reload→scan→completion→reload 无限递归栈溢出（154 真机闪退）。
    private func refresh() {
        entries = BearyPeopleStore.visibleEntries()
        people = BearyPeopleStore.people().sorted { a, b in
            let la = BearyPeopleStore.mentions(of: a, in: entries).first?.createdAt ?? a.createdAt
            let lb = BearyPeopleStore.mentions(of: b, in: entries).first?.createdAt ?? b.createdAt
            return la > lb
        }
        unnamed = BearyPeopleStore.groups().filter { $0.personId == nil && !$0.ignored }
        tableView.reloadData()
    }

    private func reload() {
        refresh()
        BearyFaceScanner.scanIfEnabled(entries: entries) { [weak self] in self?.refresh() }
    }

    @objc private func addPersonTapped() {
        promptName(title: NSLocalizedString("people.add.title", comment: "")) { [weak self] name in
            guard let name = name, !name.isEmpty else { return }
            BearyPeopleStore.addPerson(name: name)
            self?.reload()
        }
    }

    func promptName(title: String, done: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = NSLocalizedString("people.name.placeholder", comment: "") }
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel) { _ in done(nil) })
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default) { _ in
            done(alert.textFields?.first?.text?.trimmingCharacters(in: .whitespaces))
        })
        present(alert, animated: true)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 3 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return unnamed.count
        case 1: return max(people.count, 1)
        default: return 1
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = BearyColors.bg
        cell.textLabel?.font = BearyDynamicType.secondaryFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        cell.detailTextLabel?.font = BearyDynamicType.captionFont()
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = BearyColors.gray
        switch indexPath.section {
        case 0:
            let group = unnamed[indexPath.row]
            cell.textLabel?.text = NSLocalizedString("people.unnamed.title", comment: "")
            cell.detailTextLabel?.text = String(
                format: NSLocalizedString("people.unnamed.photos_format", comment: ""), group.photos.count)
            cell.accessoryType = .disclosureIndicator
            if let ref = group.photos.first,
               let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) {
                BearyImageLoader.shared.load(url: url, downsampleToWidth: 120) { image in
                    DispatchQueue.main.async { cell.imageView?.image = image; cell.setNeedsLayout() }
                }
            }
        case 1:
            if people.isEmpty {
                cell.textLabel?.text = NSLocalizedString("people.empty", comment: "")
                cell.selectionStyle = .none
            } else {
                let person = people[indexPath.row]
                let mentions = BearyPeopleStore.mentions(of: person, in: entries)
                cell.textLabel?.text = person.name
                cell.detailTextLabel?.text = mentions.isEmpty
                    ? NSLocalizedString("people.no_mentions", comment: "")
                    : String(format: NSLocalizedString("people.mentions_format", comment: ""), mentions.count)
                cell.accessoryType = .disclosureIndicator
            }
        default:
            cell.textLabel?.text = NSLocalizedString("people.recognition.title", comment: "")
            cell.detailTextLabel?.text = NSLocalizedString("people.recognition.detail", comment: "")
            cell.detailTextLabel?.numberOfLines = 0
            let toggle = UISwitch()
            toggle.isOn = BearyPeopleStore.photoRecognitionOn
            toggle.addTarget(self, action: #selector(recognitionToggled(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            cell.selectionStyle = .none
        }
        return cell
    }

    @objc private func recognitionToggled(_ sender: UISwitch) {
        BearyPeopleStore.photoRecognitionOn = sender.isOn
        reload()
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            let group = unnamed[indexPath.row]
            promptName(title: NSLocalizedString("people.unnamed.name_title", comment: "")) { [weak self] name in
                guard let name = name, !name.isEmpty else { return }
                let person = BearyPeopleStore.addPerson(name: name)
                var groups = BearyPeopleStore.groups()
                if let idx = groups.firstIndex(where: { $0.id == group.id }) {
                    groups[idx].personId = person.id
                }
                BearyPeopleStore.saveGroups(groups)
                self?.reload()
            }
        } else if indexPath.section == 1, !people.isEmpty {
            let detail = BearyPersonDetailViewController(person: people[indexPath.row], entries: entries)
            navigationController?.pushViewController(detail, animated: true)
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        if indexPath.section == 0 {
            let group = unnamed[indexPath.row]
            let ignore = UIContextualAction(style: .normal, title: NSLocalizedString("people.group.ignore", comment: "")) { [weak self] _, _, done in
                var groups = BearyPeopleStore.groups()
                if let idx = groups.firstIndex(where: { $0.id == group.id }) { groups[idx].ignored = true }
                BearyPeopleStore.saveGroups(groups)
                self?.reload()
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [ignore])
        }
        if indexPath.section == 1, !people.isEmpty {
            let person = people[indexPath.row]
            let delete = UIContextualAction(style: .destructive, title: NSLocalizedString("people.delete", comment: "")) { [weak self] _, _, done in
                BearyPeopleStore.deletePerson(id: person.id)
                self?.reload()
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [delete])
        }
        return nil
    }
}

// MARK: - 人物档案

final class BearyPersonDetailViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var person: BearyPerson
    private let entries: [Entry]
    private let tableView = UITableView(frame: .zero, style: .plain)

    init(person: BearyPerson, entries: [Entry]) {
        self.person = person
        self.entries = entries
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var mentions: [Entry] { BearyPeopleStore.mentions(of: person, in: entries) }
    private var groups: [BearyFaceGroup] {
        BearyPeopleStore.groups().filter { $0.personId == person.id && !$0.ignored }
    }
    private var photoRefs: [BearyFacePhotoRef] {
        var refs = groups.flatMap { $0.photos }
        for entry in mentions {
            for key in entry.images ?? [] {
                let ref = BearyFacePhotoRef(entryId: entry.id ?? "", imageKey: key)
                if !refs.contains(ref) { refs.append(ref) }
            }
        }
        return refs
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        title = person.name
        tableView.backgroundColor = BearyColors.bg
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func numberOfSections(in tableView: UITableView) -> Int { 4 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 3
        case 1: return photoRefs.isEmpty ? 1 : 1
        case 2: return max(mentions.count, 1)
        default: return groups.isEmpty ? 1 : 3
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 1: return NSLocalizedString("people.detail.photos", comment: "")
        case 2: return NSLocalizedString("people.detail.timeline", comment: "")
        default: return nil
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.backgroundColor = BearyColors.bg
        cell.textLabel?.font = BearyDynamicType.secondaryFont()
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.textColor = BearyColors.ink
        cell.detailTextLabel?.font = BearyDynamicType.captionFont()
        cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        cell.detailTextLabel?.textColor = BearyColors.gray
        cell.selectionStyle = .none
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            cell.textLabel?.text = person.name
            cell.detailTextLabel?.text = mentions.first.map {
                String(format: NSLocalizedString("people.detail.last_mention_format", comment: ""),
                       Self.dateText($0.createdAt))
            } ?? NSLocalizedString("people.no_mentions", comment: "")
        case (0, 1):
            cell.textLabel?.text = NSLocalizedString("people.birthday.title", comment: "")
            if let m = person.birthdayMonth, let d = person.birthdayDay {
                cell.detailTextLabel?.text = String(
                    format: NSLocalizedString("people.birthday.value_format", comment: ""), m, d)
            } else {
                cell.detailTextLabel?.text = NSLocalizedString("people.birthday.unset", comment: "")
            }
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case (0, 2):
            cell.textLabel?.text = NSLocalizedString("people.birthday.reminder", comment: "")
            let toggle = UISwitch()
            toggle.isOn = person.reminderOn
            toggle.addTarget(self, action: #selector(reminderToggled(_:)), for: .valueChanged)
            cell.accessoryView = toggle
        case (1, _):
            if photoRefs.isEmpty {
                cell.textLabel?.text = NSLocalizedString("people.detail.no_photos", comment: "")
            } else {
                cell.textLabel?.text = String(
                    format: NSLocalizedString("people.detail.photos_format", comment: ""), photoRefs.count)
                let strip = makePhotoStrip()
                strip.frame = CGRect(x: 16, y: 44, width: tableView.bounds.width - 32, height: 76)
                cell.contentView.addSubview(strip)
            }
        case (2, _):
            if mentions.isEmpty {
                cell.textLabel?.text = NSLocalizedString("people.no_mentions", comment: "")
            } else {
                let entry = mentions[indexPath.row]
                cell.textLabel?.text = Self.dateText(entry.createdAt)
                cell.detailTextLabel?.text = (entry.title?.isEmpty == false ? entry.title : entry.content)
                cell.detailTextLabel?.numberOfLines = 2
            }
        case (3, 0) where groups.isEmpty:
            cell.textLabel?.text = NSLocalizedString("people.group.none", comment: "")
        case (3, 0):
            cell.textLabel?.text = NSLocalizedString("people.group.merge", comment: "")
            cell.selectionStyle = .default
        case (3, 1):
            cell.textLabel?.text = NSLocalizedString("people.group.split", comment: "")
            cell.selectionStyle = .default
        default:
            cell.textLabel?.text = NSLocalizedString("people.group.not_this_person", comment: "")
            cell.selectionStyle = .default
        }
        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if indexPath.section == 1, !photoRefs.isEmpty { return 132 }
        return UITableView.automaticDimension
    }

    private func makePhotoStrip() -> UIView {
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        var x: CGFloat = 0
        for ref in photoRefs.prefix(12) {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = BearyCorners.small
            imageView.backgroundColor = BearyColors.surface2
            imageView.frame = CGRect(x: x, y: 0, width: 76, height: 76)
            scroll.addSubview(imageView)
            if let url = BearyImageURLs.imageURL(key: ref.imageKey, thumb: true) {
                BearyImageLoader.shared.load(url: url, downsampleToWidth: 240) { image in
                    DispatchQueue.main.async { imageView.image = image }
                }
            }
            x += 84
        }
        scroll.contentSize = CGSize(width: x, height: 76)
        return scroll
    }

    @objc private func reminderToggled(_ sender: UISwitch) {
        person.reminderOn = sender.isOn
        BearyPeopleStore.updatePerson(person)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0, indexPath.row == 1 {
            pickBirthday()
        } else if indexPath.section == 3, !groups.isEmpty {
            switch indexPath.row {
            case 0: mergeGroups()
            case 1: splitGroups()
            default: removeFirstPhotoFromGroups()
            }
            tableView.reloadData()
        }
    }

    private func pickBirthday() {
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .wheels
        let alert = UIAlertController(title: NSLocalizedString("people.birthday.title", comment: ""),
                                      message: Array(repeating: "", count: 9).joined(separator: "\n"), preferredStyle: .actionSheet)
        picker.frame = CGRect(x: 0, y: 44, width: alert.view.bounds.width - 16, height: 180)
        alert.view.addSubview(picker)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default) { [weak self] _ in
            guard let self = self else { return }
            let comps = Calendar.current.dateComponents([.year, .month, .day], from: picker.date)
            self.person.birthdayYear = comps.year
            self.person.birthdayMonth = comps.month
            self.person.birthdayDay = comps.day
            BearyPeopleStore.updatePerson(self.person)
            self.tableView.reloadData()
        })
        if let pop = alert.popoverPresentationController {
            pop.sourceView = view
            pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        }
        present(alert, animated: true)
    }

    private func mergeGroups() {
        var all = BearyPeopleStore.groups()
        let mine = all.filter { $0.personId == person.id && !$0.ignored }
        guard mine.count > 1, let first = mine.first else { return }
        var merged = first
        for group in mine.dropFirst() {
            for photo in group.photos where !merged.photos.contains(photo) { merged.photos.append(photo) }
        }
        all.removeAll { $0.personId == person.id && !$0.ignored }
        all.append(merged)
        BearyPeopleStore.saveGroups(all)
    }

    private func splitGroups() {
        var all = BearyPeopleStore.groups()
        let mine = all.filter { $0.personId == person.id && !$0.ignored }
        all.removeAll { $0.personId == person.id && !$0.ignored }
        for group in mine {
            for photo in group.photos {
                all.append(BearyFaceGroup(id: UUID().uuidString, personId: person.id,
                                          photos: [photo], featureData: group.featureData, ignored: false))
            }
        }
        BearyPeopleStore.saveGroups(all)
    }

    private func removeFirstPhotoFromGroups() {
        var all = BearyPeopleStore.groups()
        guard let idx = all.firstIndex(where: { $0.personId == person.id && !$0.ignored && !$0.photos.isEmpty })
        else { return }
        let removed = all[idx].photos.removeFirst()
        all.append(BearyFaceGroup(id: UUID().uuidString, personId: nil,
                                  photos: [removed], featureData: nil, ignored: false))
        BearyPeopleStore.saveGroups(all)
    }

    static func dateText(_ millis: Int?) -> String {
        guard let millis = millis else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }
}
