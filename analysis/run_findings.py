"""Run analysis/findings.sql and print every result. Run from the repository root."""

from pathlib import Path

import duckdb

SQL_FILE = Path(__file__).with_name("findings.sql")

con = duckdb.connect()
for statement in duckdb.extract_statements(SQL_FILE.read_text(encoding="utf-8")):
    result = con.execute(statement)
    columns = [column[0] for column in result.description or []]
    rows = result.fetchall()
    if columns in ([], ["Count"]):  # CREATE VIEW statements return nothing useful
        continue
    print("\n" + " | ".join(columns))
    for row in rows:
        print(" | ".join(f"{v:,.2f}" if isinstance(v, float) else str(v) for v in row))
