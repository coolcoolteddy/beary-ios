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

    /// Withdraw the old presentation before scheduling any replacement read.
    func clearMapDataForIdentityChange() {
        allEntries = []
        guard isViewLoaded else { return }
        mapLookups.cancel()
        mapLookups = mapSource.makeMapLookups()
        loadGeneration += 1
        cancelGeocoding()
        clearMapReturnContext()
        fetchCollected = []
        fetchResumeBefore = nil
        fetchResumeBeforeId = nil
        fetchResumePage = 1
        fetchInterrupted = false
        fetchCapped = false
        isLoadingMore = false
        pendingGeocodeGroupIds.removeAll()
        regionBeforeFirstGeocode = nil
        mapView.isHidden = true
        tableView.isHidden = true
        tableView.tableFooterView = nil
        for cell in tableView.visibleCells {
            cell.contentConfiguration = nil
            cell.accessibilityLabel = nil
        }
        groups = []
        unlocatedGroups = []
        transientFailedGroups = []
        selectedGroup = nil
        geocodeCache.removeAll()
        districtLocaleNamesCache.removeAll()
        groupDisplayNames.removeAll()
        locatedCoordinates.removeAll()
        for annotation in mapView.annotations {
            if let marker = mapView.view(for: annotation) as? MKMarkerAnnotationView {
                marker.glyphText = nil
                marker.accessibilityLabel = nil
            }
        }
        for pin in clusterAnnotations.values {
            pin.memberGroupIds = []
            pin.groupId = ""
            pin.clusterId = ""
            pin.totalCount = 0
            pin.title = nil
            pin.subtitle = nil
        }
        clusterAnnotations.removeAll()
        mapView.removeAnnotations(mapView.annotations)
        mapView.setVisibleMapRect(.world, animated: false)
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
        cancelLocalSearch?()
        cancelLocalSearch = nil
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
