#!/usr/bin/env python3
"""Static wiring and synthetic intent model; not native UI/GPS/storage tests."""
from pathlib import Path
from dataclasses import dataclass, replace

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
toolbar = (ROOT / "BearyComposerToolbar.swift").read_text()
draft = (ROOT / "BearyComposerDraft.swift").read_text()
controller = (ROOT / "BearyComposerViewController.swift").read_text()
publish = (ROOT / "BearyComposerPublish.swift").read_text()


def body(source, name, successor):
    return source[source.index("func " + name):source.index("func " + successor)]


def source_contract():
    change = body(toolbar, "metadataDidChange", "didTapDateMeta")
    assert all(s in change for s in ("refreshMetaRow", "scheduleDraftSave()", "updatePublishState()"))
    assert "metadataFreshDocumentOwner == BearyBookmarkStore.currentOwner()" in toolbar
    assert "scope == currentMetadataScope()" in toolbar
    assert "timeZone: diaryDateTimeZone.identifier" in toolbar
    assert "owner: BearyBookmarkStore.currentOwner()" in toolbar
    assert "scope.diaryDay == scope.today" in toolbar
    assert "self.metadataPickerGeneration == pickerGeneration" in toolbar
    assert "self.weatherUserDecided = true" in toolbar
    assert toolbar.count("self.locationUserDecided = true") == 2
    assert "self.weatherRetryScope = scope" not in toolbar  # failure stores current ticket below
    assert "weatherRetryScope = scope" in toolbar and "weatherRetryScope == scope" in toolbar
    weather = body(toolbar, "fetchWeatherWith", "noteWeatherFetchFailed")
    assert "self.acceptsWeatherCompletion(scope, generation: generation)" in weather
    weather_completion = body(toolbar, "acceptsWeatherCompletion", "acceptsLocationCompletion")
    assert "weatherFetchGeneration == generation" in weather_completion
    assert "guard acceptsMetadata(scope)" in weather_completion
    assert "invalidateWeatherRequests()" in weather_completion
    assert "if acceptsMetadata(currentMetadataScope()) { refreshMetaRow() }" in weather_completion
    assert "self.automaticWeatherCoordinates = WeatherCoordinates" in weather
    assert "self.metadataDidChange(weatherFade: changed)" in weather
    assert "weatherDisplayOnlyTemperature = fetched.temperature" in weather
    geocode = body(toolbar, "reverseGeocodeAndSetCurrentLocation", "refreshWeatherForLocation")
    assert "self.acceptsLocationCompletion(scope, generation: generation)" in geocode
    location_completion = body(toolbar, "acceptsLocationCompletion", "invalidateWeatherRequests")
    assert "locationFetchGeneration == generation" in location_completion
    assert "guard acceptsMetadata(scope)" in location_completion
    assert "invalidateLocationRequests()" in location_completion
    assert "autoLocationFillAttempted = false" in location_completion
    assert "self.reconcileAutomaticWeather(for: place)" in geocode
    assert "self.metadataDidChange(animated: true)" in geocode
    location = body(toolbar, "autoFillLocationIfNeeded", "reverseGeocodeAndSetCurrentLocation")
    assert "case .denied, .unavailable:\n                    self.autoLocationFillInFlight = false" in location
    assert "fetchWeatherWith" not in location
    assert "autoFillWeatherIfNeeded()" not in draft[:draft.index("func restoreDraft()")]
    assert "autoFillWeatherIfNeeded()" not in publish
    assert "metadataFreshDocumentOwner = current.owner" in draft
    assert "metadataFreshDocumentOwner = draft == nil" in draft
    assert "current.owner == restoreMetadataScope.owner" in draft
    assert "self.acceptsMetadata(self.currentMetadataScope())" in draft
    assert "if draft == nil { autoFillWeatherIfNeeded() }" in draft
    assert controller.count("retireMetadataForBusyEditor()") == 3
    picker = body(toolbar, "presentLocationPickerSheet", "autoFillWeatherIfNeeded")
    assert picker.index("self.reconcileAutomaticWeather(for: location)") < picker.index("self.selectedLocation = location")
    assert picker.index("self.reconcileAutomaticWeather(for: nil)") < picker.index("self.selectedLocation = nil")
    assert picker.count("self.metadataDidChange(animated: true)") == 2
    reconcile = body(toolbar, "reconcileAutomaticWeather", "acceptsWeatherCompletion")
    assert "guard weatherIsAutoFilled else { return }" in reconcile
    assert "if source == next { return }" in reconcile
    assert "weatherCoordinates(of: selectedLocation) == next" in reconcile
    clear = body(toolbar, "clearAutomaticWeather", "reconcileAutomaticWeather")
    assert all(x in clear for x in ("selectedWeather = nil", "selectedTemperature = nil",
                                   "weatherIsAutoFilled = false", "automaticWeatherCoordinates = nil"))
    reset = body(toolbar, "resetMetadataForDocumentReplacement", "retireMetadataForBusyEditor")
    assert all(x in reset for x in ("invalidateMetadataRequests()", "automaticWeatherCoordinates = nil",
                                    "metadataFreshDocumentOwner = nil", "weatherIsAutoFilled = false",
                                    "locationIsAutoFilled = false", "weatherUserDecided = false",
                                    "locationUserDecided = false"))
    setup = body(draft, "setupEditContent", "fetchEditEntryForMissingQuote")
    assert setup.index("resetMetadataForDocumentReplacement()") < setup.index("selectedWeather = entry.weather")
    replacement = body(draft, "beginDraftDocumentReplacement", "replaceDraftDocument")
    assert "resetMetadataForDocumentReplacement()" in replacement
    checkpoint = body(publish, "applyEditCheckpoint", "restoreCheckpointQuote")
    assert checkpoint.index("resetMetadataForDocumentReplacement()") < checkpoint.index("selectedWeather = checkpoint.weather")
    assert "checkpoint.accountId == editCheckpointAccountId()" in checkpoint
    offer = body(publish, "maybeOfferEditCheckpointRestore", "editCheckpointDiffersFromOriginal")
    # The checkpoint receipt now carries the same captured metadata scope
    # through a shared gate instead of maintaining a parallel pending token.
    assert "metadataScope: currentMetadataScope()" in offer
    assert "self.pendingEditCheckpoint = (snapshot, scope)" in offer
    gate = body(publish, "checkpointScopeIsCurrent", "checkpointPromptIsCurrent")
    assert "current.owner == scope.metadataScope.owner" in gate
    assert "current.document == scope.metadataScope.document" in gate
    assert "acceptsMetadata(current)" in gate
    assert "self.checkpointScopeIsCurrent(entryId: entryId, scope: scope," in offer
    promptGate = body(publish, "checkpointPromptIsCurrent", "editCheckpointDiffersFromOriginal")
    assert "receipt.accountId == editCheckpointAccountId()" in promptGate
    assert "checkpointScopeIsCurrent(entryId: receipt.entryId, scope: scope," in promptGate
    prompt = body(publish, "maybePresentEditCheckpointPrompt", "maybePresentCorruptCheckpointPrompt")
    assert prompt.count("checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope") == 4
    assert "pendingEditCheckpoint = nil" in prompt
    assert prompt.index("validateReadCheckpointAsync(snapshot.receipt)") < prompt.index("applyEditCheckpoint(snapshot.checkpoint)")
    corrupted = body(publish, "maybePresentCorruptCheckpointPrompt", "applyEditCheckpoint")
    assert corrupted.count("checkpointPromptIsCurrent(receipt, scope: scope") == 2
    assert "discardReadCheckpointAsync(receipt)" in corrupted



@dataclass(frozen=True)
class Scope:
    owner: tuple = (1, 1, 1)
    document: int = 0
    day: str = "today"
    today: str = "today"
    tz: str = "Asia/Shanghai"


class Editor:
    def __init__(self):
        self.scope = Scope()
        self.fresh_owner = None
        self.editing = self.busy = self.retired = False
        self.weather_enabled = self.location_enabled = True
        self.weather = self.location = self.temp = self.origin = None
        self.auto_weather = False
        self.weather_busy = self.location_busy = False
        self.manual_weather = self.manual_location = False
        self.w = self.l = self.saves = self.updates = 0
        self.retry_ticket = None

    def fresh(self):
        self.fresh_owner = self.scope.owner

    def current(self, scope):
        return scope == self.scope and not self.busy and not self.retired

    def ambient(self):
        return (not self.editing and self.scope.owner == self.fresh_owner
                and self.scope.day == self.scope.today)

    def admit(self, kind, explicit=False):
        if not self.current(self.scope) or self.scope.day != self.scope.today:
            return None
        if not explicit and not self.ambient():
            return None
        if kind == "weather":
            if self.manual_weather or not self.weather_enabled:
                return None
            self.w += 1
            self.retry_ticket = None
            self.weather_busy = True
            return self.scope, self.w
        if self.manual_location or not self.location_enabled:
            return None
        self.l += 1
        self.location_busy = True
        return self.scope, self.l

    def commit(self):
        self.saves += 1
        self.updates += 1

    def settle(self, kind, ticket, value):
        scope, gen = ticket
        if kind == "weather":
            if self.w != gen:
                return False
            self.weather_busy = False
            if not self.current(scope) or self.manual_weather or not self.weather_enabled:
                return False
            self.weather = value
            self.auto_weather = True
        else:
            if self.l != gen:
                return False
            self.location_busy = False
            if not self.current(scope) or self.manual_location or not self.location_enabled or not self.ambient():
                return False
            self.location = value
        self.commit()
        return True

    def restore_checkpoint(self, weather, location):
        # Same document, owner, date: generations still retire old requests.
        self.w += 1
        self.l += 1
        self.weather_busy = self.location_busy = False
        self.retry_ticket = self.fresh_owner = self.origin = self.temp = None
        self.manual_weather = self.manual_location = self.auto_weather = False
        self.weather, self.location = weather, location

    def choose(self, kind, value):
        if kind == "weather":
            self.manual_weather = True
            self.weather = value
            self.auto_weather = False
            self.temp = self.origin = None
            self.w += 1
            self.weather_busy = False
        else:
            self.manual_location = True
            if self.auto_weather and (value is None or (self.origin or self.location) != value):
                self.weather = self.temp = self.origin = None
                self.auto_weather = False
            self.location = value
            self.w += 1
            self.l += 1
            self.weather_busy = self.location_busy = False
        self.retry_ticket = None
        self.commit()


def model_contract():
    e = Editor()
    assert e.admit("weather") is None              # load failure/not read yet
    e.editing = True; e.fresh()
    assert e.admit("weather") is None              # saved edit
    assert e.admit("location") is None
    t = e.admit("weather", explicit=True)
    assert e.settle("weather", t, "cloud")         # explicit place today
    assert e.saves == e.updates == 1
    e = Editor(); e.fresh()
    w = e.admit("weather"); l = e.admit("location")
    e.choose("weather", None)
    assert not e.settle("weather", w, "late")      # explicit clear
    assert e.settle("location", l, "town")         # independent fields
    assert e.weather is None and e.saves == e.updates == 2
    e = Editor(); e.fresh()
    w = e.admit("weather"); l = e.admit("location")
    e.choose("location", None)
    assert not e.settle("weather", w, "late")      # previous coordinates
    assert not e.settle("location", l, "late")
    e = Editor(); e.fresh()
    for change in (
        {"owner": (1, 2, 1)}, {"owner": (2, 3, 2)}, {"document": 1},
        {"day": "past"}, {"today": "next-day"}, {"tz": "UTC"},
    ):
        e.scope = Scope(); e.fresh()
        w = e.admit("weather"); l = e.admit("location")
        e.scope = replace(e.scope, **change)
        assert not e.settle("weather", w, "late")
        assert not e.settle("location", l, "late")
    e.scope = Scope(); e.fresh()
    w = e.admit("weather"); e.busy = True
    assert not e.settle("weather", w, "late")
    e.busy = False; e.retired = True
    assert not e.settle("weather", w, "late")
    e = Editor(); e.fresh()
    w = e.admit("weather"); e.weather_enabled = False
    assert not e.settle("weather", w, "late")
    e.scope = replace(e.scope, day="past")
    assert e.admit("weather", explicit=True) is None
    e = Editor(); e.fresh()
    old = e.admit("weather"); e.retry_ticket = old
    new = e.admit("weather")
    assert e.retry_ticket is None
    assert not e.settle("weather", old, "old")
    assert e.settle("weather", new, "new")
    # Old derived weather must not survive a changed/cleared place when a
    # new provider fails, is disabled, or receives no coordinate.
    for target in ("new-coord", None, "address-without-coordinates"):
        e = Editor(); e.fresh()
        e.location = e.origin = "old-coord"
        e.weather, e.temp, e.auto_weather = "sun", 21, True
        e.weather_enabled = False
        e.choose("location", target)
        assert e.weather is None and e.temp is None and e.origin is None
        assert not e.auto_weather and e.saves == e.updates == 1
        assert e.admit("weather", explicit=True) is None
    e = Editor(); e.fresh()
    e.location = e.origin = "same-coordinates"
    e.weather, e.temp, e.auto_weather = "sun", 21, True
    e.choose("location", "same-coordinates")
    assert e.weather == "sun" and e.temp == 21
    e.choose("weather", "manual")
    e.choose("location", "different")
    assert e.weather == "manual"
    e = Editor(); e.fresh()
    for change in ({"today": "tomorrow"}, {"tz": "UTC"}):
        e.scope = Scope(); e.fresh()
        w = e.admit("weather"); l = e.admit("location")
        e.scope = replace(e.scope, **change)
        assert not e.settle("weather", w, "late") and not e.weather_busy
        assert not e.settle("location", l, "late") and not e.location_busy
    e = Editor(); e.fresh()
    old = e.admit("weather"); new = e.admit("weather")
    assert not e.settle("weather", old, "old") and e.weather_busy
    assert e.settle("weather", new, "new") and not e.weather_busy
    e = Editor(); e.editing = True
    e.choose("location", "before")
    old = e.admit("weather", explicit=True)
    same_scope = e.scope
    e.restore_checkpoint(None, "saved")
    assert e.scope == same_scope and e.weather is None and e.origin is None
    assert not e.settle("weather", old, "late-before-checkpoint")
    e.choose("location", "new")
    new = e.admit("weather", explicit=True)
    assert not e.settle("weather", old, "late-before-checkpoint") and e.weather_busy
    assert e.settle("weather", new, "new-current")



if __name__ == "__main__":
    source_contract()
    model_contract()
    print("PASS: metadata source wiring and synthetic intent model (native tests not run)")
