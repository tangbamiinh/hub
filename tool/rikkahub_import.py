#!/usr/bin/env python3
"""Convert a RikkaHub backup database into Kelivo's SQLite schema.

Usage:
    rikkahub_import.py <rikka_hub.db> <kelivo.db> [--dry-run]

<kelivo.db> must be a Kelivo database created by the app itself (schema v5),
because the DDL is drift-generated. The script only INSERTs rows and never
touches the schema.

Mapping notes
-------------
* Conversation: id/title/create_at/update_at/is_pinned carry over. RikkaHub's
  per-conversation model override has no Kelivo equivalent (Kelivo resolves
  model per assistant), so it is dropped.
* Message nodes: RikkaHub stores a *list* of message versions per node and a
  `select_index`; only the selected version is imported (Kelivo has its own
  version-group representation and inventing one would show phantom branches).
* Parts:
    text      -> text       (verbatim payload)
    reasoning -> reasoning  (verbatim payload)
    tool      -> tool_call  ({"id","name","arguments","content","server"})
    notice    -> text       (title + body)
    others    -> text       (rendered as a quoted fallback)
* Usage numbers carry over to prompt/completion/cached/total token columns.
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from datetime import datetime, timezone
from typing import Any, Iterable

MAX_TITLE = 200
TOOL_CONTENT_LIMIT = 20000


def us(iso: str | None, fallback_ms: int | None = None) -> int:
    """ISO-8601 (naive local) -> microseconds since epoch."""
    if iso:
        try:
            dt = datetime.fromisoformat(iso)
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=datetime.now().astimezone().tzinfo)
            return int(dt.timestamp() * 1_000_000)
        except ValueError:
            pass
    if fallback_ms is not None:
        return int(fallback_ms) * 1000
    return int(datetime.now().timestamp() * 1_000_000)


def clean_title(raw: str, fallback: str) -> str:
    title = " ".join((raw or "").split())
    if not title:
        title = fallback
    return title[:MAX_TITLE]


def tool_output_text(output: Any) -> str:
    if output is None:
        return ""
    if isinstance(output, str):
        return output
    if isinstance(output, list):
        chunks = []
        for item in output:
            if isinstance(item, dict):
                if item.get("type") == "text" and isinstance(item.get("text"), str):
                    chunks.append(item["text"])
                elif item.get("type") == "image":
                    chunks.append("[image]")
                else:
                    chunks.append(json.dumps(item, ensure_ascii=False))
            else:
                chunks.append(str(item))
        return "\n".join(chunks)
    return json.dumps(output, ensure_ascii=False)


def parse_arguments(raw: Any) -> Any:
    if isinstance(raw, str):
        try:
            return json.loads(raw)
        except (ValueError, TypeError):
            return {"_raw": raw}
    if raw is None:
        return {}
    return raw


def convert_parts(parts: Iterable[dict], message_time: int) -> list[tuple[str, str]]:
    """RikkaHub part list -> [(kelivo_kind, payload)] with blanks dropped."""
    out: list[tuple[str, str]] = []
    for part in parts:
        kind = part.get("type")
        if kind == "text":
            text = part.get("text") or ""
            if text.strip():
                out.append(("text", text))
        elif kind == "reasoning":
            text = part.get("reasoning") or ""
            if text.strip():
                out.append(("reasoning", text))
        elif kind == "tool":
            payload = {
                "id": part.get("toolCallId") or "",
                "name": part.get("toolName") or "tool",
                "arguments": parse_arguments(part.get("input")),
                "content": tool_output_text(part.get("output"))[:TOOL_CONTENT_LIMIT],
                "server": False,
            }
            out.append(("tool_call", json.dumps(payload, ensure_ascii=False)))
        elif kind == "notice":
            title = (part.get("title") or "").strip()
            body = (part.get("text") or "").strip()
            text = "\n".join(x for x in (title, body) if x)
            if text:
                out.append(("text", f"> {text}"))
        elif kind == "image":
            url = part.get("url") or part.get("image") or ""
            if url:
                out.append(
                    (
                        "image",
                        json.dumps(
                            {"uri": url, "mime": part.get("mime")},
                            ensure_ascii=False,
                        ),
                    )
                )
        else:
            text = json.dumps(part, ensure_ascii=False)
            out.append(("text", f"> [{kind}] {text}"))
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("rikka", help="RikkaHub rikka_hub.db")
    ap.add_argument("kelivo", help="Kelivo kelivo.db (app-created, schema v5)")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument(
        "--assistant-id",
        default=None,
        help="Kelivo assistant id to attach every conversation to "
        "(default: leave NULL so the app falls back to its default assistant)",
    )
    args = ap.parse_args()

    src = sqlite3.connect(f"file:{args.rikka}?mode=ro", uri=True)
    src.row_factory = sqlite3.Row
    dst = sqlite3.connect(args.kelivo)
    dst.execute("PRAGMA foreign_keys = ON")

    schema = dst.execute("PRAGMA user_version").fetchone()[0]
    if schema != 5:
        print(f"refusing: kelivo.db user_version={schema}, expected 5", file=sys.stderr)
        return 2

    convs = src.execute(
        "SELECT id, title, create_at, update_at, is_pinned FROM ConversationEntity"
    ).fetchall()

    n_conv = n_msg = n_part = 0
    for conv in convs:
        cid = conv["id"]
        nodes = src.execute(
            "SELECT node_index, messages, select_index FROM message_node "
            "WHERE conversation_id = ? ORDER BY node_index",
            (cid,),
        ).fetchall()

        created = int(conv["create_at"]) * 1000
        updated = int(conv["update_at"]) * 1000

        rows: list[tuple[str, str, int, list[tuple[str, str]], dict]] = []
        for node in nodes:
            try:
                versions = json.loads(node["messages"])
            except (ValueError, TypeError):
                continue
            if not versions:
                continue
            idx = node["select_index"] or 0
            if idx < 0 or idx >= len(versions):
                idx = 0
            msg = versions[idx]
            role = msg.get("role")
            if role not in ("user", "assistant", "system"):
                role = "assistant" if role in ("model",) else "user"
            parts = convert_parts(msg.get("parts") or [], created)
            if not parts:
                continue
            ts = us(msg.get("createdAt"), int(conv["create_at"]))
            usage = msg.get("usage") or {}
            rows.append(
                (
                    msg.get("id") or f"{cid}-{node['node_index']}",
                    role,
                    ts,
                    parts,
                    usage,
                )
            )

        if rows:
            updated = max(updated, max(r[2] for r in rows))

        dst.execute(
            """
            INSERT INTO conversation_rows (
                id, title, created_at, updated_at, is_pinned, assistant_id,
                truncate_index, version_selections_json, summary,
                last_summarized_message_count, chat_suggestions_json,
                injected_memory_hash, last_memory_extracted_order,
                chat_model_provider, chat_model_id, extras_json
            ) VALUES (?,?,?,?,?,?,-1,'{}',NULL,0,'[]',NULL,-1,NULL,NULL,'{}')
            """,
            (cid, clean_title(conv["title"], "Untitled"), created, updated, 1 if conv["is_pinned"] else 0, args.assistant_id),
        )
        n_conv += 1

        for order, (mid, role, ts, parts, usage) in enumerate(rows):
            dst.execute(
                """
                INSERT INTO message_rows (
                    id, conversation_id, role, timestamp, model_id, provider_id,
                    total_tokens, is_streaming, reasoning_start_at,
                    reasoning_finished_at, translation, reasoning_segments_json,
                    group_id, version, prompt_tokens, completion_tokens,
                    cached_tokens, duration_ms, message_order, updated_at,
                    sender_id, extras_json
                ) VALUES (?,?,?,?,NULL,NULL,?,0,NULL,NULL,NULL,NULL,NULL,0,?,?,?,NULL,?,NULL,NULL,'{}')
                """,
                (
                    mid,
                    cid,
                    role,
                    ts,
                    usage.get("totalTokens"),
                    usage.get("promptTokens"),
                    usage.get("completionTokens"),
                    usage.get("cachedTokens"),
                    order,
                ),
            )
            n_msg += 1
            for ordinal, (kind, payload) in enumerate(parts):
                dst.execute(
                    """
                    INSERT INTO message_part_rows (
                        conversation_id, revision_id, ordinal, kind, payload,
                        created_at, updated_at
                    ) VALUES (?,?,?,?,?,?,?)
                    """,
                    (cid, mid, ordinal, kind, payload, ts, ts),
                )
                n_part += 1

    if args.dry_run:
        dst.rollback()
    else:
        dst.commit()
    dst.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    print(
        f"{'[dry-run] ' if args.dry_run else ''}"
        f"conversations={n_conv} messages={n_msg} parts={n_part}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
