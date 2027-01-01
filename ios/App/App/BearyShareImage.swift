import UIKit

// ===== 分享成图 v11（2026-12-10 Li 定版）=====
// 详情页 ⋯ 菜单「保存为图片」：先开开关页（头像昵称／水印每次默认关、本次临时，
// 日期记住上次选择），
// 点「分享图片」后离屏 3 倍渲染、走系统分享；免费，不走 Plus 门。
// 版式见 ~/workspace/tmp-checks/share-image-v9/preview-v11.html（mock，只看版式与颜色）：
// 简洁、无白卡片；颜色按 App 详情页 token（BearyColors.bg/ink/gray，深色跟系统走）；
// 顶部头像＋昵称一行（首字母占位圆），下面日期、标题 18pt 粗体、正文 17pt／行距 pitch 字号×1.41；
// 有图的日记照片放标题下面；右下角官方大写 Beary logo；不加品牌句、不加互动按钮；
// 图片合成不得非等比拉伸；画布高度跟内容走、卡片顶部对齐；长文出长图。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

/// 分享成图度量（裸数值一律收这里，不散落各处；数值取自 preview-v11）。
private enum BearyShareImageMetrics {
    /// 成图画布宽（iPhone 标准宽，与预览同值）。
    static let canvasWidth: CGFloat = 393
    /// 左右边距。
    static let horizontalMargin: CGFloat = 24
    /// 顶边距。
    static let topInset: CGFloat = 28
    /// 底边距。
    static let bottomInset: CGFloat = 40
    /// 头行到标题的间距。
    static let headerTitleGap: CGFloat = 16
    /// 标题到照片／正文的间距。
    static let titleContentGap: CGFloat = BearySpace.sm
    /// 照片到正文的间距。
    static let photoBodyGap: CGFloat = 12
    /// 正文到 logo 的间距。
    static let bodyLogoGap: CGFloat = 28
    /// 正文段间距（预览段落之间 18）。
    static let bodyParagraphSpacing: CGFloat = 18
    /// 头像直径。
    static let avatarDiameter: CGFloat = 36
    /// 头像与名字列的间距。
    static let avatarNameGap: CGFloat = 10
    /// 名字行与日期行的间距。
    static let nameDateGap: CGFloat = 2
    /// logo 宽（预览 120；官方 logo 原图 620×220，等比缩）。
    static let logoWidth: CGFloat = 120
    /// 照片圆角（App 图片条同值）。
    static let photoCornerRadius: CGFloat = 12
    /// 照片之间的间距。
    static let photoGap: CGFloat = 12
    /// 照片最多张数（详情图片条同上限）。
    static let maxPhotos: Int = 9
    /// 离屏渲染倍率。
    static let renderScale: CGFloat = 3
    /// 成图像素高上限（polish-p2-22）：长文＋9 图 3 倍渲染像素高可达数万、
    /// 超系统单图纹理上限后渲染失败；超限时按比例降倍率保完整图，
    /// 不截断、不只报保存失败。
    static let maxPixelHeight: CGFloat = 16384
    /// 缺图补下载等待上限（秒，opt-A17）：超时按现有缓存继续，
    /// 不让一次卡死的下载堵死分享。
    static let missingPhotoDownloadTimeout: TimeInterval = 15
    /// 分享钮高（BearyButton primaryPill 同档）。
    static let shareButtonHeight: CGFloat = BearySheetChrome.listRowMinHeight
    /// 开关页实时预览高（aspectFit，长图等比缩进此高，不裁剪）。
    static let previewHeight: CGFloat = 300
    /// polish-p2-18: fixed canvas font sizes, no Dynamic Type scaling.
    static let titleFontSize: CGFloat = 18
    static let bodyFontSize: CGFloat = 17
    static let authorFontSize: CGFloat = 15
    static let secondaryFontSize: CGFloat = 13
    static let initialFontSize: CGFloat = 17
}

/// 分享成图开关（2026-12-20 Li 定）：头像昵称每次打开默认关、本次临时，
/// 不落盘、不记本篇，关掉重开回关；水印跟作者开关（作者关时水印跟关且
/// 置灰不可单独开，作者开时水印跟开、之后可再单独关）；日期照旧记住
/// 上次选择（opt-A18，只日期落盘）。
struct BearyShareImageOptions {
    var showAuthor = false
    var showDate = true
    var showLogo = false

    /// 旧版三开关共用落盘的作者／水印 key：新版不再写，只作老用户判定
    /// （旧版拨任一开关都会把三 key 一起写下，有其一即此前拨过分享开关；
    /// 日期 key 新版仍在写，不能拿它判老用户，否则新用户拨一次日期
    /// 下次打开会被误判）。从未拨过开关的老用户与新用户无存值可分，
    /// 不出现提示。
    private static let legacyAuthorKey = "beary.shareImage.showAuthor"
    private static let legacyLogoKey = "beary.shareImage.showLogo"
    private static let dateKey = "beary.shareImage.showDate"
    private static let authorDefaultHintShownKey = "beary.shareImage.authorDefaultHintShown"

    /// 老用户首次打开分享页才出现一次的默认变化轻提示；新用户不出现。
    static var shouldShowAuthorDefaultHint: Bool {
        let defaults = UserDefaults.standard
        let isLegacyUser = defaults.object(forKey: legacyAuthorKey) != nil
            || defaults.object(forKey: legacyLogoKey) != nil
        return isLegacyUser && !defaults.bool(forKey: authorDefaultHintShownKey)
    }

    /// 提示已出现即记下并清掉旧作者／水印存值：关掉提示、关掉分享页
    /// 或分享后都不再出现，旧存值也不再参与判定。
    static func markAuthorDefaultHintShown() {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: authorDefaultHintShownKey)
        defaults.removeObject(forKey: legacyAuthorKey)
        defaults.removeObject(forKey: legacyLogoKey)
    }

    /// 每次打开：作者与水印默认关（不读旧存值），日期读上次选择
    /// （从未拨过保持默认开）。
    static func load() -> BearyShareImageOptions {
        let defaults = UserDefaults.standard
        let showDate = defaults.object(forKey: dateKey) == nil ? true : defaults.bool(forKey: dateKey)
        return BearyShareImageOptions(showAuthor: false, showDate: showDate, showLogo: false)
    }

    /// 只落盘日期；作者与水印本次临时，绝不写盘。
    func saveDate() {
        UserDefaults.standard.set(showDate, forKey: Self.dateKey)
    }
}

/// 分享成图渲染器：纯函数，离屏 3 倍渲染；画布高度跟内容走。
/// 调用方在主线程先算好 nickname／dateString 再传进来（DateFormatter 非线程安全，
/// 渲染本身走后台队列）。
enum BearyShareImageRenderer {

    /// 渲染一张分享图；内容全空（无标题、无正文、无照片）时仍出头行＋logo，不回 nil。
    static func render(entry: Entry, nickname: String?, dateString: String?, options: BearyShareImageOptions, isDark: Bool, avatarImage: UIImage? = nil) -> UIImage? {
        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let bg = BearyColors.bg.resolvedColor(with: traits)
        let ink = BearyColors.ink.resolvedColor(with: traits)
        let gray = BearyColors.gray.resolvedColor(with: traits)
        let contentWidth = BearyShareImageMetrics.canvasWidth - BearyShareImageMetrics.horizontalMargin * 2

        // 内联 GIF 首帧：只取缓存（与照片区同口径不走网络），缺了仍是
        // 灰色占位块；不传首帧时分享图里自定义表情只剩占位块。
        let gifFirstFrames = inlineGIFFirstFrames(for: entry)

        // 标题富文本（18pt 粗体，行距同正文口径 lineHeight×0.36）。
        let titleFont = BearyDynamicType.tabular(UIFont.boldSystemFont(ofSize: BearyShareImageMetrics.titleFontSize)) // polish-p2-18
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineSpacing = titleFont.lineHeight * 0.24
        titleParagraph.lineBreakMode = .byWordWrapping
        let trimmedTitle = (entry.title ?? "").trimmed
        let titleText: NSAttributedString? = trimmedTitle.isEmpty ? nil : BearyText.inlineAttributedText(
            from: trimmedTitle, font: titleFont, color: ink, paragraphStyle: titleParagraph, dark: isDark, gifImageKeys: entry.images, gifFirstFrames: gifFirstFrames)

        // 正文富文本（详情页同款：17pt，行 pitch 字号×1.41，段间距 18；内联 [mood:]/[gif:] 记号转附件）。
        let bodyFont = BearyDynamicType.tabular(BearyText.effectiveBodyFont(UIFont.systemFont(ofSize: BearyShareImageMetrics.bodyFontSize), for: entry.content ?? "")) // polish-p2-18
        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineSpacing = BearyDynamicType.bodyLineSpacing(for: bodyFont)
        bodyParagraph.paragraphSpacing = BearyShareImageMetrics.bodyParagraphSpacing
        bodyParagraph.lineBreakMode = .byWordWrapping // polish-p2-1
        let bodyContent = entry.content ?? ""
        let bodyText: NSAttributedString? = bodyContent.isEmpty ? nil : BearyText.inlineAttributedText(
            from: bodyContent, font: bodyFont, color: ink, paragraphStyle: bodyParagraph, dark: isDark, gifImageKeys: entry.images, gifFirstFrames: gifFirstFrames)

        // 照片：只取缓存里已有的（不走网络）；示例日记走 bundle 图；内联图不进照片区。
        let photos = photoImages(for: entry, contentWidth: contentWidth)

        // logo：官方大写 Beary 原版（不带圣诞帽，与年报同口径）；资产缺失时整区不占位。
        let logoImage = UIImage(named: "LogoHorizontal")
        let logoHeight: CGFloat = {
            guard let logo = logoImage, logo.size.width > 0 else { return 0 }
            return BearyShareImageMetrics.logoWidth * logo.size.height / logo.size.width
        }()

        // 量高：头行／标题／照片／正文／logo 五块，块间按定版间距。
        let showAuthorRow = options.showAuthor && nickname != nil
        let showDateLine = options.showDate && dateString != nil
        let headerHeight: CGFloat = {
            if showAuthorRow { return BearyShareImageMetrics.avatarDiameter }
            if showDateLine { return BearyDynamicType.tabular(UIFont.systemFont(ofSize: BearyShareImageMetrics.secondaryFontSize)).lineHeight } // polish-p2-18
            return 0
        }()
        let titleHeight = titleText.map { ceil($0.boundingRect(with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height) } ?? 0
        // 照片排版跟随日记所选（2026-12-18 Li 定）：多图按全局图片排版
        // 设置渲染——九宫格 3 列方格、轮播整页完整显示逐页竖排、默认
        // 横列 216 高按宽高比定宽换行；单图三档同走现行满宽自然高。
        // 帧坐标相对照片区左上（轮播页撑满画布宽，x 为负边距抵消）。
        let photoFrames = Self.photoFrames(photos: photos, contentWidth: contentWidth)
        let photosHeight: CGFloat = photoFrames.map { $0.rect.maxY }.max() ?? 0
        let bodyHeight = bodyText.map { ceil($0.boundingRect(with: CGSize(width: contentWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height) } ?? 0
        let showLogo = options.showLogo && logoImage != nil

        var totalHeight = BearyShareImageMetrics.topInset + BearyShareImageMetrics.bottomInset
        var sectionCount = 0
        for height in [headerHeight, titleHeight, photosHeight, bodyHeight, showLogo ? logoHeight : 0] where height > 0 {
            totalHeight += height
            sectionCount += 1
        }
        // 块间间距（量高与落笔共用同一组开关，免得两边算岔）：头行→标题 16、
        // 标题→照片／正文 12、照片→正文 12、正文→logo 28。
        let gapAfterHeader = headerHeight > 0 && (titleHeight > 0 || photosHeight > 0 || bodyHeight > 0 || showLogo)
        let gapAfterTitle = titleHeight > 0 && (photosHeight > 0 || bodyHeight > 0)
        let gapAfterPhotos = photosHeight > 0 && bodyHeight > 0
        let gapBeforeLogo = showLogo && sectionCount > 1
        if gapAfterHeader { totalHeight += BearyShareImageMetrics.headerTitleGap }
        if gapAfterTitle { totalHeight += BearyShareImageMetrics.titleContentGap }
        if gapAfterPhotos { totalHeight += BearyShareImageMetrics.photoBodyGap }
        if gapBeforeLogo { totalHeight += BearyShareImageMetrics.bodyLogoGap }

        let format = UIGraphicsImageRendererFormat()
        // polish-p2-22：像素高超上限时降倍率（宽高同比例，版式不变），
        // 长图仍完整出图，只是倍率低于 3。
        format.scale = totalHeight > 0
            ? min(BearyShareImageMetrics.renderScale, BearyShareImageMetrics.maxPixelHeight / totalHeight)
            : BearyShareImageMetrics.renderScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: BearyShareImageMetrics.canvasWidth, height: totalHeight), format: format)
        return renderer.image { context in
            let ctx = context.cgContext
            ctx.setFillColor(bg.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: BearyShareImageMetrics.canvasWidth, height: totalHeight))
            var y = BearyShareImageMetrics.topInset
            let x = BearyShareImageMetrics.horizontalMargin

            // 头行：头像＋昵称一行（日期在名字下面）；无昵称时只剩日期行。
            if showAuthorRow, let nickname = nickname {
                let avatarRect = CGRect(x: x, y: y, width: BearyShareImageMetrics.avatarDiameter, height: BearyShareImageMetrics.avatarDiameter)
                if let avatarImage = avatarImage, avatarImage.size.width > 0, avatarImage.size.height > 0 {
                    // 真头像：圆形裁剪、等比填满（aspectFill），不拉伸。
                    ctx.saveGState()
                    ctx.addEllipse(in: avatarRect)
                    ctx.clip()
                    let scale = max(avatarRect.width / avatarImage.size.width, avatarRect.height / avatarImage.size.height)
                    let drawSize = CGSize(width: avatarImage.size.width * scale, height: avatarImage.size.height * scale)
                    avatarImage.draw(in: CGRect(x: avatarRect.midX - drawSize.width / 2, y: avatarRect.midY - drawSize.height / 2, width: drawSize.width, height: drawSize.height))
                    ctx.restoreGState()
                } else {
                ctx.setFillColor(ink.cgColor)
                ctx.fillEllipse(in: avatarRect)
                let initial = String(nickname.prefix(1)).uppercased()
                let initialFont = BearyDynamicType.tabular(UIFont.boldSystemFont(ofSize: BearyShareImageMetrics.initialFontSize)) // polish-p2-18
                let initialAttrs: [NSAttributedString.Key: Any] = [.font: initialFont, .foregroundColor: bg]
                let initialSize = (initial as NSString).size(withAttributes: initialAttrs)
                let initialOrigin = CGPoint(
                    x: avatarRect.midX - initialSize.width / 2,
                    y: avatarRect.midY - initialSize.height / 2)
                (initial as NSString).draw(at: initialOrigin, withAttributes: initialAttrs)
                }
                let nameFont = BearyDynamicType.tabular(UIFont.systemFont(ofSize: BearyShareImageMetrics.authorFontSize, weight: .semibold)) // polish-p2-18
                // polish-p2-21：昵称/日期按可用宽尾截，头行高不变、长名不裁出画布。
                let truncating = NSMutableParagraphStyle()
                truncating.lineBreakMode = .byTruncatingTail
                let nameAttrs: [NSAttributedString.Key: Any] = [.font: nameFont, .foregroundColor: ink, .paragraphStyle: truncating]
                let nameSize = (nickname as NSString).size(withAttributes: nameAttrs)
                let textX = x + BearyShareImageMetrics.avatarDiameter + BearyShareImageMetrics.avatarNameGap
                let textMaxWidth = contentWidth - BearyShareImageMetrics.avatarDiameter - BearyShareImageMetrics.avatarNameGap
                let nameY: CGFloat
                if showDateLine, let dateString = dateString {
                    let dateFont = BearyDynamicType.tabular(UIFont.systemFont(ofSize: BearyShareImageMetrics.secondaryFontSize)) // polish-p2-18
                    let dateAttrs: [NSAttributedString.Key: Any] = [.font: dateFont, .foregroundColor: gray, .paragraphStyle: truncating]
                    let dateSize = (dateString as NSString).size(withAttributes: dateAttrs)
                    let textHeight = nameSize.height + BearyShareImageMetrics.nameDateGap + dateSize.height
                    nameY = y + (BearyShareImageMetrics.avatarDiameter - textHeight) / 2
                    (nickname as NSString).draw(with: CGRect(x: textX, y: nameY, width: textMaxWidth, height: nameSize.height), options: [.usesLineFragmentOrigin], attributes: nameAttrs, context: nil)
                    (dateString as NSString).draw(with: CGRect(x: textX, y: nameY + nameSize.height + BearyShareImageMetrics.nameDateGap, width: textMaxWidth, height: dateSize.height), options: [.usesLineFragmentOrigin], attributes: dateAttrs, context: nil)
                } else {
                    nameY = y + (BearyShareImageMetrics.avatarDiameter - nameSize.height) / 2
                    (nickname as NSString).draw(with: CGRect(x: textX, y: nameY, width: textMaxWidth, height: nameSize.height), options: [.usesLineFragmentOrigin], attributes: nameAttrs, context: nil)
                }
                y += headerHeight
                if gapAfterHeader { y += BearyShareImageMetrics.headerTitleGap }
            } else if showDateLine, let dateString = dateString {
                let dateFont = BearyDynamicType.tabular(UIFont.systemFont(ofSize: BearyShareImageMetrics.secondaryFontSize)) // polish-p2-18
                let truncating = NSMutableParagraphStyle()
                truncating.lineBreakMode = .byTruncatingTail
                let dateAttrs: [NSAttributedString.Key: Any] = [.font: dateFont, .foregroundColor: gray, .paragraphStyle: truncating]
                let dateSize = (dateString as NSString).size(withAttributes: dateAttrs)
                (dateString as NSString).draw(with: CGRect(x: x, y: y, width: contentWidth, height: dateSize.height), options: [.usesLineFragmentOrigin], attributes: dateAttrs, context: nil)
                y += headerHeight
                if gapAfterHeader { y += BearyShareImageMetrics.headerTitleGap }
            }

            // 标题。
            if let titleText = titleText {
                titleText.draw(with: CGRect(x: x, y: y, width: contentWidth, height: titleHeight), options: [.usesLineFragmentOrigin], context: nil)
                y += titleHeight
                if gapAfterTitle {
                    y += BearyShareImageMetrics.titleContentGap
                }
            }

            // 照片：按所选排版的帧落笔（九宫格／横列 aspectFill 居中裁，
            // 轮播 aspectFit 完整显示＋暖底，单图等比满宽不裁）。
            let backdrop = BearyColors.carouselBackdrop.resolvedColor(with: traits)
            for frame in photoFrames {
                let rect = frame.rect.offsetBy(dx: x, dy: y)
                let clip = UIBezierPath(roundedRect: rect, cornerRadius: frame.cornerRadius)
                ctx.saveGState()
                clip.addClip()
                if frame.showsBackdrop {
                    ctx.setFillColor(backdrop.cgColor)
                    ctx.fill(rect)
                }
                let photo = frame.photo
                if photo.size.width > 0, photo.size.height > 0 {
                    let scale = frame.fillsFrame
                        ? max(rect.width / photo.size.width, rect.height / photo.size.height)
                        : min(rect.width / photo.size.width, rect.height / photo.size.height)
                    let drawSize = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                    photo.draw(in: CGRect(x: rect.midX - drawSize.width / 2, y: rect.midY - drawSize.height / 2, width: drawSize.width, height: drawSize.height))
                }
                ctx.restoreGState()
            }
            y += photosHeight
            if gapAfterPhotos {
                y += BearyShareImageMetrics.photoBodyGap
            }

            // 正文。
            if let bodyText = bodyText {
                bodyText.draw(with: CGRect(x: x, y: y, width: contentWidth, height: bodyHeight), options: [.usesLineFragmentOrigin], context: nil)
                y += bodyHeight
            }

            // logo：右下角，120 宽等比。
            if showLogo, let logo = logoImage {
                if gapBeforeLogo {
                    y += BearyShareImageMetrics.bodyLogoGap
                }
                let logoRect = CGRect(
                    x: x + contentWidth - BearyShareImageMetrics.logoWidth,
                    y: y,
                    width: BearyShareImageMetrics.logoWidth,
                    height: logoHeight)
                logo.draw(in: logoRect)
            }
        }
    }

    /// 一张照片在分享图里的落位（相对照片区左上）。
    private struct PhotoFrame {
        let photo: UIImage
        let rect: CGRect
        /// true＝aspectFill 居中裁满帧；false＝aspectFit 完整显示。
        let fillsFrame: Bool
        let cornerRadius: CGFloat
        /// 轮播页暖底（完整显示的空白处）。
        let showsBackdrop: Bool
    }

    /// 按日记所选排版算照片帧（公式与详情／卡片同源：九宫格边长走
    /// bearyGridSide、轮播高走 BearyImageStrip.carouselHeight、横列槽宽
    /// 走 bearyStripWidth，间距同 App 内 BearySpace.sm）。静态图不能横滑，
    /// 轮播逐页竖排、横列超宽换行，照片一张不丢。
    private static func photoFrames(photos: [UIImage], contentWidth: CGFloat) -> [PhotoFrame] {
        guard photos.count > 1 else {
            return photos.map { photo in
                PhotoFrame(
                    photo: photo,
                    rect: CGRect(x: 0, y: 0, width: contentWidth, height: contentWidth * photo.size.height / max(photo.size.width, 1)),
                    fillsFrame: false,
                    cornerRadius: BearyShareImageMetrics.photoCornerRadius,
                    showsBackdrop: false)
            }
        }
        let spacing = BearySpace.sm
        switch BearyImageLayout.current {
        case .grid:
            let side = bearyGridSide(width: contentWidth, fallbackWidth: contentWidth, horizontalDeduction: spacing * 2)
            return photos.enumerated().map { index, photo in
                let column = CGFloat(index % 3)
                let row = CGFloat(index / 3)
                return PhotoFrame(
                    photo: photo,
                    rect: CGRect(x: column * (side + spacing), y: row * (side + spacing), width: side, height: side),
                    fillsFrame: true,
                    cornerRadius: BearyShareImageMetrics.photoCornerRadius,
                    showsBackdrop: false)
            }
        case .carousel:
            // 详情轮播撑满屏宽无圆角，分享图同口径撑满画布宽。
            let pageWidth = BearyShareImageMetrics.canvasWidth
            let pageHeight = BearyImageStrip.carouselHeight(pageWidth: pageWidth)
            return photos.enumerated().map { index, photo in
                PhotoFrame(
                    photo: photo,
                    rect: CGRect(x: -BearyShareImageMetrics.horizontalMargin, y: CGFloat(index) * (pageHeight + spacing), width: pageWidth, height: pageHeight),
                    fillsFrame: false,
                    cornerRadius: 0,
                    showsBackdrop: true)
            }
        case .row:
            var frames: [PhotoFrame] = []
            var cursorX: CGFloat = 0
            var cursorY: CGFloat = 0
            for photo in photos {
                let slotWidth = min(bearyStripWidth(forImageSize: photo.size, height: BearyImageStrip.height), contentWidth)
                if cursorX > 0, cursorX + slotWidth > contentWidth {
                    cursorX = 0
                    cursorY += BearyImageStrip.height + spacing
                }
                frames.append(PhotoFrame(
                    photo: photo,
                    rect: CGRect(x: cursorX, y: cursorY, width: slotWidth, height: BearyImageStrip.height),
                    fillsFrame: true,
                    cornerRadius: BearyShareImageMetrics.photoCornerRadius,
                    showsBackdrop: false))
                cursorX += slotWidth + spacing
            }
            return frames
        }
    }

    /// 节日贴纸预渲染（主线程调用，render 派后台前先调）：节日款无 PNG、
    /// 静态帧靠 Lottie 渲染且只能在主线程真渲染，后台 render 里取不到图
    /// 会把 [mood:key] 记号原文画进分享图。按标题／正文各自字号走一遍
    /// inlineAttachment 把静态帧渲进缓存，后台 render 命中缓存取图。
    /// 基础 40 款走 PNG 资产、后台可取，不用预渲染。
    static func prewarmInlineEmotes(entry: Entry, isDark: Bool) {
        guard Thread.isMainThread else { return }
        let titleFont = BearyDynamicType.tabular(UIFont.boldSystemFont(ofSize: BearyShareImageMetrics.titleFontSize))
        let bodyFont = BearyDynamicType.tabular(BearyText.effectiveBodyFont(
            UIFont.systemFont(ofSize: BearyShareImageMetrics.bodyFontSize), for: entry.content ?? ""))
        for key in festivalMoodKeys(in: entry.title ?? "") {
            _ = BearyText.inlineAttachment(for: key, font: titleFont, dark: isDark)
        }
        for key in festivalMoodKeys(in: entry.content ?? "") {
            _ = BearyText.inlineAttachment(for: key, font: bodyFont, dark: isDark)
        }
    }

    /// 文本里出现的节日款心情 key（去重；正则与 inlineAttributedText 同款）。
    private static func festivalMoodKeys(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "\\[mood:([a-z]+)\\]", options: []) else { return [] }
        let ns = text as NSString
        var seen = Set<String>()
        var keys: [String] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: match.range(at: 1))
            if BearyText.festivalMoodKeys.contains(key), seen.insert(key).inserted {
                keys.append(key)
            }
        }
        return keys
    }

    /// 内联 GIF 首帧表（rand → 首帧）：内联 key 经图片加载器取缓存图，
    /// 动画图取第一帧；缓存没有的不入表，附件走灰色占位块。
    private static func inlineGIFFirstFrames(for entry: Entry) -> [String: UIImage] {
        var frames: [String: UIImage] = [:]
        for key in entry.images ?? [] where BearyGIF.isInlineImageKey(key, content: entry.content ?? "", title: entry.title ?? "") {
            guard let rand = BearyGIF.randKey(from: key), frames[rand] == nil,
                  let url = BearyImageURLs.imageURL(key: key, thumb: false),
                  let cached = BearyImageLoader.shared.cachedImageIncludingDisk(
                    url: url, downsampleToWidth: BearyShareImageMetrics.bodyFontSize * 1.875 * BearyShareImageMetrics.renderScale)
            else { continue }
            frames[rand] = cached.images?.first ?? cached
        }
        return frames
    }

    /// 照片区应进图里却不在缓存里的张数（与 photoImages 同口径过滤）：
    /// 开关页点分享前据此提示，不许未缓存照片悄悄缺席。
    static func missingPhotoCount(for entry: Entry) -> Int {
        let contentWidth = BearyShareImageMetrics.canvasWidth - BearyShareImageMetrics.horizontalMargin * 2
        let keys = (entry.images ?? []).filter {
            !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false
        }
        var missing = 0
        for key in keys.prefix(BearyShareImageMetrics.maxPhotos) {
            if BearySampleDiaries.bundledImage(forKey: key) != nil { continue }
            guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { missing += 1; continue }
            if BearyImageLoader.shared.cachedImageIncludingDisk(
                url: url, downsampleToWidth: contentWidth * BearyShareImageMetrics.renderScale) == nil {
                missing += 1
            }
        }
        return missing
    }

    /// 缺图的可下载 URL（与 missingPhotoCount 同口径过滤，opt-A17）：
    /// 开关页点分享先按此清单自动补下载，补不齐才提示缺图分享；
    /// 算不出 URL 的 key 不入清单（无从下载），仍计入缺图数警告。
    static func missingPhotoURLs(for entry: Entry) -> [URL] {
        let contentWidth = BearyShareImageMetrics.canvasWidth - BearyShareImageMetrics.horizontalMargin * 2
        let keys = (entry.images ?? []).filter {
            !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false
        }
        var urls: [URL] = []
        for key in keys.prefix(BearyShareImageMetrics.maxPhotos) {
            if BearySampleDiaries.bundledImage(forKey: key) != nil { continue }
            guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { continue }
            if BearyImageLoader.shared.cachedImageIncludingDisk(
                url: url, downsampleToWidth: contentWidth * BearyShareImageMetrics.renderScale) == nil {
                urls.append(url)
            }
        }
        return urls
    }

    /// 照片取图：示例日记走 bundle 图，其余只取缓存里已有的（不走网络）；
    /// 内联图（已插进正文／标题里播）不进照片区，空 key 跳过，最多 9 张。
    private static func photoImages(for entry: Entry, contentWidth: CGFloat) -> [UIImage] {
        let keys = (entry.images ?? []).filter {
            !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false
        }
        var images: [UIImage] = []
        for key in keys.prefix(BearyShareImageMetrics.maxPhotos) {
            if let local = BearySampleDiaries.bundledImage(forKey: key) {
                images.append(local)
                continue
            }
            guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { continue }
            if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(
                url: url, downsampleToWidth: contentWidth * BearyShareImageMetrics.renderScale) {
                images.append(cached)
            }
        }
        return images
    }
}

// MARK: - Share privacy authority

/// One export admission shared by all callers. The UI copy is not proof of
/// current privacy; only a unique readable primary in the current bucket is.
private final class BearyShareImageLease: NSObject {
    // Only main uses the weak-presenter registry. The worker can observe a
    // lease's irrevocable liveness without borrowing a newer user action.
    private static let accepted = NSMapTable<UIViewController, BearyShareImageLease>.weakToStrongObjects()
    static let didRetire = Notification.Name("bearyShareImageIntentDidRetire")
    private weak var presenter: UIViewController?
    private weak var surface: UIViewController?
    private let lock = NSLock()
    private var live = true
    private var observers: [NSObjectProtocol] = []
    var isLive: Bool { lock.withLock { live } }

    static func begin(from presenter: UIViewController) -> BearyShareImageLease {
        precondition(Thread.isMainThread)
        let previous = accepted.object(forKey: presenter)
        let lease = BearyShareImageLease(presenter: presenter)
        accepted.setObject(lease, forKey: presenter)
        previous?.invalidate()
        return lease
    }

    func bindSurface(_ controller: UIViewController) {
        guard Thread.isMainThread, isPresentedIntent else { return }
        surface = controller
    }

    // True container departure is a permanent retirement, even if the same
    // presenter is shown again before the old disk or render callback.
    static func retireHost(_ host: UIViewController?) {
        guard Thread.isMainThread, let host else { return }
        accepted.object(forKey: host)?.invalidate()
    }

    static func hostDidDisappear(_ host: UIViewController) {
        guard Thread.isMainThread, let lease = accepted.object(forKey: host) else { return }
        // A committed pop/dismiss (including removal of an ancestor) always
        // ends the intent. Own adaptive options and system activity sheets
        // may temporarily cover the still-current presenter.
        var parent: UIViewController? = host
        while let controller = parent {
            if controller.isBeingDismissed || controller.isMovingFromParent {
                lease.invalidate()
                return
            }
            parent = controller.parent
        }
        if let nav = host.navigationController, nav.topViewController !== host {
            lease.invalidate()
            return
        }
        if let surface = lease.surface, surface.presentingViewController != nil,
           !surface.isBeingDismissed { return }
        lease.invalidate()
    }

    var isPresentedIntent: Bool {
        guard Thread.isMainThread, isLive, let presenter,
              Self.accepted.object(forKey: presenter) === self,
              !presenter.isBeingDismissed, !presenter.isMovingFromParent else { return false }
        if let nav = presenter.navigationController, nav.topViewController !== presenter { return false }
        var controller: UIViewController? = presenter.parent
        while let parent = controller {
            guard !parent.isBeingDismissed, !parent.isMovingFromParent else { return false }
            controller = parent.parent
        }
        // A full-screen adaptation can temporarily detach the original
        // presenter's view. Only our exact still-presented modal may carry
        // this action through that interval, never a different sheet.
        if let surface, surface.presentingViewController != nil,
           !surface.isBeingDismissed, surface.viewIfLoaded?.window != nil { return true }
        guard let view = presenter.viewIfLoaded, view.window != nil else { return false }
        var ancestor: UIView? = view
        while let current = ancestor {
            guard !current.isHidden, current.alpha > 0.01 else { return false }
            ancestor = current.superview
        }
        return true
    }

    func invalidate() {
        let retired = lock.withLock {
            guard live else { return false }
            live = false
            return true
        }
        guard retired else { return }
        let notify = {
            if let presenter = self.presenter, Self.accepted.object(forKey: presenter) === self {
                Self.accepted.removeObject(forKey: presenter)
            }
            BearyBroadcast.post(name: Self.didRetire, object: self)
        }
        if Thread.isMainThread { notify() } else { DispatchQueue.main.async(execute: notify) }
    }

    private init(presenter: UIViewController) {
        self.presenter = presenter
        super.init()
        // A background/account/clear excursion revokes the exact user action
        // even if the same account and entry are visible again later.
        for name in [UIApplication.didEnterBackgroundNotification,
                     .bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyAPI.authEpochDidChange, BearyLocalClearDurableState.didBeginNotification] { // local-first: allow local authority invalidation
            observers.append(NotificationCenter.default.addObserver(forName: name,
                object: nil, queue: .main) { [weak self] _ in
                self?.invalidate()
            })
        }
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
}

private struct BearyShareImageScope {
    let lease: BearyShareImageLease
    // Existing original logical owner/credential and clear-ticket proof.
    // The physical draft directory is not an identity or an export grant.
    let identity: BearyDiaryLock.MutationIdentity
    let owner: Int
    let ownerGeneration: UInt64
    let auth: Int
    let session: Int
    let clear: Int
    let purge: Int
    let publication: Int
    let trash: Int
    let tombstones: Int

    static func capture(from presenter: UIViewController) -> Self? {
        guard Thread.isMainThread else { return nil }
        let lease = BearyShareImageLease.begin(from: presenter)
        guard lease.isPresentedIntent,
              BearyDraftStore.currentAccountId == SessionManager.localAccountId,
              let identity = BearyDiaryLock.MutationIdentity(),
              let publication = BearyPeoplePublicationFence.shared.current() else {
            lease.invalidate()
            return nil
        }
        let scope = Self(lease: lease, identity: identity, owner: identity.accountId,
            ownerGeneration: BearyPeoplePublicationFence.shared.rowOwnerGeneration,
            auth: SessionManager.shared.currentAuthEpoch,
            session: SessionManager.shared.currentSessionGeneration,
            clear: BearyCloudKitCheckpointStore.currentClearEpoch,
            purge: BearyEntrySync.shared.purgeGeneration(forAccountId: identity.accountId),
            publication: publication, trash: BearyTrashSyncStore.currentWriteSequence(),
            tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        guard identity.active && scope.storageCurrent(), lease.isPresentedIntent else {
            lease.invalidate()
            return nil
        }
        return scope
    }

    func storageCurrent() -> Bool {
        lease.isLive && BearyLocalClearDurableState.acceptsLocalMutation(identity.clear)
            && SessionManager.shared.currentAuthEpoch == auth
            && SessionManager.shared.currentSessionGeneration == session
            && BearyPeoplePublicationFence.shared.rowOwnerGeneration == ownerGeneration
            && BearyPeoplePublicationFence.shared.current() == publication
            && BearyTrashSyncStore.currentWriteSequence() == trash
            && BearyTombstoneStore.currentPeopleExposureRevision() == tombstones
            && BearyCloudKitCheckpointStore.currentClearEpoch == clear
            && BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge
    }

    // Verify the original credential/owner only on this explicit UI action;
    // primary archive reads remain on the worker.
    func current(_ entry: Entry, requireReveal: Bool = true, requireActive: Bool = true) -> Bool {
        guard Thread.isMainThread, identity.active, identity.accountId == owner,
              lease.isPresentedIntent,
              BearyDraftStore.currentAccountId == SessionManager.localAccountId,
              SessionManager.shared.currentAuthEpoch == auth,
              SessionManager.shared.currentSessionGeneration == session,
              UIApplication.shared.applicationState != .background,
              (!requireActive || UIApplication.shared.applicationState == .active),
              !BearyAppLockManager.shared.isLocked,
              eligible(entry), storageCurrent() else { return false }
        return !requireReveal || !entry.isFaceLocked || BearyDiaryLock.isRevealed(entry: entry)
    }

    func whenActive(_ entry: Entry, perform: @escaping () -> Void) {
        guard current(entry, requireActive: false) else { lease.invalidate(); return }
        if current(entry) { perform(); return }
        // Face ID may report success while the app is still inactive. Resume
        // this exact still-authorized action once, only at actual activation.
        var tokens: [NSObjectProtocol] = []
        var pending = true
        let cancel = {
            pending = false
            tokens.forEach { NotificationCenter.default.removeObserver($0) }
            tokens.removeAll()
        }
        let resume = {
            guard pending else { return }
            cancel()
            guard current(entry) else { lease.invalidate(); return }
            perform()
        }
        tokens.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main) { _ in resume() })
        tokens.append(NotificationCenter.default.addObserver(forName: BearyShareImageLease.didRetire,
            object: lease, queue: .main) { _ in cancel() })
        // Drop captured diary/image immediately on cancellation, rather than
        // retaining it until the next foreground activation.
        for name in [UIApplication.didEnterBackgroundNotification,
                     .bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyAPI.authEpochDidChange, BearyLocalClearDurableState.didBeginNotification, // local-first: allow local authority invalidation
                     .bearyPeoplePrivacySourcesDidChange, BearyDiaryLock.revealClearedNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName: name,
                object: nil, queue: .main) { _ in
                if name == UIApplication.didEnterBackgroundNotification
                    || name == .bearyUserDidChange || name == .bearyLocalDataDidClear
                    || !current(entry, requireActive: false) { cancel(); lease.invalidate() }
            })
        }
        if UIApplication.shared.applicationState == .active { resume() }
    }

    private func eligible(_ entry: Entry) -> Bool {
        // Explicit user export is separate from auto-sync deviceOnly policy.
        !entry.isArchived && !entry.isPlaceholder && !entry.isSample && entry.isMine != false
            && (entry.archived == nil || entry.archived == 0)
            && (entry.faceLocked == nil || entry.faceLocked == 0 || entry.faceLocked == 1)
            && (entry.authorId == nil || entry.authorId == owner)
    }

    /// Background only: no fallback to a recovered backup or normalized cache.
    func verified(_ expected: Entry) -> Entry? {
        guard storageCurrent(), eligible(expected), let id = expected.id, !id.isEmpty,
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: owner),
              let trashed = BearyTrashSyncStore.strictPeopleTrashIds(accountId: owner,
                expectedSequence: trash, expectedPublication: publication),
              !blocked.contains(id), !trashed.contains(id),
              let matches = BearyEntrySyncStore.strictReceiptEntries(accountId: owner, matching: [id]),
              matches.count == 1, let actual = matches.first, eligible(actual),
              actual.createdAt == expected.createdAt, actual.updatedAt == expected.updatedAt,
              actual.tzName == expected.tzName, actual.isFaceLocked == expected.isFaceLocked,
              actual.faceLockedAt == expected.faceLockedAt,
              actual.isPublic == expected.isPublic, actual.visibility == expected.visibility,
              actual.isDeviceOnly == expected.isDeviceOnly,
              BearyEntrySyncStore.contentFingerprint(actual) == BearyEntrySyncStore.contentFingerprint(expected),
              storageCurrent() else { return nil }
        return actual
    }
}

/// The activity placeholder contains no diary pixels. A later item request
/// rechecks the same revocable authority before handing the actual image out.
private final class BearyShareImageActivitySource: NSObject, UIActivityItemSource {
    private var image: UIImage?
    let scope: BearyShareImageScope
    let entry: Entry
    weak var activity: UIActivityViewController?
    private var observers: [NSObjectProtocol] = []

    init(image: UIImage, scope: BearyShareImageScope, entry: Entry) {
        self.image = image
        self.scope = scope
        self.entry = entry
        super.init()
        observers.append(NotificationCenter.default.addObserver(forName: BearyShareImageLease.didRetire,
            object: scope.lease, queue: .main) { [weak self] _ in self?.retireImage() })
        for name in [UIApplication.didEnterBackgroundNotification,
                     .bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyAPI.authEpochDidChange, BearyLocalClearDurableState.didBeginNotification, // local-first: allow local authority invalidation
                     .bearyPeoplePrivacySourcesDidChange, BearyDiaryLock.revealClearedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name,
                object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.scope.current(self.entry) else { return }
                self.retireImage()
            })
        }
    }
    private func retireImage() {
        guard image != nil else { return }
        image = nil
        scope.lease.invalidate()
        if activity?.presentingViewController != nil {
            activity?.dismiss(animated: BearyMotion.animated(false))
        }
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        UIImage()
    }
    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        // nil is UIKit's discovery/preview request, not a selected target.
        // Do not return diary pixels to speculative activity resolution.
        guard activityType != nil, Thread.isMainThread, scope.current(entry) else { return nil }
        return image
    }
}

// MARK: - 开关页

/// 分享成图开关页：三个开关（作者／水印每次默认关、水印跟作者，日期记住上次）
/// ＋「分享图片」钮，走系统底 sheet（暗格页同款）。
final class BearyShareImageOptionsViewController: UIViewController {

    private let entry: Entry
    private let scope: BearyShareImageScope
    private var invalidated = false
    private var handingOffToActivity = false
    private var privacyObservers: [NSObjectProtocol] = []
    private weak var presenter: UIViewController?
    private let nickname: String?
    private let dateString: String?
    private var options = BearyShareImageOptions.load()
    /// 老用户默认变化轻提示是否本次出现（init 时判定，出现即记已示）。
    private let showsAuthorDefaultHint = BearyShareImageOptions.shouldShowAuthorDefaultHint
    private var isRendering = false
    /// 缺图已提示过一次：再点分享即按缺图版继续，不把用户堵死在开关页。
    private var missingPhotosWarned = false
    private var avatarImage: UIImage?
    private var previewGeneration = 0
    private let previewImageView: UIImageView = {
        let view = UIImageView()
        view.accessibilityIgnoresInvertColors = true
        return view
    }()

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let cardView = UIView()
    private let cardStack = UIStackView()
    private let authorTitleLabel = UILabel()
    private let authorSwitch = UISwitch()
    private let dateTitleLabel = UILabel()
    private let dateSwitch = UISwitch()
    private let logoTitleLabel = UILabel()
    private let logoSwitch = UISwitch()
    private let hintView = UIView()
    private let hintLabel = UILabel()
    private let hintCloseButton = UIButton(type: .custom)
    private let shareButton = BearyButton.make(style: .primaryPill(.orange), title: NSLocalizedString("share_image.share_button", comment: ""))
    private var sheetHeightCache = BearySystemSheet.HeightCache()

    private init(entry: Entry, presenter: UIViewController, scope: BearyShareImageScope) {
        self.scope = scope
        self.entry = entry
        self.presenter = presenter
        self.nickname = Self.nickname(for: entry)
        self.dateString = Self.dateString(for: entry)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        if showsAuthorDefaultHint {
            BearyShareImageOptions.markAuthorDefaultHintShown()
        }
        buildViews()
        buildConstraints()
        observePrivacy()
        guard authorize() else { return }
        loadAvatarImage()
        refreshPreview()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        _ = authorize()
        // 微明度分组底（2026-12-14 首期）：present 在 viewDidLoad 后写
        // surface3，故在 willAppear 覆盖为灰底衬白/亮开关卡。
        view.backgroundColor = BearyColors.groupedSheetBackground
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !authorize(), presentingViewController != nil, !isBeingDismissed {
            dismiss(animated: BearyMotion.animated(false))
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // An ordinary close/cancel retires this intent. The share button is
        // the only explicit path that transfers it to a pending activity.
        if !handingOffToActivity { scope.lease.invalidate() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            sheetHeightCache.invalidate()
        }
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            refreshPreview()
        }
    }

    // MARK: - 昵称与日期（主线程算好，渲染走后台时不再碰 DateFormatter）

    /// 昵称：本篇作者名 → 当前账号昵称 → @handle；三者全无时不显头行。
    static func nickname(for entry: Entry) -> String? {
        let fromEntry = (entry.authorName ?? "").trimmed
        if !fromEntry.isEmpty { return fromEntry }
        let fromAccount = (SessionManager.shared.localPresentationUser?.displayName ?? "").trimmed
        if !fromAccount.isEmpty { return fromAccount }
        let handle = (SessionManager.shared.currentUser?.handle ?? "").trimmed
        return handle.nilIfEmpty
    }

    /// 日期：yyyy年M月d日 星期X，按本篇时区（无创建时间时不显日期行）。
    static func dateString(for entry: Entry) -> String? {
        guard let createdAt = entry.createdAt else { return nil }
        let date = Date(millisecondsSince1970: createdAt)
        return BearyLocalizedDate.formatter(template: "yyyyMMMMdEEEE", zhFormat: "yyyy年M月d日 EEEE", timeZone: entry.diaryTimeZone).string(from: date)
    }

    // MARK: - 视图搭建

    private func buildViews() {
        scrollView.delaysContentTouches = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.md
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = NSLocalizedString("diary.save_image", comment: "")
        BearySheetChrome.configureTitle(titleLabel)

        cardView.backgroundColor = BearyColors.sheetCard
        cardView.layer.cornerRadius = BearyCorners.groupedCard
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.distribution = .fillEqually
        cardStack.spacing = BearySpace.md
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        // 审查批3-27：开关行走 BearySheetCardView.makeSwitchRow 构造器
        // （原手工拼法原样收口）；卡底色 2026-12-14 改 surface3。
        cardStack.addArrangedSubview(BearySheetCardView.makeSwitchRow(
            titleLabel: authorTitleLabel,
            toggle: authorSwitch,
            title: NSLocalizedString("share_image.avatar_name", comment: ""),
            isOn: options.showAuthor && nickname != nil,
            isEnabled: nickname != nil,
            disabledHint: NSLocalizedString("share_image.avatar_name_unavailable_hint", comment: ""),
            minHeight: max(BearySwitchStyle.rowMinHeight, BearySheetChrome.listRowMinHeight),
            target: self,
            action: #selector(authorSwitchChanged(_:))))
        cardStack.addArrangedSubview(BearySheetCardView.makeSwitchRow(
            titleLabel: dateTitleLabel,
            toggle: dateSwitch,
            title: NSLocalizedString("share_image.date", comment: ""),
            isOn: options.showDate && dateString != nil,
            isEnabled: dateString != nil,
            disabledHint: NSLocalizedString("share_image.date_unavailable_hint", comment: ""),
            minHeight: max(BearySwitchStyle.rowMinHeight, BearySheetChrome.listRowMinHeight),
            target: self,
            action: #selector(dateSwitchChanged(_:))))
        cardStack.addArrangedSubview(BearySheetCardView.makeSwitchRow(
            titleLabel: logoTitleLabel,
            toggle: logoSwitch,
            title: NSLocalizedString("share_image.logo", comment: ""),
            isOn: options.showLogo,
            isEnabled: options.showAuthor,
            disabledHint: NSLocalizedString("share_image.logo_follows_author_hint", comment: ""),
            minHeight: max(BearySwitchStyle.rowMinHeight, BearySheetChrome.listRowMinHeight),
            target: self,
            action: #selector(logoSwitchChanged(_:))))

        // 老用户轻提示（预览定版）：橙浅底一条，文案左、关闭钮右，
        // 夹在成图预览与开关卡之间；新用户不建此条。
        if showsAuthorDefaultHint {
            hintView.backgroundColor = BearyColors.alpha(BearyColors.orange, 0.12)
            hintView.layer.cornerRadius = BearyCorners.single
            hintView.translatesAutoresizingMaskIntoConstraints = false
            hintLabel.text = NSLocalizedString("share_image.author_default_hint", comment: "")
            hintLabel.font = BearyDynamicType.captionFont()
            hintLabel.adjustsFontForContentSizeCategory = true
            hintLabel.textColor = BearyColors.deepOrangeText
            hintLabel.numberOfLines = 0
            hintLabel.translatesAutoresizingMaskIntoConstraints = false
            hintCloseButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 15), for: .normal)
            hintCloseButton.tintColor = BearyColors.deepOrangeText
            hintCloseButton.accessibilityLabel = NSLocalizedString("common.close", comment: "")
            hintCloseButton.translatesAutoresizingMaskIntoConstraints = false
            hintCloseButton.addTarget(self, action: #selector(hintCloseTapped), for: .touchUpInside)
            hintCloseButton.bearyAddPressFeedback()
            hintView.addSubview(hintLabel)
            hintView.addSubview(hintCloseButton)
            NSLayoutConstraint.activate([
                hintLabel.leadingAnchor.constraint(equalTo: hintView.leadingAnchor, constant: BearySpace.md),
                hintLabel.topAnchor.constraint(equalTo: hintView.topAnchor, constant: BearySpace.md),
                hintLabel.bottomAnchor.constraint(equalTo: hintView.bottomAnchor, constant: -BearySpace.md),
                hintLabel.trailingAnchor.constraint(equalTo: hintCloseButton.leadingAnchor, constant: -BearySpace.xs),
                hintCloseButton.trailingAnchor.constraint(equalTo: hintView.trailingAnchor),
                hintCloseButton.centerYAnchor.constraint(equalTo: hintView.centerYAnchor),
                hintCloseButton.topAnchor.constraint(greaterThanOrEqualTo: hintView.topAnchor),
                hintCloseButton.bottomAnchor.constraint(lessThanOrEqualTo: hintView.bottomAnchor),
                hintCloseButton.widthAnchor.constraint(equalToConstant: 44),
                hintCloseButton.heightAnchor.constraint(equalToConstant: 44),
            ])
        }

        previewImageView.contentMode = .scaleAspectFit
        previewImageView.backgroundColor = BearyColors.surface1
        previewImageView.layer.cornerRadius = BearyCorners.single
        previewImageView.layer.masksToBounds = true
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.isAccessibilityElement = true
        previewImageView.accessibilityLabel = NSLocalizedString("diary.save_image", comment: "")

        shareButton.translatesAutoresizingMaskIntoConstraints = false
        shareButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyShareImageMetrics.shareButtonHeight).bearyPriority998().isActive = true
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)

        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(previewImageView)
        if showsAuthorDefaultHint {
            contentStack.addArrangedSubview(hintView)
        }
        contentStack.addArrangedSubview(cardView)
        syncLogoSwitch(animated: false)
        // 分享钮钉底不进滚动区（同 #3463 日记本保存钮口径）：总高
        // 超 detent 88% 封顶的小屏上打开也看得见分享钮，不用上滑；
        // 滚动区只滚标题／预览／开关卡。
        view.addSubview(shareButton)
        cardView.addSubview(cardStack)
    }

    private func buildConstraints() {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: shareButton.topAnchor, constant: -BearySpace.md),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            shareButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            shareButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            shareButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.sm),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySheetChrome.titleTopInset),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2),
            cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -BearySpace.lg),
            cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -BearySpace.lg),
            previewImageView.heightAnchor.constraint(equalToConstant: BearyShareImageMetrics.previewHeight),
        ])
        contentStack.setCustomSpacing(BearySpace.xs, after: titleLabel)
    }

    // MARK: - 内容高（底 sheet detent 用，暗格页同款口径）

    private func updatePreferredContentSize() {
        // 带缓存分段量高收一处：三键宽／内容键（恒 0，内容变
        // 走 invalidate）／底安全区不变不重跑 fitting。顶距
        // titleTopInset（30）＋滚动内容＋钮上距 md＋分享钮高＋
        // 钮下距 sm＋底安全区（分享钮已钉底出滚动区，量高单独
        // 加上；超封顶时滚动区自己滚）。
        BearySystemSheet.applyCachedFittingContentSize(
            for: self,
            cache: sheetHeightCache,
            contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize,
            segments: [BearySystemSheet.FittingSegment(contentStack, widthInset: BearySpace.lg * 2),
                       BearySystemSheet.FittingSegment(shareButton, widthInset: BearySpace.lg * 2)],
            bottomPadding: BearySheetChrome.titleTopInset + BearySpace.md + BearySpace.sm
        )
    }

    // MARK: - 开关与分享

    /// 作者开关本次临时、不落盘；水印跟作者：开作者水印跟开，
    /// 关作者水印跟关并置灰。
    @objc private func authorSwitchChanged(_ sender: UISwitch) {
        options.showAuthor = sender.isOn
        options.showLogo = sender.isOn
        syncLogoSwitch(animated: true)
        refreshPreview()
    }

    @objc private func dateSwitchChanged(_ sender: UISwitch) {
        options.showDate = sender.isOn
        options.saveDate()
        refreshPreview()
    }

    /// 水印只在作者开时可单独开关（作者关时开关已禁用，行身点按
    /// 同样被 makeSwitchRow 的 isEnabled 守卫挡住；此处再兜一层）。
    @objc private func logoSwitchChanged(_ sender: UISwitch) {
        guard options.showAuthor else {
            syncLogoSwitch(animated: false)
            return
        }
        options.showLogo = sender.isOn
        refreshPreview()
    }

    /// 水印行跟作者状态同步：开关值、可用态、标题置灰与读屏提示。
    private func syncLogoSwitch(animated: Bool) {
        logoSwitch.setOn(options.showLogo, animated: animated && BearyMotion.animated(true))
        logoSwitch.isEnabled = options.showAuthor
        logoTitleLabel.textColor = options.showAuthor ? BearyColors.ink : BearyColors.gray
        logoSwitch.accessibilityHint = options.showAuthor
            ? nil
            : NSLocalizedString("share_image.logo_follows_author_hint", comment: "")
        if options.showAuthor {
            logoSwitch.accessibilityTraits.remove(.notEnabled)
        } else {
            logoSwitch.accessibilityTraits.insert(.notEnabled)
        }
    }

    @objc private func hintCloseTapped() {
        hintView.removeFromSuperview()
        // 内容高变了：清量高缓存，让 detent 按新高重算。
        sheetHeightCache.invalidate()
        view.setNeedsLayout()
    }

    /// 真头像：本篇 authorAvatar → 当前账号 avatar；先取缓存，未命中异步补下，
    /// 到图后刷预览（开关页与成图共用同一张，不用首字母占位冒充）。
    deinit {
        privacyObservers.forEach { NotificationCenter.default.removeObserver($0) }
        if !handingOffToActivity { scope.lease.invalidate() }
    }

    private func observePrivacy() {
        privacyObservers.append(NotificationCenter.default.addObserver(forName: BearyShareImageLease.didRetire,
            object: scope.lease, queue: .main) { [weak self] _ in _ = self?.authorize() })
        for name in [Notification.Name.bearyPeoplePrivacySourcesDidChange,
                     .bearyUserDidChange, .bearyLocalDataDidClear,
                     BearyAPI.authEpochDidChange, BearyLocalClearDurableState.didBeginNotification, // local-first: allow local authority invalidation
                     BearyDiaryLock.revealClearedNotification,
                     UIApplication.didEnterBackgroundNotification] {
            privacyObservers.append(NotificationCenter.default.addObserver(forName: name,
                object: nil, queue: .main) { [weak self] _ in
                _ = self?.authorize()
            })
        }
    }

    @discardableResult
    private func authorize() -> Bool {
        guard !invalidated, scope.current(entry) else {
            if !invalidated {
                invalidated = true
                scope.lease.invalidate()
                previewGeneration += 1
                previewImageView.image = nil
                shareButton.setEnabledVisual(false)
                if presentingViewController != nil, !isBeingDismissed {
                    dismiss(animated: BearyMotion.animated(false))
                }
            }
            return false
        }
        return true
    }

    private func loadAvatarImage() {
        // 头像本地化：本人头像读本地哈希（游客亦然），未迁移才回落
        // 篇上／账号的服务端路径。
        guard let url = BearyAvatarLocal.ownAvatarURL(
            serverPath: entry.authorAvatar ?? SessionManager.shared.currentUser?.avatar) else { return }
        let width = BearyShareImageMetrics.avatarDiameter * BearyShareImageMetrics.renderScale
        if let cached = BearyImageLoader.shared.cachedImageIncludingDisk(url: url, downsampleToWidth: width) {
            avatarImage = cached
            return
        }
        BearyImageLoader.shared.load(url: url) { [weak self] image in
            DispatchQueue.main.async {
                guard let self = self, let image = image, self.authorize() else { return }
                self.avatarImage = image
                self.refreshPreview()
            }
        }
    }

    /// 实时预览：开关一动即按当前选项后台重渲染，代次守卫丢弃过期回包。
    private func refreshPreview() {
        guard authorize() else { return }
        previewGeneration += 1
        let generation = previewGeneration
        let entry = self.entry
        let nickname = self.nickname
        let dateString = self.dateString
        let options = self.options
        let isDark = traitCollection.userInterfaceStyle == .dark
        let avatarImage = self.avatarImage
        BearyShareImageRenderer.prewarmInlineEmotes(entry: entry, isDark: isDark)
        let scope = self.scope
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard scope.storageCurrent() else { return }
            let image = BearyShareImageRenderer.render(entry: entry, nickname: nickname, dateString: dateString, options: options, isDark: isDark, avatarImage: avatarImage)
            DispatchQueue.main.async {
                guard let self = self, generation == self.previewGeneration, self.authorize() else { return }
                self.previewImageView.image = image
            }
        }
    }

    /// 点「分享图片」：缺图先自动补下载（opt-A17），补不齐才提示再点
    /// 按缺图版分享；随后关开关页、后台离屏渲染，好了走系统分享。
    /// 补下载与渲染期间给进度 toast（polish-p2-24），不让用户干等猜测；
    /// 渲染失败 toast 与系统相册保存失败分开，不误报保存动作。
    @objc private func shareTapped() {
        guard !isRendering, authorize() else { return }
        let missingURLs = BearyShareImageRenderer.missingPhotoURLs(for: entry)
        if !missingURLs.isEmpty, !missingPhotosWarned {
            downloadMissingPhotos(missingURLs)
            return
        }
        beginShareRender()
    }

    /// opt-A17：自动补下载缺图（带进度 toast＋分享钮禁用防重复点），
    /// 全部回包或超时后复查：补齐直接分享，仍缺才警告、再点按缺图版分享。
    private func downloadMissingPhotos(_ urls: [URL]) {
        isRendering = true
        shareButton.setEnabledVisual(false)
        BearyToast.show(in: view, message: NSLocalizedString("share_image.generating", comment: ""))
        var remaining = urls.count
        var finished = false
        let finish: () -> Void = { [weak self] in
            guard let self = self, !finished, self.authorize() else { return }
            finished = true
            self.isRendering = false
            self.shareButton.setEnabledVisual(true)
            let missing = BearyShareImageRenderer.missingPhotoCount(for: self.entry)
            if missing > 0 {
                self.missingPhotosWarned = true
                BearyToast.show(in: self.view, message: NSString.localizedStringWithFormat(NSLocalizedString("share_image.missing_photos_warning", comment: "") as NSString, missing) as String)
            } else {
                self.beginShareRender()
            }
        }
        // 单张下载被取消时加载器不回调（切号等），超时兜底防分享堵死。
        DispatchQueue.main.asyncAfter(deadline: .now() + BearyShareImageMetrics.missingPhotoDownloadTimeout) {
            finish()
        }
        let photoWidth = (BearyShareImageMetrics.canvasWidth - BearyShareImageMetrics.horizontalMargin * 2)
            * BearyShareImageMetrics.renderScale
        for url in urls {
            // Use the same size as missingPhotoCount()/render. A verified
            // cold hash photo is now warmed off-main before the recheck.
            BearyImageLoader.shared.load(url: url, downsampleToWidth: photoWidth) { _ in
                DispatchQueue.main.async {
                    remaining -= 1
                    if remaining <= 0 { finish() }
                }
            }
        }
    }

    private func beginShareRender() {
        guard authorize() else { return }
        isRendering = true
        shareButton.setEnabledVisual(false)
        let entry = self.entry
        let nickname = self.nickname
        let dateString = self.dateString
        let options = self.options
        let isDark = traitCollection.userInterfaceStyle == .dark
        let avatarImage = self.avatarImage
        let presenter = self.presenter
        let scope = self.scope
        BearyShareImageRenderer.prewarmInlineEmotes(entry: entry, isDark: isDark)
        handingOffToActivity = true
        dismiss(animated: BearyMotion.animated(true)) {
            guard scope.current(entry) else { scope.lease.invalidate(); return }
            // polish-p2-24：渲染期间在呈现页给进度 toast，完成弹系统分享
            // 即撤（toast 自行到期，分享页盖在其上不冲突）。
            if let presenter = presenter {
                BearyToast.show(in: presenter.view, message: NSLocalizedString("share_image.generating", comment: ""))
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak presenter] in
                guard let verified = scope.verified(entry) else { scope.lease.invalidate(); return }
                let image = BearyShareImageRenderer.render(entry: verified, nickname: nickname, dateString: dateString, options: options, isDark: isDark, avatarImage: avatarImage)
                guard scope.verified(verified) != nil else { scope.lease.invalidate(); return }
                DispatchQueue.main.async { [weak presenter] in
                    guard let presenter = presenter, presenter.view.window != nil,
                          presenter.presentedViewController == nil,
                          scope.current(verified, requireActive: false) else { scope.lease.invalidate(); return }
                    guard let image = image else {
                        scope.lease.invalidate()
                        BearyToast.show(in: presenter.view, message: NSLocalizedString("share_image.generation_failed", comment: ""))
                        return
                    }
                    scope.whenActive(verified) { [weak presenter] in
                        guard let presenter, presenter.view.window != nil,
                              presenter.presentedViewController == nil, scope.current(verified) else { scope.lease.invalidate(); return }
                        let source = BearyShareImageActivitySource(image: image, scope: scope, entry: verified)
                        let activity = UIActivityViewController(activityItems: [source], applicationActivities: nil)
                        source.activity = activity
                        scope.lease.bindSurface(activity)
                        // iPad popover 锚点：详情页锚 ••• 钮，时间线等其余呈现页锚整页。
                        let sourceView: UIView = (presenter as? BearyDetailViewController)?.moreButton ?? presenter.view
                        BearyShareSheet.present(activity, from: presenter, sourceView: sourceView, sourceRect: sourceView.bounds) { _, _, _, _ in
                            scope.lease.invalidate()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Host lifecycle / presentation

    static func retireHost(_ host: UIViewController?) {
        BearyShareImageLease.retireHost(host)
    }

    static func hostDidDisappear(_ host: UIViewController) {
        BearyShareImageLease.hostDidDisappear(host)
    }

    static func show(from presenter: UIViewController, entry: Entry) {
        guard let scope = BearyShareImageScope.capture(from: presenter) else {
            BearyToast.show(in: presenter.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        guard scope.current(entry, requireReveal: false) else {
            scope.lease.invalidate()
            BearyToast.show(in: presenter.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak presenter] in
            let verified = scope.verified(entry)
            DispatchQueue.main.async { [weak presenter] in
                guard scope.lease.isPresentedIntent else { scope.lease.invalidate(); return }
                guard let presenter, presenter.view.window != nil,
                      presenter.presentedViewController == nil else { scope.lease.invalidate(); return }
                guard let verified, scope.current(verified, requireReveal: false) else {
                    scope.lease.invalidate()
                    BearyToast.show(in: presenter.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                    return
                }
                // Existing ordinary-lock policy: revealed is allowed. Dark
                // grid was denied before any reveal/Face ID request.
                BearyDiaryLock.requestAccessIfLocked(entry: verified, allowRevealed: true, verifiedLockState: verified.isFaceLocked) { [weak presenter] granted in
                    guard granted, let presenter, scope.lease.isPresentedIntent else {
                        scope.lease.invalidate(); return
                    }
                    scope.whenActive(verified) { [weak presenter] in
                        guard let presenter, presenter.view.window != nil,
                              presenter.presentedViewController == nil,
                              scope.current(verified) else { scope.lease.invalidate(); return }
                        let sheet = BearyShareImageOptionsViewController(entry: verified, presenter: presenter, scope: scope)
                        scope.lease.bindSurface(sheet)
                        guard BearySystemSheet.present(sheet, from: presenter) else {
                            scope.lease.invalidate()
                            return
                        }
                    }
                }
            }
        }
    }
}
