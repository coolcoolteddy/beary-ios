import UIKit

// O-2 拆分：生日＋城市初值（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

extension BearyEditProfileViewController {

    /// 生日行显示文案（2026-11-20 17:38 Li 纠正：具体出生日期只在本页显示）：
    /// 有年份显完整年月日，否则只显月日。
    func birthdayFieldText(year: Int?, month: Int?, day: Int?) -> String? {
        guard let month = month, let day = day else { return nil }
        if let year = year { return String(format: NSLocalizedString("editprofile.birthday_full_format", comment: ""), year, month, day) }
        return String(format: NSLocalizedString("timeline.date.month_day", comment: ""), month, day)
    }

    /// 把日期钳制到 1900-01-01–当年 12 月 31 日（最近合法值）。
    func clampedBirthdayDate(_ date: Date) -> Date {
        min(max(date, Self.birthdayMinimumDate), Self.birthdayMaximumDate)
    }

    /// 生日选择器指到当前值（已有生日时指到该日，没选过时保持今天）；
    /// ID 卡表单 textFieldDidBeginEditing 同款。
    func syncBirthdayPickerDate() {
        var components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        if let year = birthdayYear { components.year = year }
        if let month = birthdayMonth, let day = birthdayDay {
            components.month = month
            components.day = day
        }
        if let date = Calendar.current.date(from: components) {
            let clamped = clampedBirthdayDate(date)
            birthdayPicker.date = clamped
            if clamped != date {
                // 超出范围的旧值落到最近合法值（不清空、不报错），字段文案同步跟上。
                let clampedComponents = Calendar.current.dateComponents([.year, .month, .day], from: clamped)
                birthdayYear = clampedComponents.year
                birthdayMonth = clampedComponents.month
                birthdayDay = clampedComponents.day
                birthdayField.text = birthdayFieldText(year: birthdayYear, month: birthdayMonth, day: birthdayDay)
            }
        }
    }

    /// 生日初值补填（签名初值同款口径）：入口没带、本地也没有时，用 /me 回来的
    /// 服务端值补初值；用户已动手改过时不覆盖。
    func fillBirthdayInitialFromMe(_ user: MeUser?) {
        guard !birthdayLoaded, !birthdayEdited else { return }
        guard let month = user?.birthdayMonth, let day = user?.birthdayDay else { return }
        initialBirthdayYear = user?.birthdayYear
        initialBirthdayMonth = month
        initialBirthdayDay = day
        birthdayYear = user?.birthdayYear
        birthdayMonth = month
        birthdayDay = day
        birthdayLoaded = true
        birthdayField.text = birthdayFieldText(year: birthdayYear, month: month, day: day)
        syncBirthdayPickerDate()
    }

    /// 城市行显示文案：三级全选时「国家 · 地区 · 城市」，否则「请选择」
    ///（BearyIDCardData.cityFieldText 同款）。
    func refreshCityButton() {
        if let country = cityCountry, let region = cityRegion, let city = cityCity {
            cityButton.setTitle([country, region, city].joined(separator: " · "), for: .normal)
            cityButton.setTitleColor(BearyColors.ink, for: .normal)
        } else {
            cityButton.setTitle(NSLocalizedString("editprofile.city_select_placeholder", comment: ""), for: .normal)
            cityButton.setTitleColor(BearyColors.gray, for: .normal)
        }
    }

    /// 城市初值补填（生日初值同款口径）：入口没带、本地也没有时，用 /me 回来的
    /// 服务端值补初值；用户已动手改过时不覆盖。
    func fillCityInitialFromMe(_ user: MeUser?) {
        guard !cityLoaded, !cityEdited else { return }
        guard let country = user?.country, let region = user?.region, let city = user?.city else { return }
        initialCountry = country
        initialRegion = region
        initialCity = city
        cityCountry = country
        cityRegion = region
        cityCity = city
        cityLoaded = true
        refreshCityButton()
    }

    @objc func birthdayPickerChanged(_ sender: UIDatePicker) {
        let clamped = clampedBirthdayDate(sender.date)
        if clamped != sender.date { sender.date = clamped }
        let components = Calendar.current.dateComponents([.year, .month, .day], from: clamped)
        birthdayYear = components.year
        birthdayMonth = components.month
        birthdayDay = components.day
        birthdayEdited = true
        birthdayField.text = birthdayFieldText(year: birthdayYear, month: birthdayMonth, day: birthdayDay)
    }

    @objc func birthdayPickerDone() {
        birthdayField.resignFirstResponder()
    }

    @objc func birthdayPickerClear() {
        birthdayYear = nil
        birthdayMonth = nil
        birthdayDay = nil
        birthdayEdited = true
        birthdayField.text = ""
        birthdayField.resignFirstResponder()
    }
}
