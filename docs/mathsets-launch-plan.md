# MathSets launch plan

The goal: students anywhere can install MathSets on their iPhone or iPad from a link and
practice, without us breaking copyright and without spending more than we have to.

Total cost: $99 a year for Apple's developer program, plus a few cents of AI when we fix
broken math. Nothing else costs money.

## The idea in one paragraph

The app doesn't come with problems built in. On first open, it downloads them from a free
spot on GitHub. Tournament problems (HMMT, CMIMC, Math Prize) are in that download, but only
from tournaments that said yes. AIME and AMC problems are different. We only send a list of
them: which problem it is, the answer, how hard it is and its topic. When a student opens one,
the app shows it straight from the AoPS website inside the app and saves it on the phone, so
it opens instantly and works offline next time. We never host AIME's wording ourselves.

## Steps

### Step 1. Test AoPS on your phone (free, do this first)

- **Me:** a small test screen that opens 20 AIME problems from AoPS, hides everything except
  the problem, and saves each page on the phone.
- **You:** run it on your iPhone, then turn on airplane mode and check the problems still open.
- **If it works:** go on to step 2.
- **If AoPS blocks it:** stop and rethink AIME before paying anything. The fallback is launching
  with tournament problems only, plus asking MAA for permission.

### Step 2. Ask the tournaments for permission (you, about 30 minutes)

- **Me:** a short email you can send to HMMT, CMIMC and Math Prize. It asks to include their
  problems in a free practice app, with their name and a link on every problem.
- **You:** send them and tell me who answers.
- Whoever says yes goes in. Whoever says no or doesn't answer stays out of the public version.
  You keep everything in your own copy either way.
- Optional: email MAA too. A no changes nothing.

### Step 3. Make a public version of the problem bank (me)

The build makes two versions:

- **Your private version:** everything, the way you use it now.
- **The public version:** the tournaments that said yes, plus the AIME/AMC list with no wording.

The same checks as today run on both. Broken math gets fixed or hidden. A problem that mentions
a diagram it doesn't have gets hidden.

### Step 4. Put the public version online (me, then one command from you)

- **Me:** set up a free public GitHub repo called `mathsets-data` to hold the download.
- **You:** each time you want to publish new problems, run one command.

### Step 5. App downloads problems on first open (me)

- **First open:** a "Getting problems ready" screen with a progress bar.
- **After that:** each time the app opens, it checks for a newer set and quietly updates.
- **Progress:** students' attempts and stats carry over.

### Step 6. Show AIME/AMC from AoPS inside the app (me)

- **What students see:** the problem and its diagram, with nothing else from the page.
- **Solutions:** stay hidden until the student answers or taps Reveal.
- **Offline:** every opened problem is saved on the phone. The app also loads the next 3
  shuffle problems ahead of time, plus all 15 when a mock test starts.
- **The rest works as now:** answer checking, shuffle, filters, review, stats.
- **If AoPS ever fails to load:** an "Open on AoPS" button appears, and the answer box still
  works.

### Step 7. Check the tournament diagrams once (you, about 20 minutes)

- **Me:** one web page showing every diagram next to its problem.
- **You:** scroll through and mark any that are cut off or wrong.
- Marked ones get hidden until they're fixed.

### Step 8. Rename to MathSets and add the small extras (me)

- New name and icon text.
- A short privacy note: we collect nothing, and AI questions go straight from the phone to the
  student's own AI provider.
- Each problem credits where it came from.

### Step 9. Release (you)

1. Pay Apple's $99 developer fee.
2. Upload the app from Xcode to TestFlight. I'll write the clicks out step by step.
3. Apple does one short review.
4. You get a public link that up to 10,000 people can use to install.

## What could go wrong

- **AoPS blocks the app.** Step 1 catches this before you pay anything.
- **Tournaments say no.** The app launches with AIME/AMC and whoever said yes. Others can be
  added later.
- **AoPS changes its website.** The problem view might show extra stuff until I update it,
  usually a small fix.
- **Apple asks questions in review.** Usually about the AI key or privacy. We answer and
  resubmit.

## Who does what

| You | Me |
|---|---|
| Run the step 1 test on your iPhone | Write all the code |
| Send the emails | Draft the emails |
| Scroll the diagram page once | Build the diagram page |
| Run one command to publish problems | Set up the publishing |
| Pay $99 and upload to TestFlight | Write out the upload clicks |
