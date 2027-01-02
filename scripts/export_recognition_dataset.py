#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""导出识图任务数据为训练数据集：images/ + labels.jsonl

数据来源：NAS 上 ezbookkeeping 的 SQLite 数据库（recognition_task 表）与
storage/recognition_tasks/ 目录下保存的图片（上传原图、逻辑删除不删图）。

用法示例（本机运行，通过 nas_config 的 SSH 配置访问 NAS）：
    python scripts/export_recognition_dataset.py --out dataset
    python scripts/export_recognition_dataset.py --out dataset --source screenshot --status completed
    python scripts/export_recognition_dataset.py --out dataset --imported-only
    python scripts/export_recognition_dataset.py --out dataset --unimported-only --exclude-deleted

本机/服务器本地文件模式（脚本放在 NAS 或已挂载目录时）：
    python export_recognition_dataset.py --out dataset --db /path/ezbookkeeping.db --images-dir /path/storage/recognition_tasks

筛选：
    --source      screenshot,manual,share 可多个（逗号分隔）
    --status      pending,processing,completed,failed 可多个（逗号分隔）
    --imported-only / --unimported-only
    --exclude-deleted  排除逻辑删除的任务（默认包含）
    --min-created / --max-created  Unix 时间戳范围（可选）

labels.jsonl 每行一条任务：
    image             images/<task_id>.<ext>（相对导出目录）
    label_source      confirmed（已确认入账后的最终结果）/ model（仅模型初始结果）/ none
    transactions      标签结果数组：优先 final_result_json，否则 result_json
    transaction_ids   确认入账后实际创建的交易 ID 列表（仅 confirmed 有）
    label_origin      标签来源：ledger（实际交易表当前值）/ task_final_result（入账回写快照）/ model
    model_result      模型初始识别结果（result_json）
    reviewed / reviewed_at / review_note
                      人工审阅批注（识别有问题时记录的问题描述，用于后续规则整理/微调）

说明：confirmed 标签优先取 `transaction` 表里这些交易 ID 的**当前值**（用户在账本里改过/删过
都会反映出来），取不到时才退回任务的 final_result_json 快照。
"""

import argparse
import json
import os
import shutil
import sqlite3
import sys

DEFAULT_REMOTE_DB = "/volume2/docker/ezbk/ezbookkeeping.db"
DEFAULT_REMOTE_IMAGES_DIR = "/volume2/docker/ezbk/storage/recognition_tasks"

STATUS_NAMES = {
    0: "pending",
    1: "processing",
    2: "completed",
    3: "failed",
}
STATUS_VALUES = {v: k for k, v in STATUS_NAMES.items()}


def parse_list_arg(values):
    items = []
    for value in values or []:
        for part in str(value).split(","):
            part = part.strip()
            if part:
                items.append(part)
    return items


def decode_hex_text(hex_value):
    if not hex_value:
        return ""
    try:
        return bytes.fromhex(hex_value).decode("utf-8", "replace")
    except ValueError:
        return ""


def parse_json_array(text):
    if not text:
        return []
    try:
        parsed = json.loads(text)
    except Exception:
        return []
    if isinstance(parsed, list):
        return parsed
    return [parsed]


def select_rows_remote(filters):
    """通过 SSH 在 NAS 上用 sqlite3 查询任务行（hex 编码文本列，避免分隔符/换行问题）。"""
    here = os.path.dirname(os.path.abspath(__file__))
    if here not in sys.path:
        sys.path.insert(0, here)
    import paramiko
    import nas_config

    _, port, user, password = nas_config.parse_creds(nas_config.resolve_creds([]))
    cli = paramiko.SSHClient()
    cli.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    if nas_config.connect_any(cli, port, user, password, nas_config.NAS_HOSTS) is None:
        raise SystemExit("无法连接 NAS（检查桌面凭据文件或 Tailscale 网络）")

    try:
        rows = query_via_remote_sqlite(cli, filters, nas_config)
        return rows, cli
    except Exception:
        cli.close()
        raise


def build_where(filters):
    clauses = []
    if filters["sources"]:
        quoted = ",".join("'%s'" % s.replace("'", "''") for s in filters["sources"])
        clauses.append("source IN (%s)" % quoted)
    if filters["statuses"]:
        values = ",".join(str(STATUS_VALUES[s]) for s in filters["statuses"])
        clauses.append("status IN (%s)" % values)
    if filters["imported_only"]:
        clauses.append("imported = 1")
    if filters["unimported_only"]:
        clauses.append("imported = 0")
    if filters["exclude_deleted"]:
        clauses.append("deleted = 0")
    if filters["min_created"] is not None:
        clauses.append("created_unix_time >= %d" % int(filters["min_created"]))
    if filters["max_created"] is not None:
        clauses.append("created_unix_time <= %d" % int(filters["max_created"]))
    return (" WHERE " + " AND ".join(clauses)) if clauses else ""


def select_sql(where):
    return (
        "SELECT task_id, uid, deleted, status, COALESCE(source,''), COALESCE(image_extension,''), "
        "COALESCE(result_count,0), hex(COALESCE(result_json,'')), hex(COALESCE(final_result_json,'')), "
        "hex(COALESCE(transaction_ids,'')), COALESCE(imported,0), COALESCE(imported_count,0), "
        "COALESCE(created_unix_time,0), COALESCE(completed_unix_time,0), hex(COALESCE(error_message,'')), "
        "hex(COALESCE(review_note,'')), COALESCE(reviewed,0), COALESCE(reviewed_unix_time,0) "
        "FROM recognition_task" + where + " ORDER BY created_unix_time ASC, task_id ASC"
    )


def decode_rows(raw_rows):
    records = []
    for parts in raw_rows:
        if len(parts) < 18:
            continue
        records.append({
            "task_id": int(parts[0]),
            "uid": int(parts[1]),
            "deleted": bool(int(parts[2])),
            "status": int(parts[3]),
            "source": parts[4],
            "image_extension": parts[5] or "jpg",
            "result_count": int(parts[6]),
            "result_json": decode_hex_text(parts[7]),
            "final_result_json": decode_hex_text(parts[8]),
            "transaction_ids": decode_hex_text(parts[9]),
            "imported": bool(int(parts[10])),
            "imported_count": int(parts[11]),
            "created_unix_time": int(parts[12]),
            "completed_unix_time": int(parts[13]),
            "error_message": decode_hex_text(parts[14]),
            "review_note": decode_hex_text(parts[15]),
            "reviewed": bool(int(parts[16])),
            "reviewed_unix_time": int(parts[17]),
        })
    return records


def run_remote_sql(cli, sql):
    """在 NAS 上通过 sqlite3 执行 SQL，返回以 | 分隔的行。"""
    # base64 包一层，避免 SSH/BSD sh 引号转义问题
    import base64
    encoded_sql = base64.b64encode(sql.encode("utf-8")).decode("ascii")
    cmd = (
        "SQL=$(printf '%%s' '%s' | base64 -d); "
        "SQLITE=$(command -v sqlite3 2>/dev/null || echo /usr/bin/sqlite3); "
        "\"$SQLITE\" '%s' \"$SQL\""
    ) % (encoded_sql, DEFAULT_REMOTE_DB)
    _, stdout, stderr = cli.exec_command(cmd, timeout=60)
    out = stdout.read().decode("utf-8", "replace")
    err = stderr.read().decode("utf-8", "replace")
    if err.strip():
        print("[warn] sqlite3:", err.strip()[:300])
    return [line.split("|") for line in out.splitlines() if line.strip()]


def query_via_remote_sqlite(cli, filters, nas_config):
    return decode_rows(run_remote_sql(cli, select_sql(build_where(filters))))


def collect_transaction_ids(records):
    ids = set()
    for record in records:
        for tid in parse_json_array(record.get("transaction_ids", "")):
            tid = str(tid)
            if tid.isdigit():
                ids.add(tid)
    return sorted(ids, key=lambda x: int(x))


def parse_ledger_row(parts):
    if len(parts) < 11:
        return None
    return {
        "transaction_id": str(parts[0]),
        "type": int(parts[1]),
        "category_id": str(parts[2]),
        "account_id": str(parts[3]),
        "transaction_time": int(parts[4]),
        "utc_offset": int(parts[5]),
        "amount": int(parts[6]),
        "related_account_id": str(parts[7]),
        "related_account_amount": int(parts[8]),
        "comment": decode_hex_text(parts[9]),
        "deleted": bool(int(parts[10])),
        "tag_ids": [],
    }


def _ledger_select_sql(id_list):
    return (
        "SELECT transaction_id, type, category_id, account_id, transaction_time, "
        "COALESCE(timezone_utc_offset,0), amount, COALESCE(related_account_id,0), "
        "COALESCE(related_account_amount,0), hex(COALESCE(comment,'')), COALESCE(deleted,0) "
        "FROM `transaction` WHERE transaction_id IN (%s)" % id_list
    )


def _ledger_tags_sql(id_list):
    return (
        "SELECT transaction_id, tag_id FROM transaction_tag_index "
        "WHERE deleted=0 AND transaction_id IN (%s)" % id_list
    )


def query_transactions_remote(cli, ids):
    """读取实际交易表当前值（用户后来在账本里修改/删除都会反映），按 transaction_id 索引。"""
    result = {}
    if not ids:
        return result
    for start in range(0, len(ids), 200):
        chunk = ids[start:start + 200]
        id_list = ",".join(chunk)
        for parts in run_remote_sql(cli, _ledger_select_sql(id_list)):
            row = parse_ledger_row(parts)
            if row is not None:
                result[row["transaction_id"]] = row
        for parts in run_remote_sql(cli, _ledger_tags_sql(id_list)):
            if len(parts) < 2 or not parts[1]:
                continue
            row = result.get(str(parts[0]))
            if row is not None:
                row["tag_ids"].append(str(parts[1]))
    return result


def query_transactions_local(db_path, ids):
    result = {}
    if not ids:
        return result
    conn = sqlite3.connect(db_path)
    try:
        for start in range(0, len(ids), 200):
            chunk = ids[start:start + 200]
            placeholders = ",".join("?" for _ in chunk)
            try:
                cur = conn.execute(_ledger_select_sql(placeholders), chunk)
                rows = [[("" if v is None else str(v)) for v in row] for row in cur.fetchall()]
                for parts in rows:
                    row = parse_ledger_row(parts)
                    if row is not None:
                        result[row["transaction_id"]] = row
                cur = conn.execute(_ledger_tags_sql(placeholders), chunk)
                for parts in cur.fetchall():
                    if len(parts) < 2 or not parts[1]:
                        continue
                    row = result.get(str(parts[0]))
                    if row is not None:
                        row["tag_ids"].append(str(parts[1]))
            except sqlite3.OperationalError:
                # 老库/精简库没有 transaction 表时退回任务快照标签
                return result
    finally:
        conn.close()
    return result


def ledger_transaction_to_label(tx):
    """把实际交易行转成与识别结果同一结构的标签。"""
    label = {
        "type": tx["type"],
        "time": tx["transaction_time"],
        "categoryId": tx["category_id"],
        "sourceAccountId": tx["account_id"],
        "sourceAmount": tx["amount"],
        "tagIds": tx["tag_ids"],
        "comment": tx["comment"] or None,
        "transactionId": tx["transaction_id"],
    }
    if tx["type"] == 4:
        label["destinationAccountId"] = tx["related_account_id"] if tx["related_account_id"] != "0" else None
        label["destinationAmount"] = tx["related_account_amount"]
    return label


def query_local(db_path, filters):
    conn = sqlite3.connect(db_path)
    conn.row_factory = None
    try:
        cur = conn.execute(select_sql(build_where(filters)))
        rows = [[("" if v is None else str(v)) for v in row] for row in cur.fetchall()]
    finally:
        conn.close()
    return decode_rows(rows)


def read_remote_file(cli, path):
    cmd = "cat '%s' 2>/dev/null" % path.replace("'", "'\\''")
    _, stdout, stderr = cli.exec_command(cmd, timeout=60)
    data = stdout.read()
    return data


def build_label(record, image_rel_path, ledger_map=None):
    model_results = parse_json_array(record["result_json"])
    final_results = parse_json_array(record["final_result_json"])
    transaction_ids = parse_json_array(record["transaction_ids"])
    transaction_ids = [str(x) for x in transaction_ids]

    ledger_rows = []
    if ledger_map:
        ledger_rows = [ledger_map[tid] for tid in transaction_ids if tid in ledger_map]
    active_rows = [row for row in ledger_rows if not row["deleted"]]
    deleted_ids = [row["transaction_id"] for row in ledger_rows if row["deleted"]]

    label_origin = None

    if record["imported"] and ledger_rows:
        # 实际交易表为准：用户入账后在账本里编辑/删除的修正都会反映到标签里
        label_source = "confirmed"
        label_origin = "ledger"
        transactions = [ledger_transaction_to_label(row) for row in active_rows]
    elif record["imported"] and final_results:
        label_source = "confirmed"
        label_origin = "task_final_result"
        transactions = final_results
    elif model_results:
        label_source = "model"
        label_origin = "model"
        transactions = model_results
    else:
        label_source = "none"
        transactions = []

    return {
        "image": image_rel_path,
        "task_id": str(record["task_id"]),
        "status": STATUS_NAMES.get(record["status"], str(record["status"])),
        "source": record["source"],
        "deleted": record["deleted"],
        "created_at": record["created_unix_time"],
        "completed_at": record["completed_unix_time"] or None,
        "imported": record["imported"],
        "imported_count": record["imported_count"],
        "label_source": label_source,
        "label_origin": label_origin,
        "transactions": transactions,
        "transaction_ids": transaction_ids if label_source == "confirmed" else [],
        "deleted_transaction_ids": deleted_ids,
        "model_result": model_results,
        "reviewed": record["reviewed"],
        "reviewed_at": record["reviewed_unix_time"] or None,
        "review_note": record["review_note"] or None,
        "error_message": record["error_message"] or None,
    }


def main():
    parser = argparse.ArgumentParser(description="Export recognition tasks as images/ + labels.jsonl training dataset")
    parser.add_argument("--out", default="recognition_dataset", help="output directory (default: recognition_dataset)")
    parser.add_argument("--source", action="append", default=[], help="filter sources, e.g. screenshot,manual,share")
    parser.add_argument("--status", action="append", default=[], help="filter statuses: pending,processing,completed,failed")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--imported-only", action="store_true", help="only tasks already confirmed/imported")
    group.add_argument("--unimported-only", action="store_true", help="only tasks not imported yet")
    parser.add_argument("--exclude-deleted", action="store_true", help="exclude logically deleted tasks")
    parser.add_argument("--min-created", type=int, default=None, help="min created unix timestamp")
    parser.add_argument("--max-created", type=int, default=None, help="max created unix timestamp")
    parser.add_argument("--db", default=None, help="local sqlite db path (local mode)")
    parser.add_argument("--images-dir", default=None, help="local recognition_tasks images dir (local mode)")
    args = parser.parse_args()

    sources = parse_list_arg(args.source)
    statuses = parse_list_arg(args.status)
    unknown_sources = [s for s in sources if not s.replace("_", "").replace("-", "").isalnum()]
    if unknown_sources:
        raise SystemExit("invalid source filter: %s" % unknown_sources)
    for s in statuses:
        if s not in STATUS_VALUES:
            raise SystemExit("invalid status filter: %s (choose from %s)" % (s, ",".join(STATUS_VALUES)))

    filters = {
        "sources": sources,
        "statuses": statuses,
        "imported_only": args.imported_only,
        "unimported_only": args.unimported_only,
        "exclude_deleted": args.exclude_deleted,
        "min_created": args.min_created,
        "max_created": args.max_created,
    }

    local_mode = args.db is not None or args.images_dir is not None
    cli = None
    if local_mode:
        db_path = args.db or DEFAULT_REMOTE_DB
        images_dir = args.images_dir or DEFAULT_REMOTE_IMAGES_DIR
        if not os.path.isfile(db_path):
            raise SystemExit("db not found: %s" % db_path)
        records = query_local(db_path, filters)
        ledger_map = query_transactions_local(db_path, collect_transaction_ids(records))
    else:
        records, cli = select_rows_remote(filters)
        images_dir = DEFAULT_REMOTE_IMAGES_DIR
        ledger_map = query_transactions_remote(cli, collect_transaction_ids(records))

    out_dir = os.path.abspath(args.out)
    out_images_dir = os.path.join(out_dir, "images")
    os.makedirs(out_images_dir, exist_ok=True)

    labels = []
    skipped_missing = 0
    try:
        for record in records:
            ext = (record["image_extension"] or "jpg").lower()
            filename = "%d.%s" % (record["task_id"], ext)
            target_path = os.path.join(out_images_dir, filename)
            if local_mode:
                source_path = os.path.join(images_dir, filename)
                if not os.path.isfile(source_path):
                    skipped_missing += 1
                    continue
                shutil.copyfile(source_path, target_path)
            else:
                source_path = "%s/%s" % (images_dir, filename)
                data = read_remote_file(cli, source_path)
                if not data:
                    skipped_missing += 1
                    continue
                with open(target_path, "wb") as fh:
                    fh.write(data)

            labels.append(build_label(record, "images/" + filename, ledger_map))
    finally:
        if cli is not None:
            cli.close()

    labels_path = os.path.join(out_dir, "labels.jsonl")
    with open(labels_path, "w", encoding="utf-8") as fh:
        for item in labels:
            fh.write(json.dumps(item, ensure_ascii=False) + "\n")

    summary = {}
    for item in labels:
        key = "%s/%s" % (item["status"], item["label_source"])
        summary[key] = summary.get(key, 0) + 1
    print("exported %d task(s) -> %s" % (len(labels), out_dir))
    print("  images:", os.path.join(out_dir, "images"))
    print("  labels:", labels_path)
    if skipped_missing:
        print("  skipped %d task(s) whose image file is missing" % skipped_missing)
    if summary:
        print("  summary:", ", ".join("%s=%d" % (k, summary[k]) for k in sorted(summary)))


if __name__ == "__main__":
    main()
