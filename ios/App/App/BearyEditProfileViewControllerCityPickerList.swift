import UIKit

// O-2 拆分：城市级联选择器列表（UITableViewDataSource/Delegate）（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

// MARK: - 城市级联选择器列表（引导表单同款：当前级打勾、未到末级带右箭头）

extension BearyEditProfileViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return cityPickerRows().count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "BearyEditProfileCityPickerCell", for: indexPath)
        let rows = cityPickerRows()
        guard indexPath.row < rows.count else { return cell }
        let name = rows[indexPath.row]
        cell.textLabel?.font = BearyDynamicType.fieldFont()
        cell.textLabel?.textColor = BearyColors.ink
        cell.textLabel?.text = name
        cell.backgroundColor = BearyColors.bg
        cell.selectionStyle = .none
        let isCurrent = cityPickerCurrentSelection() == name
        if isCurrent {
            let checkImage = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 18))
            checkImage.tintColor = BearyColors.deepOrangeText
            checkImage.contentMode = .scaleAspectFit
            checkImage.translatesAutoresizingMaskIntoConstraints = false
            checkImage.widthAnchor.constraint(equalToConstant: 18).isActive = true
            checkImage.heightAnchor.constraint(equalToConstant: 18).isActive = true
            cell.accessoryView = checkImage
        } else if cityPickerLevel < 2 {
            let chevronImage = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 14))
            chevronImage.tintColor = BearyColors.gray
            chevronImage.contentMode = .scaleAspectFit
            chevronImage.translatesAutoresizingMaskIntoConstraints = false
            chevronImage.widthAnchor.constraint(equalToConstant: 14).isActive = true
            chevronImage.heightAnchor.constraint(equalToConstant: 14).isActive = true
            cell.accessoryView = chevronImage
        } else {
            cell.accessoryView = nil
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let rows = cityPickerRows()
        guard indexPath.row < rows.count else { return }
        let name = rows[indexPath.row]
        switch cityPickerLevel {
        case 0:
            cityCountry = name
            cityRegion = nil
            cityCity = nil
            cityEdited = true
            cityPickerLevel = 1
            refreshCityPicker()
        case 1:
            cityRegion = name
            cityCity = nil
            cityEdited = true
            cityPickerLevel = 2
            refreshCityPicker()
        default:
            cityCity = name
            cityEdited = true
            refreshCityButton()
            showCityPicker(false)
        }
    }
}
