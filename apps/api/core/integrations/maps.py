"""
The one entry point for maps: `maps.get()` returns the active provider module (Admin → Settings → Google Maps →
Provider). Both modules expose the same functions and return shapes:

    configured() · autocomplete() · place_details() · reverse_geocode() · geocode_text() · route()

Provider-independent helpers (distance, Plus Codes, the offline label) are re-exported here.
"""
from __future__ import annotations

from types import ModuleType

from core import settings_service

from . import google_maps, maps_simulation
from .google_maps import DETOUR_FACTOR, haversine_m, is_plus_code, offline_place, plus_code, short_plus_code  # noqa: F401


def provider() -> str:
    return settings_service.get("maps.google").provider


def get() -> ModuleType:
    return maps_simulation if provider() == "simulation" else google_maps


def is_simulation() -> bool:
    return provider() == "simulation"
