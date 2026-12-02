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
| AIME 1983–2026 (Hugging Face datasets) | 1,052 problems; 691 with an AoPS solution checked against the official answer; 59 gap-fillers with unverified answers, hidden by default; 13 problems still missing |
| AMC 12 #21–25, 2000–2025 (Hugging Face) | 239 problems with answer choices; no solutions |
| AoPS Wiki | Not crawled: AoPS shows scripts a Cloudflare bot check. Every AIME/AMC problem links to its AoPS page instead ("More solutions on AoPS") |
| AHSME #26–30, 2021 Fall AMC 12 | Not covered yet |
| Asymptote figures (60 problems) | Source kept; rendering to images not built yet |
| Tournament discovery: HMMT, PUMaC, SMT, BMT, CMIMC, Math Prize for Girls | Done: 503 PDF sets listed in `pipeline/manifests/` |
| ARML | Manual: its site blocks scripts. Download PDFs to `pipeline/local_pdfs/arml/` and list them in `manifests/arml.json` |
| PDF → problems with Claude (Batch API) | Written, not yet run (needs an Anthropic API key) |
| Difficulty: position priors → bands A1/A2/A3 | Done; pairwise LLM calibration not built yet |
| Topic tags, dedupe, embeddings | Not built yet |
| AIMECore (answer checking, filters, review scheduling, Claude + OpenAI-compatible streaming, board tools, tutor prompts) | Done, 20 tests passing on Linux |
| Mock AIME (generated on the difficulty curve, or a real past AIME; timed; results + review queue) | Core logic tested; app screens written |
| Problem-of-the-day widget (home screen, lock screen, Mac desktop; streak) | Core logic tested; widget written |
| SwiftUI app + widget | Written, not yet compiled: needs Xcode on a Mac |

## Building the bank

```bash
cd pipeline
uv sync
uv run aime-pipeline seed                 # AIME + verified solutions -> work/hf.jsonl, AMC 12 #21-25 -> work/amc12.jsonl
uv run aime-pipeline discover             # tournament PDFs -> manifests/*.json (already committed)
export ANTHROPIC_API_KEY=...
uv run aime-pipeline extract --dry-run    # token count + cost estimate, spends nothing
uv run aime-pipeline extract --submit     # one Message Batch (50% price)
uv run aime-pipeline extract --collect <batch_id>
uv run aime-pipeline build                # merges work/*.jsonl -> dist/problems.sqlite + dist/assets/
uv run pytest
```

Where the problems come from: `gneubig/aime-1983-2024` and MathArena (AIME statements and answers), `Prompt48/AIME_Problem_Set_1983-2024` (AoPS solutions; its rows are partly misaligned, so a solution is matched by statement text and kept only when its final answer equals the official one) and `edev2000/amc12-full` (AMC 12). The AoPS Wiki itself serves scripts a bot check, so `aime-pipeline aops` stops right away; it stays in the code in case that changes.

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

Set your development team in the project to run on a device. Both the app and the widget use the App Group `group.local.aimeshuffler` (the widget reads today's problem from it), so register that group for your team in Xcode → Signing & Capabilities on both targets. iCloud sync also needs an iCloud container on that team. Without one the app stores progress locally.

You can also import a newer bank from inside the app: Sidebar → Import bank…. Progress is keyed by stable problem ids, so it carries over.

Core logic tests: `cd app/Packages/AIMECore && swift test`.

## Mock AIME

Sidebar → Mock AIME → New mock AIME:

- **Generated**: #1–5 from the AIME 1–5 band, #6–10 from 6–10, #11–15 from 11–15, easiest first within each group, with topics mixed. Only problems with 000–999 answers are used, and by default only ones you haven't seen.
- **Real past AIME**: any AIME whose 15 problems are all in the bank.

The clock is wall time (3 hours by default) and keeps running if you leave the app; an unfinished test resumes on launch and submits itself at the deadline. AI help is off until you submit. Results show the score per group of five and the time spent on each problem. Each problem is recorded as an attempt, misses go into the review queue, and tapping a row opens the problem with its solutions and the tutor.

## Problem of the day

Each day picks one problem: AIME 1–5 level on Monday and Tuesday, 11–15 level on Friday and Saturday, 6–10 level otherwise. The pick is seeded by the date, so every device with the same bank shows the same problem. The widget comes in small, medium and large sizes plus lock-screen sizes on iPhone. It shows the statement as plain text (no figures) and your streak of solved daily problems, and tapping it opens the problem in the app. The app precomputes 14 days whenever it comes to the foreground.

## AI setup

Settings → Which AI. Providers:

| Provider | What you enter | Notes |
|---|---|---|
| Local model | Base URL + model name | Any OpenAI-compatible server (Ollama, LM Studio, llama.cpp, vLLM, mlx-lm). At home use the lab's LAN address, e.g. `http://192.168.1.20:11434/v1`; away, Tailscale or an SSH tunnel to `127.0.0.1`. |
| Claude | Anthropic API key | Model and thinking level pickers. Default Claude Opus 5.5. |
| OpenAI | API key + model | |
| Gemini | API key + model | Uses Gemini's OpenAI-compatible endpoint. |
| OpenRouter | API key + model | One key for many vendors' models (`vendor/model` names). |

For OpenAI, Gemini and OpenRouter, the **Models** button loads the list of models your key can use, so you don't have to type names. Keys are stored in the Keychain and synced with iCloud Keychain; requests go straight from your device to the provider.

**Automatic** (the default) uses the local model whenever it answers (`GET /models`, 1.5 s timeout, checked on every network change) and otherwise the cloud provider you pick under "When the local model isn't reachable, use". If that one has no key, it takes any other provider that has one. The chat header shows which provider and model are answering. The problem figure is sent as an image to OpenAI and Gemini; Claude gets the image and the Asymptote source.

The tutor gets the problem, its figure (image plus Asymptote source when there is one), the official answer and the published solutions. Its instructions tell it not to reveal any of them above the hint level you asked for. It can draw on the whiteboard (angle marks, equal ticks, auxiliary lines, labels, highlighted regions, named step frames) and search the bank for similar problems.
