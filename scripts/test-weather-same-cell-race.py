"""Synthetic editor callback schedules + Swift wiring checks. No GPS or network."""
import itertools
import math
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SOURCE = (APP / "BearyComposerToolbar.swift").read_text(encoding="utf8")
A, B, C = (10.011, -20.011), (10.028, -20.039), (10.028, -20.051)


def body(start, end):
    return SOURCE.split("func " + start, 1)[1].split("func " + end, 1)[0]


def cell(point):
    return tuple(math.copysign(math.floor(abs(v) * 10 + .5), v) for v in point)


class Editor:
    """One autoFillWeatherIfNeeded, with independently delivered GPS and place."""
    def __init__(self, share=True):
        self.share = share
        self.requests = []
        self.weather = self.pending = self.source = None
        self.scope = dict(owner=1, session=1, day=1, zone=1, clear=1)
        self.ticket = None
        self.live = self.authorized = True

    def start(self, point):
        self.ticket = self.scope.copy()
        self.pending = len(self.requests)
        self.requests.append(point)

    def geocode(self, point, place=True, explicit=False):
        if not self.live:
            return
        same = lambda p: p is not None and cell(p) == cell(point)
        reuse = self.share and not explicit and (same(self.source) or
                (self.pending is not None and same(self.requests[self.pending])))
        if place and self.source != point and not (reuse and same(self.source)):
            self.weather = self.source = None
        if not reuse:
            self.start(point)

    def reply(self, index, result):
        if not self.live or not self.authorized or self.scope != self.ticket or self.pending != index:
            return
        self.pending = None
        if result:
            self.source = self.requests[index]
            self.weather = result


class Race(unittest.TestCase):
    def test_original_loss_and_shared_request(self):
        for first, share in itertools.product((False, True), repeat=2):
            e = Editor(share)
            e.start(A)
            if first:
                e.reply(0, "sun")
            e.geocode(B)
            if not first:
                e.reply(0, "sun")
            e.reply(1, None)  # W2 timeout only exists on the old path
            self.assertEqual(len(e.requests), 1 if share else 2)
            self.assertEqual(e.weather, "sun" if share else None)

    def test_late_failures_and_duplicates(self):
        for order in itertools.permutations(("place", "success", "stale")):
            e = Editor()
            e.start(C)
            e.start(A)
            for event in order:
                if event == "place":
                    e.geocode(B)
                elif event == "success":
                    e.reply(1, "rain")
                else:
                    e.reply(0, "snow")
            e.reply(1, None)
            self.assertEqual((e.weather, len(e.requests)), ("rain", 2))

    def test_replacement_and_fallback(self):
        for point, explicit in ((C, False), (B, True)):
            e = Editor()
            e.start(A)
            e.geocode(point, explicit=explicit)
            e.reply(0, "stale")
            self.assertIsNone(e.weather)
            e.reply(1, "current")
            self.assertEqual(e.weather, "current")
        for first in (A, None):
            e = Editor()
            e.start(first)
            e.reply(0, None)
            e.geocode(B, place=False)
            self.assertEqual(e.requests, [first, B])

    def test_retired_while_shared(self):
        for change in ("owner", "session", "day", "zone", "clear", "close", "revoke"):
            with self.subTest(change=change):
                e = Editor()
                e.start(A)
                e.geocode(B)
                if change == "close":
                    e.live = False
                elif change == "revoke":
                    e.authorized = False
                else:
                    e.scope[change] += 1
                e.reply(0, "stale")
                self.assertIsNone(e.weather)

    def test_entry_and_invalidation_wiring(self):
        start = body("autoFillWeatherIfNeeded", "autoFillLocationIfNeeded")
        self.assertIn("autoFillLocationIfNeeded()", start)
        self.assertIn("BearyOneShotLocation.request", start)
        geo = body("reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation")
        self.assertLess(geo.index("self.acceptsLocationCompletion"), geo.index("self.canReuseAmbientWeather"))
        self.assertLess(geo.index("self.canReuseAmbientWeather"), geo.index("self.reconcileAutomaticWeather"))
        self.assertLess(geo.index("self.selectedLocation = place"), geo.index("if reuseWeather { return }"))
        self.assertLess(geo.index("if reuseWeather { return }"), geo.index("self.refreshWeatherForLocation"))
        self.assertIn("ambientWeather = nil", body("invalidateWeatherRequests", "invalidateLocationRequests"))
        self.assertIn("invalidateWeatherRequests()", body("refreshWeatherForLocation", "clearQuoteWeatherEmotes"))
        self.assertIn("invalidateWeatherRequests()", body("didTapWeatherChip", "presentLocationPickerSheet"))
        self.assertNotIn("canReuseAmbientWeather", body("presentLocationPickerSheet", "autoFillWeatherIfNeeded"))

    def test_retry_keeps_source_across_failures(self):
        picker = body("presentLocationPickerSheet", "autoFillWeatherIfNeeded")
        self.assertIn("source: .pickedLocation", picker)
        geo = body("reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation")
        self.assertIn("source: .ambientGPS", geo)
        auto = body("autoFillWeatherIfNeeded", "autoFillLocationIfNeeded")
        self.assertIn("source: .ambientGPS", auto)
        self.assertEqual(auto.count("source: .ip"), 3)
        self.assertIn("source: locationUserDecided ? .pickedLocation : .ambientGPS", auto)
        fetch = body("fetchWeatherWith", "noteWeatherFetchFailed")
        self.assertNotIn("locationUserDecided", fetch)
        self.assertIn("error: error, scope: scope, source: source", fetch)
        failure = body("noteWeatherFetchFailed", "showSavingBanner")
        self.assertIn("weatherRetryCoordinates = (latitude: latitude, longitude: longitude, source: source)", failure)
        self.assertIn("source != .ip", failure)

    def test_tap_checks_origin_before_consuming_ticket(self):
        tap = body("didTapWeatherChip", "presentLocationPickerSheet")
        self.assertLess(tap.index("canRetryWeather(coordinates)"), tap.index("invalidateWeatherRequests()"))
        self.assertIn("source: coordinates.source", tap)
        self.assertIn("generation: weatherFetchGeneration, isAutomatic: false", tap)
        self.assertLess(tap.index("if weatherRetryAvailable {"), tap.index("BearyWeatherPickerSheetViewController"))
        allowed = body("canRetryWeather", "didTapWeatherChip")
        self.assertIn("case .ambientGPS: return hasLocationPermission", allowed)
        self.assertIn("case .ip: return false", allowed)
        self.assertIn("weatherCoordinates(of: selectedLocation) ==", allowed)
        self.assertNotIn("isWeatherEnabled", allowed + tap)
        fetch = body("fetchWeatherWith", "noteWeatherFetchFailed")
        self.assertIn("if isAutomatic && ambientGPS && !allowsAmbientLocation", fetch)
        self.assertIn("!ambientGPS || (isAutomatic ? self.allowsAmbientLocation : self.hasLocationPermission)", fetch)
        self.assertIn("!isAutomatic || self.allowsAutomaticWeather", fetch)

    def test_manual_gps_uses_original_coordinates_and_os_permission_only(self):
        self.assertIn("private var hasLocationPermission: Bool", SOURCE)
        permission = SOURCE.split("private var hasLocationPermission: Bool")[1].split("private var allowsAmbientLocation")[0]
        self.assertIn("switch CLLocationManager().authorizationStatus", permission)
        self.assertIn("default: return false", permission)
        self.assertNotIn("BearyAutoFetch", permission)
        self.assertIn("BearyAutoFetch.isLocationEnabled && hasLocationPermission", SOURCE)
        tap = body("didTapWeatherChip", "presentLocationPickerSheet")
        self.assertIn("guard acceptsMetadata(scope)", tap)
        self.assertIn("weatherRetryScope == scope, scope.diaryDay == scope.today", tap)
        self.assertIn("fetchWeatherWith(latitude: coordinates.latitude, longitude: coordinates.longitude", tap)
        fetch = body("fetchWeatherWith", "noteWeatherFetchFailed")
        self.assertNotIn("BearyOneShotLocation.request", tap + fetch)
        self.assertNotIn("allowsAmbientLocation", body("canRetryWeather", "didTapWeatherChip") + tap)
        completion = fetch.split("DispatchQueue.main.async")[1]
        self.assertLess(completion.index("self.acceptsWeatherCompletion"), completion.index("self.hasLocationPermission"))
        self.assertLess(completion.index("self.hasLocationPermission"), completion.index("switch result"))
        self.assertIn("self.manualWeatherRetry?.generation != generation", completion)

    def test_late_geocode_cannot_cancel_manual_retry_on_preference_change(self):
        geo = body("reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation")
        denied = geo.split("guard self.allowsAmbientLocation else {")[1].split("let reuseWeather")[0]
        self.assertIn("let revoked = !self.hasLocationPermission", denied)
        self.assertIn("self.manualWeatherRetry != nil || self.weatherRetryCoordinates?.source == .ambientGPS", denied)
        self.assertIn("if self.ambientWeather != nil || revoked {", denied)
        self.assertEqual(denied.count("self.invalidateWeatherRequests()"), 1)
        self.assertNotIn("fetchWeatherWith", denied)
        self.assertIn("return", denied)
        # Starting a manual retry retires any automatic in-flight marker.
        reset = body("invalidateWeatherRequests", "invalidateLocationRequests")
        self.assertIn("ambientWeather = nil", reset)
        self.assertIn("if ambientGPS, isAutomatic, let latitude, let longitude", SOURCE)

    def test_scope_and_permission_wiring(self):
        checks = body("currentMetadataScope", "weatherCoordinates")
        for token in ("draftDocumentIdentity.generation", "currentOwner()", "currentDiaryDateKey()",
                      "diaryTodayKey()", "timeZone:", "editDocumentClearIsCurrent",
                      "scope == currentMetadataScope()", "!metadataRetired", "!isClosing"):
            self.assertIn(token, checks)
        reuse = body("canReuseAmbientWeather", "reverseGeocodeAndSetCurrentLocation")
        for token in ("request.scope == scope", "request.generation == weatherFetchGeneration",
                      "BearyAPI.sameWeatherRequestCell", "allowsAutomaticWeather"):
            self.assertIn(token, reuse)
        fetch = body("fetchWeatherWith", "noteWeatherFetchFailed")
        self.assertLess(fetch.index("ambientWeather = ("), fetch.index("fetchLocalWeather"))
        self.assertLess(fetch.index("self.acceptsWeatherCompletion"), fetch.index("self.ambientWeather = nil"))
        self.assertLess(fetch.index("self.ambientWeather = nil"), fetch.index("switch result"))
        self.assertLess(fetch.index("guard let key = fetched.weatherKey"), fetch.index("self.ambientWeather = ("))
        self.assertIn("self.allowsAmbientLocation", fetch)
        self.assertIn("request.fetchedAt == nil", fetch)
        self.assertIn("guard let fetchedAt = request.fetchedAt else { return allowsAutomaticWeather }", reuse)
        self.assertNotIn("guard allowsAutomaticWeather", reuse)
        geo = body("reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation")
        self.assertLess(geo.index("let retry = self.manualWeatherRetry"), geo.index("if !self.allowsAutomaticWeather"))
        self.assertIn("self.invalidateWeatherRequests()", geo.split("if !self.allowsAutomaticWeather")[1])
        self.assertIn("BearyAPI.weatherRecentCacheTTL", reuse)
        self.assertIn("automaticWeatherCoordinates == request.coordinates", reuse)
        self.assertIn("case .authorizedAlways, .authorizedWhenInUse: return true", SOURCE)
        self.assertIn("let ambientGPS = source == .ambientGPS", fetch)
        self.assertIn("self.allowsAmbientLocation", body("reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation"))


if __name__ == "__main__":
    unittest.main()
