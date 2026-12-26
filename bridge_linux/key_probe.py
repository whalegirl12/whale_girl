"""Local key availability probe. Never serializes memory or keys."""

from __future__ import annotations

import os

from .daemon import _wechat_pids, configured_db_root, select_account_for_process
from .db import db_page_map, find_accounts, scan_process_memory
from .version_gate import check_client_version
from .settings import load_config, process_memory_disabled


def probe(*, max_mib: int = 2048, verify_database_snapshots: bool = False) -> dict:
    if not 64 <= max_mib <= 8192:
        raise ValueError('max_mib must be between 64 and 8192')
    config = load_config()
    if process_memory_disabled(config):
        # 禁止读取微信进程内存时直接返回，不触碰 /proc/<pid>/mem
        return {"ok": False, "reason": "process_memory_disabled", "keysLogged": False, "memoryReadOnly": False}
    client = check_client_version()
    pids = _wechat_pids()
    if len(pids) != 1:
        return {"ok": False, "reason": "wechat_process_not_unique", "processCount": len(pids)}
    account = select_account_for_process(find_accounts(configured_db_root(config)), config, pids[0])
    if account is None:
        return {"ok": False, "reason": "account_not_unique"}
    result = {"ok": False, "clientVersion": client.version,
              "databaseCount": len(db_page_map(account)), "verifiedKeyCount": 0,
              "keysLogged": False, "memoryReadOnly": True}
    try:
        descriptor = os.open(f"/proc/{pids[0]}/mem", os.O_RDONLY)
        os.close(descriptor)
    except OSError as exc:
        return {**result, "reason": "memory_access_denied", "errno": exc.errno}
    try:
        diagnostics = {}
        keys = scan_process_memory(pids[0], account, max_bytes=max_mib * 1024 * 1024,
                                   diagnostics=diagnostics)
    except (OSError, RuntimeError):
        return {**result, "reason": "memory_scan_failed"}
    reason = "verified_keys_available" if keys else "no_verified_keys"
    if not keys and not diagnostics.get('scanComplete'):
        reason = "scan_incomplete"
    elif not keys and (diagnostics.get('saltCandidateLimitReached') or diagnostics.get('configObjectLimitReached')):
        reason = "candidate_search_limited"
    result = {**result, "ok": bool(keys), "verifiedKeyCount": len(keys),
              "reason": reason, "scan": diagnostics}
    if verify_database_snapshots and keys:
        from .database_probe import verify_databases
        result['databases'] = verify_databases(account, keys)
        if not result['databases']['ok']:
            result['ok'] = False
            result['reason'] = 'database_verification_failed'
    return result


def main() -> int:
    import argparse
    import json

    parser = argparse.ArgumentParser(description='只读检测 Linux 微信密钥可用性，不显示密钥')
    parser.add_argument('--max-mib', type=int, default=2048,
                        help='读取预算 MiB，默认 2048，范围 64–8192；内存按块读取')
    parser.add_argument('--verify-databases', action='store_true',
                        help='在匿名内存快照中验证解密、WAL、SQLite 完整性和消息结构')
    args = parser.parse_args()
    if not 64 <= args.max_mib <= 8192:
        parser.error('--max-mib must be between 64 and 8192')
    try:
        result = probe(max_mib=args.max_mib, verify_database_snapshots=args.verify_databases)
    except (RuntimeError, OSError, ValueError):
        result = {"ok": False, "reason": "probe_failed", "keysLogged": False}
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result.get("ok") else 3


if __name__ == "__main__":
    raise SystemExit(main())
