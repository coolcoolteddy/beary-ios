import UIKit

// O-2 拆分：城市级联选择器（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    // MARK: - 城市级联选择器（引导表单同款，内嵌在本页）

    func buildCityPicker() {
        cityPickerContainer.translatesAutoresizingMaskIntoConstraints = false
        cityPickerContainer.backgroundColor = BearyColors.bg
        cityPickerContainer.isHidden = true
        view.addSubview(cityPickerContainer)
        NSLayoutConstraint.activate([
            cityPickerContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            cityPickerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cityPickerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cityPickerContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 抓手。
        let grabber = UIView()
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.backgroundColor = BearyColors.line
        grabber.layer.cornerRadius = Self.cityPickerGrabberHeight / 2
        cityPickerContainer.addSubview(grabber)
        NSLayoutConstraint.activate([
            grabber.widthAnchor.constraint(equalToConstant: 40),
            grabber.heightAnchor.constraint(equalToConstant: Self.cityPickerGrabberHeight),
            grabber.centerXAnchor.constraint(equalTo: cityPickerContainer.centerXAnchor),
            grabber.topAnchor.constraint(equalTo: cityPickerContainer.topAnchor, constant: 10),
        ])
        // 返回。
        let backButton = UIButton(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.addTarget(self, action: #selector(cityPickerBackTapped), for: .touchUpInside)
        backButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        cityPickerContainer.addSubview(backButton)
        NSLayoutConstraint.activate([
            backButton.leadingAnchor.constraint(equalTo: cityPickerContainer.leadingAnchor, constant: 8),
            backButton.topAnchor.constraint(equalTo: cityPickerContainer.topAnchor, constant: 22),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 标题＋面包屑。
        cityPickerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        cityPickerTitleLabel.font = BearyDynamicType.pageTitleFont()
        cityPickerTitleLabel.textColor = BearyColors.ink
        cityPickerTitleLabel.textAlignment = .center
        cityPickerContainer.addSubview(cityPickerTitleLabel)
        cityPickerCrumbLabel.translatesAutoresizingMaskIntoConstraints = false
        cityPickerCrumbLabel.font = BearyDynamicType.secondaryFont()
        cityPickerCrumbLabel.textColor = BearyColors.gray
        cityPickerCrumbLabel.textAlignment = .center
        cityPickerContainer.addSubview(cityPickerCrumbLabel)
        NSLayoutConstraint.activate([
            cityPickerTitleLabel.topAnchor.constraint(equalTo: cityPickerContainer.topAnchor, constant: 28),
            cityPickerTitleLabel.centerXAnchor.constraint(equalTo: cityPickerContainer.centerXAnchor),
            cityPickerCrumbLabel.topAnchor.constraint(equalTo: cityPickerTitleLabel.bottomAnchor, constant: 4),
            cityPickerCrumbLabel.centerXAnchor.constraint(equalTo: cityPickerContainer.centerXAnchor),
            cityPickerCrumbLabel.leadingAnchor.constraint(greaterThanOrEqualTo: cityPickerContainer.leadingAnchor, constant: 60),
            cityPickerCrumbLabel.trailingAnchor.constraint(equalTo: cityPickerContainer.trailingAnchor, constant: -60),
        ])
        // 列表（最高 46vh，可滚动）。
        cityPickerTableView.translatesAutoresizingMaskIntoConstraints = false
        cityPickerTableView.dataSource = self
        cityPickerTableView.delegate = self
        cityPickerTableView.rowHeight = 50
        cityPickerTableView.separatorColor = BearyColors.line
        cityPickerTableView.separatorInset = .zero
        cityPickerTableView.showsVerticalScrollIndicator = false
        cityPickerTableView.backgroundColor = BearyColors.bg
        cityPickerTableView.register(UITableViewCell.self, forCellReuseIdentifier: "BearyEditProfileCityPickerCell")
        cityPickerContainer.addSubview(cityPickerTableView)
        let tableHeight = NSLayoutConstraint(item: cityPickerTableView, attribute: .height, relatedBy: .equal, toItem: nil, attribute: .notAnAttribute, multiplier: 1, constant: 200)
        cityPickerTableHeightConstraint = tableHeight
        NSLayoutConstraint.activate([
            cityPickerTableView.topAnchor.constraint(equalTo: cityPickerCrumbLabel.bottomAnchor, constant: 16),
            cityPickerTableView.leadingAnchor.constraint(equalTo: cityPickerContainer.leadingAnchor, constant: 24),
            cityPickerTableView.trailingAnchor.constraint(equalTo: cityPickerContainer.trailingAnchor, constant: -24),
            cityPickerTableView.bottomAnchor.constraint(lessThanOrEqualTo: cityPickerContainer.bottomAnchor, constant: -20),
            tableHeight,
        ])
    }

    @objc func cityButtonTapped() {
        // 冻结期纵深防御：按钮已禁用，万一经其他路径触发仍直接拦住。
        guard !isSaving else { return }
        view.endEditing(true)
        cityPickerLevel = 0
        showCityPicker(true)
    }

    @objc func cityPickerBackTapped() {
        if cityPickerLevel == 0 {
            showCityPicker(false)
        } else {
            cityPickerLevel -= 1
            refreshCityPicker()
        }
    }

    func showCityPicker(_ show: Bool) {
        cityPickerShowing = show
        if show {
            refreshCityPicker()
            cityPickerContainer.isHidden = false
            cityPickerContainer.alpha = 0
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0) {
                self.cityPickerContainer.alpha = 1
            }
        } else {
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.micro : 0, animations: {
                self.cityPickerContainer.alpha = 0
            }, completion: { _ in
                self.cityPickerContainer.isHidden = true
                self.cityPickerContainer.alpha = 1
            })
        }
    }

    func cityPickerRows() -> [String] {
        switch cityPickerLevel {
        case 0:
            return BearyCityData.countries.map { $0.name }
        case 1:
            guard let countryName = cityCountry else { return [] }
            guard let country = BearyCityData.countries.first(where: { $0.name == countryName }) else { return [] }
            return country.regions.map { $0.name }
        default:
            guard let countryName = cityCountry, let regionName = cityRegion else { return [] }
            guard let country = BearyCityData.countries.first(where: { $0.name == countryName }) else { return [] }
            guard let region = country.regions.first(where: { $0.name == regionName }) else { return [] }
            return region.cities
        }
    }

    func cityPickerCurrentSelection() -> String? {
        switch cityPickerLevel {
        case 0: return cityCountry
        case 1: return cityRegion
        default: return cityCity
        }
    }

    func refreshCityPicker() {
        switch cityPickerLevel {
        case 0:
            cityPickerTitleLabel.text = NSLocalizedString("editprofile.city_choose_country", comment: "")
            cityPickerCrumbLabel.text = ""
        case 1:
            cityPickerTitleLabel.text = NSLocalizedString("editprofile.city_choose_region", comment: "")
            cityPickerCrumbLabel.text = cityCountry ?? ""
        default:
            cityPickerTitleLabel.text = NSLocalizedString("editprofile.city_choose_city", comment: "")
            if let country = cityCountry, let region = cityRegion {
                cityPickerCrumbLabel.text = [country, region].joined(separator: " · ")
            } else {
                cityPickerCrumbLabel.text = ""
            }
        }
        let rows = cityPickerRows()
        let maxListHeight = UIScreen.main.bounds.height * 0.46
        let listHeight = min(CGFloat(rows.count) * 50, maxListHeight)
        cityPickerTableHeightConstraint?.constant = max(listHeight, 50)
        cityPickerTableView.reloadData()
        cityPickerTableView.setContentOffset(.zero, animated: false)
    }
}
