#!/usr/bin/env python3
"""Fail loudly when a translation would crash str.format() at runtime.

Rescuezilla formats translated strings with str.format(), eg _("Saving: {file}").format(file=path). If a translator
renames a placeholder ("{Partition}" instead of "{partition}", as happened in German in v2.4) or leaves a brace
unbalanced, that string raises KeyError/ValueError only when the user reaches it. This checks every non-fuzzy
msgstr against its msgid:

  error:   msgstr uses a placeholder the msgid doesn't have, or msgstr is not a valid format string
  warning: msgstr drops a placeholder the msgid has (no crash, but information is lost)

Usage: check-placeholders.py FILE.po [FILE.po ...]
Exit status 1 if any error was found.
"""

import ast
import string
import sys


def parse_po(path):
    """Yield (line_number, msgid, msgstr_list, is_fuzzy) for each entry. Handles msgctxt, plurals and continuation
    lines; enough of the format for checking, not a general parser."""
    entry = None
    field = None
    fuzzy_pending = False

    def finish(e):
        if e is not None and "msgid" in e:
            strs = [e[k] for k in sorted(e) if k.startswith("msgstr")]
            return (e["line"], e["msgid"], e.get("msgid_plural"), strs, e["fuzzy"])
        return None

    with open(path, encoding="utf-8") as f:
        for number, raw in enumerate(f, start=1):
            line = raw.strip()
            if line.startswith("#,"):
                done = finish(entry)
                if done:
                    yield done
                entry, field = None, None
                fuzzy_pending = "fuzzy" in line
                continue
            if line.startswith("#") or line == "":
                continue
            keyword, _, rest = line.partition(" ")
            if line.startswith('"'):
                if entry is not None and field is not None:
                    entry[field] += ast.literal_eval(line)
                continue
            # A new entry starts at msgctxt, or at msgid unless it follows this entry's own msgctxt.
            starts_entry = keyword == "msgctxt" or (
                keyword == "msgid"
                and (entry is None or "msgid" in entry or "msgctxt" not in entry)
            )
            if starts_entry:
                done = finish(entry)
                if done:
                    yield done
                entry = {"line": number, "fuzzy": fuzzy_pending}
                fuzzy_pending = False
            if entry is None:
                entry = {"line": number, "fuzzy": fuzzy_pending}
                fuzzy_pending = False
            if keyword.startswith("msgstr[") or keyword in (
                "msgctxt",
                "msgid",
                "msgid_plural",
                "msgstr",
            ):
                field = keyword
                entry[field] = ast.literal_eval(rest)
    done = finish(entry)
    if done:
        yield done


def fields(text):
    """Return the set of replacement-field names in a str.format() string. Raises ValueError if it is invalid."""
    names = set()
    for _literal, name, _spec, _conv in string.Formatter().parse(text):
        if name is not None:
            names.add(name)
    return names


def check_file(path):
    errors, warnings = [], []
    for line, msgid, msgid_plural, msgstrs, fuzzy in parse_po(path):
        if fuzzy or msgid == "":
            continue
        try:
            expected = fields(msgid) | (fields(msgid_plural) if msgid_plural else set())
        except ValueError:
            # The English string isn't a format string (eg literal braces), so it can't be .format()ed either.
            continue
        if not expected:
            continue
        for msgstr in msgstrs:
            if msgstr == "":
                continue
            where = "{}:{}: msgid {!r}".format(path, line, msgid[:70])
            try:
                got = fields(msgstr)
            except ValueError as e:
                errors.append(
                    "{}: msgstr is not a valid format string ({})".format(where, e)
                )
                continue
            extra = got - expected
            if extra:
                errors.append(
                    "{}: msgstr has unknown placeholder(s) {} (expected {})".format(
                        where,
                        sorted("{" + x + "}" for x in extra),
                        sorted("{" + x + "}" for x in expected),
                    )
                )
            missing = expected - got
            if missing:
                warnings.append(
                    "{}: msgstr drops placeholder(s) {}".format(
                        where, sorted("{" + x + "}" for x in missing)
                    )
                )
    return errors, warnings


def main(paths):
    all_errors = 0
    for path in paths:
        errors, warnings = check_file(path)
        for w in warnings:
            print("warning: " + w, file=sys.stderr)
        for e in errors:
            print("error: " + e, file=sys.stderr)
        all_errors += len(errors)
    if all_errors:
        print(
            "Error: {} translation(s) would crash at runtime. Fix them in Weblate or the .po file.".format(
                all_errors
            ),
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
