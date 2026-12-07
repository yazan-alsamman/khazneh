"""Self-hosted vault API. Run behind the bundled HTTPS reverse proxy."""

from contextlib import closing, contextmanager
from getpass import getpass
import hashlib
import hmac
import os
import secrets
import sqlite3
import time
import uuid

from flask import Flask, jsonify, request
from werkzeug.middleware.proxy_fix import ProxyFix

from records import ID_PATTERN, validated_item

DB_PATH = os.environ.get("VAULT_DB", "/data/vault.sqlite3")
app = Flask(__name__)
app.config["MAX_CONTENT_LENGTH"] = 128 * 1024
app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1)


@contextmanager
def database():
    with closing(sqlite3.connect(DB_PATH, timeout=10)) as connection:
        connection.row_factory = sqlite3.Row
        with connection:
            yield connection


def start():
    with database() as db:
        db.executescript("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS profile (
                singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                subject TEXT NOT NULL, email TEXT NOT NULL,
                salt BLOB NOT NULL, password_hash BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS sessions (
                digest TEXT PRIMARY KEY, subject TEXT NOT NULL, expires INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS attempts (
                address TEXT NOT NULL, at INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS attempts_time ON attempts (at);
            CREATE TABLE IF NOT EXISTS items (
                subject TEXT NOT NULL, id TEXT NOT NULL,
                name TEXT NOT NULL, type TEXT NOT NULL, account TEXT NOT NULL,
                box TEXT NOT NULL, PRIMARY KEY (subject, id)
            );
        """)


def password_hash(password, salt):
    return hashlib.scrypt(
        password.encode(), salt=salt, n=2**17, r=8, p=1, maxmem=256 * 1024**2
    )


def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()


def now():
    return int(time.time())


@app.after_request
def prevent_caching(response):
    response.headers["Cache-Control"] = "no-store"
    return response


@app.post("/login")
def login():
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return jsonify(error="Invalid login"), 400
    email, password = data.get("email"), data.get("password")
    if not isinstance(email, str) or not isinstance(password, str):
        return jsonify(error="Invalid login"), 400
    if not 1 <= len(email) <= 254 or not 1 <= len(password) <= 1024:
        return jsonify(error="Invalid login"), 400

    address = request.remote_addr or "unknown"
    current = now()
    with database() as db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("DELETE FROM attempts WHERE at <= ?", (current - 60,))
        total, from_address = db.execute(
            "SELECT COUNT(*), COUNT(CASE WHEN address = ? THEN 1 END) FROM attempts",
            (address,),
        ).fetchone()
        if total >= 20 or from_address >= 6:
            return jsonify(error="Try again later"), 429
        db.execute("INSERT INTO attempts VALUES (?, ?)", (address, current))
        profile = db.execute("SELECT * FROM profile").fetchone()

    if profile is None:
        return jsonify(error="Vault setup required"), 503
    valid_password = hmac.compare_digest(
        password_hash(password, profile["salt"]), profile["password_hash"]
    )
    if email.strip().casefold() != profile["email"] or not valid_password:
        return jsonify(error="Unauthorized"), 401

    token = secrets.token_urlsafe(32)
    subject = profile["subject"]
    with database() as db:
        db.execute("DELETE FROM sessions WHERE expires <= ?", (current,))
        db.execute("INSERT INTO sessions VALUES (?, ?, ?)", (digest(token), subject, now() + 900))
    return jsonify(token=token, subject=subject)


def authenticated_subject(db):
    scheme, _, token = request.headers.get("Authorization", "").partition(" ")
    if scheme != "Bearer" or len(token) != 43:
        return None
    session = db.execute(
        "SELECT subject FROM sessions WHERE digest = ? AND expires > ?",
        (digest(token), now()),
    ).fetchone()
    return session["subject"] if session else None


@app.route("/items", methods=["GET", "POST"])
def items():
    with database() as db:
        subject = authenticated_subject(db)
        if subject is None:
            return jsonify(error="Unauthorized"), 401
        if request.method == "GET":
            after = request.args.get("after")
            if after is not None and not ID_PATTERN.fullmatch(after):
                return jsonify(error="Invalid cursor"), 400
            selected = db.execute("""
                SELECT id, name, type, account, box FROM items
                WHERE subject = ? AND id > ? ORDER BY id LIMIT 21
            """, (subject, after or "")).fetchall()
            return jsonify(
                items=[dict(row) for row in selected[:20]],
                after=selected[19]["id"] if len(selected) > 20 else None,
            )

        try:
            item = validated_item(request.get_data(as_text=True))
        except (ValueError, TypeError):
            return jsonify(error="Invalid item"), 400
        entry = {"subject": subject, **item}
        result = db.execute("""
            INSERT INTO items VALUES (:subject, :id, :name, :type, :account, :box)
            ON CONFLICT(subject, id) DO NOTHING
        """, entry)
        if result.rowcount:
            return jsonify(id=item["id"]), 201
        stored = db.execute(
            "SELECT * FROM items WHERE subject = ? AND id = ?", (subject, item["id"])
        ).fetchone()
        if stored is not None and dict(stored) == entry:
            return jsonify(id=item["id"])
        return jsonify(error="Item already exists"), 409


def create_account():
    email = input("Vault account email: ").strip().casefold()
    password = getpass("Vault account password: ")
    if not 1 <= len(email) <= 254 or not 16 <= len(password) <= 1024:
        raise SystemExit("Enter an email and a password of at least 16 characters.")
    if password != getpass("Confirm account password: "):
        raise SystemExit("Passwords do not match.")
    salt = secrets.token_bytes(32)
    with database() as db:
        if db.execute("SELECT 1 FROM profile").fetchone():
            raise SystemExit("An account already exists.")
        db.execute(
            "INSERT INTO profile VALUES (1, ?, ?, ?, ?)",
            (str(uuid.uuid4()), email, salt, password_hash(password, salt)),
        )
    print("Vault account created.")


start()
if __name__ == "__main__":
    create_account()
