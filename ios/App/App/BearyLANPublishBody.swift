import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：发布体构造（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Publish bodies (same field rules as the cloud request bodies)

/// Builds the LAN publish/update request bodies with the same field rules as
/// BearyAPI.publishEntry / updateEntry (non-nil fields only, explicit nulls
/// for clears, visibility -> published mapping). Kept here so this PR does
/// not touch BearyNativeCommon; the routing piece may later share one
/// builder for both roads.
enum BearyLANPublishBody {

    static func publish(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool
    ) -> [String: Any] {
        var body: [String: Any] = ["content": content, "images": images, "client_req": clientReq]
        if let tz = timeZoneName { body["tz_name"] = tz }
        if let live = liveVideos, !live.isEmpty { body["live_videos"] = live }
        // 入库 dims（补修组C）：接收端 servePublishEntry 把 body 原样
        // 解成 Entry，img_dims 经 convertFromSnakeCase 落 imgDims。
        if let imgDims {
            let dims = imgDims.filter { images.contains($0.key) && $0.value.count >= 2 && $0.value[0] > 0 && $0.value[1] > 0 }
            if !dims.isEmpty { body["img_dims"] = dims }
        }
        if let video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        }
        if let t = title { body["title"] = t }
        if let w = weather { body["weather"] = w }
        if weather != nil, let temp = temperature { body["temperature_c"] = temp }
        if let loc = locationName { body["location_name"] = loc }
        if let district = locationDistrict { body["location_district"] = district }
        if let lat = locationLatitude { body["location_lat"] = lat }
        if let lng = locationLongitude { body["location_lng"] = lng }
        if let v = locationCountry { body["location_country"] = v }
        if let v = locationRegion { body["location_region"] = v }
        if let v = locationCity { body["location_city"] = v }
        if let v = locationStreet { body["location_street"] = v }
        if let q = quoteId { body["quote_id"] = q }
        if publishQuote { body["publish_quote"] = 1 }
        if let p = published { body["published"] = p }
        if let v = visibility {
            body["visibility"] = v
            if v == "friends" { body["published"] = 0 }
            if v == "public" { body["published"] = 1 }
            if v == "private" { body["published"] = 0 }
        }
        if let mentioned = mentionedUserId { body["mentioned_user_id"] = mentioned }
        if let tags, !tags.isEmpty { body["tags"] = tags }
        if let d = date { body["date"] = d }
        return body
    }

    static func update(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool
    ) -> [String: Any] {
        var body: [String: Any] = ["id": id, "content": content, "images": images]
        if let live = liveVideos { body["live_videos"] = live }
        if let video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        } else if clearVideo {
            body["video"] = NSNull()
        }
        if let w = weather { body["weather"] = w }
        if let q = quoteId { body["quote_id"] = q }
        if let t = title { body["title"] = t }
        if let mentioned = mentionedUserId { body["mentioned_user_id"] = mentioned }
        if clearMentioned { body["mentioned_user_id"] = NSNull() }
        if let loc = locationName { body["location_name"] = loc }
        if clearLocationName { body["location_name"] = NSNull() }
        if let district = locationDistrict { body["location_district"] = district }
        if clearLocationDistrict { body["location_district"] = NSNull() }
        if let lat = locationLatitude { body["location_lat"] = lat }
        if let lng = locationLongitude { body["location_lng"] = lng }
        if clearLocationCoords {
            body["location_lat"] = NSNull()
            body["location_lng"] = NSNull()
        }
        if let v = locationCountry { body["location_country"] = v }
        if let v = locationRegion { body["location_region"] = v }
        if let v = locationCity { body["location_city"] = v }
        if let v = locationStreet { body["location_street"] = v }
        if clearLocationDetail {
            body["location_country"] = NSNull()
            body["location_region"] = NSNull()
            body["location_city"] = NSNull()
            body["location_street"] = NSNull()
        }
        if let temp = temperature { body["temperature_c"] = temp }
        if let tags { body["tags"] = tags }
        if let baseline = baselineUpdatedAt { body["baseline_updated_at"] = baseline }
        if force { body["force"] = true }
        if silentImageSwap { body["silent_image_swap"] = true }
        return body
    }
}
