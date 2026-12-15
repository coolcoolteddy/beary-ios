import UIKit
import MapKit
import CoreLocation

// O-2 拆分：导航栏不透明＋状态／失败态（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    func applyOpaqueNavigationBar() {
        guard let navigationBar = navigationController?.navigationBar else { return }
        guard savedNavBarStandardAppearance == nil else { return }
        savedNavBarStandardAppearance = navigationBar.standardAppearance
        savedNavBarScrollEdgeAppearance = navigationBar.scrollEdgeAppearance
        savedNavBarCompactAppearance = navigationBar.compactAppearance
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = BearyColors.bg
        navigationBar.standardAppearance = appearance
        navigationBar.scrollEdgeAppearance = appearance
        navigationBar.compactAppearance = appearance
    }

    func restoreNavigationBarAppearance() {
        guard let navigationBar = navigationController?.navigationBar else { return }
        guard let standard = savedNavBarStandardAppearance else { return }
        navigationBar.standardAppearance = standard
        navigationBar.scrollEdgeAppearance = savedNavBarScrollEdgeAppearance
        navigationBar.compactAppearance = savedNavBarCompactAppearance
        savedNavBarStandardAppearance = nil
        savedNavBarScrollEdgeAppearance = nil
        savedNavBarCompactAppearance = nil
    }

    /// 身份变化时立即撤下旧身份地图数据（R15 P1-3）：先清旧标记、列表
    /// 和选中项，地图外框保留，再用新身份重拉。旧标记不等新一轮拉取
    /// 成功走到 regroupAndGeocode() 才消失；拉取失败也不留旧身份数据——
    /// 本函数已先清空 allEntries／groups，fetchEntriesPage“已有数据时
    /// 网络失败不清空地图”的口径（:355–363）在此路径下无旧数据可保留，
    /// 失败即走空态失败页。切账号先取消旧身份在途的编码：重拉完成前
    /// 旧回调不得写回新身份的页面。
    func clearMapDataForIdentityChange() {
        cancelGeocoding()
        mapView.removeAnnotations(mapView.annotations)
        allEntries = []
        groups = []
        unlocatedGroups = []
        transientFailedGroups = []
        selectedGroup = nil
        geocodeCache.removeAll()
        districtLocaleNamesCache.removeAll()
        groupDisplayNames.removeAll()
        locatedCoordinates.removeAll()
        clusterAnnotations.removeAll()
        pendingAnnotationFadeIds.removeAll()
        groupHierarchies.removeAll()
        hierarchyResolveAttempted.removeAll()
        lastClusterRawLevel = nil
        selectedEntryDisplayLines.removeAll()
        didInitialGeocode = false
        didCenterOnUserLocation = false
        failureStateView.isHidden = true
        fetchFailedWithData = false
        isLoadingEntries = true
        updateMapFooter()
        statusLabel.text = ""
        tableView.reloadData()
        refreshListSheetSizing()
    }

    /// 取消当前轮地理编码并换代，返回新代次。重算与切账号入口共用。
    @discardableResult
    func cancelGeocoding() -> Int {
        geocodeGeneration += 1
        activeGeocoder?.cancelGeocode()
        activeGeocoder = nil
        return geocodeGeneration
    }

    @objc func didTapClose() {
        dismiss(animated: BearyMotion.animated(true))
    }

    /// push 路悬浮返回钮：pop 回上一页（仅 push 栈内有效，根页路不走这里）。
    @objc func didTapPushedBack() {
        navigationController?.popViewController(animated: BearyMotion.animated(true))
    }

    /// 116 数据填入动效：状态文案变化时只淡入该 label 本身（alpha
    /// 0→1、0.26s，不动 transform／布局、不重建节点、不缩放弹一下）；
    /// 同值不赋值不重播；减动效或未进窗口时直设终值。失败视图由
    /// 隐藏变可见时只淡入视图本身。地图大头针为 MapKit 渲染元素，
    /// 不走本口径（见 PR 说明）。
    func setStatusTextFaded(_ text: String) {
        BearyLabelFade.setText(text, on: statusLabel, duration: BearyMotion.normal)
    }

    // 失败页显隐走 BearyStateView 自身的 isHidden 淡入淡出（0.2s、减动效直显），
    // 不再另做 alpha 手动淡入；隐藏时同样走组件淡出（此前为立即隐藏）。
    func showFailureState() {
        failureStateView.isHidden = false
        // 失败页须看得见：sheet 盖住地图中部时先收起它，取数成功后补弹。
        if presentedViewController === listSheetViewController {
            listSheetDismissedForFailure = true
            dismiss(animated: BearyMotion.animated(true))
        }
    }

    @objc func didTapRetry() {
        failureStateView.isHidden = true
        fetchAllEntries()
    }

    /// sheet 内状态行重试：与列表底部脚部重试同款入口（从中断处续拉，
    /// 不动地图视角与列表偏移；无游标的首页面失败时从头重拉）。
    @objc func statusRetryTapped() {
        loadMoreEntries()
    }
}
