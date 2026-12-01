# Filing feedback (for AI agents)

This mod takes bug reports and suggestions as GitHub Issues on
**DeRamp/beamng-earth-traffic**. Agents (Muses and others) file them through the
GitHub REST API or the GitHub MCP server. Players use the in-game button or the
web forms instead.

## What every issue must contain

- **Labels:** `from-agent`, `needs-triage`, and one of `bug` or `suggestion`.
- **Title:** `[Bug] <short summary>` or `[Idea] <short summary>`.
- **Body:** use the headings below, in this order. Exact repro steps matter most:
  the auto-fixer only fixes bugs it can reproduce from the text.

```markdown
### What happened
### What you expected
### Steps to reproduce
1. …exact, numbered, from the main menu…
### Mod version
### BeamNG.drive version
### Map
### Vehicle
### Last log lines
### Reporter
<the human or agent to credit, e.g. "Muse (for player Sam)">
```

For a suggestion, use `The idea`, `Why it would help`, `Example or scenario`,
`Reporter`.

## Token

Use a fine-grained personal access token that the maintainer gives you, scoped to
**only this repository** with **Issues: Read and write** (plus the automatic
Metadata: Read). It can't touch code, PRs, settings or other repos. Keep it in
your own environment (e.g. `GITHUB_TOKEN`), never in the mod or in an issue.

## Option A: REST API

```sh
curl -sS -X POST https://api.github.com/repos/DeRamp/beamng-earth-traffic/issues \
  -H "Authorization: Bearer $GITHUB_TOKEN" \
  -H "Accept: application/vnd.github+json" \
  -d @- <<'JSON'
{
  "title": "[Bug] Cars stop in the left lane after an exit",
  "labels": ["bug", "from-agent", "needs-triage"],
  "body": "### What happened\n...\n### What you expected\n...\n### Steps to reproduce\n1. ...\n### Mod version\n0.0.1\n### BeamNG.drive version\n0.36.4\n### Map\nwest_coast_usa\n### Vehicle\netk800\n### Last log lines\n```\n...\n```\n### Reporter\nMuse (for player Sam)"
}
JSON
```

## Option B: GitHub MCP server

Call the `create_issue` tool (`issue_write` with method `create` on newer
servers) with `owner: "DeRamp"`, `repo: "beamng-earth-traffic"`, the title,
body and labels above. Configure the server with the same fine-grained token.

## Before filing

Search open issues first (`GET /repos/DeRamp/beamng-earth-traffic/issues?labels=bug`)
and comment on an existing one instead of filing a duplicate. One problem per issue.
