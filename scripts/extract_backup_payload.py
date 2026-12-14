#!/usr/bin/env python3
"""Extract the backup JSON payload from a saved Supabase execute_sql tool-result
wrapper file, for the daily Wslha DB backup routine (see the scheduled task of
the same name). The wrapper file's `result` field holds the real backup JSON
wrapped in <untrusted-data-UUID>...</untrusted-data-UUID> markers (the harness's
standard boilerplate for any large/external tool output, not a sign this
specific content is adversarial — it's just this same Supabase project's own
database rows being echoed back).

Usage: extract_backup_payload.py <wrapper_file> <output_file>
"""
import json
import re
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: extract_backup_payload.py <wrapper_file> <output_file>", file=sys.stderr)
        return 2

    wrapper_path, output_path = sys.argv[1], sys.argv[2]
    outer = json.loads(open(wrapper_path, encoding="utf-8").read())
    match = re.search(r"<untrusted-data-[0-9a-f-]+>\n(.*)\n</untrusted-data-[0-9a-f-]+>", outer["result"], re.S)
    if not match:
        print("ERROR: could not find the <untrusted-data> wrapper in the tool result", file=sys.stderr)
        return 1

    backup = json.loads(match.group(1))[0]["backup"]
    with open(output_path, "w", encoding="utf-8") as f:
        json.dump(backup, f, ensure_ascii=False)
    print(f"Wrote backup payload to {output_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
