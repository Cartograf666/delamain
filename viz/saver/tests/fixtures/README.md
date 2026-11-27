# Fixtures of the Metal port (S4; read by S5–S8)

Recorded once on 2026-11-27 from `python3 viz/tests/gl/serve.py` (fixture server on 127.0.0.1:8818, synthetic home and
workers under `/tmp/viz-gl2-18`, never the live hub home), after one `event` command, with
`curl -s 127.0.0.1:8818/<path> | python3 -m json.tool`; the server was stopped with `stop` and its workers cleaned up:

| File | Request | Content |
|---|---|---|
| `state.json` | `GET /state` | 6 open stages `fixture-1…6`, 5 workers each (claude, codex, pace), `fixture-2` with an owner question, `limits`, empty `celebrations` |
| `city.json` | `GET /city` | 6 projects (4 on a `mainPlot`, 2 on a tower pad), 3889 `plotOwners` |
| `history.json` | `GET /history?hours=168` | 30 journal lines |

`scenario.json` is written by hand over them: a `cityPatch` that adds two projects of `codex-backlog-20261023` (the
`tagPrefixes` case), 17 journal lines and 3 window cascades on a 1/60 s frame clock (QUESTION, BLOCKED, failed EXIT,
answers that clear them, `pace`/`watchdog` lines that must not heat, an unknown stage, `@owner`, `@hub`), and two state
patches (context growth, an owner question, a worker that leaves, a closed stage, a removed stage, a new backlog stage,
celebrations). Do not re-record the three files: every parity test reads them.
