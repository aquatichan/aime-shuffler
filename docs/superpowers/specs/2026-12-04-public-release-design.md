# Public release on iPhone and iPad

## Intent

Get the app to competition-math students we don't know (AIME hopefuls, people preparing for
HMMT, CMIMC and similar), through the App Store or a public TestFlight link, without us
hosting problem text we have no right to distribute. Later, the same setup should carry
community contributions and opt-in solve statistics.

## Goals

- An iPhone/iPad app that passes App Store review with no problem text built in.
- **Tournament problems:** retyped text and figure crops in a bank downloaded from our server
  on first launch, with updates checked on later launches. Only sources that have granted
  permission go into this bank.
- **AIME and AMC problems:** our server ships an index only (id, answer, difficulty, topics,
  AoPS URL). The statement, solutions and diagrams are read from the AoPS Wiki inside the app,
  then cached on the phone.
- **Diagrams:** nothing with a missing or bad figure is shown by default, following the same
  gate pattern as the math check.

## Non-goals (for now)

- Cross-user statistics and a contributor workflow: later. This design must not block them.
- Android, web, accounts, payments.

## Anti-goals (failure even if it works)

- **Our server serves MAA or AoPS text.** That includes cached AoPS pages kept on our side.
- **The app bulk-crawls AoPS.** For example, prefetching the whole AIME archive on first launch.
- **A student sees broken math or a problem that refers to a diagram they can't see.** This
  applies unless they turned on "Include unverified problems".

## Constraints

- AoPS blocks scripts with a Cloudflare bot check. A real browser view, used at a human pace,
  is expected to work, but this has to be confirmed first (see the spike below).
- Apple reviews the app, not the server's content. The app must still be usable at review time,
  with AIME through AoPS even if no tournament has said yes yet.
- iOS/iPadOS 18 minimum, as now.

## Approaches considered

**AIME/AMC content:**

1. **Read from AoPS in the app, cached on the phone.** Chosen. No hosting of MAA text. AoPS
   supplies the diagrams. Needs internet the first time each problem is opened, and the
   trimming breaks if AoPS changes its page layout.
2. **Tournaments only until MAA grants a license.** The app could launch without its namesake.
   Still: email MAA in parallel, and switch to approach 1's index plus server text if they
   agree.
3. **Host AIME text anyway.** Rejected: one takedown notice can pull the app.

**Delivery of the tournament bank:**

1. **Bundled in the app.** Rejected: every bank update needs an App Store release.
2. **Downloaded from our server once, with version checks.** Chosen. Small app, updates
   without Apple, and the future home of stats uploads.

**Local PDF crops** (fetch tournament PDFs from the source sites, crop on device): rejected.
AIME has no reliable official PDFs, and on-device math recognition is poor.

## Design

### 1. Source permissions registry

`pipeline/sources.json`, committed. Per source:

- `status`: granted, pending or denied
- the date asked and the contact
- the credit line and link the source wants shown

The public build includes tournament text only for `granted`. The private build (the owner's
own bank) is unchanged and includes everything.

### 2. Two build outputs

`build --public` writes `dist/public/`:

- **`bank-<version>.sqlite`**
  - Granted tournament problems: statement, solutions and figures, as today.
  - AIME/AMC rows: `statement` and solutions are empty, plus `content = "aops"` and
    `aops_url`.
  - AMC answer choices are left out; they're visible on the AoPS page.
  - Answers, difficulty, topics and flags are kept, so answer checking, Shuffle, mocks and
    review all work.
- **`figures-<version>.zip`**
- **`manifest.json`**: version, file URLs, sha256 and sizes, plus the minimum app version.

All of the existing gates apply before writing: math check, fixmath repairs, broken solutions
dropped, broken statements hidden.

### 3. Hosting

Any static HTTPS host serves `manifest.json` and the files. The builder picks one; a free
object store such as Cloudflare R2 or GitHub Pages on a separate public repo is enough. No
server code yet.

### 4. App: getting the bank

- **First launch:** a "Getting problems ready" screen downloads the manifest, the bank and the
  figures with a progress bar. It checks sha256 and installs into the existing
  `ProblemStore.importedDirectory`.
- **Later launches:** check the manifest at most once a day, download a newer bank in the
  background, and swap it in on the next launch. Attempts carry over because ids are stable.
- **Offline first launch:** a clear retry message. The app is unusable until the first
  download finishes.

### 5. App: AoPS problems

**The reader.** `ProblemPane` shows an `AoPSPageView` (WKWebView) instead of `MathWebView` for
`content == "aops"` rows.

- Injected CSS and JS hide everything on the page except the problem statement and its
  diagrams.
- Solution sections stay hidden until the student submits or presses Reveal, then show in
  place. This matters: AoPS lists the solutions directly under the problem.
- Diagrams are AoPS's own images, so this fixes the AIME geometry problems that are missing
  figures today.

**Cache.** After a page loads, save `createWebArchiveData()` to Application Support, keyed by
problem id. Later opens load the archive, so they're instant and work offline. Keep the cache
under a size limit (for example 200 MB) and evict the least recently used.

**Prefetch, at a human pace.** A hidden web view loads one page at a time, a few seconds
apart:
- today's problem;
- the next 3 in the shuffle queue (this means Shuffle picks one ahead);
- the 15 problems of a mock test when it starts. If any can't load, warn before the timer
  starts.

**Fallback.** If AoPS fails or shows a challenge page, show the challenge in the view so the
student can pass it like any browser user. If the page still doesn't load, show an "Open on
AoPS" button. The answer box keeps working either way.

**Tutor.** It reads the trimmed statement from the page (`innerText`) and a snapshot image of
it (`takeSnapshot`) on the student's device. That replaces the stored statement and figure for
AoPS problems.

### 6. Diagram gates (pipeline)

1. **Missing figures, for every source.**
   - Any problem whose statement mentions a figure (the existing `FIGURE_WORDS` test, plus
     extraction's `has_figure`) gets `figure_missing` and `needs_review` when it has no crop
     and no `[asy]`.
   - AoPS-read AIME/AMC problems are exempt, since AoPS supplies the figure.
   - Tournament extraction already flags this for most cases.
2. **Crop review page.** `build` writes `dist/figures-review.html`: every tournament crop next
   to its problem text, with Good/Bad buttons and an export.
   - The exported JSON goes into `pipeline/figure_reviews.json`, committed.
   - The build hides problems whose crop is marked bad until they're recropped.
   - Each crop's review is tied to a hash of the image, so a recrop needs a fresh review.
3. **Optional AI pre-check.** `enrich --tasks figurecheck` asks the model whether each crop
   looks complete for its problem. It only sorts suspect crops to the top of the review page;
   it never hides anything by itself.

### 7. Store readiness

- **Name.** "AIME" (and "AMC") are very likely MAA trademarks, so the store name should avoid
  them (see Open questions).
- **Privacy.** A privacy note: no data is collected; AI calls go straight from the device to
  the provider the user configured.
- **Credits.** Each problem shows its source credit from `sources.json`.

## Order of work

1. **Spike (throwaway):** load 20 AoPS problem pages in a WKWebView on a real iPhone at human
   pace, trim them, archive them, and reload them offline. If Cloudflare blocks the web view,
   stop and rethink AIME before building anything else.
2. Permission emails go out (owner), in parallel with everything below.
3. Pipeline: `sources.json`, `build --public`, the missing-figure gate, the review page.
4. App: bank download and updates.
5. App: AoPS reader, cache, prefetch, mock prefetch, tutor input.
6. Hosting, TestFlight public link, store listing.

## Left to the builder

- The hosting provider.
- The exact AoPS selectors for trimming (inspect their page markup).
- Cache size and prefetch spacing.
- Layout of the first-launch screen.

## Calls made in this design (not discussed; check these)

- AIME/AMC answers ship in our index. Answer checking needs them, and a short answer is
  closer to a fact than to creative text. This is still the riskiest thing we host; ask MAA
  about it in the same email.
- AMC choice text is not shipped. Students read the choices on the AoPS page and type the
  letter.
- Shuffle prefetches 3 ahead.
- The private, all-sources bank keeps working through "Import bank…" for the owner.

## Open questions

- **App name:** see Store readiness.
