"""Parse SQL the way Postgres will, before CI does.

    python scripts/parse-sql.py FILE.sql [FILE.sql ...]

We develop without a local database (ADR 0013), so a syntax error in a migration or a
pgTAP file is normally found by CI, one push and several minutes later. Three layers
hide errors from a plain parse, and this checks each:

1. The file itself — pglast.parse_sql.
2. plpgsql function bodies. To the SQL parser a body is a string literal, so a typo
   inside one parses cleanly. Each `create function ... language plpgsql` statement is
   also run through pglast.parse_plpgsql.
3. pgTAP's dollar-quoted test bodies ($q$ ... $q$). Also string literals until
   lives_ok / throws_ok EXECUTEs them in CI. CLAUDE.md records the case that made this
   necessary: a column named `freeze` was legal after AS but not as a bare reference,
   and only CI's EXECUTE found it.

What it cannot see: anything that needs the schema (a misspelled column, a wrong type,
a missing function). Those still surface only in CI. It also does not look inside
`do $$ ... $$` blocks.

Requires pglast (pip install pglast). Exit status 1 if anything fails to parse.
"""

import re
import sys

import pglast

Q_BODY = re.compile(r"\$q\$(.*?)\$q\$", re.DOTALL)
PLPGSQL_FUNCTION = re.compile(
    r"^\s*create\s+(or\s+replace\s+)?function\b.*\blanguage\s+plpgsql\b",
    re.IGNORECASE | re.DOTALL,
)

# pglast 8.4's parse_plpgsql fails on EVERY `returns trigger` function with a JSON decode
# error ("Expecting ',' delimiter") — including app.forbid_grn_mutation, which has run in
# production since August. It is the library's serialisation, not the SQL. Parsing the
# same body as `returns record` still parses every statement in it (proved by planting
# `end iff;` and watching it fail), and `return new` / NEW / OLD / TG_OP are legal there.
RETURNS_TRIGGER = re.compile(r"\breturns\s+trigger\b", re.IGNORECASE)


def check(path: str) -> list[str]:
    with open(path, encoding="utf-8") as handle:
        sql = handle.read()

    problems: list[str] = []

    try:
        pglast.parse_sql(sql)
    except pglast.parser.ParseError as error:
        return [f"{path}: {error}"]

    for statement in pglast.split(sql, with_parser=True):
        if PLPGSQL_FUNCTION.search(statement):
            try:
                pglast.parse_plpgsql(RETURNS_TRIGGER.sub("returns record", statement, count=1))
            except Exception as error:  # parse_plpgsql raises a bare ParseError subclass
                first_line = statement.strip().splitlines()[0][:80]
                problems.append(f"{path}: plpgsql in [{first_line}]: {error}")

    for index, match in enumerate(Q_BODY.finditer(sql), start=1):
        body = match.group(1)
        try:
            pglast.parse_sql(body)
        except pglast.parser.ParseError as error:
            line = sql.count("\n", 0, match.start()) + 1
            problems.append(f"{path}:{line}: $q$ body #{index}: {error}")

    return problems


def main(paths: list[str]) -> int:
    if not paths:
        print(__doc__)
        return 1

    failed = False
    for path in paths:
        problems = check(path)
        if problems:
            failed = True
            for problem in problems:
                print(problem)
        else:
            print(f"{path}: ok")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
