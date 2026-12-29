#!/bin/bash
# Offline localization checks:
# - Validates .strings syntax, duplicate keys, empty values, and plutil -lint (when on macOS)
# - Verifies exact 1:1 en/ja key-set parity and format-specifier parity across iOS App, Controls, and Mac
# - Verifies all GhostL10n.tr/format literal keys in live Swift files exist in en/ja Localizable.strings
# - Verifies project.yml declarations and that device.guide stays machine-facing English
# - Compiles and runs Swift unit tests for AppLanguage & GhostL10n when swiftc is available
set -euo pipefail
cd "$(dirname "$0")/../.."

python3 - <<'PY'
import pathlib
import re
import sys

def parse_strings_file(path: pathlib.Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    # Strip /* ... */ block comments and // line comments outside string literals
    i, n = 0, len(text)
    entries: dict[str, str] = {}

    def skip_ws_and_comments(pos: int) -> int:
        while pos < n:
            if text[pos].isspace():
                pos += 1
            elif text.startswith("/*", pos):
                end = text.find("*/", pos + 2)
                if end == -1:
                    raise ValueError(f"{path}: unterminated block comment at {pos}")
                pos = end + 2
            elif text.startswith("//", pos):
                end = text.find("\n", pos + 2)
                pos = n if end == -1 else end + 1
            else:
                break
        return pos

    def read_quoted(pos: int) -> tuple[str, int]:
        if pos >= n or text[pos] != '"':
            raise ValueError(f"{path}: expected '\"' at {pos}")
        pos += 1
        out = []
        while pos < n:
            ch = text[pos]
            if ch == "\\":
                pos += 1
                if pos >= n:
                    raise ValueError(f"{path}: trailing backslash")
                esc = text[pos]
                mapping = {'n': '\n', 'r': '\r', 't': '\t', '"': '"', '\\': '\\'}
                out.append(mapping.get(esc, '\\' + esc))
                pos += 1
            elif ch == '"':
                return "".join(out), pos + 1
            else:
                out.append(ch)
                pos += 1
        raise ValueError(f"{path}: unterminated string literal")

    while True:
        i = skip_ws_and_comments(i)
        if i >= n:
            break
        key, i = read_quoted(i)
        i = skip_ws_and_comments(i)
        if i >= n or text[i] != "=":
            raise ValueError(f"{path}: expected '=' after key {key!r} at {i}")
        i += 1
        i = skip_ws_and_comments(i)
        val, i = read_quoted(i)
        i = skip_ws_and_comments(i)
        if i >= n or text[i] != ";":
            raise ValueError(f"{path}: expected ';' after value for {key!r} at {i}")
        i += 1
        if key in entries:
            raise ValueError(f"{path}: duplicate key {key!r}")
        if not val.strip():
            raise ValueError(f"{path}: empty value for key {key!r}")
        entries[key] = val
    return entries

SPEC_RE = re.compile(r"%(?:(\d+)\$)?(?:ll|l|h)?[@dfiuxXsc%]")

def format_specs(s: str) -> list[str]:
    specs = []
    for m in SPEC_RE.finditer(s):
        tok = m.group(0)
        if tok == "%%":
            continue
        # Normalize positional %1$@ -> $@ for order-independent comparison if needed
        specs.append(re.sub(r"%\d+\$", "%", tok))
    return sorted(specs)

pairs = [
    ("iOS/App/en.lproj/Localizable.strings", "iOS/App/ja.lproj/Localizable.strings"),
    ("iOS/App/en.lproj/InfoPlist.strings", "iOS/App/ja.lproj/InfoPlist.strings"),
    ("iOS/Controls/en.lproj/Localizable.strings", "iOS/Controls/ja.lproj/Localizable.strings"),
    ("macOS/App/en.lproj/Localizable.strings", "macOS/App/ja.lproj/Localizable.strings"),
    ("macOS/App/en.lproj/InfoPlist.strings", "macOS/App/ja.lproj/InfoPlist.strings"),
]

parsed = {}
total_keys = 0
for en_rel, ja_rel in pairs:
    en_path, ja_path = pathlib.Path(en_rel), pathlib.Path(ja_rel)
    assert en_path.is_file(), f"Missing {en_rel}"
    assert ja_path.is_file(), f"Missing {ja_rel}"
    en_map = parse_strings_file(en_path)
    ja_map = parse_strings_file(ja_path)
    assert en_map, f"Empty strings file: {en_rel}"

    en_keys, ja_keys = set(en_map), set(ja_map)
    missing_in_ja = sorted(en_keys - ja_keys)
    missing_in_en = sorted(ja_keys - en_keys)
    assert not missing_in_ja, f"{ja_rel} missing keys: {missing_in_ja}"
    assert not missing_in_en, f"{en_rel} missing keys: {missing_in_en}"

    for key in sorted(en_keys):
        en_specs = format_specs(en_map[key])
        ja_specs = format_specs(ja_map[key])
        assert en_specs == ja_specs, (
            f"Format specifier mismatch for {key!r} in {ja_rel}: en={en_specs} ja={ja_specs}"
        )

    parsed[en_rel] = en_map
    parsed[ja_rel] = ja_map
    total_keys += len(en_keys)

# Verify every literal GhostL10n.tr("...") / GhostL10n.format("...") in live Swift files is present.
def unescape_swift_literal(raw: str) -> str:
    return (
        raw.replace(r"\n", "\n")
           .replace(r"\r", "\r")
           .replace(r"\t", "\t")
           .replace(r"\"", '"')
           .replace(r"\\", "\\")
    )

L10N_CALL_RE = re.compile(r'GhostL10n\.(?:tr|format)\(\s*"((?:\\.|[^"\\])*)"')

def check_swift_keys(swift_files: list[str], table_rel: str) -> int:
    table = parsed[table_rel]
    checked = 0
    missing = []
    for f in swift_files:
        src = pathlib.Path(f).read_text(encoding="utf-8")
        for m in L10N_CALL_RE.finditer(src):
            key = unescape_swift_literal(m.group(1))
            checked += 1
            if key not in table:
                missing.append((f, key))
    assert not missing, f"Missing keys in {table_rel}: {missing}"
    return checked

ios_swift = [
    "iOS/App/App.swift",
    "iOS/App/Page.swift",
    "iOS/App/LiveView.swift",
    "iOS/App/SettingsPage.swift",
    "iOS/App/YourAIPage.swift",
    "iOS/App/OnPhonePage.swift",
    "iOS/App/HelpPage.swift",
    "iOS/App/FlightGuide.swift",
    "iOS/App/FaultView.swift",
    "iOS/App/FlightStyle.swift",
    "iOS/App/FlightLive.swift",
    "iOS/App/FlightSupport.swift",
    "iOS/App/SessionNotices.swift",
    "iOS/App/PhoneMind.swift",
    "iOS/App/Capture.swift",
    "iOS/App/GhostLocale.swift",
    "iOS/App/GhostLink.swift",
    "iOS/App/GhostBLEPeripheral.swift",
    "iOS/App/GhostQRScanner.swift",
    "iOS/App/GhostSpeech.swift",
]
mac_swift = [
    "macOS/App/MuseGhostMacApp.swift",
    "macOS/App/GhostMacController.swift",
    "macOS/App/GhostMacIPhoneExport.swift",
    "iOS/App/GhostLocale.swift",
    "iOS/App/GhostLink.swift",
    "iOS/App/GhostBLEPeripheral.swift",
]

ios_checked = check_swift_keys(ios_swift, "iOS/App/en.lproj/Localizable.strings")
mac_checked = check_swift_keys(mac_swift, "macOS/App/en.lproj/Localizable.strings")

# Verify machine-facing gadget specs and device.guide stay English (no GhostL10n references).
for gadget_file in ["iOS/App/GhostCore.swift", "iOS/App/GhostGadget.swift", "macOS/App/GhostMacGadget.swift"]:
    src = pathlib.Path(gadget_file).read_text(encoding="utf-8")
    assert "GhostL10n" not in src, f"{gadget_file} must not localize machine-facing gadget commands/guide"

# Verify XcodeGen project specs and prepare-mac.sh wiring.
for proj in ["iOS/project.yml", "macOS/project.yml"]:
    yml = pathlib.Path(proj).read_text(encoding="utf-8")
    assert "developmentLanguage: en" in yml, f"{proj} missing developmentLanguage: en"
    assert "CFBundleLocalizations: [en, ja]" in yml, f"{proj} missing CFBundleLocalizations: [en, ja]"

prep_mac = pathlib.Path("Tools/prepare-mac.sh").read_text(encoding="utf-8")
assert "iOS/App/GhostLocale.swift" in prep_mac, "Tools/prepare-mac.sh must stage GhostLocale.swift"
assert "iOS/App/GhostChat.swift" in prep_mac, "Tools/prepare-mac.sh must stage GhostChat.swift"

ios_yml = pathlib.Path("iOS/project.yml").read_text(encoding="utf-8")
assert "NSSpeechRecognitionUsageDescription:" in ios_yml, "iOS/project.yml missing NSSpeechRecognitionUsageDescription"
assert "Speech.framework" in ios_yml, "iOS/project.yml missing Speech.framework"

print(
    f"Passed localization table parity ({total_keys} keys across {len(pairs)} pairs), "
    f"format specifier, Swift literal coverage ({ios_checked} iOS, {mac_checked} Mac), and project checks."
)
PY

if command -v plutil >/dev/null 2>&1; then
    for f in \
        iOS/App/en.lproj/Localizable.strings \
        iOS/App/ja.lproj/Localizable.strings \
        iOS/App/en.lproj/InfoPlist.strings \
        iOS/App/ja.lproj/InfoPlist.strings \
        iOS/Controls/en.lproj/Localizable.strings \
        iOS/Controls/ja.lproj/Localizable.strings \
        macOS/App/en.lproj/Localizable.strings \
        macOS/App/ja.lproj/Localizable.strings \
        macOS/App/en.lproj/InfoPlist.strings \
        macOS/App/ja.lproj/InfoPlist.strings; do
        plutil -lint "$f" >/dev/null
    done
    echo "Passed plutil -lint on all 10 .strings files."
fi

if command -v swiftc >/dev/null 2>&1; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/flight-l10n.XXXXXXXX")
    trap 'rm -r "$work"' EXIT
    swiftc -swift-version 5 -parse-as-library \
        iOS/App/GhostLocale.swift \
        Tests/Flight/Localization.swift \
        -o "$work/test-l10n"
    "$work/test-l10n"
fi
