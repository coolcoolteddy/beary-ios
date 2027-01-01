#!/usr/bin/env python3
"""Offline verification of exact crayon PNG alpha and Swift appearance signatures.

This reads source PNG bytes; XCTest separately tests native catalog resolution.
"""
import ast
import hashlib
import json
import re
import struct
import unittest
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "ios/App"
CATALOG = ROOT / "App/BearyIllustrations.xcassets"
SWIFT_TEST = ROOT / "BearyCoreTests/BearyIllustrationTests.swift"


def decode_rgba(path):
    """Read lossless 8-bit, noninterlaced RGBA PNGs, including PNG row filters."""
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", path
    offset = 8
    body = bytearray()
    while offset < len(data):
        size, tag = struct.unpack_from(">I4s", data, offset)
        payload = data[offset + 8:offset + 8 + size]
        assert len(payload) == size, path
        assert zlib.crc32(tag + payload) == struct.unpack_from(">I", data, offset + 8 + size)[0], path
        if tag == b"IHDR":
            width, height, depth, colour, compression, filters, interlace = struct.unpack(">IIBBBBB", payload)
            assert (depth, colour, compression, filters, interlace) == (8, 6, 0, 0, 0), path
        elif tag == b"IDAT":
            body.extend(payload)
        offset += 12 + size
    raw = zlib.decompress(body)
    stride = width * 4
    assert len(raw) == (stride + 1) * height, path
    rows = []
    previous = bytes(stride)
    for y in range(height):
        start = y * (stride + 1)
        mode = raw[start]
        assert mode <= 4, path
        row = bytearray(raw[start + 1:start + stride + 1])
        for x in range(stride):
            a = row[x - 4] if x >= 4 else 0
            b = previous[x]
            c = previous[x - 4] if x >= 4 else 0
            if mode == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                correction = a if pa <= pb and pa <= pc else b if pb <= pc else c
            else:
                correction = (0, a, b, (a + b) // 2)[mode]
            row[x] = (row[x] + correction) & 255
        rows.append(row)
        previous = row
    return width, height, b"".join(rows)


def premultiplied(image, x, y):
    width, height, pixels = image
    assert 0 <= x < width and 0 <= y < height
    r, g, b, a = pixels[(y * width + x) * 4:(y * width + x + 1) * 4]
    return [(channel * a + 127) // 255 for channel in (r, g, b)]


class CrayonIllustations(unittest.TestCase):
    def test_catalog_alpha_and_directional_fingerprints(self):
        swift = SWIFT_TEST.read_text(encoding="utf-8")
        signature_switch = swift.split("private func appearancePoints", 1)[1].split("private func assertAppearancePair", 1)[0]
        sections = re.split(r"        case \.(\w+):", signature_switch)
        points = {}
        for name, section in zip(sections[1::2], sections[2::2]):
            points[name] = [(int(x), int(y), metric, ast.literal_eval(light), ast.literal_eval(dark))
                            for x, y, metric, light, dark in re.findall(
                                r"AppearancePoint\(x: (\d+), y: (\d+), metric: \.(\w+),\s*"
                                r"light: (\[\[.*?\]\]),\s*dark: (\[\[.*?\]\])", section)]
        # Swift enum name differs from its asset raw value.
        points["mcp_robot"] = points.pop("mcpRobot")
        self.assertEqual(set(points), {d.stem.removeprefix("beary_art_") for d in CATALOG.glob("*.imageset")})
        self.assertTrue(all(points.values()))
        # Exact scaled files from the five approved shared originals. Existing
        # two-palette art retains every prior directional assertion.
        shared_originals = {
            "camera": ("d9dc45081bcb6bdf2fd88a4289b182ac97902b204294a21f200e31cbfaa8393e", "1efefd4321ad23c3ad099a344bb829bb113d4f1fa8995475635c36323ab9a24a", "e3780054203bbbbb2c8ae71ad9bcbfb8f16c402530a0047571c14f0daecd608a"),
            "suitcase": ("9a9b834deaa4c992a4ca794dace7ce3d5dbc035996f9ee19fc1584431213b197", "6dd92fc56cfc43ced7d6e3b1fb28f210bfa52efc3f2cc414483f6e436a1d845f", "bc590450bae900e43b928e3044ec26062515b3adcbeff701ec9df688bdbe3c09"),
            "film": ("1f75d2a5c69a682dbb80ddf0c865e0dbb55fbd7baba1413eb0d55779aef69f61", "14fcc94b53cd76be9dc1d6653c71edfeb64c4b25617216d2c5456d3ada64de23", "288c3e529267406ea62f5f2401869bedf16d3149e7b9d2d160cceb238134507d"),
            "binder": ("a81c72f47e97b6f88c459098de6e0c0edac4d1a1b909f472d868f8d5d2e87880", "d85ba632087f014b7668a529303e3d088101507e912dd3926c50d72d5b158b81", "2651558cbe3c0a46f9615a6f05a37ba99d9325056f604e47606b730a0f09b8dc"),
            "compass": ("d9662b4618d7def3a501a4d8c3c17dc70f3e62cf8741351fb7c58135e4ee77f4", "95e445f53102e739c10803276462498f4eb6d4951e4f110eeae3492fe5ada8e3", "31270c8b671cf1ce82e70ee793dbeff0e5f3269bd54b47ba796d3aa31e2be76e"),
        }
        self.assertEqual({name for name, samples in points.items()
                          if all(metric == "sharedOriginal" for _, _, metric, _, _ in samples)},
                         set(shared_originals))
        for name, samples in points.items():
            directory = CATALOG / f"beary_art_{name}.imageset"
            catalogue = json.loads((directory / "Contents.json").read_text(encoding="utf-8"))
            shared = name in shared_originals
            self.assertEqual(len(catalogue["images"]), 3 if shared else 6)
            for scale in (1, 2, 3):
                with self.subTest(art=name, scale=scale):
                    images = []
                    for style in (("light",) if shared else ("light", "dark")):
                        filename = f"{style}@{scale}x.png"
                        entries = [entry for entry in catalogue["images"] if entry["filename"] == filename]
                        self.assertEqual(len(entries), 1)
                        self.assertEqual(entries[0]["scale"], f"{scale}x")
                        self.assertEqual(entries[0].get("appearances", []),
                                         [{"appearance": "luminosity", "value": "dark"}] if style == "dark" else [])
                        images.append(decode_rgba(directory / filename))
                    if shared:
                        original = directory / f"light@{scale}x.png"
                        self.assertEqual(hashlib.sha256(original.read_bytes()).hexdigest(),
                                         shared_originals[name][scale - 1])
                        self.assertEqual(images[0][:2], (88 * scale, 88 * scale))
                        self.assertEqual(min(images[0][2][3::4]), 0)
                        self.assertGreater(max(images[0][2][3::4]), 0)
                        images.append(images[0])  # one universal asset, same exact bytes
                    light, dark = images
                    self.assertEqual(light[:2], dark[:2])
                    self.assertEqual(light[2][3::4], dark[2][3::4])
                    for x, y, metric, expected_light, expected_dark in samples:
                        actual = [premultiplied(image, x * scale + scale // 2, y * scale + scale // 2)
                                  for image in images]
                        expected = [expected_light[scale - 1], expected_dark[scale - 1]]
                        self.assertEqual(actual, expected)

                        def contract(pair):
                            for colour, reference in zip(pair, expected):
                                for channel in range(3):
                                    tolerance = 1 if metric == "seedBlue" and channel == 2 else 2
                                    if abs(colour[channel] - reference[channel]) > tolerance:
                                        return False
                            if metric == "sharedOriginal":
                                return pair[0] == pair[1]
                            if metric == "seedBlue":
                                return pair[1][2] > pair[0][2]
                            if metric == "rgbSum":
                                return sum(pair[0]) - sum(pair[1]) > 20
                            if metric == "invertedRGBSum":
                                return sum(pair[1]) - sum(pair[0]) > 20
                            channel = {"red": 0, "green": 1, "blue": 2}[metric]
                            return pair[0][channel] - pair[1][channel] > 20

                        self.assertTrue(contract(actual))
                        if shared:
                            altered = list(actual[0])
                            altered[0] = 0 if altered[0] > 127 else 255
                            self.assertFalse(contract([altered, actual[1]])) # wrong pigment
                        else:
                            self.assertFalse(contract(actual[::-1]))           # reversed
                            self.assertFalse(contract([actual[0], actual[0]]))  # light fallback
                            self.assertFalse(contract([actual[1], actual[1]]))  # dark fallback


if __name__ == "__main__":
    unittest.main()
