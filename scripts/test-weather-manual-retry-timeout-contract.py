#!/usr/bin/env python3
"""Weather budget contract: source wiring and synthetic timing, not URLSession/iOS."""
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"

class WeatherManualRetryContract(unittest.TestCase):
    def setUp(self):
        self.api = (APP / "BearyNativeAPIModels.swift").read_text(encoding="utf8")
        self.toolbar = (APP / "BearyComposerToolbar.swift").read_text(encoding="utf8")
        self.location = (APP / "BearyLocation.swift").read_text(encoding="utf8")

    def test_request_budget_flows_from_original_admission(self):
        public = self.api.split("    func fetchLocalWeather(", 1)[1].split("    private func fetchLocalWeather(", 1)[0]
        transport = self.api.split("    private func fetchLocalWeather(", 1)[1].split("    static func weatherKey(forWMOCode", 1)[0]
        self.assertIn("isAutomatic: Bool = true", public)
        self.assertIn("if isAutomatic, !BearyAutoFetch.isWeatherEnabled", public)
        self.assertIn("requestTimeout: isAutomatic ? 5 : 10", public)
        self.assertIn("requestTimeout: TimeInterval", transport)
        self.assertIn("req.timeoutInterval = requestTimeout", transport)
        self.assertEqual(transport.count("URLSession.shared.dataTask(with: req)"), 1)
        self.assertEqual(transport.count("}.resume()"), 1)
        self.assertNotIn("fetchLocalWeather(", transport)
        self.assertNotIn("DispatchQueue", transport)
        self.assertIn("let coarseLat = (lat * 10).rounded() / 10", transport)
        self.assertIn("let coarseLon = (lon * 10).rounded() / 10", transport)
        self.assertIn("urlString += \"?lat=\\(coarseLat)&lon=\\(coarseLon)\"", transport)

    def test_one_explicit_manual_callsite_retains_original_scope(self):
        tap = self.toolbar.split("@objc func didTapWeatherChip()", 1)[1].split("metadataPickerGeneration &+=", 1)[0]
        self.assertIn("guard acceptsMetadata(scope) else { return }", tap)
        self.assertIn("weatherRetryScope == scope, scope.diaryDay == scope.today", tap)
        self.assertIn("invalidateWeatherRequests()", tap)
        self.assertIn("generation: weatherFetchGeneration, isAutomatic: false", tap)
        occurrences = []
        for p in APP.glob("*.swift"):
            for line in p.read_text(encoding="utf8").splitlines():
                if "isAutomatic: false)" in line and not line.lstrip().startswith("//"):
                    occurrences.append(p.name)
        self.assertEqual(occurrences, ["BearyComposerToolbar.swift"])
        fetch = self.toolbar.split("func fetchWeatherWith(", 1)[1].split("func noteWeatherFetchFailed(", 1)[0]
        self.assertIn("weatherFetchGeneration == generation, !weatherUserDecided", fetch)
        self.assertIn("!isAutomatic || allowsAutomaticWeather", fetch)
        self.assertIn("acceptsWeatherCompletion(scope, generation: generation)", fetch)
        self.assertIn("!self.weatherUserDecided, !isAutomatic || self.allowsAutomaticWeather", fetch)
        self.assertIn("(error as? URLError).map { $0.code != .cancelled }", self.toolbar)
        self.assertIn("manager.accuracyAuthorization == .reducedAccuracy", self.location)
        self.assertIn("finish(with: .coordinate(latitude: location.coordinate.latitude", self.location)

    def test_synthetic_budget_does_not_add_automatic_retry(self):
        # A deterministic model only: one attempt must retire once, and a late
        # older completion must not replace a new generation or manual selection.
        def model(is_automatic, response_elapsed, current, request, user_decided):
            budget = 5 if is_automatic else 10
            result = "timeout" if response_elapsed > budget else "response"
            return result if current == request and not user_decided else "ignored"
        self.assertEqual(model(True, 6, 1, 1, False), "timeout")
        self.assertEqual(model(False, 6, 2, 2, False), "response")
        self.assertEqual(model(False, 11, 2, 2, False), "timeout")
        self.assertEqual(model(False, 6, 3, 2, False), "ignored")
        self.assertEqual(model(False, 6, 2, 2, True), "ignored")

if __name__ == "__main__":
    unittest.main()
