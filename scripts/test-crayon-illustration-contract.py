#!/usr/bin/env python3
"""Offline verification of exact crayon PNG alpha and Swift appearance signatures.

This reads source PNG bytes; XCTest separately tests native catalog resolution.
"""
import ast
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
        for name, samples in points.items():
            directory = CATALOG / f"beary_art_{name}.imageset"
            catalogue = json.loads((directory / "Contents.json").read_text(encoding="utf-8"))
            self.assertEqual(len(catalogue["images"]), 6)
            for scale in (1, 2, 3):
                with self.subTest(art=name, scale=scale):
                    images = []
                    for style in ("light", "dark"):
                        filename = f"{style}@{scale}x.png"
                        entries = [entry for entry in catalogue["images"] if entry["filename"] == filename]
                        self.assertEqual(len(entries), 1)
                        self.assertEqual(entries[0]["scale"], f"{scale}x")
                        self.assertEqual(entries[0].get("appearances", []),
                                         [{"appearance": "luminosity", "value": "dark"}] if style == "dark" else [])
                        images.append(decode_rgba(directory / filename))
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
                            if metric == "seedBlue":
                                return pair[1][2] > pair[0][2]
                            if metric == "rgbSum":
                                return sum(pair[0]) - sum(pair[1]) > 20
                            if metric == "invertedRGBSum":
                                return sum(pair[1]) - sum(pair[0]) > 20
                            channel = {"red": 0, "green": 1, "blue": 2}[metric]
                            return pair[0][channel] - pair[1][channel] > 20

                        self.assertTrue(contract(actual))
                        self.assertFalse(contract(actual[::-1]))           # reversed
                        self.assertFalse(contract([actual[0], actual[0]]))  # light fallback
                        self.assertFalse(contract([actual[1], actual[1]]))  # dark fallback


if __name__ == "__main__":
    unittest.main()
