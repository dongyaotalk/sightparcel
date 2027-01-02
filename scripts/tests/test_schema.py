import copy
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_schema as cs


class SchemaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.validator = staticmethod(cs.compile_artifact_schema())

    def validate(self, manifest):
        return cs.validate_manifest_bytes(json.dumps(manifest).encode("utf-8"), self.validator)

    def composite(self):
        m = cs.sample_editable_manifest()
        m["annotations"] = []
        m["required_features"] = ["composite-1"]
        m["source"]["bounds"].update(x=0, y=0)
        m["crop"].update(x=0, y=0)
        m["source"]["composite"] = {
            "mapping": "resampled_composite", "scale_num": 2, "scale_den": 1,
            "segments": [
                {"index": i, "rotation": 90 * i, "scale_num": i + 1, "scale_den": 1,
                 "source_rect_px": {"x": 0, "y": 0, "width": n, "height": n},
                 "dest_rect_px": {"x": i * 32, "y": 0, "width": 32, "height": 32},
                 "resampling": "nearest" if i == 0 else "none"}
                for i, n in enumerate((16, 32))
            ],
        }
        return m

    def test_composite_feature_binding_and_same_density(self):
        m = self.composite()
        self.validate(m)
        mapping = m["source"]["composite"]
        first = mapping["segments"][0]
        first.update(scale_num=2, resampling="none")
        first["source_rect_px"].update(width=32, height=32)
        self.assertRaises(cs.InvalidManifestError, self.validate, m)
        mapping["mapping"] = "same_density_composite"
        self.validate(m)
        m["required_features"].clear()
        self.assertRaises(cs.InvalidManifestError, self.validate, m)
        for m in (cs.sample_editable_manifest(), cs.sample_flattened_share_manifest()):
            m["required_features"].append("composite-1")
            self.assertRaises(cs.InvalidManifestError, self.validate, m)

    def test_composite_metadata_closed_local_checked_before_support(self):
        for field, value in (("index", 1), ("rotation", 360), ("scale_den", 0),
                             ("scale_num", 3), ("resampling", "none"), ("resampling", "unknown"),
                             ("display_id", 12), ("timestamp", 123)):
            m = self.composite()
            m["required_features"].append("future-feature")
            m["source"]["composite"]["segments"][0][field] = value
            self.assertRaises(cs.InvalidManifestError, self.validate, m)
        m = self.composite()
        m["source"]["composite"].update(scale_num=4, scale_den=2)
        self.assertRaises(cs.InvalidManifestError, self.validate, m)
        for rect, field, value in (("dest_rect_px", "x", 1), ("source_rect_px", "x", -1),
                                   ("source_rect_px", "y", 32768), ("source_rect_px", "height", 1)):
            m = self.composite()
            m["source"]["composite"]["segments"][0][rect][field] = value
            self.assertRaises(cs.InvalidManifestError, self.validate, m)

    def scroll(self):
        m = cs.sample_editable_manifest()
        m["annotations"] = []
        m["required_features"] = ["scroll-1"]
        m["source"]["bounds"] = {"x": 0, "y": 0, "width": 160, "height": 400}
        m["crop"] = {"x": 0, "y": 0, "width": 160, "height": 400}
        m["resources"] = [dict(m["resources"][0], width=160, height=400)]
        m["source"]["scroll"] = {
            "method": "scroll",
            "mapping": "stitched",
            "direction": "down",
            "viewport_width": 160,
            "viewport_height": 120,
            "frames_merged": 5,
            "segment_index": 0,
            "sticky_top_px": 16,
            "sticky_bottom_px": 12,
            "min_confidence_bp": 9950,
        }
        return m

    def test_scroll_feature_binding_semantics_and_exclusion(self):
        m = self.scroll()
        self.validate(m)

        # Removing scroll-1 feature while scroll metadata is present fails.
        no_feat = copy.deepcopy(m)
        no_feat["required_features"] = []
        self.assertRaises(cs.InvalidManifestError, self.validate, no_feat)

        # Adding scroll-1 without source.scroll fails (including flattened_share).
        for base in (cs.sample_editable_manifest(), cs.sample_flattened_share_manifest()):
            base["required_features"].append("scroll-1")
            self.assertRaises(cs.InvalidManifestError, self.validate, base)

        # Combining composite and scroll metadata fails.
        both = self.composite()
        both["required_features"].append("scroll-1")
        both["source"]["scroll"] = {
            "method": "scroll", "mapping": "stitched", "direction": "down",
            "viewport_width": 64, "viewport_height": 32, "frames_merged": 1,
            "segment_index": 0, "sticky_top_px": 0, "sticky_bottom_px": 0, "min_confidence_bp": 10000,
        }
        self.assertRaises(cs.InvalidManifestError, self.validate, both)

        # Invalid scroll fields checked before unknown required_features.
        for field, value in (
            ("method", "region"),
            ("mapping", "native_single"),
            ("direction", "up"),
            ("viewport_width", 128),
            ("viewport_height", 401),
            ("frames_merged", 1),
            ("frames_merged", 2),
            ("frames_merged", 300),
            ("sticky_top_px", 41),
            ("min_confidence_bp", 0),
            ("window_title", "leaked"),
        ):
            bad = self.scroll()
            bad["required_features"].append("future-feature")
            bad["source"]["scroll"][field] = value
            self.assertRaises(cs.InvalidManifestError, self.validate, bad)

    def test_valid_editable_and_flattened_share(self):
        self.validate(cs.sample_editable_manifest())
        self.validate(cs.sample_flattened_share_manifest())

    def test_strict_json_duplicate_keys_trailing_bom_depth_and_size(self):
        self.assertRaises(cs.InvalidManifestError, cs.load_strict_json, b'{"a":1,"a":2}')
        self.assertRaises(cs.InvalidManifestError, cs.load_strict_json, b'{"a":1} extra')
        self.assertRaises(cs.InvalidManifestError, cs.load_strict_json, b"\xef\xbb\xbf{}")
        self.assertRaises(cs.InvalidManifestError, cs.load_strict_json, b'{"a":1.5}')
        depth_32 = ("[" * 32 + "0" + "]" * 32).encode("utf-8")
        cs.load_strict_json(depth_32)
        depth_33 = ("[" * 33 + "0" + "]" * 33).encode("utf-8")
        self.assertRaises(cs.InvalidManifestError, cs.load_strict_json, depth_33)
        self.assertRaises(
            cs.InvalidManifestError,
            cs.load_strict_json,
            b" " * (cs.MAX_MANIFEST_BYTES + 1),
        )

    def test_closed_object_rejects_unknown_metadata_keys(self):
        m = cs.sample_editable_manifest()
        m["window_title"] = "private"
        self.assertRaises(cs.InvalidManifestError, self.validate, m)
        m2 = cs.sample_editable_manifest()
        m2["source"]["device_id"] = "display-0"
        self.assertRaises(cs.InvalidManifestError, self.validate, m2)

    def test_uuid_v4_and_revision_rules(self):
        for bad_uuid in (
            "11111111-1111-1111-8111-111111111111",  # version 1
            "11111111-1111-4111-c111-111111111111",  # invalid variant
            "11111111-1111-4111-8111-11111111111A",  # uppercase
        ):
            m = cs.sample_flattened_share_manifest()
            m["artifact_id"] = bad_uuid
            self.assertRaises(cs.InvalidManifestError, self.validate, m)
        same = cs.sample_flattened_share_manifest()
        same["revision_id"] = same["artifact_id"]
        self.assertRaises(cs.InvalidManifestError, self.validate, same)
        zero_rev = cs.sample_flattened_share_manifest()
        zero_rev["revision"] = 0
        self.assertRaises(cs.InvalidManifestError, self.validate, zero_rev)

    def test_resource_count_size_and_pixel_limits(self):
        # 129 resources exceeds MAX_RESOURCES=128
        m = cs.sample_editable_manifest()
        h = m["resources"][1]["sha256"]
        for i in range(127):
            m["resources"].append({
                "id": f"extra-{i}",
                "role": "derived",
                "media_type": "image/png",
                "sha256": h,
                "path": f"resources/{h}.png",
                "byte_length": 256,
                "width": 32,
                "height": 16,
                "derivation": {"inputs": ["src"], "recipe": "crop", "revision": 1},
            })
        self.assertEqual(len(m["resources"]), 129)
        self.assertRaises(cs.InvalidManifestError, self.validate, m)

        # > 160 MiB single resource
        big_item = cs.sample_flattened_share_manifest()
        big_item["resources"][0]["byte_length"] = cs.MAX_RESOURCE_BYTES + 1
        self.assertRaises(cs.InvalidManifestError, self.validate, big_item)

        # > 512 MiB total encoded data across 4 resources of 150 MiB each
        big_total = cs.sample_editable_manifest()
        big_total["resources"][0]["byte_length"] = 150 * 1024 * 1024
        big_total["resources"][1]["byte_length"] = 150 * 1024 * 1024
        for idx in range(2):
            hx = f"{idx + 1:064x}"
            big_total["resources"].append({
                "id": f"big-{idx}",
                "role": "derived",
                "media_type": "image/png",
                "sha256": hx,
                "path": f"resources/{hx}.png",
                "byte_length": 150 * 1024 * 1024,
                "width": 32,
                "height": 16,
                "derivation": {"inputs": ["src"], "recipe": "crop", "revision": 1},
            })
        self.assertRaises(cs.InvalidManifestError, self.validate, big_total)

        # > 32 MiPixels (8192 * 8192 = 64 MiPixels)
        huge_canvas = cs.sample_flattened_share_manifest()
        huge_canvas["resources"][0]["width"] = 8192
        huge_canvas["resources"][0]["height"] = 8192
        huge_canvas["crop"]["width"] = 8192
        huge_canvas["crop"]["height"] = 8192
        self.assertRaises(cs.InvalidManifestError, self.validate, huge_canvas)

    def test_derivation_cycles_stale_revisions_and_missing_refs(self):
        # Stale revision
        stale = cs.sample_editable_manifest()
        stale["resources"][1]["derivation"]["revision"] = 2
        self.assertRaises(cs.InvalidManifestError, self.validate, stale)

        # Missing input reference
        missing = cs.sample_editable_manifest()
        missing["resources"][1]["derivation"]["inputs"] = ["ghost"]
        self.assertRaises(cs.InvalidManifestError, self.validate, missing)

        # 2-node cycle
        cyc = cs.sample_editable_manifest()
        b = copy.deepcopy(cyc["resources"][1])
        b["id"] = "other"
        b["role"] = "derived"
        b["derivation"]["inputs"] = ["rendered"]
        cyc["resources"][1]["derivation"]["inputs"] = ["other"]
        cyc["resources"].append(b)
        self.assertRaises(cs.InvalidManifestError, self.validate, cyc)

    def test_geometry_and_flattened_share_leakage_rules(self):
        bad_crop = cs.sample_editable_manifest()
        bad_crop["crop"]["x"] = -11
        self.assertRaises(cs.InvalidManifestError, self.validate, bad_crop)

        bad_ann = cs.sample_editable_manifest()
        bad_ann["annotations"][0]["geometry"]["x_16"] = -10 * 16 - 1
        self.assertRaises(cs.InvalidManifestError, self.validate, bad_ann)

        leak_origin = cs.sample_flattened_share_manifest()
        leak_origin["crop"]["x"] = 1
        self.assertRaises(cs.InvalidManifestError, self.validate, leak_origin)

        leak_ann = cs.sample_flattened_share_manifest()
        leak_ann["annotations"] = cs.sample_editable_manifest()["annotations"]
        self.assertRaises(cs.InvalidManifestError, self.validate, leak_ann)

    def test_annotation_feature_width_support_and_pen(self):
        doc = cs.sample_editable_manifest()
        item = doc["annotations"][0]
        for width in (0, 4097):
            item["stroke_width_p16"] = width
            self.assertRaises(cs.InvalidManifestError, self.validate, doc)
        for width in range(1, 16):
            item["stroke_width_p16"] = width
            self.assertRaises(cs.UnsupportedFeatureError, self.validate, doc)
        for width in (16, 4096):
            item["stroke_width_p16"] = width
            self.validate(doc)
        item["geometry"] = {"kind": "pen", "points_p16": [[-160, -64], [0, 0], [8, 8]]}
        self.validate(doc)
        item["fill"] = [0, 0, 0, 255]
        self.assertRaises(cs.InvalidManifestError, self.validate, doc)
        item["fill"] = None
        for points in ([[1, 1]], [[-161, 0], [1, 0]], [[1, 1], [1, 1]], [[1, 2]]*8193):
            item["geometry"]["points_p16"] = points
            self.assertRaises(cs.InvalidManifestError, self.validate, doc)
        item["geometry"] = dict(doc["annotations"][1]["geometry"], kind="line")
        self.validate(doc)
        doc["required_features"] = []
        self.assertRaises(cs.InvalidManifestError, self.validate, doc)
        self.validate(json.loads((Path(__file__).resolve().parents[2] /
                                  "docs/protocol/examples/minimal.json").read_bytes()))

    def test_ux04_extended_features_masks_and_geometry(self):
        doc = cs.sample_editable_manifest()
        mask = {
            "id": "mask-1", "role": "mask", "media_type": "image/png",
            "sha256": "d" * 64, "path": "resources/" + "d" * 64 + ".png",
            "byte_length": 64, "width": 4, "height": 4, "derivation": None,
        }
        doc["resources"].append(mask)
        text = {
            "kind": "text", "x_16": -8 * 16, "y_16": -2 * 16,
            "width_16": 64, "height_16": 64, "text": "验收 A",
            "font_family": "system", "font_size_p16": 320, "mask_resource_id": "mask-1",
        }
        doc["annotations"][0]["geometry"] = text
        doc["required_features"] = ["annotations-1", "annotations-2"]
        self.validate(doc)

        # Multiple size-matching text annotations may share one compliant mask.
        shared = copy.deepcopy(doc)
        second = copy.deepcopy(shared["annotations"][0])
        second["id"] = "ann-2"
        second["order"] = 2
        second["geometry"]["x_16"] = -6 * 16
        shared["annotations"].append(second)
        self.validate(shared)

        # Exact annotations-2 binding and unknown feature rejection.
        missing = copy.deepcopy(doc)
        missing["required_features"] = ["annotations-1"]
        self.assertRaises(cs.InvalidManifestError, self.validate, missing)
        future = copy.deepcopy(doc)
        future["required_features"].append("future")
        self.assertRaises(cs.UnsupportedFeatureError, self.validate, future)

        # Mask refs: missing role, wrong dims, unreferenced mask, flattened leak.
        bad = copy.deepcopy(doc)
        bad["annotations"][0]["geometry"]["mask_resource_id"] = "missing"
        self.assertRaises(cs.InvalidManifestError, self.validate, bad)
        bad = copy.deepcopy(doc)
        bad["resources"][-1]["role"] = "derived"
        self.assertRaises(cs.InvalidManifestError, self.validate, bad)
        bad = copy.deepcopy(doc)
        bad["annotations"][0]["geometry"]["width_16"] = 48
        self.assertRaises(cs.InvalidManifestError, self.validate, bad)
        bad = copy.deepcopy(doc)
        bad["annotations"][0]["geometry"] = {
            "kind": "ellipse", "x_16": -8 * 16, "y_16": -2 * 16,
            "width_16": 64, "height_16": 64,
        }
        self.assertRaises(cs.InvalidManifestError, self.validate, bad)  # orphan mask
        flat = cs.sample_flattened_share_manifest()
        flat["resources"].append({
            "id": "mask-1", "role": "mask", "media_type": "image/png",
            "sha256": "e" * 64, "path": "resources/" + "e" * 64 + ".png",
            "byte_length": 64, "width": 4, "height": 4, "derivation": None,
        })
        self.assertRaises(cs.InvalidManifestError, self.validate, flat)

        # Ellipse/highlight fill; mosaic fill rejected; step square/999 limit.
        ell = copy.deepcopy(doc)
        ell["annotations"][0]["fill"] = [0, 0, 255, 128]
        ell["annotations"][0]["geometry"] = {
            "kind": "ellipse", "x_16": -8 * 16, "y_16": -2 * 16,
            "width_16": 64, "height_16": 64,
        }
        ell["resources"].pop()
        ell["required_features"] = ["annotations-1", "annotations-2"]
        # Still has hidden arrow? Arrow is annotations-1 only, so annotations-2
        # requires at least one extended geometry: replace arrow too.
        ell["annotations"][1]["geometry"] = {
            "kind": "highlight", "x_16": -8 * 16, "y_16": -2 * 16,
            "width_16": 32, "height_16": 32,
        }
        self.validate(ell)
        mos = copy.deepcopy(ell)
        mos["annotations"][0]["geometry"] = {
            "kind": "mosaic", "x_16": -8 * 16, "y_16": -2 * 16,
            "width_16": 64, "height_16": 64, "block_size_px": 8,
        }
        self.assertRaises(cs.InvalidManifestError, self.validate, mos)
        mos["annotations"][0]["fill"] = None
        self.validate(mos)
        for block in (1, 129):
            mos["annotations"][0]["geometry"]["block_size_px"] = block
            self.assertRaises(cs.InvalidManifestError, self.validate, mos)
        step = copy.deepcopy(ell)
        step["annotations"][0]["fill"] = None
        step["annotations"][0]["geometry"] = {
            "kind": "step", "x_16": -8 * 16, "y_16": -2 * 16,
            "width_16": 64, "height_16": 64, "number": 999,
        }
        self.validate(step)
        for number in (0, 1000):
            step["annotations"][0]["geometry"]["number"] = number
            self.assertRaises(cs.InvalidManifestError, self.validate, step)
        step["annotations"][0]["geometry"].update(number=1, width_16=64, height_16=48)
        self.assertRaises(cs.InvalidManifestError, self.validate, step)

    def test_invalid_data_reported_before_unsupported_feature(self):
        valid_future = cs.sample_flattened_share_manifest()
        valid_future["required_features"] = ["future-layer-v2"]
        self.assertRaises(cs.UnsupportedFeatureError, self.validate, valid_future)

        invalid_future = copy.deepcopy(valid_future)
        invalid_future["resources"][0]["path"] = "resources/" + ("f" * 64) + ".png"
        self.assertRaises(cs.InvalidManifestError, self.validate, invalid_future)


if __name__ == "__main__":
    unittest.main()
