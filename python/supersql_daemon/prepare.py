"""Oracle SQL & PL/SQL statement preparation, SQL_ID hashing, binds & substitutions.

Implements the exact contract of `@oracle/sql-developer-api` (`SqlPrepareResponse`,
`SqlStatementType`, 29 `BindDataType`s, `BindMode`, `Substitution`, `EchoMode`) plus
table/alias extraction and SQL Developer magic format comment hints (`/*csv*/`, `/*json*/`, etc.).
"""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Tuple

ORACLE_SQL_ID_ALPHABET = "0123456789abcdfghjkmnpqrstuvwxyz"

BIND_DATA_TYPES = {
    "CHAR", "NCHAR", "NVARCHAR2", "DATE", "VARCHAR2", "NUMBER", "FLOAT",
    "LONG", "BINARY_FLOAT", "BINARY_DOUBLE", "TIMESTAMP",
    "TIMESTAMP_WITH_TIME_ZONE", "TIMESTAMP_WITH_LOCAL_TIME_ZONE",
    "INTERVAL_YEAR_TO_MONTH", "INTERVALYM", "INTERVAL_DAY_TO_SECOND", "INTERVALDS",
    "RAW", "REFCURSOR", "SYS_REFCURSOR", "LONG_RAW", "ROWID", "UROWID",
    "CLOB", "NCLOB", "BLOB", "BFILE", "JSON", "XML",
}

MAGIC_FORMAT_HINTS = {
    "csv", "json", "insert", "html", "xml", "markdown", "ansiconsole", "delimited", "loader",
}

SQLPLUS_DIRECTIVES = {
    "SET", "SPOOL", "DEFINE", "DEF", "UNDEFINE", "UNDEF", "ACCEPT", "ACC",
    "PROMPT", "PRO", "WHENEVER", "SHOW", "SHO", "DESC", "DESCRIBE", "INFO",
    "DDL", "LOAD", "LIQUIBASE", "LB", "CTAS", "APEX", "COLUMN", "COL",
    "CLEAR", "CL", "PAUSE", "EXIT", "QUIT", "CONNECT", "CONN", "DISCONNECT",
    "DISC", "TIMING", "TIMI", "VARIABLE", "VAR", "PRINT", "EXEC", "EXECUTE",
    "HOST", "HO", "REM", "REMARK", "FORMAT", "CD", "ALIAS", "HISTORY",
}

PLSQL_START_RE = re.compile(
    r"^(?:DECLARE|BEGIN|CREATE\s+(?:OR\s+REPLACE\s+)?(?:(?:NON)?EDITIONABLE\s+)?"
    r"(?:PROCEDURE|FUNCTION|PACKAGE(?:\s+BODY)?|TRIGGER|TYPE(?:\s+BODY)?|LIBRARY))\b",
    re.IGNORECASE,
)

TXN_RE = re.compile(r"^(?:COMMIT|ROLLBACK|SAVEPOINT|SET\s+TRANSACTION|SET\s+CONSTRAINTS)\b", re.IGNORECASE)
SESSION_RE = re.compile(r"^ALTER\s+SESSION\b", re.IGNORECASE)
SYSTEM_RE = re.compile(r"^ALTER\s+SYSTEM\b", re.IGNORECASE)
QUERY_RE = re.compile(r"^(?:SELECT|WITH|EXPLAIN\s+PLAN)\b", re.IGNORECASE)
DML_RE = re.compile(r"^(?:INSERT|UPDATE|DELETE|MERGE|LOCK\s+TABLE)\b", re.IGNORECASE)
DDL_RE = re.compile(
    r"^(?:CREATE|ALTER|DROP|TRUNCATE|RENAME|GRANT|REVOKE|COMMENT|AUDIT|NOAUDIT|ANALYZE|FLASHBACK|PURGE)\b",
    re.IGNORECASE,
)

DEFINE_RE = re.compile(r"^\s*DEF(?:INE)?\s+([A-Za-z_][A-Za-z0-9_$#]*)\s*=\s*(.+?)\s*$", re.IGNORECASE)
ACCEPT_RE = re.compile(
    r"^\s*ACC(?:EPT)?\s+([A-Za-z_][A-Za-z0-9_$#]*)"
    r"(?:\s+(NUMBER|CHAR|DATE|BINARY_FLOAT|BINARY_DOUBLE))?"
    r"(?:\s+FOR(?:MAT)?\s+(\S+))?"
    r"(?:\s+DEF(?:AULT)?\s+('(?:''|[^'])*'|\S+))?"
    r"(?:\s+(?:PROMPT\s+('(?:''|[^'])*'|[^\n]+?)|NOPR(?:OMPT)?))?"
    r"(?:\s+(HIDE))?\s*$",
    re.IGNORECASE,
)

TABLE_REF_RE = re.compile(
    r"\b(?:FROM|JOIN|UPDATE|INTO)\s+"
    r"(?:ONLY\s*\(\s*)?"
    r"(?:(?P<schema>[A-Za-z_][A-Za-z0-9_$#]*)\.)?"
    r"(?P<table>[A-Za-z_][A-Za-z0-9_$#]*)"
    r"(?:\s+(?:AS\s+)?(?P<alias>[A-Za-z_][A-Za-z0-9_$#]*))?",
    re.IGNORECASE,
)

ALIAS_STOPWORDS = {
    "WHERE", "JOIN", "INNER", "LEFT", "RIGHT", "FULL", "CROSS", "NATURAL",
    "ON", "USING", "GROUP", "ORDER", "HAVING", "UNION", "INTERSECT", "MINUS",
    "SET", "VALUES", "CONNECT", "START", "FETCH", "OFFSET", "FOR", "MODEL",
    "PIVOT", "UNPIVOT", "MATCH_RECOGNIZE", "RETURNING", "INTO", "SELECT",
}

Q_CLOSE = {"[": "]", "(": ")", "{": "}", "<": ">"}


@dataclass
class StatementSpan:
    text: str
    start_offset: int
    end_offset: int
    start_line: int  # 0-based
    start_col: int
    end_line: int    # 0-based
    end_col: int
    statement_type: str
    format_hint: Optional[str] = None


def compute_oracle_sql_id(sql_text: str) -> str:
    """Compute Oracle's canonical 13-character SQL_ID from SQL text.

    Algorithm: MD5(sql_text + '\\0'), take last 8 bytes as two little-endian
    uint32 words (msb = bytes[8..11], lsb = bytes[12..15]), combine into 64-bit
    integer, encode in Oracle's 32-char alphabet (13 base-32 digits, MSB first).
    """
    digest = hashlib.md5((sql_text + "\x00").encode("utf-8")).digest()
    msb = int.from_bytes(digest[8:12], "little")
    lsb = int.from_bytes(digest[12:16], "little")
    val = (msb << 32) | lsb
    chars: List[str] = []
    for _ in range(13):
        chars.append(ORACLE_SQL_ID_ALPHABET[val & 0x1F])
        val >>= 5
    return "".join(reversed(chars))


def _line_col_index(text: str) -> List[int]:
    starts = [0]
    for idx, ch in enumerate(text):
        if ch == "\n":
            starts.append(idx + 1)
    return starts


def _offset_to_pos(line_starts: List[int], offset: int) -> Tuple[int, int]:
    lo, hi = 0, len(line_starts) - 1
    while lo <= hi:
        mid = (lo + hi) // 2
        if line_starts[mid] <= offset:
            lo = mid + 1
        else:
            hi = mid - 1
    line = max(0, hi)
    return line, offset - line_starts[line]


def _pos_to_offset(text: str, line: int, character: int) -> int:
    line_starts = _line_col_index(text)
    if line < 0:
        return 0
    if line >= len(line_starts):
        return len(text)
    line_start = line_starts[line]
    line_end = line_starts[line + 1] - 1 if line + 1 < len(line_starts) else len(text)
    return min(line_start + max(0, character), line_end)


def _strip_leading_comments(sql: str) -> Tuple[str, Optional[str]]:
    """Return SQL without leading comments/whitespace, and any magic format hint."""
    i = 0
    n = len(sql)
    hint: Optional[str] = None
    while i < n:
        while i < n and sql[i].isspace():
            i += 1
        if sql.startswith("--", i):
            nl = sql.find("\n", i)
            i = n if nl == -1 else nl + 1
        elif sql.startswith("/*", i):
            end = sql.find("*/", i + 2)
            if end == -1:
                break
            inner = sql[i + 2 : end].strip().lower()
            if inner in MAGIC_FORMAT_HINTS and hint is None:
                hint = inner
            i = end + 2
        else:
            break
    return sql[i:], hint


def extract_magic_format_hint(sql: str) -> Optional[str]:
    """Extract SQL Developer magic comment format hint (e.g. SELECT /*csv*/ * FROM ...)."""
    for match in re.finditer(r"/\*\s*([A-Za-z]+)\s*\*/", sql[:300]):
        token = match.group(1).lower()
        if token in MAGIC_FORMAT_HINTS:
            return token
    return None


def classify_statement(sql: str) -> str:
    body, _ = _strip_leading_comments(sql)
    body = body.strip()
    if not body:
        return "ignore"
    if body.startswith("@") or body.startswith("@@"):
        return "sqlplus"
    first_word = body.split(None, 1)[0].upper().rstrip(";")
    if first_word in SQLPLUS_DIRECTIVES:
        return "sqlplus"
    if PLSQL_START_RE.match(body):
        return "plsql"
    if QUERY_RE.match(body):
        return "query"
    if DML_RE.match(body):
        return "dml"
    if TXN_RE.match(body):
        return "transaction-control"
    if SESSION_RE.match(body):
        return "session-control"
    if SYSTEM_RE.match(body):
        return "system-control"
    if DDL_RE.match(body):
        return "ddl"
    return "other"


def split_statements(script: str) -> List[StatementSpan]:
    """Split an Oracle SQL/PLSQL script into exact statement spans."""
    line_starts = _line_col_index(script)
    n = len(script)
    i = 0
    spans: List[StatementSpan] = []

    def push_span(raw_start: int, raw_end: int) -> None:
        chunk = script[raw_start:raw_end]
        # Trim outer whitespace while preserving exact offsets
        ltrim = len(chunk) - len(chunk.lstrip())
        rtrim = len(chunk) - len(chunk.rstrip())
        s = raw_start + ltrim
        e = raw_end - rtrim
        if s >= e:
            return
        text = script[s:e]
        stype = classify_statement(text)
        if stype == "ignore":
            return
        sl, sc = _offset_to_pos(line_starts, s)
        el, ec = _offset_to_pos(line_starts, e)
        spans.append(
            StatementSpan(
                text=text,
                start_offset=s,
                end_offset=e,
                start_line=sl,
                start_col=sc,
                end_line=el,
                end_col=ec,
                statement_type=stype,
                format_hint=extract_magic_format_hint(text),
            )
        )

    while i < n:
        # Skip whitespace
        while i < n and script[i].isspace():
            i += 1
        if i >= n:
            break

        stmt_start = i
        preview, _ = _strip_leading_comments(script[stmt_start:])
        if not preview.strip():
            break

        # Standalone slash separator
        if preview.startswith("/") and (len(preview) == 1 or preview[1] in "\r\n \t"):
            nl = script.find("\n", stmt_start)
            i = n if nl == -1 else nl + 1
            continue

        # Single-line SQL*Plus / SQLcl directive
        first_token = preview.split(None, 1)[0].upper().rstrip(";")
        if preview.startswith("@") or first_token in SQLPLUS_DIRECTIVES:
            nl = script.find("\n", stmt_start)
            end = n if nl == -1 else nl
            push_span(stmt_start, end)
            i = n if nl == -1 else nl + 1
            continue

        is_plsql = bool(PLSQL_START_RE.match(preview))

        # Scan character by character respecting quotes, q-quotes, and comments
        while i < n:
            ch = script[i]

            # Line comment
            if ch == "-" and i + 1 < n and script[i + 1] == "-":
                nl = script.find("\n", i + 2)
                i = n if nl == -1 else nl + 1
                continue

            # Block comment
            if ch == "/" and i + 1 < n and script[i + 1] == "*":
                end_c = script.find("*/", i + 2)
                i = n if end_c == -1 else end_c + 2
                continue

            # Oracle alternative quote literal q'[...]' or Q'!...!'
            if ch in ("q", "Q") and i + 2 < n and script[i + 1] == "'":
                delim = script[i + 2]
                close_delim = Q_CLOSE.get(delim, delim)
                end_q = script.find(close_delim + "'", i + 3)
                i = n if end_q == -1 else end_q + 2
                continue

            # Single-quoted string
            if ch == "'":
                i += 1
                while i < n:
                    if script[i] == "'":
                        if i + 1 < n and script[i + 1] == "'":
                            i += 2
                            continue
                        i += 1
                        break
                    i += 1
                continue

            # Double-quoted identifier
            if ch == '"':
                i += 1
                while i < n and script[i] != '"':
                    i += 1
                i = min(n, i + 1)
                continue

            # Standalone `/` on its own line terminates PL/SQL or SQL
            if ch == "/" and (i == 0 or script[i - 1] == "\n"):
                rest_end = script.find("\n", i)
                line_rest = script[i + 1 : n if rest_end == -1 else rest_end]
                if not line_rest.strip():
                    push_span(stmt_start, i)
                    i = n if rest_end == -1 else rest_end + 1
                    stmt_start = i
                    break

            # Semicolon terminates non-PL/SQL statements
            if ch == ";" and not is_plsql:
                push_span(stmt_start, i)
                i += 1
                stmt_start = i
                break

            i += 1
        else:
            push_span(stmt_start, n)

    return spans


def _iter_code_segments(sql: str):
    """Yield (start_idx, segment_text) outside strings and comments."""
    n = len(sql)
    i = 0
    seg_start = 0

    def flush(end: int):
        if seg_start < end:
            return (seg_start, sql[seg_start:end])
        return None

    while i < n:
        ch = sql[i]
        if ch == "-" and i + 1 < n and sql[i + 1] == "-":
            item = flush(i)
            if item:
                yield item
            nl = sql.find("\n", i + 2)
            i = n if nl == -1 else nl + 1
            seg_start = i
            continue
        if ch == "/" and i + 1 < n and sql[i + 1] == "*":
            item = flush(i)
            if item:
                yield item
            end_c = sql.find("*/", i + 2)
            i = n if end_c == -1 else end_c + 2
            seg_start = i
            continue
        if ch in ("q", "Q") and i + 2 < n and sql[i + 1] == "'":
            item = flush(i)
            if item:
                yield item
            delim = sql[i + 2]
            close_delim = Q_CLOSE.get(delim, delim)
            end_q = sql.find(close_delim + "'", i + 3)
            i = n if end_q == -1 else end_q + 2
            seg_start = i
            continue
        if ch == "'":
            item = flush(i)
            if item:
                yield item
            i += 1
            while i < n:
                if sql[i] == "'":
                    if i + 1 < n and sql[i + 1] == "'":
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            seg_start = i
            continue
        if ch == '"':
            item = flush(i)
            if item:
                yield item
            i += 1
            while i < n and sql[i] != '"':
                i += 1
            i = min(n, i + 1)
            seg_start = i
            continue
        i += 1

    item = flush(n)
    if item:
        yield item


def extract_binds(sql: str) -> List[Dict[str, Any]]:
    """Extract Oracle :bind variables outside strings/comments."""
    seen: Dict[str, Dict[str, Any]] = {}
    bind_re = re.compile(r"(?<![:\w]):([A-Za-z_][A-Za-z0-9_$#]*|[0-9]+)")
    for base_idx, seg in _iter_code_segments(sql):
        for m in bind_re.finditer(seg):
            name = m.group(1)
            upper = name.upper()
            # Skip PL/SQL trigger pseudo-records :NEW / :OLD
            if upper in ("NEW", "OLD"):
                continue
            # Skip assignment := if somehow matched
            abs_pos = base_idx + m.start()
            if abs_pos + 1 < len(sql) and sql[abs_pos + 1] == "=":
                continue
            if upper not in seen:
                seen[upper] = {
                    "name": name,
                    "value": "",
                    "dataType": "VARCHAR2",
                    "mode": "IN",
                }
    return list(seen.values())


def extract_substitutions(sql: str) -> List[Dict[str, Any]]:
    """Extract &var, &&var, DEFINE, and ACCEPT substitution definitions."""
    line_starts = _line_col_index(sql)
    results: List[Dict[str, Any]] = []
    defined: Dict[str, str] = {}
    seen_prompt_first: set[str] = set()

    for line in sql.splitlines():
        dm = DEFINE_RE.match(line)
        if dm:
            name, val = dm.group(1), dm.group(2).strip().strip("'")
            defined[name.upper()] = val
            results.append({"name": name, "kind": "DEFINED", "value": val})
            continue
        am = ACCEPT_RE.match(line)
        if am:
            name, dtype, fmt, default_val, prompt, hide = am.groups()
            item: Dict[str, Any] = {
                "name": name,
                "kind": "ACCEPT",
                "echoMode": "HIDDEN" if hide else "NORMAL",
            }
            if dtype:
                item["dataType"] = dtype.upper()
            if fmt:
                item["format"] = fmt
            if default_val:
                item["defaultValue"] = default_val.strip("'")
            if prompt:
                item["prompt"] = prompt.strip("'")
            results.append(item)

    subst_re = re.compile(r"(&&)([A-Za-z_][A-Za-z0-9_$#]*)\.?|(&)([A-Za-z_][A-Za-z0-9_$#]*)\.?")
    for base_idx, seg in _iter_code_segments(sql):
        for m in subst_re.finditer(seg):
            is_double = m.group(1) == "&&"
            name = m.group(2) if is_double else m.group(4)
            upper = name.upper()
            start_off = base_idx + m.start()
            end_off = base_idx + m.end()
            sl, sc = _offset_to_pos(line_starts, start_off)
            el, ec = _offset_to_pos(line_starts, end_off)
            rng = {
                "start": {"line": sl, "character": sc},
                "end": {"line": el, "character": ec},
            }
            if upper in defined:
                results.append(
                    {"name": name, "kind": "DEFINED", "value": defined[upper], "range": rng}
                )
            elif is_double:
                if upper not in seen_prompt_first:
                    seen_prompt_first.add(upper)
                    results.append(
                        {"name": name, "kind": "PROMPT_FIRST", "echoMode": "NORMAL", "range": rng}
                    )
            else:
                results.append(
                    {"name": name, "kind": "PROMPT_ALWAYS", "echoMode": "NORMAL", "range": rng}
                )

    return results


def apply_substitutions(sql: str, values: Dict[str, str]) -> str:
    """Substitute &var and &&var occurrences with user-provided values."""
    if not values:
        return sql
    lower_map = {k.upper(): v for k, v in values.items()}
    subst_re = re.compile(r"&&?([A-Za-z_][A-Za-z0-9_$#]*)\.?")

    def repl(match: re.Match[str]) -> str:
        name = match.group(1).upper()
        return lower_map.get(name, match.group(0))

    return subst_re.sub(repl, sql)


def extract_table_references(sql: str) -> List[Dict[str, Optional[str]]]:
    """Extract tables and aliases referenced in a SQL statement (for Column Picker & LSP)."""
    refs: List[Dict[str, Optional[str]]] = []
    seen = set()
    code_only = " ".join(seg for _, seg in _iter_code_segments(sql))
    for m in TABLE_REF_RE.finditer(code_only):
        schema = m.group("schema")
        table = m.group("table")
        alias = m.group("alias")
        if alias and alias.upper() in ALIAS_STOPWORDS:
            alias = None
        if table.upper() in ("SELECT", "DUAL") and not schema:
            if table.upper() == "SELECT":
                continue
        key = (schema.upper() if schema else None, table.upper(), alias.upper() if alias else None)
        if key not in seen:
            seen.add(key)
            refs.append({
                "schema": schema.upper() if schema else None,
                "table": table.upper(),
                "alias": alias,
            })
    return refs


def check_unbounded_dml(sql: str) -> Optional[str]:
    """Return a warning reason if SQL is an UPDATE/DELETE without WHERE, or TRUNCATE/DROP."""
    body, _ = _strip_leading_comments(sql)
    upper = " ".join(seg for _, seg in _iter_code_segments(body)).strip().upper()
    if re.match(r"^(?:DROP|TRUNCATE)\b", upper):
        return "Destructive DDL statement (DROP / TRUNCATE)"
    if re.match(r"^DELETE\b", upper) and not re.search(r"\bWHERE\b", upper):
        return "Unbounded DELETE without WHERE clause"
    if re.match(r"^UPDATE\b", upper) and not re.search(r"\bWHERE\b", upper):
        return "Unbounded UPDATE without WHERE clause"
    return None


def prepare_sql(sql: str, position: Optional[Dict[str, int]] = None) -> Dict[str, Any]:
    """Analyze SQL buffer at optional cursor position, returning `SqlPrepareResponse`."""
    spans = split_statements(sql)
    if not spans:
        return {"statementType": "ignore", "statementText": "", "binds": [], "substitutions": []}

    selected = spans[0]
    if position is not None:
        offset = _pos_to_offset(sql, int(position.get("line", 0)), int(position.get("character", 0)))
        found: Optional[StatementSpan] = None
        for sp in spans:
            if sp.start_offset <= offset <= sp.end_offset + 1:
                found = sp
                break
        if found is None:
            # Pick nearest preceding statement, or first statement if cursor is before all
            for sp in spans:
                if sp.start_offset <= offset:
                    found = sp
            if found is None:
                found = spans[0]
        selected = found

    resp: Dict[str, Any] = {
        "statementType": selected.statement_type,
        "statementText": selected.text,
        "statementRange": {
            "start": {"line": selected.start_line, "character": selected.start_col},
            "end": {"line": selected.end_line, "character": selected.end_col},
        },
        "binds": extract_binds(selected.text),
        "substitutions": extract_substitutions(selected.text),
        "tables": extract_table_references(selected.text),
    }
    if selected.format_hint:
        resp["formatHint"] = selected.format_hint
    if selected.statement_type == "query":
        resp["statementSqlId"] = compute_oracle_sql_id(selected.text)
    warning = check_unbounded_dml(selected.text)
    if warning:
        resp["safetyWarning"] = warning
    return resp
