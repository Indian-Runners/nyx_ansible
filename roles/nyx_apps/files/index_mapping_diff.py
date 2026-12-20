#!/usr/bin/env python3
"""Report existing indices whose mappings disagree with the base index templates.

Reads {"templates": [...], "mappings": {...}} on stdin (the template file and
the Elasticsearch _mapping response) and prints {"bad_indices": [...]}.

Only the fields declared by the matching template are compared: extra dynamic
fields created by newer services are allowed. A missing declared field, a
different type, or a missing multi-field (.keyword) marks the index for a
rebuild so it can be recreated with the template applied.
"""
import fnmatch
import json
import sys


def describe(spec, default_type="object"):
    ftype = spec.get("type", default_type)
    if "ignore_above" in spec:
        return "%s(ignore_above=%s)" % (ftype, spec["ignore_above"])
    return ftype


def flatten(properties, prefix=""):
    out = {}
    for key, spec in properties.items():
        if not isinstance(spec, dict):
            continue
        field = prefix + key
        ftype = spec.get("type", "object")
        out[field] = describe(spec)
        if ftype == "text" and isinstance(spec.get("fields"), dict):
            for subkey, subspec in spec["fields"].items():
                if isinstance(subspec, dict):
                    out[field + "." + subkey] = describe(subspec)
        if isinstance(spec.get("properties"), dict):
            out.update(flatten(spec["properties"], field + "."))
    return out


def main():
    data = json.load(sys.stdin)
    templates = data.get("templates", [])
    mappings = data.get("mappings", {})
    bad = []
    for index, meta in sorted(mappings.items()):
        if index.endswith("__nyx_rebuild"):
            continue
        matched = None
        for template in templates:
            body = template.get("body", {})
            patterns = body.get("index_patterns", [])
            priority = body.get("priority", 0)
            if any(fnmatch.fnmatchcase(index, pattern) for pattern in patterns):
                if matched is None or priority > matched[1]:
                    matched = (template, priority)
        if matched is None:
            continue
        template = matched[0]
        template_props = (template["body"].get("template", {})
                          .get("mappings", {}).get("properties", {}))
        actual_props = meta.get("mappings", {}).get("properties", {})
        expected = flatten(template_props)
        actual = flatten(actual_props)
        mismatches = []
        for field, expected_type in sorted(expected.items()):
            actual_type = actual.get(field)
            if actual_type is None:
                mismatches.append("%s: missing (%s)" % (field, expected_type))
            elif actual_type != expected_type:
                mismatches.append("%s: %s != %s" % (field, actual_type, expected_type))
        if mismatches:
            bad.append({
                "index": index,
                "template": template["name"],
                "mismatches": mismatches,
            })
    print(json.dumps({"bad_indices": bad}))


if __name__ == "__main__":
    main()
