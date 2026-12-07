import binascii
import json
import os

import boto3
from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError

from records import ID_PATTERN, validated_item

table = boto3.resource("dynamodb").Table(os.environ["TABLE"])
def response(status, data):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json", "cache-control": "no-store"},
        "body": json.dumps(data),
    }



def handler(event, _context):
    claims = event["requestContext"].get("authorizer", {}).get("jwt", {}).get("claims", {})
    owner = claims.get("sub")
    if not owner or claims.get("token_use") != "id":
        return response(401, {"error": "Unauthorized"})
    if event["routeKey"] == "GET /items":
        query = {
            "KeyConditionExpression": Key("owner").eq(owner),
            "Limit": 20,
            "ConsistentRead": True,
        }
        cursor = (event.get("queryStringParameters") or {}).get("after")
        if cursor:
            if not ID_PATTERN.fullmatch(cursor):
                return response(400, {"error": "Invalid cursor"})
            query["ExclusiveStartKey"] = {"owner": owner, "id": cursor}
        page = table.query(**query)
        items = [{key: value for key, value in item.items() if key != "owner"}
                 for item in page["Items"]]
        return response(200, {
            "items": items,
            "after": page.get("LastEvaluatedKey", {}).get("id"),
        })
    if event["routeKey"] == "POST /items":
        try:
            item = validated_item(event.get("body") or "")
        except (ValueError, TypeError, binascii.Error):
            return response(400, {"error": "Invalid item"})
        record = {**item, "owner": owner}
        try:
            table.put_item(Item=record, ConditionExpression="attribute_not_exists(id)")
        except ClientError as error:
            if error.response["Error"]["Code"] == "ConditionalCheckFailedException":
                previous = table.query(
                    KeyConditionExpression=Key("owner").eq(owner) & Key("id").eq(item["id"]),
                    ConsistentRead=True,
                ).get("Items", [])
                if previous == [record]:
                    return response(200, {"id": item["id"]})
                return response(409, {"error": "Item already exists"})
            raise
        return response(201, {"id": item["id"]})
    return response(404, {"error": "Not found"})
