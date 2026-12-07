import base64
import json
import re

ITEM_TYPES = {"password", "env", "api", "token", "other"}
ID_PATTERN = re.compile(r"[0-9a-f]{32}")


def validated_item(body):
    if len(body) > 100_000:
        raise ValueError
    item = json.loads(body)
    if not isinstance(item, dict) or set(item) != {"id", "name", "type", "account", "box"}:
        raise ValueError
    if any(not isinstance(value, str) for value in item.values()):
        raise ValueError
    if not ID_PATTERN.fullmatch(item["id"]) or item["type"] not in ITEM_TYPES:
        raise ValueError
    if not item["name"].strip() or len(item["name"]) > 120 or len(item["account"]) > 254:
        raise ValueError
    if not 29 <= len(base64.b64decode(item["box"], validate=True)) <= 65_564:
        raise ValueError
    return item
