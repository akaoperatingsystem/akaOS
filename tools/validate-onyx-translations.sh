#!/usr/bin/env bash
# Validate the root Onyx gettext template and translation catalogs.
# Requires GNU gettext and Python 3. Falls back to Ubuntu WSL on Windows.
set -euo pipefail

if (( $# != 0 )); then
    printf 'Usage: %s\n' "${0##*/}" >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PO_DIR="$ROOT_DIR/po"
EXPECTED_LOCALES=(es pt_BR fr de ru ja ko it zh_CN zh_TW zh_HK pl cs id vi ms)

runtime_ready() {
    command -v msgfmt >/dev/null 2>&1 &&
        python3 -c 'import sys' >/dev/null 2>&1
}

reexec_in_ubuntu_wsl() {
    local script_path=$1
    shift

    if ! command -v cygpath >/dev/null 2>&1; then
        return 1
    fi

    local script_wsl arg wsl_arg
    script_wsl=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u \
        "$(cygpath -w "$script_path")")
    script_wsl=${script_wsl//$'\r'/}

    local -a wsl_args=()
    for arg in "$@"; do
        wsl_arg=$arg
        case "$arg" in
            /*)
                wsl_arg=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u \
                    "$(cygpath -w "$arg")")
                ;;
            ?:/*|?:\\*)
                wsl_arg=$(MSYS2_ARG_CONV_EXCL='*' wsl.exe -d Ubuntu --exec wslpath -u "$arg")
                ;;
        esac
        wsl_args+=("${wsl_arg//$'\r'/}")
    done

    export MSYS2_ARG_CONV_EXCL='*'
    exec wsl.exe -d Ubuntu --exec bash "$script_wsl" "${wsl_args[@]}"
}

if ! runtime_ready; then
    if command -v wsl.exe >/dev/null 2>&1 &&
        wsl.exe -d Ubuntu --exec sh -c \
            'command -v msgfmt >/dev/null 2>&1 && python3 -c "import sys" >/dev/null 2>&1' \
            >/dev/null 2>&1; then
        reexec_in_ubuntu_wsl "$ROOT_DIR/tools/validate-onyx-translations.sh" "$@"
    fi
    printf 'error: GNU msgfmt and Python 3 are required (Ubuntu WSL fallback unavailable).\n' >&2
    exit 1
fi

if [[ ! -f "$PO_DIR/onyx.pot" ]]; then
    printf 'error: missing %s\n' "$PO_DIR/onyx.pot" >&2
    exit 1
fi

shopt -s nullglob
po_files=("$PO_DIR"/*.po)
shopt -u nullglob

actual_locales=()
for po_file in "${po_files[@]}"; do
    po_name=${po_file##*/}
    actual_locales+=("${po_name%.po}")
done

sorted_actual=()
sorted_expected=()
if (( ${#actual_locales[@]} > 0 )); then
    mapfile -t sorted_actual < <(printf '%s\n' "${actual_locales[@]}" | LC_ALL=C sort)
fi
mapfile -t sorted_expected < <(printf '%s\n' "${EXPECTED_LOCALES[@]}" | LC_ALL=C sort)

if [[ "${sorted_actual[*]}" != "${sorted_expected[*]}" ]]; then
    printf 'error: the Onyx locale set must be exactly: %s\n' "${EXPECTED_LOCALES[*]}" >&2
    if (( ${#sorted_actual[@]} > 0 )); then
        printf 'Found: %s\n' "${sorted_actual[*]}" >&2
    else
        printf 'Found: no .po catalogs\n' >&2
    fi
    exit 1
fi

check_catalog() {
    local catalog=$1
    if ! msgfmt --check --check-format -o /dev/null "$catalog"; then
        printf 'error: msgfmt rejected %s\n' "$catalog" >&2
        return 1
    fi
}

check_catalog "$PO_DIR/onyx.pot"
for locale in "${EXPECTED_LOCALES[@]}"; do
    check_catalog "$PO_DIR/$locale.po"
done

python3 - "$PO_DIR" "${EXPECTED_LOCALES[@]}" <<'PY'
import ast
import re
import sys
from collections import Counter
from pathlib import Path

po_dir = Path(sys.argv[1])
locales = sys.argv[2:]
errors = []

plural_forms = {
    "en": "nplurals=2; plural=(n != 1);",
    "es": "nplurals=2; plural=(n != 1);",
    "pt_BR": "nplurals=2; plural=(n != 1);",
    "fr": "nplurals=2; plural=(n > 1);",
    "de": "nplurals=2; plural=(n != 1);",
    "ru": "nplurals=3; plural=(n%10==1 && n%100!=11 ? 0 : n%10>=2 && n%10<=4 && (n%100<10 || n%100>=20) ? 1 : 2);",
    "ja": "nplurals=1; plural=0;",
    "ko": "nplurals=1; plural=0;",
    "it": "nplurals=2; plural=(n != 1);",
    "zh_CN": "nplurals=1; plural=0;",
    "zh_TW": "nplurals=1; plural=0;",
    "zh_HK": "nplurals=1; plural=0;",
    "pl": "nplurals=3; plural=(n==1 ? 0 : n%10>=2 && n%10<=4 && (n%100<12 || n%100>14) ? 1 : 2);",
    "cs": "nplurals=3; plural=(n==1 ? 0 : (n>=2 && n<=4) ? 1 : 2);",
    "id": "nplurals=1; plural=0;",
    "vi": "nplurals=1; plural=0;",
    "ms": "nplurals=1; plural=0;",
}

required_msgids = (
    "Onyx",
    "akaOS",
    "Terminal",
    "Files",
    "Settings",
    "Text Editor",
    "Calculator",
    "Calendar",
    "System Monitor",
    "Video Player",
    "Preview",
    "Search",
    "Open",
    "Save",
    "Cancel",
    "Apply",
    "Back",
    "Close",
    "Minimize",
    "Maximize",
    "Lock Screen",
    "Log Out",
    "Shut Down",
    "Restart",
    "Sleep",
    "Display",
    "Audio",
    "Theme",
    "Network",
    "Language",
    "Wi-Fi",
    "Bluetooth",
    "VPN",
    "PID",
    "MiB",
    "Welcome, {name}!",
    "{n} process",
)

unchanged_msgids = {"Onyx", "akaOS", "Wi-Fi", "Bluetooth", "VPN", "PID", "MiB"}
placeholder_re = re.compile(r"\{[^{}]+\}")
field_re = re.compile(
    r'^(msgctxt|msgid|msgid_plural|msgstr(?:\[(\d+)\])?)\s+("(?:[^"\\]|\\.)*")$'
)


def unquote(token, path, line_number):
    try:
        value = ast.literal_eval(token)
    except (SyntaxError, ValueError) as exc:
        raise ValueError(f"{path}:{line_number}: invalid quoted string") from exc
    if not isinstance(value, str):
        raise ValueError(f"{path}:{line_number}: expected a quoted string")
    return value


def parse_catalog(path):
    entries = []
    current = None
    active_field = None
    flags = set()

    def finish_entry():
        nonlocal current, active_field, flags
        if current is not None:
            current["flags"] = set(flags)
            entries.append(current)
        current = None
        active_field = None
        flags = set()

    for line_number, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw_line.strip()
        if not line:
            finish_entry()
            continue

        if line.startswith("#"):
            if line.startswith("#,"):
                flags.update(flag.strip() for flag in line[2:].split(","))
            elif line.startswith("#~"):
                flags.add("obsolete")
            continue

        match = field_re.match(line)
        if match:
            field, plural_index, quoted = match.groups()
            if field in ("msgctxt", "msgid") and current is not None:
                finish_entry()
            if current is None:
                current = {"line": line_number}
            key = field if plural_index is None else f"msgstr[{plural_index}]"
            if key in current:
                raise ValueError(f"{path}:{line_number}: duplicate {key} field")
            current[key] = unquote(quoted, path, line_number)
            active_field = key
            continue

        if line.startswith('"'):
            if current is None or active_field is None:
                raise ValueError(f"{path}:{line_number}: orphaned string continuation")
            current[active_field] += unquote(line, path, line_number)
            continue

        raise ValueError(f"{path}:{line_number}: unrecognized catalog syntax")

    finish_entry()

    for entry in entries:
        if "msgid" not in entry:
            raise ValueError(f"{path}:{entry['line']}: entry has no msgid")
        if "fuzzy" in entry["flags"]:
            raise ValueError(f"{path}:{entry['line']}: fuzzy entries are not allowed")
        if "obsolete" in entry["flags"]:
            raise ValueError(f"{path}:{entry['line']}: obsolete entries are not allowed")

    return entries


def index_entries(entries, path):
    indexed = {}
    for entry in entries:
        key = (entry.get("msgctxt", ""), entry["msgid"])
        if key in indexed:
            raise ValueError(f"{path}:{entry['line']}: duplicate msgid {entry['msgid']!r}")
        indexed[key] = entry
    return indexed


def check_header(path, locale, indexed):
    entry = indexed.get(("", ""))
    if entry is None or "msgstr" not in entry:
        errors.append(f"{path}: missing catalog header")
        return

    headers = {}
    for line in entry["msgstr"].splitlines():
        if ":" in line:
            name, value = line.split(":", 1)
            headers[name.strip().lower()] = value.strip()

    if headers.get("language") != locale:
        errors.append(f"{path}: Language header must be {locale!r}")
    if not re.search(
        r"(?:^|;)\s*charset\s*=\s*UTF-8\s*(?:;|$)",
        headers.get("content-type", ""),
        re.IGNORECASE,
    ):
        errors.append(f"{path}: Content-Type must declare charset=UTF-8")
    if headers.get("plural-forms") != plural_forms[locale]:
        errors.append(
            f"{path}: incorrect Plural-Forms; expected {plural_forms[locale]}"
        )


def translation_forms(path, entry, plural_count):
    if "msgid_plural" in entry:
        if "msgstr" in entry:
            errors.append(f"{path}:{entry['line']}: plural entry has an unindexed msgstr")
        actual_indexes = {
            int(match.group(1))
            for key in entry
            if (match := re.fullmatch(r"msgstr\[(\d+)\]", key))
        }
        expected_indexes = set(range(plural_count))
        if actual_indexes != expected_indexes:
            errors.append(
                f"{path}:{entry['line']}: plural msgstr indexes must be 0..{plural_count - 1}"
            )
        return [entry.get(f"msgstr[{index}]", "") for index in range(plural_count)]

    indexed = [key for key in entry if key.startswith("msgstr[")]
    if indexed:
        errors.append(f"{path}:{entry['line']}: singular entry has indexed msgstr fields")
    value = entry.get("msgstr")
    if not value:
        errors.append(f"{path}:{entry['line']}: empty translation for {entry['msgid']!r}")
        return [""]
    return [value]


def check_placeholders(path, entry, translations):
    sources = [entry["msgid"]]
    if "msgid_plural" in entry:
        sources.append(entry["msgid_plural"])
    for source in sources:
        expected = Counter(placeholder_re.findall(source))
        for translation in translations:
            actual = Counter(placeholder_re.findall(translation))
            if actual != expected:
                errors.append(
                    f"{path}:{entry['line']}: placeholders differ for {entry['msgid']!r}: "
                    f"expected {dict(expected)}, found {dict(actual)}"
                )


try:
    template_path = po_dir / "onyx.pot"
    template_entries = index_entries(parse_catalog(template_path), template_path)
except ValueError as exc:
    print(f"error: {exc}", file=sys.stderr)
    sys.exit(1)

check_header(template_path, "en", template_entries)
template_messages = {key: entry for key, entry in template_entries.items() if key != ("", "")}
template_ids = {key[1] for key in template_messages}
for msgid in required_msgids:
    if msgid not in template_ids:
        errors.append(f"{template_path}: missing required msgid {msgid!r}")

for locale in locales:
    path = po_dir / f"{locale}.po"
    try:
        indexed = index_entries(parse_catalog(path), path)
    except ValueError as exc:
        errors.append(str(exc))
        continue

    check_header(path, locale, indexed)
    messages = {key: entry for key, entry in indexed.items() if key != ("", "")}

    for key in sorted(template_messages.keys() - messages.keys()):
        errors.append(f"{path}: missing msgid {key[1]!r}")
    for key in sorted(messages.keys() - template_messages.keys()):
        errors.append(f"{path}: unexpected msgid {key[1]!r}")

    plural_count = int(re.search(r"nplurals=(\d+)", plural_forms[locale]).group(1))
    for key, source_entry in template_messages.items():
        entry = messages.get(key)
        if entry is None:
            continue
        translations = translation_forms(path, entry, plural_count)
        check_placeholders(path, entry, translations)
        if entry["msgid"] in unchanged_msgids:
            for translation in translations:
                if translation != entry["msgid"]:
                    errors.append(
                        f"{path}:{entry['line']}: protected term {entry['msgid']!r} "
                        "must remain unchanged"
                    )

if errors:
    for error in errors:
        print(f"error: {error}", file=sys.stderr)
    sys.exit(1)
PY

printf 'Validated po/onyx.pot and %d Onyx catalogs with GNU msgfmt.\n' "${#EXPECTED_LOCALES[@]}"
