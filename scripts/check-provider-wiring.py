#!/usr/bin/env python3
"""Guard: every multi-account provider family in AccountsSection.canAddAccounts
must also be recognized in AccountNames.family(of:) so Rename... works."""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ACCOUNTS_SECTION = ROOT / "Sources/Pulse/UI/Settings/AccountsSection.swift"
ACCOUNT_NAMES = ROOT / "Sources/Pulse/Core/Services/AccountNames.swift"


def extract_body(path: Path, signature: str) -> str:
    text = path.read_text()
    start = text.find(signature)
    if start < 0:
        sys.exit(f"FAIL: could not find `{signature}` in {path.relative_to(ROOT)}")
    brace = text.find("{", start)
    depth = 0
    for i in range(brace, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[brace : i + 1]
    sys.exit(f"FAIL: unbalanced braces for `{signature}` in {path.relative_to(ROOT)}")


def main() -> None:
    can_add_body = extract_body(ACCOUNTS_SECTION, "static func canAddAccounts(")
    family_body = extract_body(ACCOUNT_NAMES, "private static func family(of id: ProviderID)")

    can_add = sorted(set(re.findall(r"==\s*\.([a-zA-Z0-9_]+)", can_add_body)))
    if not can_add:
        sys.exit("FAIL: no provider families found in AccountCapability.canAddAccounts")

    missing = [f for f in can_add if f".{f}" not in family_body]
    if missing:
        sys.exit(
            f"FAIL: AccountNames.family(of:) is missing multi-account families: {', '.join(missing)}"
        )

    print(f"PASS: all {len(can_add)} multi-account families wired in AccountNames ({', '.join(can_add)})")


if __name__ == "__main__":
    main()
