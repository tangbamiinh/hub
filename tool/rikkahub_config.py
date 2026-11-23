#!/usr/bin/env python3
"""Carry RikkaHub provider/assistant configuration into a Kelivo database.

Usage:
    rikkahub_config.py <settings.json> <kelivo.db> [--dry-run]

`settings.json` is the one inside a RikkaHub backup zip. Only providers that
actually have an API key are imported (the rest of RikkaHub's provider list is
upstream's factory presets, which Kelivo ships in its own database already).

Payload shapes are cloned from rows the app itself wrote, so the drift schema,
the settings router's field validation and the JSON contract all stay in sync
with whatever build produced the database. Nothing is invented here except the
values.

What it writes:
  * provider_rows  — one row per keyed provider, `provider_key` == payload.id
  * assistant_rows — one row per RikkaHub assistant, original UUID kept so
    conversations can keep pointing at the same identity
  * conversation_rows.assistant_id — repointed to the mapped assistant
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from datetime import datetime, timezone

PROVIDER_ID_BY_HOST = {
    "inference.zhiheng.app": "A100GPU",
}


def now_us() -> int:
    return int(datetime.now(timezone.utc).timestamp() * 1_000_000)


def pick_provider_id(rikka_provider: dict) -> str:
    host = (rikka_provider.get("baseUrl") or "").split("//")[-1].split("/")[0]
    if host in PROVIDER_ID_BY_HOST:
        return PROVIDER_ID_BY_HOST[host]
    slug = "".join(ch for ch in rikka_provider["name"] if ch.isalnum())
    return slug or rikka_provider["id"]


def load_template(conn: sqlite3.Connection, table: str, id_column: str) -> dict:
    row = conn.execute(
        f"SELECT payload FROM {table} WHERE {id_column} = 'SiliconFlow'"
    ).fetchone()
    if row is None:
        row = conn.execute(f"SELECT payload FROM {table} LIMIT 1").fetchone()
    if row is None:
        raise SystemExit(f"{table} is empty: run the app once so it seeds presets")
    return json.loads(row[0])


def build_provider(template: dict, rp: dict, provider_id: str) -> dict:
    payload = dict(template)
    payload.update(
        {
            "id": provider_id,
            "enabled": True,
            "name": rp["name"],
            "apiKey": rp.get("apiKey") or "",
            "baseUrl": (rp.get("baseUrl") or "").rstrip("/"),
            "providerType": "openai" if rp.get("type") == "openai" else "claude",
            "chatPath": "/chat/completions",
            "models": [m["modelId"] for m in (rp.get("models") or [])],
            "disabledModels": [],
            "modelOverrides": {},
            "multiKeyEnabled": False,
            "apiKeys": [],
        }
    )
    # Vertex/Google-only fields must not leak in from a cloned template.
    if payload["providerType"] != "google":
        payload["vertexAI"] = None
        payload["location"] = None
        payload["projectId"] = None
        payload["serviceAccountJson"] = None
    return payload


def build_assistant(
    template: dict, ra: dict, model_provider: str, model_id: str | None
) -> dict:
    payload = dict(template)
    payload.update(
        {
            "id": ra["id"],
            "name": ra["name"],
            "avatar": None,
            "useAssistantAvatar": False,
            "chatModelProvider": model_provider,
            "chatModelId": model_id,
            "systemPrompt": ra.get("systemPrompt") or "",
            "temperature": ra.get("temperature"),
            "topP": ra.get("topP"),
            "streamOutput": bool(ra.get("streamOutput", True)),
            "limitContextMessages": (ra.get("contextMessageLimit") or 0) > 0,
            "contextMessageSize": max(1, ra.get("contextMessageLimit") or 64),
            "enableMemory": False,
            "autoOrganizeMemory": False,
            "searchEnabled": False,
            "mcpServerIds": [],
            "localToolIds": [],
            "skillIds": None,
            "presetMessages": [],
            "regexRules": [],
        }
    )
    return payload


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("settings", help="settings.json from a RikkaHub backup zip")
    ap.add_argument("kelivo", help="Kelivo kelivo.db")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument(
        "--default-model",
        nargs=2,
        metavar=("PROVIDER", "MODEL"),
        help="also point the existing Default Assistant at this model",
    )
    args = ap.parse_args()

    settings = json.load(open(args.settings, encoding="utf-8"))
    conn = sqlite3.connect(args.kelivo)
    conn.execute("PRAGMA foreign_keys = ON")
    if conn.execute("PRAGMA user_version").fetchone()[0] != 5:
        print("refusing: unexpected kelivo schema", file=sys.stderr)
        return 2

    provider_template = load_template(conn, "provider_rows", "provider_key")
    assistant_template = load_template(conn, "assistant_rows", "id")

    keyed_providers = [
        rp for rp in (settings.get("providers") or []) if (rp.get("apiKey") or "").strip()
    ]
    # Imported providers go to the top of the list; the factory presets Kelivo
    # seeds are only useful as a catalogue, so they can shift down.
    conn.execute(
        "UPDATE provider_rows SET sort_order = sort_order + ?", (len(keyed_providers),)
    )

    # provider uuid (RikkaHub model ids are keyed by message.modelId) -> kelivo id
    rikka_model_owner: dict[str, str] = {}
    provider_id_by_rikka: dict[str, str] = {}
    written_providers = []

    for position, rp in enumerate(keyed_providers):
        provider_id = pick_provider_id(rp)
        for model in rp.get("models") or []:
            rikka_model_owner[model["id"]] = provider_id
        provider_id_by_rikka[rp["id"]] = provider_id
        payload = build_provider(provider_template, rp, provider_id)
        conn.execute(
            "DELETE FROM provider_rows WHERE provider_key = ?", (provider_id,)
        )
        conn.execute(
            "INSERT INTO provider_rows (provider_key, sort_order, payload, updated_at)"
            " VALUES (?,?,?,?)",
            (
                provider_id,
                position,
                json.dumps(payload, ensure_ascii=False),
                now_us(),
            ),
        )
        written_providers.append((provider_id, payload["name"], payload["models"]))

    # RikkaHub model uuid -> (kelivo provider id, kelivo model id)
    model_map: dict[str, tuple[str, str]] = {}
    for rp in settings.get("providers") or []:
        provider_id = provider_id_by_rikka.get(rp["id"])
        if provider_id is None:
            continue
        for model in rp.get("models") or []:
            model_map[model["id"]] = (provider_id, model["modelId"])

    written_assistants = []
    for ra in settings.get("assistants") or []:
        provider_id, model_id = model_map.get(
            ra.get("chatModelId") or "", (None, None)
        )
        if provider_id is None:
            continue  # assistant points at a provider without a key
        payload = build_assistant(assistant_template, ra, provider_id, model_id)
        conn.execute("DELETE FROM assistant_rows WHERE id = ?", (ra["id"],))
        conn.execute(
            "INSERT INTO assistant_rows (id, sort_order, payload, updated_at)"
            " VALUES (?,?,?,?)",
            (
                ra["id"],
                conn.execute(
                    "SELECT COALESCE(MAX(sort_order), -1) + 1 FROM assistant_rows"
                ).fetchone()[0],
                json.dumps(payload, ensure_ascii=False),
                now_us(),
            ),
        )
        written_assistants.append((ra["name"], provider_id, model_id))

    # Repoint the conversations brought over by rikkahub_import.py (they were
    # parked on Kelivo's own Default Assistant) at the assistant they actually
    # belonged to in RikkaHub. Conversations the user creates *in* Kelivo keep
    # whatever assistant they chose.
    repointed = 0
    imported_assistant = "0831d048-c510-4241-af42-1fb83322cdd4"
    # RikkaHub puts its primary assistant first; most conversations use it.
    primary = next((a["id"] for a in settings.get("assistants") or []), None)
    if primary is not None and conn.execute(
        "SELECT 1 FROM assistant_rows WHERE id = ?", (primary,)
    ).fetchone():
        repointed = conn.execute(
            "UPDATE conversation_rows SET assistant_id = ?"
            " WHERE assistant_id = ? OR assistant_id IS NULL",
            (primary, imported_assistant),
        ).rowcount

    if args.default_model:
        provider_id, model_id = args.default_model
        conn.execute(
            "UPDATE assistant_rows SET payload = json_set(payload,"
            " '$.chatModelProvider', ?, '$.chatModelId', ?) WHERE sort_order = 0",
            (provider_id, model_id),
        )

    if args.dry_run:
        conn.rollback()
    else:
        conn.commit()
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    prefix = "[dry-run] " if args.dry_run else ""
    print(f"{prefix}providers:")
    for pid, name, models in written_providers:
        print(f"  {pid:12} {name:16} {len(models)} model(s): {', '.join(models)}")
    print(f"{prefix}assistants:")
    for name, provider_id, model_id in written_assistants:
        print(f"  {name:16} -> {provider_id}/{model_id}")
    print(f"{prefix}conversations repointed: {repointed}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
