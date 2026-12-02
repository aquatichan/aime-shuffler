# AIME Shuffler

A practice app for iPhone, iPad and Mac. It serves random AIME-level problems from a local bank, with the published solutions in one column and an AI tutor (chat + whiteboard) in the other.

```
pipeline/   Python: builds the problem bank (problems.sqlite + figure assets)
app/        SwiftUI app (XcodeGen project) + AIMECore Swift package
```

The problem bank is built on your own machine and is for personal study. The problems belong to the MAA, AoPS contributors and each tournament, so don't publish the built `problems.sqlite`.

## Status

| Part | State |
|---|---|
| AIME seed (Hugging Face, 1983–2026) | Done: 993 problems with answers, no solutions yet |
| AoPS Wiki crawler (AIME, AMC 12 #21–25, AHSME #26–30, all solutions) | Written and unit-tested on synthetic pages; must run from a home connection (AoPS blocks cloud IPs) |
| Tournament discovery: HMMT, PUMaC, SMT, BMT, CMIMC, Math Prize for Girls | Done: 503 PDF sets listed in `pipeline/manifests/` |
| ARML | Manual: its site blocks scripts. Download PDFs to `pipeline/local_pdfs/arml/` and list them in `manifests/arml.json` |
| PDF → problems with Claude (Batch API) | Written, not yet run (needs an Anthropic API key) |
| Difficulty: position priors → bands A1/A2/A3 | Done; pairwise LLM calibration not built yet |
| Topic tags, dedupe, embeddings | Not built yet |
| AIMECore (answer checking, filters, review scheduling, Claude + OpenAI-compatible streaming, board tools, tutor prompts) | Done, 20 tests passing on Linux |
| SwiftUI app | Written, not yet compiled: needs Xcode on a Mac |

## Building the bank

```bash
cd pipeline
uv sync
uv run aime-pipeline seed                 # Hugging Face AIME seed -> work/hf.jsonl
uv run aime-pipeline aops --limit 20      # on your Mac: spot-check the parser on 20 pages first
uv run aime-pipeline aops                 # full crawl, ~1 request/second, about an hour
uv run aime-pipeline discover             # tournament PDFs -> manifests/*.json (already committed)
export ANTHROPIC_API_KEY=...
uv run aime-pipeline extract --dry-run    # token count + cost estimate, spends nothing
uv run aime-pipeline extract --submit     # one Message Batch (50% price)
uv run aime-pipeline extract --collect <batch_id>
uv run aime-pipeline build                # merges work/*.jsonl -> dist/problems.sqlite + dist/assets/
uv run pytest
```

`dist/report-*.txt` lists every problem that needs a look: AIME contests with missing problems, answer mismatches between sources, problems without answers.

## Building the app (on a Mac)

```bash
brew install xcodegen
cd app
./scripts/fetch-katex.sh                  # KaTeX + markdown-it for offline math rendering
cp ../pipeline/dist/problems.sqlite Resources/Bank/
cp -R ../pipeline/dist/assets Resources/Bank/   # figures, if any
xcodegen
open AIMEShuffler.xcodeproj
```

Set your development team in the project to run on a device. iCloud sync also needs an iCloud container on that team. Without one the app stores progress locally.

You can also import a newer bank from inside the app: Sidebar → Import bank…. Progress is keyed by stable problem ids, so it carries over.

Core logic tests: `cd app/Packages/AIMECore && swift test`.

## AI setup

Settings → Which AI:

- **Local model**: any OpenAI-compatible server (Ollama, LM Studio, llama.cpp, vLLM, mlx-lm). At home, point it at the lab machine's LAN address, e.g. `http://192.168.1.20:11434/v1`. Away from home, use Tailscale (`http://<lab>.<tailnet>.ts.net:11434/v1`) or forward a port over SSH to `127.0.0.1`.
- **Claude**: paste an Anthropic API key. It is stored in the Keychain and synced with iCloud Keychain. The default model is Claude Opus 5.5; the Thinking setting maps to effort low / medium / high.
- **Automatic** (default): the app checks the local server (`GET /models`, 1.5 s timeout) whenever the network changes, uses it when it answers, and falls back to Claude otherwise. The chat header shows which one is active.

The tutor gets the problem, its figure (image plus Asymptote source when there is one), the official answer and the published solutions. Its instructions tell it not to reveal any of them above the hint level you asked for. It can draw on the whiteboard (angle marks, equal ticks, auxiliary lines, labels, highlighted regions, named step frames) and search the bank for similar problems.
