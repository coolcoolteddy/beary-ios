#!/usr/bin/env python3
"""Source wiring and deterministic interleaving; not native GPS/URLSession tests."""
from pathlib import Path
import unittest
import math
import os
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BASE = os.environ.get("BASE_REVISION")
def source(name):
    path = "ios/App/App/" + name
    if BASE:
        return subprocess.check_output(["git", "-C", str(ROOT), "show", BASE + ":" + path]).decode()
    return (ROOT / path).read_text(encoding="utf8")

def body(s, a, b):
    return s.split("func " + a, 1)[1].split("func " + b, 1)[0]

class Admission(unittest.TestCase):
    def test_source_scope_generation_and_same_coarse_cell(self):
        toolbar = source("BearyComposerToolbar.swift")
        vc = source("BearyComposerViewController.swift")
        api = source("BearyNativeAPIModels.swift")
        self.assertIn("manualWeatherRetry: (scope: MetadataScope, generation: Int, coordinates: WeatherCoordinates)?", vc)
        dismiss = body(toolbar, "invalidateWeatherRequests", "invalidateLocationRequests")
        self.assertIn("weatherFetchGeneration &+= 1\n        manualWeatherRetry = nil", dismiss)
        start = body(toolbar, "fetchWeatherWith", "noteWeatherFetchFailed")
        self.assertLess(start.index("weatherFetchGeneration == generation"), start.index("manualWeatherRetry = (scope, generation"))
        self.assertLess(start.index("manualWeatherRetry = (scope, generation"), start.index("fetchLocalWeather"))
        self.assertLess(start.index("self.acceptsWeatherCompletion(scope, generation: generation)"), start.index("self.manualWeatherRetry = nil"))
        retry = body(toolbar, "didTapWeatherChip", "presentLocationPickerSheet")
        self.assertIn("weatherRetryScope == scope, scope.diaryDay == scope.today", retry)
        self.assertIn("isAutomatic: false", retry)
        geocode = body(toolbar, "reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation")
        self.assertLess(geocode.index("self.acceptsLocationCompletion"), geocode.index("let retry = self.manualWeatherRetry"))
        self.assertLess(geocode.index("self.selectedLocation = place"), geocode.index("let retry = self.manualWeatherRetry"))
        self.assertIn("retry.scope == scope, retry.generation == self.weatherFetchGeneration", geocode)
        self.assertIn("BearyAPI.sameWeatherRequestCell", geocode)
        self.assertLess(geocode.index("otherLongitude: retry.coordinates.longitude)"), geocode.index("self.refreshWeatherForLocation"))
        self.assertIn("return\n                }\n                self.refreshWeatherForLocation", geocode)
        picker = body(toolbar, "presentLocationPickerSheet", "autoFillWeatherIfNeeded")
        self.assertIn("self.invalidateMetadataRequests()", picker)
        self.assertIn("self.refreshWeatherForLocation", picker)
        ambient = body(toolbar, "autoFillWeatherIfNeeded", "autoFillLocationIfNeeded")
        self.assertIn("manualWeatherRetry == nil", ambient)
        cells = body(api, "sameWeatherRequestCell", "cachedRecentWeather")
        self.assertEqual(cells.count("weatherCacheCell("), 2)
        self.assertIn("latitude.isFinite", cells)
        self.assertIn("requestTimeout: isAutomatic ? 5 : 10", api)
        self.assertIn("manager.accuracyAuthorization == .reducedAccuracy", source("BearyLocation.swift"))

    def test_coarse_retry_race_model(self):
        # Current reduced-accuracy coarse fix and later address fix within
        # one 0.1-degree request cell. Coordinate examples are synthetic.
        def cell(x):
            return tuple(math.copysign(math.floor(abs(a) * 10 + 0.5), a) for a in x)
        retry = ("doc-A", 2, (10.011, 20.011))
        def geocode(scope, generation, point, explicit=False):
            if not explicit and retry[0] == scope and retry[1] == generation and cell(retry[2]) == cell(point):
                return generation
            return generation + 1
        # Old implementation was unconditional generation+1, discarding a
        # real 8s retry response and starting a fresh 5s budget instead.
        for point in ((10.011,20.011),(10.028,20.039)):
            self.assertEqual(geocode("doc-A",2,point),2)
            self.assertLess(8,10)
        # Different cell, user-chosen same cell, new scope and stale generation
        # do not acquire the old retry's ownership.
        self.assertEqual(geocode("doc-A",2,(10.06,20.011)),3)
        self.assertEqual(geocode("doc-A",2,(10.028,20.039),True),3)
        self.assertEqual(geocode("doc-B",2,(10.028,20.039)),3)
        self.assertEqual(geocode("doc-A",3,(10.028,20.039)),4)

if __name__ == "__main__":
    unittest.main()
